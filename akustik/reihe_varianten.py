"""Varianten im Vergleich: Kalman, Frequenzschieber, Kerben, Kombinationen – über Stimmen, Wege, Szenen.

    uv run reihe_varianten.py "<Ordner mit Mikroport-Spuren>" ergebnisse/varianten.csv [Prozesse] [Szenen,...]
Alle Läufe mit Low-Cut 100 Hz (Kanalzug wie am Pult); Gewinn gegenüber „ohne“ (auch mit Low-Cut).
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

VARIANTEN = {
    "kalman": dict(afc="kalman"),
    "schieber5": dict(schieben=5),
    "kalman+schieber5": dict(afc="kalman", schieben=5),
    "kalman+kerben": dict(afc="kalman", kerben=True),
}
WEGE_HIER = ["steht Mitte", "steht vorn links", "quer 4 m", "nach vorn 4 m"]


def lauf(job):
    szene, stimme, datei, ab, wegname = job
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
    aus = {"szene": szene, "stimme": stimme, "weg": wegname}
    aus["ohne"], _ = f.hoechste(hs, s, start, FS, lowcut=100)
    for name, kw in VARIANTEN.items():
        k, _ = f.hoechste(hs, s, start, FS, lowcut=100, N=SZENEN[szene], **kw)
        aus[name] = None if k is None or aus["ohne"] is None else k - aus["ohne"]
        if "kerben" in kw:
            aus["kerben_anzahl"] = len(f.hoechste.kerben)
    return aus


if __name__ == "__main__":
    ordner, ziel = sys.argv[1], sys.argv[2]
    prozesse = int(sys.argv[3]) if len(sys.argv) > 3 else 4
    szenen = sys.argv[4].split(",") if len(sys.argv) > 4 else list(SZENEN)
    stimmen = []
    for st in STIMMEN:
        datei = glob.glob(f"{ordner}/{st}*{SITZUNG}.wav")[0]
        _, ab = ausschnitt(datei)
        stimmen.append((st, datei, ab))
    jobs = [(sz, st, d, ab, w) for sz in szenen for st, d, ab in stimmen for w in WEGE_HIER]
    felder = ["szene", "stimme", "weg", "ohne", *VARIANTEN, "kerben_anzahl"]
    with ProcessPoolExecutor(prozesse) as ex, open(ziel, "w", newline="") as fh:
        out = csv.DictWriter(fh, fieldnames=felder)
        out.writeheader()
        for r in ex.map(lauf, jobs):
            out.writerow(r)
            fh.flush()
            print(r, flush=True)
