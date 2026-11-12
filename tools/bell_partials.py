#!/usr/bin/env python3
"""Teiltöne einer echten Glocke aus einer Aufnahme messen → Modalsynthese (Big Ben, Große Glocke).

  bell_partials.py analyse <freesound-id | datei> [--start s --end s] [--nominal-hint 330] [--plot]
  bell_partials.py merge  a.json b.json …        Messungen mehrerer Aufnahmen mitteln
  bell_partials.py quarters <id|datei> --start s --end s   Viertelglocken (Westminster-Folge) messen
  bell_partials.py apply  <json> … [--absolute]  → engine/bigben_measured.scd (lädt bigben.scd automatisch)

Ablauf analyse:
  1. Freesound-Vorschau (HQ-OGG) laden → samples/raw/freesound_<id>.ogg (Schlüssel: config/freesound.key)
  2. Anschläge finden (Spektralfluss); ohne --start/--end wird die längste regelmäßige Folge (3.5–7 s Abstand)
     als Stundenschläge genommen – Viertelschläge davor fallen damit raus.
  3. Je Anschlag: hochauflösendes Spektrum der ersten Sekunde → Spitzen (parabolisch interpoliert),
     Pegelverlauf je Spitze bis zum nächsten Schlag → Abklingzeit T60 (Geradenfit in dB, Rest vom Vorschlag abgezogen)
  4. Spitzen über alle Anschläge clustern (±0.6 %), nur was in ≥ 50 % der Schläge auftaucht
  5. Bezug: Nominal = stärkste Spitze nahe --nominal-hint; Schlagton (Prime) = Nominal / 2 → ratio = f / Prime
Ergebnis: engine/data/partials_<quelle>.json  (ratio, amp 0..1, t60 s, f Hz, hits)
"""
import argparse, json, pathlib, sys, urllib.request

import numpy as np
from scipy.signal import find_peaks, stft

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import soundlib  # noqa: E402

ROOT = soundlib.ROOT
RAW = ROOT / "samples" / "raw"
DATA = ROOT / "engine" / "data"
SR = soundlib.SR


def fetch(src):
    p = pathlib.Path(src)
    if p.exists():
        return p, p.stem, {"source": str(p)}
    import fetch_freesound as fs
    sid = int(src)
    r = fs.api(f"/sounds/{sid}/", fields=fs.FIELDS)
    out = RAW / f"freesound_{sid}.ogg"
    if not out.exists():
        RAW.mkdir(parents=True, exist_ok=True)
        with urllib.request.urlopen(r["previews"]["preview-hq-ogg"], timeout=120) as f:
            out.write_bytes(f.read())
    meta = {"source": r["url"], "name": r["name"], "author": r["username"], "license": fs.lic(r["license"])}
    print(f"{r['name']} · {meta['author']} · {meta['license']}")
    return out, f"fs{sid}", meta


def onsets(x):
    f, t, Z = stft(x, SR, nperseg=2048, noverlap=2048 - 480)
    m = np.log1p(np.abs(Z[(f > 80) & (f < 6000)]) * 50)
    flux = np.maximum(np.diff(m, axis=1), 0).sum(0)
    flux = (flux - np.median(flux)) / (np.percentile(flux, 99) - np.median(flux) + 1e-9)
    pk, _ = find_peaks(flux, height=0.25, distance=int(0.6 / (t[1] - t[0])))
    return t[1:][pk], flux[pk]


def regular_run(on, lo=3.5, hi=7.0):
    """Längste Folge von Anschlägen mit gleichmäßigem Abstand (Stundenschläge)."""
    best = []
    for i in range(len(on)):
        run = [on[i]]
        for t in on[i + 1:]:
            d = t - run[-1]
            if d < lo:
                continue
            if d > hi:
                break
            if len(run) > 1 and abs(d - (run[1] - run[0])) > 0.6:
                break
            run.append(t)
        if len(run) > len(best):
            best = run
    return best


def peaks_in(seg, fmin=55, fmax=4500):
    n = 1 << 17
    w = seg[: SR] * np.hanning(min(len(seg), SR))
    S = np.abs(np.fft.rfft(w, n))
    fr = np.fft.rfftfreq(n, 1 / SR)
    band = (fr > fmin) & (fr < fmax)
    Sdb = 20 * np.log10(S + 1e-12)
    floor = np.percentile(Sdb[band], 60)
    pk, _ = find_peaks(Sdb, prominence=8, height=floor + 12, distance=int(1.5 / (fr[1] - fr[0])))
    pk = pk[band[pk]]
    out = []
    for k in pk:   # parabolische Interpolation
        a, b, c = Sdb[k - 1], Sdb[k], Sdb[k + 1]
        d = 0.5 * (a - c) / (a - 2 * b + c)
        out.append((fr[k] + d * (fr[1] - fr[0]), b - 0.25 * (a - c) * d))
    return out


def t60(x, on, nxt, f):
    """Abklingzeit eines Teiltons zwischen Anschlag und nächstem Schlag."""
    hop, win = 0.05, 0.4
    n = int(win * SR)
    t0, t1 = on + 0.15, min(nxt - 0.05, on + 12)
    if t1 - t0 < 1.0:
        return None
    ph = np.exp(-2j * np.pi * f * np.arange(n) / SR) * np.hanning(n)
    def lev(t):
        i = int(t * SR)
        return np.abs(np.dot(x[i:i + n], ph)) ** 2 if i >= 0 and i + n <= len(x) else np.nan
    pre = lev(on - win - 0.03)
    ts = np.arange(t0, t1 - win, hop)
    p = np.array([lev(t) for t in ts])
    if not np.isfinite(pre):
        pre = 0
    # Rest des vorigen Schlags fällt mit weiter; grob als konstant abgezogen (konservativ)
    p = np.maximum(p - pre * 0.9, p * 0.02)
    L = 10 * np.log10(p + 1e-20)
    ok = L > L.max() - 40
    if ok.sum() < 6:
        return None
    sl = np.polyfit(ts[ok], L[ok], 1)[0]
    return float(np.clip(-60 / sl, 0.1, 120)) if sl < -0.2 else 120.0


def analyse(a):
    path, tag, meta = fetch(a.src)
    x = soundlib.decode(path).mean(1)
    on, _ = onsets(x)
    if a.start is not None:
        hits = [t for t in on if a.start <= t <= (a.end or 1e9)]
    else:
        hits = regular_run(on)
    if len(hits) < 2:
        sys.exit(f"zu wenig Anschläge gefunden ({len(hits)}); alle Onsets: {np.round(on, 1).tolist()} → --start/--end setzen")
    print(f"{len(hits)} Anschläge: {np.round(hits, 2).tolist()}")
    nexts = hits[1:] + [min(hits[-1] + 15, len(x) / SR)]
    per = []
    for t, nx in zip(hits, nexts):
        i = int((t + 0.02) * SR)
        per.append([(f, A, t, nx) for f, A in peaks_in(x[i:i + SR * 2])])
    # Clustern
    allp = sorted(p for hp in per for p in hp)
    clusters = []
    for p in allp:
        if clusters and p[0] / clusters[-1][-1][0] < 1.006:
            clusters[-1].append(p)
        else:
            clusters.append([p])
    need = max(2, int(np.ceil(len(hits) * 0.5)))
    parts = []
    for c in clusters:
        if len({p[2] for p in c}) < need:
            continue
        f = float(np.median([p[0] for p in c]))
        A = float(np.median([p[1] for p in c]))
        strikes = {p[2]: p for p in c}   # je Anschlag nur der stärkste Treffer
        sample = sorted(strikes.values(), key=lambda p: -p[1])[:6]
        ds = [d for p in sample if (d := t60(x, p[2], p[3], p[0])) is not None]
        parts.append({"f": round(f, 2), "db": A, "t60": round(float(np.median(ds)), 2) if ds else None,
                      "hits": len(strikes)})
    if not parts:
        sys.exit("keine stabilen Teiltöne gefunden")
    # Bezug Nominal
    near = [p for p in parts if a.nominal_hint / 1.3 < p["f"] < a.nominal_hint * 1.3]
    nom = max(near, key=lambda p: p["db"]) if near else max(parts, key=lambda p: p["db"])
    prime = nom["f"] / 2
    # Rauschen/Stadt: tiefe Spitzen ohne messbares Abklingen raus – außer dem Hum (≈ Prime/2)
    hum = min((p for p in parts if p["f"] < prime * 0.8), key=lambda p: abs(p["f"] / prime - 0.5), default=None)
    parts = [p for p in parts if p is hum or not (p["f"] < prime * 0.95 and (p["t60"] or 120) >= 60)]
    if hum and (hum["t60"] or 120) >= 60:
        hum["t60"] = None   # in Schlagabständen nicht messbar → apply setzt Modellwert
    top = max(p["db"] for p in parts)
    parts = sorted(parts, key=lambda p: -p["db"])[: a.max]
    for p in parts:
        p["ratio"] = round(p["f"] / prime, 4)
        p["amp"] = round(10 ** ((p["db"] - top) / 20), 4)
    parts.sort(key=lambda p: p["f"])
    res = {"meta": meta, "strikes": len(hits), "nominal_hz": nom["f"], "strike_hz": round(prime, 2), "partials": parts}
    DATA.mkdir(parents=True, exist_ok=True)
    out = DATA / f"partials_{tag}.json"
    out.write_text(json.dumps(res, indent=1, ensure_ascii=False))
    show(res)
    print(f"→ {out.relative_to(ROOT)}")
    if a.plot:
        plot(x, hits, res, DATA / f"partials_{tag}.png")


def show(res):
    print(f"Nominal {res['nominal_hz']:.1f} Hz → Schlagton {res['strike_hz']:.1f} Hz")
    print("   f/Hz    ratio    amp    T60/s  Treffer")
    for p in res["partials"]:
        print(f"{p['f']:8.1f}  {p['ratio']:7.3f}  {p['amp']:5.3f}  {p['t60'] if p['t60'] else '  –':>6}  {p['hits']}")


def plot(x, hits, res, out):
    import matplotlib
    matplotlib.use("Agg")
    import matplotlib.pyplot as plt
    fig, ax = plt.subplots(2, 1, figsize=(12, 7))
    ax[0].specgram(x, NFFT=8192, Fs=SR, noverlap=6144, cmap="magma", vmin=-140)
    ax[0].set_ylim(0, 3000)
    for t in hits:
        ax[0].axvline(t, color="c", lw=0.6)
    ax[0].set_ylabel("Hz")
    for p in res["partials"]:
        ax[1].vlines(p["f"], 0, p["amp"], lw=2)
        ax[1].text(p["f"], p["amp"], f"{p['ratio']:.2f}", fontsize=7, ha="center", va="bottom")
    ax[1].set_xscale("log"); ax[1].set_xlabel("Hz"); ax[1].set_ylabel("amp")
    fig.tight_layout(); fig.savefig(out, dpi=110)
    print(f"→ {out.relative_to(ROOT)}")


def merge(a):
    rs = [json.loads(pathlib.Path(f).read_text()) for f in a.files]
    allp = sorted(((p["ratio"], p, i) for i, r in enumerate(rs) for p in r["partials"]), key=lambda q: q[0])
    cl = []
    for q in allp:
        if cl and q[0] / cl[-1][-1][0] < 1.008:
            cl[-1].append(q)
        else:
            cl.append([q])
    parts = []
    for c in cl:
        if len({q[2] for q in c}) < max(1, len(rs) // 2 + (len(rs) > 2)):
            continue
        ps = [q[1] for q in c]
        t = [p["t60"] for p in ps if p["t60"]]
        parts.append({"ratio": round(float(np.median([p["ratio"] for p in ps])), 4),
                      "amp": round(float(np.median([p["amp"] for p in ps])), 4),
                      "t60": round(float(np.median(t)), 2) if t else None,
                      "f": round(float(np.median([p["f"] for p in ps])), 2), "hits": len(ps)})
    res = {"meta": [r["meta"] for r in rs], "strikes": sum(r["strikes"] for r in rs),
           "nominal_hz": float(np.median([r["nominal_hz"] for r in rs])),
           "strike_hz": float(np.median([r["strike_hz"] for r in rs])), "partials": parts}
    out = DATA / "partials_merged.json"
    out.write_text(json.dumps(res, indent=1, ensure_ascii=False))
    show(res)
    print(f"→ {out.relative_to(ROOT)}")


# Nominale der Viertelglocken G#, F#, E, B relativ zum Nominal der Großen Glocke
# (gemessen an Freesound 259965, Westminster-Folge geprüft; gleichstufig wären es 2.52 / 2.245 / 2.0 / 1.498)
QUARTER_STEPS = [2.616, 2.27, 2.04, 1.518]
QUARTER_RING = [0.9, 0.95, 1.0, 1.15]


def new_peaks(x, t, dur, fmin=120, fmax=5000):
    """Spitzen nur der neu angeschlagenen Glocke: Leistungsspektrum nach minus vor dem Anschlag."""
    n, w = 1 << 16, int(dur * SR)
    i = int(t * SR)
    if i - w - int(0.02 * SR) < 0:
        return []
    win = np.hanning(w)
    P = lambda k: np.abs(np.fft.rfft(x[k:k + w] * win, n)) ** 2
    d = np.maximum(P(i + int(0.03 * SR)) - P(i - w - int(0.02 * SR)), 0)
    L = 10 * np.log10(d + 1e-12)
    fr = np.fft.rfftfreq(n, 1 / SR)
    band = (fr > fmin) & (fr < fmax)
    pk, _ = find_peaks(L, prominence=10, height=L[band].max() - 40, distance=int(2 / (fr[1] - fr[0])))
    return [(fr[k], L[k]) for k in pk[band[pk]]]


def quarters(a):
    """Viertelglocken: Schläge im Bereich --start/--end den 4 Glocken zuordnen (über ihr Nominal), Teiltöne je Glocke.
    Abklingzeiten sind zwischen den dichten Viertelschlägen nicht messbar → apply nimmt dafür das Modell."""
    path, tag, meta = fetch(a.src)
    x = soundlib.decode(path).mean(1)
    on, _ = onsets(x)
    hits = [t for t in on if a.start <= t <= a.end]
    great_nom = a.great_nominal
    noms = [great_nom * s for s in QUARTER_STEPS]
    per = {i: [] for i in range(4)}
    seq = [c for c in a.seq if c in "0123x"] if a.seq else None
    if seq and len(seq) != len(hits):
        sys.exit(f"--seq hat {len(seq)} Einträge, gefunden wurden {len(hits)} Schläge: {np.round(hits, 2).tolist()}")
    for k, (t, nx) in enumerate(zip(hits, hits[1:] + [hits[-1] + 1.5])):
        pk = new_peaks(x, t, min(max(nx - t - 0.05, 0.3), 0.6))
        if seq:   # Zuordnung über die bekannte Westminster-Folge (0=G#, 1=F#, 2=E, 3=B, x=überspringen)
            if seq[k] != "x":
                per[int(seq[k])].append((t, pk))
            continue
        # sonst: Nominal-Kandidat mit stärkster Spitze innerhalb ±4 %
        score = [max((A for f, A in pk if abs(f / n - 1) < 0.04), default=-999) for n in noms]
        b = int(np.argmax(score))
        if score[b] > -999:
            per[b].append((t, pk))
    bells = {}
    for b, lst in per.items():
        print(f"Glocke {b + 1}: {len(lst)} Schläge")
        if len(lst) < 2:
            continue
        allp = sorted(((f, A, t) for t, pk in lst for f, A in pk), key=lambda q: q[0])
        cl = []
        for q in allp:
            if cl and q[0] / cl[-1][-1][0] < 1.008:
                cl[-1].append(q)
            else:
                cl.append([q])
        need = max(2, int(np.ceil(len(lst) * 0.5)))
        parts = [{"f": float(np.median([q[0] for q in c])), "db": float(np.median([q[1] for q in c])),
                  "hits": len({q[2] for q in c})} for c in cl if len({q[2] for q in c}) >= need]
        # Nominal: Spitze mit Superquinte (×1.5) und Oktav-Nominal (×2.0–2.1) darüber, im Bereich ±12 % der Erwartung
        def has(f, lo, hi):
            return any(lo <= q["f"] / f <= hi for q in parts)
        cand = [p for p in parts if abs(p["f"] / noms[b] - 1) < 0.12]
        sc = lambda p: p["db"] + 12 * has(p["f"], 1.47, 1.53) + 12 * has(p["f"], 1.98, 2.12)
        nom = max(cand, key=sc) if cand else {"f": noms[b], "db": 0}
        prime, top = nom["f"] / 2, max(p["db"] for p in parts)
        parts = sorted(parts, key=lambda p: -p["db"])[: a.max]
        for p in parts:
            p.update(f=round(p["f"], 2), ratio=round(p["f"] / prime, 4), amp=round(10 ** ((p["db"] - top) / 20), 4), t60=None)
        parts.sort(key=lambda p: p["f"])
        bells[b] = {"nominal_hz": nom["f"], "strike_hz": round(prime, 2), "strikes": len(lst), "partials": parts}
        show(bells[b])
    out = DATA / f"quarters_{tag}.json"
    out.write_text(json.dumps({"meta": meta, "bells": bells}, indent=1, ensure_ascii=False))
    print(f"→ {out.relative_to(ROOT)}")


def sc_rows(ps, bell, a):
    def dec(p):
        if p["t60"]:
            return min(p["t60"], a.max_t60) * a.decay_scale
        if bell < 4:   # Modell wie in bigben.scd: 13 * ratio^-1, Hum 16 s, mal Nachklang-Faktor
            return (16 if p["ratio"] < 0.7 else 13 / p["ratio"]) * QUARTER_RING[bell]
        return a.max_t60 if p["ratio"] < 0.7 else 4
    keep = [p for p in ps if p["amp"] >= a.min_amp and p["ratio"] >= 0.45]   # unter dem Hum: Fremdton/Rest
    top = max(p["amp"] for p in keep)
    return ", ".join(f"[{p['ratio']}, {p['amp'] / top:.4f}, {dec(p):.2f}]" for p in keep)


def apply(a):
    lines, metas, used = [], [], []
    for fn in a.files:
        res = json.loads(pathlib.Path(fn).read_text())
        metas += res["meta"] if isinstance(res["meta"], list) else [res["meta"]]
        bells = {int(k): v for k, v in res["bells"].items()} if "bells" in res else {a.bell: res}
        for b, r in bells.items():
            lines.append(f"// Glocke {b + 1}: Schlagton {r['strike_hz']:.1f} Hz (Nominal {r['nominal_hz']:.1f} Hz)")
            lines.append(f"~bb.partials[{b}] = [{sc_rows(r['partials'], b, a)}];")
            if a.absolute:
                lines.append(f"~bb.freqs[{b}] = {r['strike_hz']:.2f};")
            used.append(b)
    seen, src = set(), []
    for m in metas:
        if m.get("source") not in seen:
            seen.add(m.get("source"))
            src.append(f"//   {m.get('name', '?')} – {m.get('author', '?')} ({m.get('license', '?')}) {m.get('source', '')}")
    out = ROOT / "engine" / "bigben_measured.scd"
    out.write_text("// automatisch erzeugt von tools/bell_partials.py apply – gemessene Teiltöne, ersetzen das Modell\n"
                   "// Quellen:\n" + "\n".join(src) + "\n// [ratio zur Prime, amp, T60 s]\n(\n"
                   + "\n".join(lines) + f"\n~bb.gain = ~bb.gain * {10 ** (a.gain_db / 20):.3f};   // Pegelausgleich gegenüber dem Modell"
                   + f"\n~bb.measured = {sorted(set(used))};\n)\n")
    print(f"Glocken {[b + 1 for b in sorted(set(used))]} → {out.relative_to(ROOT)}  (bigben.scd lädt sie beim nächsten Start)")


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    p = sub.add_parser("analyse")
    p.add_argument("src")
    p.add_argument("--start", type=float)
    p.add_argument("--end", type=float)
    p.add_argument("--nominal-hint", type=float, default=330.0, help="erwartetes Nominal (Big Ben ≈ E4)")
    p.add_argument("--max", type=int, default=28)
    p.add_argument("--plot", action="store_true")
    p = sub.add_parser("merge")
    p.add_argument("files", nargs="+")
    p = sub.add_parser("quarters")
    p.add_argument("src")
    p.add_argument("--start", type=float, required=True)
    p.add_argument("--end", type=float, required=True)
    p.add_argument("--great-nominal", type=float, default=335.0, help="gemessenes Nominal der Großen Glocke")
    p.add_argument("--seq", help='Glocke je Schlag in Westminster-Folge, 0=G# 1=F# 2=E 3=B x=überspringen, z. B. "2012 0213 x 3102"')
    p.add_argument("--max", type=int, default=20)
    p = sub.add_parser("apply")
    p.add_argument("files", nargs="+")
    p.add_argument("--bell", type=int, default=4)
    p.add_argument("--min-amp", type=float, default=0.02)
    p.add_argument("--max-t60", type=float, default=40.0)
    p.add_argument("--decay-scale", type=float, default=1.0)
    p.add_argument("--gain-db", type=float, default=4.0, help="Pegelausgleich gegenüber dem Modell")
    p.add_argument("--absolute", action="store_true", help="gemessene Tonhöhe statt E3 übernehmen")
    a = ap.parse_args()
    {"analyse": analyse, "merge": merge, "quarters": quarters, "apply": apply}[a.cmd](a)


if __name__ == "__main__":
    main()
