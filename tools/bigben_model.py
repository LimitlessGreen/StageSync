#!/usr/bin/env python3
"""Big Ben: Glockenmodell und Einzelschläge aus einer sauberen Aufnahme (Analyse → Resynthese).

  bigben_model.py [--plot]

Quelle: Freesound 833107 (CC0) – vier Viertelfolgen, 10 s freier Ausklang, 11 Stundenschläge, 37 s freier Ausklang.
Die fünf Glocken haben getrennte Teiltöne; darauf beruht alles:

  1. Teiltöne finden (Spektren in mehreren Auflösungen) und über die Pegelsprünge an den Anschlägen
     der richtigen Glocke zuordnen.
  2. Jeden Teilton schmalbandig verfolgen (komplexe Hüllkurve): Frequenz, Anfangspegel, Abklingzeit.
     Dicht liegende Teiltöne (Schwebung) bleiben als Gruppe zusammen und werden per Ausgleich getrennt.
  3. Einzelschlag je Glocke = Aufnahme ohne die Teiltöne der anderen Glocken; nach dem nächsten Schlag
     nur noch die eigenen Teilton-Bänder (echte Hüllkurven samt Schwebung), danach exponentiell verlängert.
     → voller Ausklang, nichts abgeschnitten. Die Große Glocke ist ihr letzter Schlag (37 s echt).
  4. Anschlag-Rest (Aufnahme ohne alle Teiltöne, ~0.6 s) für den Hybrid-Modus: echter Hammerschlag + Modalsynthese.

Ausgabe: samples/bigben/b<n>.wav, r<n>.wav · engine/bigben_model.scd · engine/data/bigben_model.json (+ .png)
"""
import argparse, json, pathlib, sys

import numpy as np
import soundfile as sf
from scipy.fft import fft, ifft, next_fast_len
from scipy.interpolate import CubicSpline
from scipy.optimize import least_squares
from scipy.signal import butter, find_peaks, sosfiltfilt
from scipy.signal.windows import blackmanharris

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import bell_partials as bp  # noqa: E402
import soundlib  # noqa: E402

ROOT, SR = soundlib.ROOT, soundlib.SR
OUT = ROOT / "samples" / "bigben"
SRC = "833107"
# Viertelschläge der Aufnahme: (Zeit s, Glocke)  0 = G#  1 = F#  2 = E  3 = B(H)
QUARTERS = [(0.74, 0), (1.62, 1), (2.31, 3), (3.815, 2), (4.47, 1), (5.075, 0), (5.845, 2), (7.035, 0),
            (7.785, 2), (8.46, 1), (9.115, 3), (10.555, 3), (11.29, 1), (11.88, 0), (12.58, 2)]
Q_FREE = 22.55            # bis hier klingen die Viertelglocken frei aus (dann 1. Stundenschlag)
HOUR_LAST, G_LEN = 59.675, 37.0
NAMES = ["G#", "F#", "E", "B", "Big Ben"]
SIG_MIN, SIG_MAX = 0.8, 12.0   # Bandbreite (Sigma, Hz) der Teilton-Filter
RES_LEN = [0.55, 0.55, 0.55, 0.55, 1.3]   # Länge des Anschlag-Rests (s)
MAX_MODES = 72


def refine_onset(hf_env, t):
    """Beginn des steilsten Anstiegs der Höhen (> 2.5 kHz) in ±30 ms."""
    i, k = int((t - 0.03) * SR), int(0.006 * SR)
    seg = np.log(hf_env[i: i + int(0.06 * SR) + k] + 1e-7)
    return (i + int(np.argmax(seg[k:] - seg[:-k]))) / SR


def spec_peaks(x, t0, t1, fmin, fmax, prom=12, span=75, above=20):
    seg = x[int(t0 * SR): int(t1 * SR)]
    n = next_fast_len(len(seg) * 4)
    S = 20 * np.log10(np.abs(np.fft.rfft(seg * blackmanharris(len(seg)), n)) + 1e-12)
    fr = np.fft.rfftfreq(n, 1 / SR)
    band = (fr > fmin) & (fr < fmax)
    # örtlicher Rauschboden: Median je Block (≥ 25 Hz bzw. 40 Filterbreiten), dazwischen interpoliert
    blk = max(int(25 / (fr[1] - fr[0])), int(160 * n / len(seg)))
    nb = len(S) // blk
    med = np.median(S[: nb * blk].reshape(nb, blk), 1)
    floor = np.interp(np.arange(len(S)), (np.arange(nb) + 0.5) * blk, med)
    pk, _ = find_peaks(S, prominence=prom, height=S[band].max() - span, distance=max(int(3 * n / len(seg)), 1))
    out = []
    for k in pk[band[pk] & (S[pk] > floor[pk] + above)]:
        a, b, c = S[k - 1], S[k], S[k + 1]
        out.append(fr[k] + 0.5 * (a - c) / (a - 2 * b + c) * (fr[1] - fr[0]))
    return out


class Seg:
    """Ausschnitt der Aufnahme mit Spektrum; liefert schmalbandige komplexe Hüllkurven."""

    def __init__(self, x, t0, t1):
        self.t0 = t0
        s = x[int(t0 * SR): int(t1 * SR)]
        self.n = next_fast_len(len(s) + SR)
        self.x = np.zeros(self.n)
        self.x[: len(s)] = s
        self.len = len(s)
        self.X = fft(self.x)
        self.T = self.n / SR
        self.fr = np.fft.fftfreq(self.n, 1 / SR)

    def gauss(self, f, sig):
        return np.exp(-0.5 * ((np.abs(self.fr) - f) / sig) ** 2)

    def track(self, f, sig):
        """→ (t, z): z·exp(i2π f_ref t) ist das analytische Bandsignal, t absolute Zeit, f_ref Bezugsfrequenz."""
        k0, h = int(round(f * self.T)), int(np.ceil(5 * sig * self.T))
        m = 1 << int(np.ceil(np.log2(8 * h + 8)))
        k = np.arange(k0 - h, k0 + h + 1)
        a = np.zeros(m, complex)
        a[(k - k0) % m] = 2 * self.X[k] * np.exp(-0.5 * ((k / self.T - f) / sig) ** 2)
        z = ifft(a) * (m / self.n)
        return self.t0 + np.arange(m) * self.T / m, z, k0 / self.T

    def filt(self, H):
        return np.real(ifft(self.X * H))[: self.len]


def env_at(t, z, a, b):
    m = (t >= a) & (t <= b)
    return np.sqrt(np.mean(np.abs(z[m]) ** 2)) if m.any() else 0.0


def assign(seg, f, sig, strikes):
    """Glocke, an deren Anschlägen der Pegel dieses Teiltons springt (None = keine)."""
    t, z, _ = seg.track(f, sig)
    st = 1 / (2 * np.pi * sig)
    d = 0.03 + 2 * st
    sc = {}
    for ts, b in strikes:
        if ts - d - 0.1 < seg.t0:
            continue
        pre, post = env_at(t, z, ts - d - 0.1, ts - d), env_at(t, z, ts + d, ts + d + 0.1)
        sc.setdefault(b, []).append((post - pre) / (post + pre + 1e-12))
    med = {b: float(np.median(v)) for b, v in sc.items()}
    b = max(med, key=med.get)
    return b if med[b] > 0.25 else None


def bands(cands):
    """Kandidaten [(f, bell)] → Gruppen dicht liegender Teiltöne einer Glocke mit Filterbreite nach Nachbarabstand."""
    cands = sorted(cands)
    groups = []
    for f, b in cands:
        if groups and groups[-1]["bell"] == b and f - groups[-1]["fs"][-1] < 1.6:
            groups[-1]["fs"].append(f)
        else:
            groups.append({"bell": b, "fs": [f]})
    for i, g in enumerate(groups):
        lo, hi = g["fs"][0], g["fs"][-1]
        d = min([lo - groups[i - 1]["fs"][-1]] if i else [1e9]) if True else 0
        d = min(d, groups[i + 1]["fs"][0] - hi if i + 1 < len(groups) else 1e9)
        g["fc"] = 0.5 * (lo + hi)
        g["sig"] = float(np.clip(d / 2.5, SIG_MIN, SIG_MAX)) + 0.5 * (hi - lo)
    return groups


def fit_group(seg, g, ts, t_free, max_t60):
    """Hüllkurve einer Gruppe verfolgen: Abklingen, Anfangspegel, Frequenzen der Mitglieder.
    Modell der Leistung: A²·exp(2·b·τ) + n² (n = Rauschboden des Bands); Schwebungs-Täler stören so nicht."""
    t, z, fref = seg.track(g["fc"], g["sig"])
    st = 1 / (2 * np.pi * g["sig"])
    ta, tb = ts + 2.5 * st, t_free - 2.5 * st
    m = (t >= ta) & (t <= tb)
    if m.sum() < 12:
        return None
    tt, zz = t[m], z[m]

    def fit(k0):
        tau, P = tt[k0:] - ts, np.log(np.abs(zz[k0:]) ** 2 + 1e-24)
        n0 = np.median(P[-max(len(P) // 8, 3):])
        e = max(len(P) // 6, 4)
        b0 = min(np.polyfit(tau[:e], P[:e], 1)[0] / 2, -0.03)
        a0 = np.max(P[:e]) - 2 * b0 * tau[0]
        r = least_squares(lambda p: np.logaddexp(p[0] + 2 * p[1] * tau, p[2]) - P, [a0, b0, n0], loss="soft_l1", f_scale=1.0)
        return r.x
    la, sl, ln = fit(0)
    if sl < 0 and -6.908 / sl > 5 and tt[-1] - ts > 4:      # lange Töne: erst nach den Echos (1.1 s) messen
        k0 = int(np.searchsorted(tt, ts + 1.15))
        la, sl, ln = fit(k0)
    else:
        k0 = 0
    if not (0.12 < -6.908 / min(sl, -1e-9) < max_t60):
        return None
    near = (t >= ts) & (t <= ts + max(0.3, 4 * st))
    a0 = min(np.exp(la / 2), 1.3 * np.abs(z[near]).max())
    n = np.exp(ln / 2)
    if a0 < 4 * n:
        return None
    t_n = ts + np.log(2.5 * n / a0) / sl          # ab hier geht der Ton im Rauschen des Bands unter
    ok = (tt >= tt[k0]) & (tt <= min(t_n, tt[-1]))
    if ok.sum() < 6:
        return None
    ph = np.unwrap(np.angle(zz[ok]))
    fofs = np.polyfit(tt[ok], ph, 1, w=np.abs(zz[ok]))[0] / (2 * np.pi)
    g.update(t=t, z=z, fref=fref, st=st, slope=float(sl), a0=float(a0), f=fref + float(fofs),
             t_fit=(float(tt[k0]), float(tt[ok][-1])), t60=float(-6.908 / sl))
    # Mitglieder der Gruppe (Schwebung): komplexe Amplituden per Ausgleich, gemeinsames Abklingen
    fs = g["fs"]
    g["members"] = [(g["f"], g["a0"])]
    if len(fs) > 1:
        tau = tt[ok] - ts
        A = np.stack([np.exp(sl * tau + 2j * np.pi * (f - fref) * tau) for f in fs], 1)
        c, *_ = np.linalg.lstsq(A, zz[ok], rcond=1e-3)
        amp = np.abs(c)
        if np.all(np.isfinite(amp)) and amp.max() < 2 * a0:
            g["members"] = [(float(f), float(am)) for f, am in zip(fs, amp) if am > 0.05 * amp.max()]
    return g


def render_band(g, ts, t_free, n, strong):
    """Bandsignal ab ts−4 ms in voller Rate: echte Hüllkurve, danach exponentielle Fortsetzung."""
    tt = ts - 0.004 + np.arange(n) / SR
    t, z = g["t"], g["z"]
    # echte Hüllkurve, solange der Ton über dem Rauschen liegt; schwache Töne gleich als Modell (Fremdschläge stören)
    tx = g["t_fit"][1] if strong else g["t_fit"][0]
    k1 = int(np.searchsorted(t, tx)) + 3
    k0 = max(int(np.searchsorted(t, ts - 0.01)) - 3, 0)
    cs = CubicSpline(t[k0:k1], z[k0:k1])
    real = tt <= t[k1 - 1]
    zr = np.zeros(n, complex)
    zr[real] = cs(tt[real])
    # Modell: Pegel aus der Ausgleichsgeraden, Phase stetig ab tx
    ph0 = np.angle(cs(tx))
    zm = np.exp(g["slope"] * (tt - ts)) * g["a0"] * np.exp(1j * (ph0 + 2 * np.pi * (g["f"] - g["fref"]) * (tt - tx)))
    xf = max(0.04, 2 * g["st"])
    wm = np.clip((tt - (tx - xf)) / xf, 0, 1)
    wm = 0.5 - 0.5 * np.cos(np.pi * wm)
    zz = zr * (1 - wm) + zm * wm
    return np.real(zz * np.exp(2j * np.pi * g["fref"] * tt))


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--plot", action="store_true")
    a = ap.parse_args()
    path, tag, meta = bp.fetch(SRC)
    x = soundlib.decode(path).mean(1).astype(np.float64)
    hf = sosfiltfilt(butter(4, 2500, "hp", fs=SR, output="sos"), x)
    hf_env = np.sqrt(np.convolve(hf ** 2, np.ones(96) / 96, "same"))
    q = [(refine_onset(hf_env, t), b) for t, b in QUARTERS]
    tg = refine_onset(hf_env, HOUR_LAST)
    print("Viertelschläge:", " ".join(f"{t:.3f}/{NAMES[b]}" for t, b in q), f"\nGroße Glocke: {tg:.3f}")

    # ---- 1. Kandidaten
    segq, segg = Seg(x, 0.0, Q_FREE + 0.2), Seg(x, tg - 3.0, tg + G_LEN + 2.0)
    cq = spec_peaks(x, 13.9, Q_FREE, 150, 3500, above=16)
    for f in spec_peaks(x, 12.75, 15.25, 150, 6000, prom=10, span=65, above=14):     # kürzer klingende Töne
        if all(abs(f - c) > 1.0 for c in cq):
            cq.append(f)
    for ts, b in q:
        for f in spec_peaks(x, ts + 0.02, ts + 0.42, 300, 7000, prom=8, span=55, above=13):
            if all(abs(f - c) > 5 for c in cq):
                cq.append(f)
    cq = sorted(cq)
    cg = spec_peaks(x, tg + 1.8, tg + 30, 60, 2600, above=16)
    for f in spec_peaks(x, tg + 0.3, tg + 3.3, 60, 5000, prom=10, span=65):
        if all(abs(f - c) > 0.7 for c in cg):
            cg.append(f)
    for f in spec_peaks(x, tg + 0.02, tg + 0.42, 300, 8000, prom=9, span=55, above=16):
        if all(abs(f - c) > 5 for c in cg):
            cg.append(f)
    print(f"Kandidaten: Viertel {len(cq)}, Große Glocke {len(cg)}")

    def nb_sig(f, lst):
        d = min((abs(f - c) for c in lst if abs(f - c) > 1.6), default=1e9)
        return float(np.clip(d / 2.5, SIG_MIN, SIG_MAX))
    cand_q = [(f, assign(segq, f, nb_sig(f, cq), q)) for f in cq]
    cand_q = [(f, b if b is not None else -1) for f, b in cand_q]      # −1: keiner Glocke zugeordnet → überall ausfiltern

    # ---- 2. Gruppen verfolgen
    last = {b: max(t for t, bb in q if bb == b) for b in range(4)}
    groups = {b: [] for b in range(5)}
    all_q = bands(cand_q)
    for g in all_q:
        if g["bell"] >= 0 and fit_group(segq, g, last[g["bell"]], Q_FREE, 60):
            groups[g["bell"]].append(g)
    for g in bands([(f, 4) for f in cg]):
        if fit_group(segg, g, tg, tg + G_LEN, 150):
            groups[4].append(g)

    # ---- 3. Einzelschläge
    OUT.mkdir(parents=True, exist_ok=True)
    for f in list(OUT.glob("b*.wav")) + list(OUT.glob("r*.wav")):
        f.unlink()
    res, wavs = {}, {}
    for b in range(5):
        seg, ts, t_free = (segg, tg, tg + G_LEN) if b == 4 else (segq, last[b], Q_FREE)
        gs = groups[b]
        top = max(g["a0"] for g in gs)
        gs = sorted((g for g in gs if g["a0"] > top * 10 ** (-62 / 20)), key=lambda g: -g["a0"])
        own = sum(seg.gauss(g["fc"], g["sig"]) for g in gs)
        own = own / np.maximum(own, 1)
        notch = np.ones(seg.n)
        if b < 4:
            for g in all_q:
                if g["bell"] != b:
                    notch *= 1 - seg.gauss(g["fc"], g.get("sig", SIG_MIN))
        nxt = min([t for t, bb in q if t > ts + 0.05] + [1e9]) if b < 4 else 1e9
        rl = min(RES_LEN[b], nxt - ts - 0.03)
        i0 = int((ts - 0.004 - seg.t0) * SR)
        if b == 4:
            n = int(G_LEN * SR)
            y = seg.x[i0: i0 + n].copy()
            fo = int(5 * SR)
            y[-fo:] *= np.linspace(1, 0, fo) ** 2
        else:
            t60max = max(g["t60"] for g in gs if g["a0"] > top * 0.03)
            n = int(min(max(t60max * 1.15, 6), 30) * SR)
            y = np.zeros(n)
            for g in gs:
                y += render_band(g, ts, t_free, n, g["a0"] > top * 10 ** (-26 / 20))
            fo = int(1.5 * SR)
            y[-fo:] *= np.linspace(1, 0, fo) ** 2
        r = seg.filt(notch * (1 - own))[i0: i0 + int((rl + 0.004) * SR)].copy()
        fo = int(0.7 * rl * SR)          # weich ausblenden (kein hörbarer Schnitt vor dem nächsten Schlag)
        r[-fo:] *= (0.5 + 0.5 * np.cos(np.linspace(0, np.pi, fo))) ** 2
        if b < 4:
            y[: len(r)] += r
        fi = int(0.003 * SR)
        for s in (y, r):
            s[:fi] *= np.linspace(0, 1, fi)
        wavs[b] = (y, r)
        modes = sorted(((f, am, g["t60"]) for g in gs for f, am in g["members"]), key=lambda m: -m[1])[:MAX_MODES]
        k = int(0.06 * SR)
        res[b] = {"name": NAMES[b], "strike_s": round(ts, 3), "len_s": round(n / SR, 2),
                  "modes": [[round(f, 3), am, round(t, 3)] for f, am, t in sorted(modes)],
                  "res_rms": float(np.sqrt(np.mean(r[fi: fi + k] ** 2))),
                  "res_t60": float(max(0.08, 6.908 / max(1e-3, -np.polyfit(
                      np.arange(8) * 0.03, [np.log(np.sqrt(np.mean(r[fi + j * 1440: fi + (j + 1) * 1440] ** 2)) + 1e-9)
                                            for j in range(8)], 1)[0])))}
        hum = min(res[b]["modes"], key=lambda m: m[0])
        print(f"{NAMES[b]:8s} Schlag {ts:7.3f} s · {len(res[b]['modes'])} Teiltöne ({len(gs)} Bänder) · {n / SR:4.1f} s"
              f" · tiefster {hum[0]:.1f} Hz T60 {hum[2]:.1f} s · Rest {rl:.2f} s")

    # ---- gemeinsamer Pegel: Spitze der Großen Glocke = 0.5
    gain = 0.5 / np.abs(wavs[4][0]).max()
    for b, (y, r) in wavs.items():
        sf.write(OUT / f"b{b}.wav", (y * gain).astype(np.float32), SR, subtype="FLOAT")
        sf.write(OUT / f"r{b}.wav", (r * gain).astype(np.float32), SR, subtype="FLOAT")
        res[b]["modes"] = [[f, round(am * gain, 6), t] for f, am, t in res[b]["modes"]]
        res[b]["res_rms"] = round(res[b]["res_rms"] * gain, 6)
        res[b]["res_t60"] = round(res[b]["res_t60"], 3)
        res[b]["peak"] = round(float(np.abs(y).max() * gain), 4)
    # gemessene Abstände der Viertelschläge (s) für die Engine
    tq = [0.07] + [t for t, _ in q]
    ioi = [[round(tq[c * 4 + k + 1] - tq[c * 4 + k], 2) for k in range(3)] + [round(tq[c * 4 + 4] - tq[c * 4 + 3], 2) if c < 3 else None]
           for c in range(4)]
    doc = {"meta": meta, "bells": res, "ioi": ioi}
    (bp.DATA / "bigben_model.json").write_text(json.dumps(doc, indent=1, ensure_ascii=False))
    sc = ROOT / "engine" / "bigben_model.scd"
    row = lambda r: "[" + ", ".join(f"[{f}, {am}, {t}]" for f, am, t in r["modes"]) + "]"
    sc.write_text(
        "// automatisch erzeugt von tools/bigben_model.py – Glockenmodell aus der Aufnahme\n"
        f"//   {meta.get('name')} – {meta.get('author')} ({meta.get('license')}) {meta.get('source')}\n(\n"
        "// je Glocke (G# F# E B, Große Glocke): Teiltöne [Hz, Amplitude, T60 s]\n~bb.modes = [\n"
        + ",\n".join(f"\t{row(res[b])}" for b in range(5)) + "\n];\n"
        + "~bb.smpFiles = " + json.dumps([f"b{b}.wav" for b in range(5)]) + ";   // ganzer Schlag mit Ausklang\n"
        + "~bb.resFiles = " + json.dumps([f"r{b}.wav" for b in range(5)]) + ";   // nur Anschlag (ohne Teiltöne)\n"
        f"~bb.resRms = [{', '.join(str(res[b]['res_rms']) for b in range(5))}];\n"
        f"~bb.resT60 = [{', '.join(str(res[b]['res_t60']) for b in range(5))}];\n)\n")
    print(f"→ {sc.relative_to(ROOT)}, samples/bigben/b0…4.wav r0…4.wav")
    if a.plot:
        import matplotlib
        matplotlib.use("Agg")
        import matplotlib.pyplot as plt
        fig, ax = plt.subplots(5, 2, figsize=(18, 20))
        for b in range(5):
            seg, ts = (segg, tg) if b == 4 else (segq, last[b])
            y = wavs[b][0]
            i0 = int((ts - 0.004 - seg.t0) * SR)
            n = min(len(y), int(12 * SR))
            for k, (s, ttl) in enumerate([(seg.x[i0: i0 + n], "Aufnahme ab Anschlag"), (y[:n], "Einzelschlag (neu)")]):
                ax[b, k].specgram(s + 1e-9 * np.random.randn(len(s)), NFFT=4096, Fs=SR, noverlap=3584, cmap="magma", vmin=-150)
                ax[b, k].set_ylim(0, 3000 if b == 4 else 5000)
                ax[b, k].set_title(f"{NAMES[b]} – {ttl}")
        fig.tight_layout()
        fig.savefig(bp.DATA / "bigben_model.png", dpi=60)
        print("→ engine/data/bigben_model.png")


if __name__ == "__main__":
    main()
