"""Versuchsreihe: Verstärkungsgewinn der Auslöscher über mehrere Stimmen, Wege und Szenen.

    uv run reihe.py "<Ordner mit Mikroport-Spuren>" ergebnis.csv
Sucht je Spur den sprachreichsten 12-s-Ausschnitt und rechnet jede Kombination in einem eigenen Prozess.
"""
import csv
import glob
import sys
from concurrent.futures import ProcessPoolExecutor

import numpy as np
import soundfile as sf
from scipy.signal import resample_poly

import feedback_sim as f

FS, DAUER = 16000, 12.0
STIMMEN = ["03-Anton", "05-Yann", "07-Julia", "10-Emma", "12-Klara", "16-Cosima"]
SITZUNG = "260621_1940"
WEGE = {  # Name: (Start x,y; Ende x,y) im Layout, Bühne ist x -10..10, y -8..0
    "steht Mitte": ((0, -4), (0, -4)),
    "steht vorn links": ((-8, -1.5), (-8, -1.5)),
    "quer 4 m": ((-2, -4), (2, -4)),
    "nach vorn 4 m": ((3, -6), (3, -2)),
    "quer 8 m": ((-4, -3), (4, -3)),
}
SZENEN = {"park": 1024, "saal": 4096}


def ausschnitt(datei):
    """Startsekunde des 12-s-Fensters mit den meisten lauten Zehntelsekunden (erste 60 Minuten)."""
    fs = sf.info(datei).samplerate
    best = (-1.0, 0)
    with sf.SoundFile(datei) as h:
        for t in range(120, 3600, 20):
            h.seek(t * fs)
            w = h.read(int(DAUER * fs))
            if len(w) < DAUER * fs:
                break
            p = 10 * np.log10(np.mean(w.reshape(-1, fs // 10) ** 2, 1) + 1e-12)
            best = max(best, (float(np.mean(p > -45)), t))
    return best


def lauf(job):
    szene, stimme, datei, ab, wegname = job
    (x0, y0), (x1, y1) = WEGE[wegname]
    n = int(np.hypot(x1 - x0, y1 - y0) / 0.1) + 1
    weg = [(x0 + (x1 - x0) * i / max(n - 1, 1), y0 + (y1 - y0) * i / max(n - 1, 1)) for i in range(n)]
    ir, spk = f.szene(szene, FS, weg)
    hs, teil = f.gesamtpfad(ir, *f.matrix(spk, FS))
    fs = sf.info(datei).samplerate
    w, _ = sf.read(datei, start=int(ab * fs), frames=int(DAUER * fs))
    w = resample_poly(w, FS, fs)
    s = w / np.sqrt(np.mean(w**2))
    start = np.floor(min(f.grenze(hs[p], teil[p], spk, FS)[0] for p in range(len(hs)))) - 4
    aus = {"szene": szene, "stimme": stimme, "weg": wegname}
    aus["ohne"], _ = f.hoechste(hs, s, start, FS)
    for art in ("nlms", "kalman"):
        k, fehl = f.hoechste(hs, s, start, FS, afc=art, N=SZENEN[szene], mu=0.002)
        aus[art] = None if k is None or aus["ohne"] is None else k - aus["ohne"]
        aus[art + "_fehler"] = None if fehl is None else round(float(fehl), 1)
    return aus


if __name__ == "__main__":
    ordner, ziel = sys.argv[1], sys.argv[2]
    stimmen = []
    for st in STIMMEN:
        datei = glob.glob(f"{ordner}/{st}*{SITZUNG}.wav")[0]
        anteil, ab = ausschnitt(datei)
        print(f"{st}: ab {ab} s, {100 * anteil:.0f}% laut", flush=True)
        stimmen.append((st, datei, ab))
    jobs = [(sz, st, d, ab, w) for sz in SZENEN for st, d, ab in stimmen for w in WEGE]
    with ProcessPoolExecutor(max_workers=int(sys.argv[3]) if len(sys.argv) > 3 else 8) as ex, open(ziel, "w", newline="") as fh:
        out = None
        for r in ex.map(lauf, jobs):
            out = out or csv.DictWriter(fh, fieldnames=list(r))
            if fh.tell() == 0:
                out.writeheader()
            out.writerow(r)
            fh.flush()
            print(r, flush=True)
