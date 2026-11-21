"""Kalman mit frequenzabhängiger Beständigkeit: Gewinn über A_hoch, Wege und Stimmen.

    uv run sweep_bewegung.py "<Ordner mit Mikroport-Spuren>" ergebnisse/bewegung.csv [Prozesse] [Szenen,...]
Wie reihe.py, aber nur Kalman mit verschiedenen A_hoch (Beständigkeit bei fs/2; leer = fest wie bisher).
"""
import csv
import glob
import sys
from concurrent.futures import ProcessPoolExecutor

import numpy as np
import soundfile as sf
from scipy.signal import resample_poly

import feedback_sim as f
from reihe import DAUER, FS, SITZUNG, STIMMEN, SZENEN, WEGE, ausschnitt

A_HOCH = [None, 0.99, 0.97, 0.9]
STIMMEN_HIER = STIMMEN[:3]
WEGE_HIER = ["steht Mitte", "quer 4 m", "nach vorn 4 m", "quer 8 m"]


def lauf(job):
    szene, stimme, datei, ab, wegname, a_hoch = job
    (x0, y0), (x1, y1) = WEGE[wegname]
    n = int(np.hypot(x1 - x0, y1 - y0) / 0.1) + 1
    weg = [(x0 + (x1 - x0) * i / max(n - 1, 1), y0 + (y1 - y0) * i / max(n - 1, 1)) for i in range(n)]
    ir, spk = f.szene(szene, FS, weg)
    hs, teil = f.gesamtpfad(ir, *f.matrix(spk, FS))
    fs = sf.info(datei).samplerate
    w, _ = sf.read(datei, start=int(ab * fs), frames=int(DAUER * fs))
    s = resample_poly(w, FS, fs)
    s /= np.sqrt(np.mean(s**2))
    start = np.floor(min(f.grenze(hs[p], teil[p], spk, FS)[0] for p in range(len(hs)))) - 4
    ohne, _ = f.hoechste(hs, s, start, FS)
    k, fehl = f.hoechste(hs, s, start, FS, afc="kalman", N=SZENEN[szene], A_hoch=a_hoch)
    return {"szene": szene, "stimme": stimme, "weg": wegname, "A_hoch": a_hoch or "",
            "ohne": ohne, "gewinn": None if k is None or ohne is None else k - ohne,
            "fehler": None if fehl is None else round(float(fehl), 1)}


if __name__ == "__main__":
    ordner, ziel = sys.argv[1], sys.argv[2]
    prozesse = int(sys.argv[3]) if len(sys.argv) > 3 else 4
    szenen = sys.argv[4].split(",") if len(sys.argv) > 4 else list(SZENEN)
    stimmen = []
    for st in STIMMEN_HIER:
        datei = glob.glob(f"{ordner}/{st}*{SITZUNG}.wav")[0]
        _, ab = ausschnitt(datei)
        stimmen.append((st, datei, ab))
    jobs = [(sz, st, d, ab, w, a) for sz in szenen for st, d, ab in stimmen for w in WEGE_HIER for a in A_HOCH]
    with ProcessPoolExecutor(prozesse) as ex, open(ziel, "w", newline="") as fh:
        out = csv.DictWriter(fh, fieldnames=["szene", "stimme", "weg", "A_hoch", "ohne", "gewinn", "fehler"])
        out.writeheader()
        for r in ex.map(lauf, jobs):
            out.writerow(r)
            fh.flush()
            print(r, flush=True)
