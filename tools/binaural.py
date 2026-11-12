"""Vereinfachte Kopfhörer-Vorschau: Mehrkanal-Aufnahme (Kanäle = config/layout.json) -> Stereo für eine Hörposition im Publikum.

Modell (ohne HRTF-Datensatz): Laufzeit + 1/r vom Lautsprecher zum Ohr,
ITD nach Woodworth, Kopfschatten als Tiefpass am abgewandten Ohr,
leichte Höhendämpfung für Lautsprecher hinter dem Hörer.
Aufruf: python3 tools/binaural.py in_mehrkanal.wav out.wav [x y]   (Standard: 0 24 = Publikumsmitte)
"""
import sys
import numpy as np
from scipy.io import wavfile
from scipy.signal import lfilter

import json, pathlib
_LAYOUT = json.loads((pathlib.Path(__file__).resolve().parent.parent / "config" / "layout.json").read_text())
SPK = [(s["x"], s["y"]) for s in _LAYOUT["speakers"]]
C, HEAD_R = 343.0, 0.0875


def onepole_lp(x, fc, sr):
    a = np.exp(-2 * np.pi * fc / sr)
    return lfilter([1 - a], [1, -a], x)


def frac_delay(x, d_samples):
    n = int(d_samples)
    frac = d_samples - n
    y = np.zeros(len(x) + n + 2)
    y[n:n + len(x)] += x * (1 - frac)
    y[n + 1:n + 1 + len(x)] += x * frac
    return y


def main():
    src, dst = sys.argv[1], sys.argv[2]
    lx, ly = (float(sys.argv[3]), float(sys.argv[4])) if len(sys.argv) > 4 else (0.0, 24.0)
    sr, x = wavfile.read(src)
    x = x.astype(np.float64)
    out = np.zeros((len(x) + int(sr * 0.3), 2))
    for i, (sx, sy) in enumerate(SPK):
        dx, dy = sx - lx, sy - ly
        dist = max(np.hypot(dx, dy), 1.0)
        az = np.arctan2(dx, -dy)            # 0 = nach vorn (Bühne), + = rechts
        lat = np.arcsin(np.clip(np.sin(az), -1, 1))
        itd = HEAD_R / C * (lat + np.sin(lat))   # >0: rechts früher
        sig = x[:, i] / dist
        if np.cos(az) < 0:                        # hinten: leicht dumpfer
            sig = onepole_lp(sig, 9000, sr)
        shadow = abs(np.sin(az))
        far = onepole_lp(sig, 20000 * (1 - 0.8 * shadow) + 800, sr) * (1 - 0.35 * shadow)
        near = sig
        base = dist / C * sr
        right, left = (near, far) if az >= 0 else (far, near)
        dl = base + max(itd, 0) * sr
        dr = base + max(-itd, 0) * sr
        yl, yr = frac_delay(left, dl), frac_delay(right, dr)
        out[:len(yl), 0] += yl[:len(out)]
        out[:len(yr), 1] += yr[:len(out)]
    out /= np.abs(out).max() * 1.12
    wavfile.write(dst, sr, (out * 32767).astype(np.int16))
    print(f"{dst}: Hörposition ({lx}, {ly}), {len(out)/sr:.1f} s")


if __name__ == "__main__":
    main()
