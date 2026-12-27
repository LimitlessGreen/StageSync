#!/usr/bin/env python3
"""Klangbibliothek: Aufnahmen importieren und für die Engine aufbereiten.

  soundlib.py add DATEI... --name "Möwen Hafen" --mode scatter [--slice] [--license CC0 --author X --source URL]
  soundlib.py list
  soundlib.py remove ID
  soundlib.py gain ID dB

Modi (siehe engine/samples.scd):
  loop     Atmo-Schleife: wird nahtlos gemacht (Ende in den Anfang überblendet), Pegel auf -24 dBFS RMS
  textur   Granular-Teppich: wie loop aufbereitet, die Engine streut Körner daraus
  scatter  Pool aus Einzelereignissen (mehrere Dateien oder --slice: eine lange Aufnahme wird zerlegt)
  oneshot  Einzelereignis(se) auf Auslösen

Alles wird nach 48 kHz / 24 bit gewandelt (ffmpeg liest praktisch jedes Format), Gleichanteil/Rumpeln
unter 25 Hz entfernt, Stille an den Rändern abgeschnitten. Quasi-Mono-Stereo wird zu Mono.
Ergebnis: samples/lib/<id>/NN.wav + Eintrag in samples/lib/index.json (inkl. Lizenzangaben).
"""
import argparse, json, os, pathlib, re, shutil, subprocess, sys, time, unicodedata

import numpy as np
import soundfile as sf
from scipy.signal import butter, sosfiltfilt

ROOT = pathlib.Path(__file__).resolve().parent.parent
LIB = pathlib.Path(os.environ.get("SC80_LIB") or ROOT / "samples" / "lib")
INDEX = LIB / "index.json"
SR = 48000
MODES = ("loop", "textur", "scatter", "oneshot")


def slug(name):
    s = name.lower().replace("ä", "ae").replace("ö", "oe").replace("ü", "ue").replace("ß", "ss")
    s = unicodedata.normalize("NFKD", s).encode("ascii", "ignore").decode()
    return re.sub(r"[^a-z0-9]+", "_", s).strip("_")[:40] or "klang"


def load_index():
    if INDEX.exists():
        return json.loads(INDEX.read_text())
    return {"sounds": {}}


def save_index(idx):
    LIB.mkdir(parents=True, exist_ok=True)
    tmp = INDEX.with_suffix(".tmp")
    tmp.write_text(json.dumps(idx, indent=1, ensure_ascii=False))
    tmp.replace(INDEX)


def decode(path):
    """Beliebige Audiodatei -> float32 [n, ch] bei 48 kHz (max. 2 Kanäle)."""
    probe = subprocess.run(["ffprobe", "-v", "error", "-select_streams", "a:0", "-show_entries",
                            "stream=channels", "-of", "csv=p=0", str(path)], capture_output=True, text=True)
    if probe.returncode != 0 or not probe.stdout.strip():
        raise ValueError("keine lesbare Audiodatei")
    ch = min(int(probe.stdout.strip().split(",")[0]), 2)
    raw = subprocess.run(["ffmpeg", "-v", "error", "-i", str(path), "-vn", "-ar", str(SR), "-ac", str(ch),
                          "-f", "f32le", "-"], capture_output=True)
    if raw.returncode != 0:
        raise ValueError(f"Dekodieren fehlgeschlagen: {raw.stderr.decode()[-160:].strip()}")
    x = np.frombuffer(raw.stdout, dtype=np.float32).reshape(-1, ch).astype(np.float64)
    if len(x) < SR * 0.02:
        raise ValueError("Aufnahme ist zu kurz")
    return x


def db(v):
    return 20 * np.log10(max(v, 1e-9))


def clean(x):
    x = sosfiltfilt(butter(2, 25, "hp", fs=SR, output="sos"), x, axis=0)
    if x.shape[1] == 2:
        l, r = x[:, 0], x[:, 1]
        den = np.sqrt((l * l).sum() * (r * r).sum())
        if den == 0 or (l * r).sum() / den > 0.985 or min(np.abs(l).max(), np.abs(r).max()) < 1e-4:
            x = x.mean(axis=1, keepdims=True) if den > 0 else x[:, [int(np.abs(r).max() > np.abs(l).max())]]
    return x


def envelope(x, hop):
    m = np.abs(x).max(axis=1)
    n = len(m) // hop
    return np.sqrt((m[:n * hop].reshape(n, hop) ** 2).mean(axis=1) + 1e-12)


def trim(x, thresh_db=-50, pad=0.02):
    hop = SR // 100
    e = envelope(x, hop)
    if len(e) == 0:
        return x
    on = np.where(e > e.max() * 10 ** (thresh_db / 20))[0]
    if len(on) == 0:
        return x
    a = max(0, on[0] * hop - int(pad * SR))
    b = min(len(x), (on[-1] + 1) * hop + int(pad * SR))
    return x[a:b]


def fade(x, t_in=0.004, t_out=0.03):
    x = x.copy()
    a, b = min(int(t_in * SR), len(x) // 2), min(int(t_out * SR), len(x) // 2)
    if a:
        x[:a] *= np.linspace(0, 1, a)[:, None]
    if b:
        x[-b:] *= np.linspace(1, 0, b)[:, None]
    return x


def make_loop(x, max_sec, xf_sec=3.0):
    """Nahtlose Schleife: gleichmäßigsten Ausschnitt wählen, Ende in den Anfang überblenden."""
    n_max = int(max_sec * SR)
    if len(x) > n_max:                       # Ausschnitt mit der ruhigsten Pegelkurve
        hop = SR // 2
        e = 20 * np.log10(envelope(x, hop))
        w = n_max // hop
        var = [e[i:i + w].std() for i in range(0, len(e) - w + 1, max(1, w // 8))]
        start = int(np.argmin(var)) * max(1, w // 8) * hop
        x = x[start:start + n_max]
    xf = int(min(xf_sec * SR, len(x) // 4))
    if xf < SR // 20:
        return x
    t = np.linspace(0, np.pi / 2, xf)[:, None]
    body = x[xf:].copy()
    body[-xf:] = body[-xf:] * np.cos(t) + x[:xf] * np.sin(t)   # gleiche Leistung
    return body


def slice_events(x, max_events=40):
    """Lange Aufnahme in Einzelereignisse zerlegen (Pegel über dem Grundgeräusch)."""
    hop = SR // 200
    e = 20 * np.log10(envelope(x, hop))
    floor = np.percentile(e, 20)
    thr = max(floor + 9, e.max() - 34)
    act = e > thr
    gap, minlen = int(0.18 * 200), int(0.07 * 200)
    segs, start, last = [], None, None
    for i, a in enumerate(act):
        if a:
            if start is None:
                start = i
            last = i
        elif start is not None and i - last > gap:
            segs.append((start, last)); start = None
    if start is not None:
        segs.append((start, last))
    out = []
    for a, b in segs:
        if b - a < minlen:
            continue
        s0 = max(0, a * hop - int(0.03 * SR))
        s1 = min(len(x), (b + 1) * hop + int(0.25 * SR))
        out.append((e[a:b + 1].max(), fade(x[s0:s1], 0.01, 0.2)))
    out.sort(key=lambda p: -p[0])
    return [seg for _, seg in out[:max_events]]


def add(files, name, mode, do_slice=False, max_sec=90.0, meta=None, gain_db=0.0, sound_id=None):
    if mode not in MODES:
        raise ValueError(f"Modus {mode}? ({', '.join(MODES)})")
    sid = sound_id or slug(name)
    idx = load_index()
    clips = []
    for f in files:
        x = clean(decode(f))
        if mode in ("loop", "textur"):
            x = trim(x, -60, 0.0)
            clips.append(make_loop(x, max_sec) if mode == "loop" else x[:int(max_sec * SR)])
        elif do_slice:
            clips += slice_events(x)
        else:
            clips.append(fade(trim(x)))
    if not clips:
        raise ValueError("kein verwertbares Material gefunden (bei --slice: keine Ereignisse über dem Grundgeräusch)")
    ch = max(c.shape[1] for c in clips)
    clips = [np.repeat(c, 2, axis=1) if c.shape[1] < ch else c for c in clips]
    # Pegel: Flächen auf RMS, Ereignisse gemeinsam auf Spitze (Verhältnis untereinander bleibt)
    if mode in ("loop", "textur"):
        clips = [c * min(10 ** (-24 / 20) / np.sqrt((c ** 2).mean() + 1e-12), 10 ** (-1 / 20) / np.abs(c).max())
                 for c in clips]
    else:
        g = 10 ** (-3 / 20) / max(np.abs(c).max() for c in clips)
        clips = [c * g for c in clips]
    out = LIB / sid
    if out.exists():
        shutil.rmtree(out)
    out.mkdir(parents=True)
    names = []
    for i, c in enumerate(clips):
        fn = f"{i + 1:02d}.wav"
        sf.write(out / fn, c.astype(np.float32), SR, subtype="PCM_24")
        names.append(f"{sid}/{fn}")
    entry = {"name": name, "mode": mode, "files": names, "channels": ch, "gain_db": gain_db,
             "seconds": round(sum(len(c) for c in clips) / SR, 1), "stamp": int(time.time()),
             "origin": [pathlib.Path(f).name for f in files]}
    entry.update({k: v for k, v in (meta or {}).items() if v})
    idx["sounds"][sid] = entry
    save_index(idx)
    return sid, entry


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    a = sub.add_parser("add")
    a.add_argument("files", nargs="+")
    a.add_argument("--name", required=True)
    a.add_argument("--mode", choices=MODES, default="loop")
    a.add_argument("--slice", action="store_true", help="lange Aufnahme in Einzelereignisse zerlegen")
    a.add_argument("--max", type=float, default=90.0, help="max. Länge für loop/textur (s)")
    a.add_argument("--gain", type=float, default=0.0)
    for k in ("license", "author", "source"):
        a.add_argument("--" + k, default="")
    sub.add_parser("list")
    r = sub.add_parser("remove"); r.add_argument("id")
    g = sub.add_parser("gain"); g.add_argument("id"); g.add_argument("db", type=float)
    args = ap.parse_args()

    if args.cmd == "add":
        sid, e = add(args.files, args.name, args.mode, args.slice, args.max,
                     {"license": args.license, "author": args.author, "source": args.source}, args.gain)
        print(f"lib:{sid}  {e['mode']}  {len(e['files'])} Datei(en)  {e['seconds']} s  {'stereo' if e['channels'] > 1 else 'mono'}")
    elif args.cmd == "list":
        for sid, e in sorted(load_index()["sounds"].items()):
            print(f"lib:{sid:<28} {e['mode']:<8} {len(e['files']):>3} Dat. {e['seconds']:>7} s  "
                  f"{e.get('license', '?'):<12} {e['name']}")
    elif args.cmd == "remove":
        idx = load_index()
        if idx["sounds"].pop(args.id, None) is None:
            sys.exit(f"{args.id} nicht gefunden")
        shutil.rmtree(LIB / args.id, ignore_errors=True)
        save_index(idx)
    elif args.cmd == "gain":
        idx = load_index()
        idx["sounds"][args.id]["gain_db"] = args.db
        idx["sounds"][args.id]["stamp"] = int(time.time())
        save_index(idx)


if __name__ == "__main__":
    main()
