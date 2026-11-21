"""Rückkopplungs-Labor: Mikro -> Matrix -> Lautsprecher -> Luft -> Mikro als geschlossene Schleife.

Szene aus config/layout.json (Park = Freifeld mit Boden und Fassade, Saal = Schuhkarton mit Nachhall).
Liefert: Verstärkungsgrenze ohne Hilfe (MSG), Anteil je Lautsprecher an der kritischen Frequenz,
und wie viel mehr Verstärkung ein einfacher adaptiver Auslöscher schafft (ASG).

Vereinfachungen: Lautsprecher als Niere (keine echte Richtwirkung), Mikro als Kugel ohne Körperschatten,
kein Wind; der Weg des Darstellers wird zwischen Stützpunkten überblendet.

    uv run feedback_sim.py --szene park
    uv run feedback_sim.py --szene saal --weg 0     # stehendes Mikro
"""
import argparse
import json
from pathlib import Path

import numpy as np
import pyroomacoustics as pra
from pyroomacoustics.directivities import Cardioid, DirectionVector
from scipy.linalg import solve_toeplitz
from scipy.signal import fftconvolve, lfilter

C = 343.0
ROLLEN_DB = {"main": 0.0, "ff": -6.0, "delay": -3.0}  # Mikro-Matrix: Pegel je Lautsprecher-Rolle


def szene(name, fs, mic_weg, fassade=None):
    """Impulsantworten ir[punkt][lautsprecher] samt Lautsprecherliste (nur die, die das Mikro bekommen)."""
    layout = json.loads((Path(__file__).parent.parent / "config/layout.json").read_text())
    spk = [s for s in layout["speakers"] if s["role"] in ROLLEN_DB]
    ox, oy = 22.0, 8.0 + (fassade or 12.0)  # Layout-Ursprung (Bühnenkante Mitte) im Raum
    if name == "park":
        # offen: nur der Rasen wirft zurück, auf Wunsch eine Wand `fassade` Meter hinter der Bühne
        mat = pra.make_materials(ceiling=0.999, east=0.999, west=0.999, north=0.999, floor=0.6,
                                 south=0.15 if fassade else 0.999)
        raum = pra.ShoeBox([44, oy + 60, 30], fs=fs, materials=mat, max_order=2, air_absorption=True)
    else:
        raum = pra.ShoeBox([44, oy + 52, 10], fs=fs, materials=pra.Material(0.4), max_order=10, air_absorption=True)
    nach_vorn = Cardioid(DirectionVector(azimuth=90, colatitude=90, degrees=True))
    for s in spk:
        raum.add_source([s["x"] + ox, s["y"] + oy, 3.0], directivity=nach_vorn)
    raum.add_microphone_array(np.array([[x + ox, y + oy, 1.5] for x, y in mic_weg]).T)
    raum.compute_rir()
    n = min(max(len(h) for zeile in raum.rir for h in zeile), int(0.7 * fs))
    ir = np.zeros((len(mic_weg), len(spk), n))
    for p, zeile in enumerate(raum.rir):
        for l, h in enumerate(zeile):
            ir[p, l, : min(n, len(h))] = h[:n]
    return ir, spk


def matrix(spk, fs):
    """Pegel und Verzögerung je Lautsprecher (Delay-Linie laufzeitrichtig zur Hauptbeschallung)."""
    g = np.array([10 ** (ROLLEN_DB[s["role"]] / 20) for s in spk])
    d = np.array([int(round(max(s["y"] + 1.0, 0) / C * fs)) if s["role"] == "delay" else 0 for s in spk])
    return g, d


def gesamtpfad(ir, g, d):
    """Mikro-Ausgang -> Mikro-Eingang über alle Lautsprecher: h[punkt], dazu Anteile teil[punkt][lautsprecher]."""
    P, L, n = ir.shape
    teil = np.zeros((P, L, n + d.max()))
    for l in range(L):
        teil[:, l, d[l] : d[l] + n] = g[l] * ir[:, l]
    return teil.sum(1), teil


def grenze(h, teil, spk, fs):
    """MSG aus dem Schleifengang (vorsichtig: Betrag allein, ohne Phase) und Anteil je Lautsprecher dort."""
    nfft = 1 << int(np.ceil(np.log2(h.shape[-1] * 8)))
    H = np.fft.rfft(h, nfft)
    k = np.argmax(np.abs(H))
    T = np.fft.rfft(teil, nfft)[:, k]
    anteil = np.real(T * np.conj(H[k])) / np.abs(H[k]) ** 2
    return -20 * np.log10(np.abs(H[k])), k * fs / nfft, sorted(zip(anteil, (s["name"] for s in spk)), reverse=True)


def sprache(n, fs, rng):
    """Sprachähnliches Signal: Stimmlippen-Impulse durch wechselnde Formanten, Zischlaute, Pausen."""
    out = np.zeros(n)
    vokale = [(730, 1090, 2440), (270, 2290, 3010), (300, 870, 2240), (530, 1840, 2480), (570, 840, 2410)]
    i, f0 = 0, 120.0
    while i < n:
        m = int(rng.uniform(0.08, 0.3) * fs)
        art = rng.choice(["v", "v", "v", "s", "p"])
        if art == "v":
            f0 = np.clip(f0 * rng.uniform(0.85, 1.18), 85, 220)
            x = np.zeros(m)
            ziel, t = f0 * rng.uniform(0.9, 1.1), 0.0  # Tonhöhe gleitet und zittert, sonst wäre sie unnatürlich starr
            while t < m:
                x[int(t)] = 1.0
                t += fs / (f0 + (ziel - f0) * t / m) * rng.normal(1, 0.015)
            for f in vokale[rng.integers(len(vokale))]:
                r = np.exp(-np.pi * 90 / fs)
                x = lfilter([1 - r], [1, -2 * r * np.cos(2 * np.pi * f / fs), r * r], x) + 0.3 * x
        elif art == "s":
            x = 0.15 * lfilter([1, -0.95], [1], rng.standard_normal(m))
        else:
            x = np.zeros(m)
        x *= np.hanning(2 * m)[:m] ** 0.2 * np.hanning(2 * m)[m:] ** 0.2 if m > 1 else 1
        out[i : i + m] = x[: n - i]
        i += m
    return out / np.sqrt(np.mean(out**2))


def lpc(x, ordnung=16):
    r = np.correlate(x, x, "full")[len(x) - 1 : len(x) + ordnung]
    if r[0] < 1e-12:
        return np.r_[1.0, np.zeros(ordnung)]
    r[0] *= 1.0001
    return np.r_[1.0, -solve_toeplitz(r[:-1], r[1:])]


class Kerben:
    """Pfeifdetektor + Kerbfilter im Mikroweg (Sicherheitsnetz hinter dem Auslöscher).

    Erkennung je Block auf dem Lautsprechersignal (Fenster `fen`): Spitze >= `papr` dB über dem Median,
    ohne Obertöne wie bei Stimme (PHPR: bei 2f und 3f mindestens `phpr` dB weniger) und `halten` Sekunden
    lang an derselben Stelle, oberhalb `f_min` (darunter Grundton, Brummen, Wind). Dann eine Kerbe dort (Güte `q`), erst -6 dB, bei erneutem Pfeifen je 3 dB tiefer
    bis `tiefe_max`; höchstens `anzahl` Kerben, die älteste weicht."""

    def __init__(self, fs, B, fen=2048, papr=15.0, phpr=10.0, halten=0.3, q=30.0, tiefe_max=-18.0, anzahl=8, f_min=150.0):
        self.k_min = int(f_min * fen / fs)
        self.fs, self.fen, self.papr, self.phpr, self.q = fs, fen, papr, phpr, q
        self.tiefe_max, self.anzahl = tiefe_max, anzahl
        self.blöcke = max(int(halten * fs / B), 1)
        self.zähler = {}  # Bin -> Blöcke in Folge
        self.liste = []  # [frequenz, tiefe_db, b, a, zustand]
        self.fenster = np.hanning(fen)
        self.protokoll = []  # (zeit, frequenz, tiefe)

    def _biquad(self, f, tiefe_db):
        # Glockenfilter (RBJ-Peaking) mit negativer Verstärkung: endliche Tiefe statt vollständiger Kerbe
        A = 10 ** (tiefe_db / 40)
        w = 2 * np.pi * f / self.fs
        al = np.sin(w) / (2 * self.q)
        b = np.array([1 + al * A, -2 * np.cos(w), 1 - al * A])
        a = np.array([1 + al / A, -2 * np.cos(w), 1 - al / A])
        return b / a[0], a / a[0]

    def filtern(self, blk):
        for k in self.liste:
            blk, k[4] = lfilter(k[2], k[3], blk, zi=k[4])
        return blk

    def prüfen(self, x_hist, zeit):
        if len(x_hist) < self.fen:
            return
        X = np.abs(np.fft.rfft(x_hist[-self.fen:] * self.fenster)) ** 2 + 1e-20
        db = 10 * np.log10(X)
        k = int(np.argmax(db[self.k_min :])) + self.k_min
        frei = db[k] - np.median(db) >= self.papr
        for h in (2, 3):
            if h * k < len(db) - 1 and db[h * k - 1 : h * k + 2].max() > db[k] - self.phpr:
                frei = False
        if not frei:
            self.zähler.clear()
            return
        # benachbarte Bins zählen gemeinsam (Frequenz wandert leicht)
        alt = next((b for b in self.zähler if abs(b - k) <= 1), None)
        n = self.zähler.pop(alt, 0) + 1 if alt is not None else 1
        self.zähler = {k: n}
        if n < self.blöcke:
            return
        self.zähler.clear()
        f = k * self.fs / self.fen
        breite = f / self.q
        vorh = next((e for e in self.liste if abs(e[0] - f) < breite), None)
        if vorh is not None:
            vorh[1] = max(vorh[1] - 3.0, self.tiefe_max)
            vorh[2], vorh[3] = self._biquad(vorh[0], vorh[1])
        else:
            if len(self.liste) >= self.anzahl:
                self.liste.pop(0)
            b, a = self._biquad(f, -6.0)
            vorh = [f, -6.0, b, a, np.zeros(2)]
            self.liste.append(vorh)
        self.protokoll.append((round(zeit, 2), round(f), vorh[1]))


class Schieber:
    """Frequenzschieber im Mikroweg (um `hz` nach oben): Hilbert-FIR + komplexe Mischung, blockweise mit Zustand.
    Bricht die Korrelation zwischen Stimme und Rückweg und verschiebt Resonanzen bei jedem Umlauf."""

    def __init__(self, fs, hz, taps=127):
        from scipy.signal import firwin2
        self.w = 2 * np.pi * hz / fs
        n = np.arange(taps) - (taps - 1) // 2
        h = np.where(n % 2, 2 / (np.pi * np.where(n == 0, 1, n)), 0.0) * np.hamming(taps)  # Hilbert-FIR
        self.h, self.verz = h, (taps - 1) // 2
        self.puffer = np.zeros(taps - 1)
        self.t = 0

    def __call__(self, blk):
        x = np.r_[self.puffer, blk]
        q = np.convolve(x, self.h, "valid")
        i = x[len(x) - len(blk) - self.verz : len(x) - self.verz]
        self.puffer = x[-len(self.puffer) :]
        ph = self.w * (self.t + np.arange(len(blk)))
        self.t += len(blk)
        return i * np.cos(ph) - q * np.sin(ph)


def schleife(hs, s, K_db, fs, afc=None, N=1024, mu=0.005, D=96, B=96, einlauf=3.0, cue=None, A=0.999, weiss=True, A_hoch=None, kerben=None, lowcut=None, schieben=None):
    """Geschlossene Schleife blockweise. hs: Gesamtpfade entlang des Wegs, s: Sprache am Mikro.

    afc: None | "nlms" | "pem" (vorgeweißt mit Sprachmodell) | "kalman" (Frequenzbereich, Schrittweite
    je Frequenz aus geschätzter Unsicherheit; A = wie beständig der Pfad angenommen wird). Die Verstärkung fährt nach `einlauf`
    Sekunden von 6 dB unter K_db auf K_db. Rückgabe: (stabil, e, Fehlausrichtung in dB je Block)."""
    T, nh = len(s), hs.shape[1]
    x = np.zeros(T + B)  # Signal auf dem Mikro-Bus hinter der Verstärkung (Referenz des Auslöschers)
    e = np.zeros(T)
    fb = np.zeros(T + B + nh)
    hd = np.zeros(N)
    fehl = []
    M = 256  # Kalman: Rahmenlänge je Teilstück
    Lp = M - B
    Pn = -(-N // Lp)
    W = np.zeros((Pn, M // 2 + 1), complex)
    P = np.full((Pn, M // 2 + 1), 1e-3)  # Unsicherheit des Pfads
    Ps = np.full(M // 2 + 1, 1e-6)  # Leistung von allem, was nicht Rückweg ist (Sprache)
    kante = int(einlauf * fs)
    if kerben is True:
        kerben = Kerben(fs, B)
    elif isinstance(kerben, dict):
        kerben = Kerben(fs, B, **kerben)
    schleife.kerben = kerben  # zum Nachsehen nach dem Lauf
    # Low-Cut im Kanalzug (Headset am Pult typisch 80–120 Hz, 2. Ordnung); None = keiner (wie die Reihe vom 13.11.)
    schieber = Schieber(fs, schieben) if schieben else None
    if lowcut:
        from scipy.signal import butter
        lc_b, lc_a = butter(2, lowcut, "highpass", fs=fs)
        lc_z = np.zeros(2)
    # Beständigkeit je Frequenz: geht der Darsteller, dreht sich die Phase oben schneller als unten.
    # 1 - A wächst mit f² von A (0 Hz) bis A_hoch (fs/2); A_hoch=None = überall gleich (alte Fassung)
    Af = A if A_hoch is None else 1 - ((1 - A) + ((1 - A_hoch) - (1 - A)) * np.linspace(0, 1, M // 2 + 1) ** 2)
    for n0 in range(0, T - B, B):
        # Verstärkung und Rückweg für diesen Block (x hängt nur von e bis n0-1 ab, weil D >= B)
        k_db = K_db - 6 * np.clip(1 - (n0 - kante) / fs, 0, 1)
        blk = slice(n0, n0 + B)
        alt = e[max(n0 - D, 0) : n0 + B - D]
        if lowcut and len(alt):
            alt, lc_z = lfilter(lc_b, lc_a, alt, zi=lc_z)
        if schieber is not None and len(alt):
            alt = schieber(alt)
        if kerben is not None and len(alt):
            kerben.prüfen(x[max(n0 - kerben.fen, 0) : n0], n0 / fs)
            alt = kerben.filtern(alt)
        x[n0 + B - len(alt) : n0 + B] = 10 ** (k_db / 20) * alt
        if cue is not None:
            x[blk] += cue[blk]
        pos = n0 / T * (len(hs) - 1)
        p, a = int(pos), pos - int(pos)
        h = hs[p] if a == 0 else (1 - a) * hs[p] + a * hs[p + 1]
        fb[n0 : n0 + B + nh - 1] += fftconvolve(x[blk], h)
        mic = s[blk] + fb[blk]
        if afc == "kalman":
            # Filter in Teilstücke der Länge Lp zerlegt, jedes mit eigenem Zustand je Frequenz
            lang = (Pn - 1) * Lp + M
            xl = np.zeros(lang)
            xl[max(lang - n0 - B, 0) :] = x[max(n0 + B - lang, 0) : n0 + B]
            ix = lang - M - Lp * np.arange(Pn)[:, None] + np.arange(M)
            X = np.fft.rfft(xl[ix])
            e[blk] = mic - np.fft.irfft((X * W).sum(0))[-B:]
            es = e[blk]
            if weiss:
                a_lpc = lpc(e[max(n0 + B - 512, 0) : n0 + B])
                X = np.fft.rfft(lfilter(a_lpc, 1, xl)[ix])
                es = lfilter(a_lpc, 1, e[max(n0 - 16, 0) : n0 + B])[-B:]
            E = np.fft.rfft(np.r_[np.zeros(M - B), es])
            X2 = np.abs(X) ** 2 * B / M
            E2 = np.abs(E) ** 2
            Ps = 0.9 * Ps + 0.1 * E2 if n0 else np.full_like(Ps, E2.mean() + 1e-6)
            Ps = np.maximum(Ps, 1e-3 * Ps.mean())  # keine Frequenz gilt je als völlig störungsfrei
            gew = P / ((P * X2).sum(0) + Ps + 1e-12)
            w = np.fft.irfft(Af * (W + gew * np.conj(X) * E))
            w[:, Lp:] = 0
            W = np.fft.rfft(w)
            P = Af * Af * (1 - gew * X2) * P + (1 - Af * Af) * (np.abs(W) ** 2 + 1e-6)
            hd = w[:, :Lp].ravel()
            m = min(len(hd), nh)
            fehl.append(10 * np.log10(np.sum((h[:m] - hd[:m]) ** 2) / np.sum(h**2) + 1e-12))
        elif afc:
            seg = np.zeros(N + B - 1)
            lo = n0 - N + 1
            seg[max(-lo, 0) :] = x[max(lo, 0) : n0 + B]
            e[blk] = mic - np.convolve(seg, hd, "valid")
            xs, es = seg, e[blk]
            if afc == "pem":  # beide Signale mit dem Sprachmodell des Fehlers weiß machen
                a_lpc = lpc(e[max(n0 + B - 512, 0) : n0 + B])
                xs = lfilter(a_lpc, 1, seg)
                es = lfilter(a_lpc, 1, e[max(n0 - 16, 0) : n0 + B])[-B:]
            hd += mu * np.correlate(xs, es, "valid")[::-1] / (N * (np.mean(xs**2) + 1e-3))
            fehl.append(10 * np.log10(np.sum((h[:N] - hd[: min(N, nh)]) ** 2) / np.sum(h**2) + 1e-12))
        else:
            e[blk] = mic
        if np.max(np.abs(e[blk])) > 300:
            return False, e[: n0 + B], fehl
    ende = e[-fs:]
    return bool(np.sqrt(np.mean(ende**2)) < 4 * np.sqrt(np.mean(s[-fs:] ** 2)) + 0.5), e, fehl


def hoechste(hs, s, start_db, fs, **kw):
    """Höchste Verstärkung in 1-dB-Schritten, bei der die Schleife ruhig bleibt.
    Mit Kerben steht danach in hoechste.kerben das Protokoll des letzten stabilen Laufs."""
    letzte, fehl = None, []
    hoechste.kerben = []
    for k in np.arange(start_db, start_db + 40, 1.0):
        ok, _, f = schleife(hs, s, k, fs, **kw)
        if not ok:
            break
        letzte, fehl = k, f
        hoechste.kerben = schleife.kerben.protokoll if schleife.kerben else []
    return letzte, (np.mean(fehl[-len(fehl) // 4 :]) if fehl else None)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--szene", choices=["park", "saal"], default="park")
    ap.add_argument("--fs", type=int, default=16000)
    ap.add_argument("--dauer", type=float, default=12.0)
    ap.add_argument("--weg", type=float, default=4.0, help="Meter, die der Darsteller in der Zeit geht (0 = steht)")
    ap.add_argument("--start", type=float, nargs=2, default=[-2.0, -4.0], help="Mikro x y im Layout")
    ap.add_argument("--taps", type=int, default=1024)
    ap.add_argument("--mu", type=float, default=0.005)
    ap.add_argument("--sprache", help="WAV mit echter Sprache statt der künstlichen Stimme")
    ap.add_argument("--ab", type=float, default=0.0, help="Startsekunde in der WAV")
    ap.add_argument("--fassade", type=float, help="Park: Wand so viele Meter hinter der Bühne")
    ap.add_argument("--cue-db", type=float, default=None, help="Zuspieler (Rauschen) auf demselben Bus, dB zur Sprache")
    ap.add_argument("--A", type=float, default=0.999, help="Kalman: Beständigkeit des Pfads je Block (0.99 = schnell)")
    ap.add_argument("--seed", type=int, default=1)
    a = ap.parse_args()

    rng = np.random.default_rng(a.seed)
    punkte = max(int(a.weg / 0.1), 0) + 1
    weg = [(a.start[0] + i * 0.1, a.start[1]) for i in range(punkte)]
    ir, spk = szene(a.szene, a.fs, weg, a.fassade)
    g, d = matrix(spk, a.fs)
    hs, teil = gesamtpfad(ir, g, d)
    T = int(a.dauer * a.fs)
    if a.sprache:
        import soundfile as sf
        from scipy.signal import resample_poly

        wfs = sf.info(a.sprache).samplerate
        w, _ = sf.read(a.sprache, start=int(a.ab * wfs), frames=int(a.dauer * wfs), always_2d=True)
        w = resample_poly(w[:, 0], a.fs, wfs)
        s = np.resize(w, T) / np.sqrt(np.mean(w**2))
    else:
        s = sprache(T, a.fs, rng)
    cue = None
    if a.cue_db is not None:
        cue = lfilter([1], [1, -0.9], rng.standard_normal(T + 96))
        cue *= 10 ** (a.cue_db / 20) / np.sqrt(np.mean(cue**2))

    msg = [grenze(hs[p], teil[p], spk, a.fs) for p in range(len(hs))]
    eng = min(range(len(msg)), key=lambda p: msg[p][0])
    m_db, f_krit, anteile = msg[eng]
    print(f"Szene {a.szene}, {len(spk)} Lautsprecher, Weg {a.weg} m ({punkte} Punkte), fs {a.fs} Hz, Pfad {hs.shape[1]} Werte")
    print(f"Grenze aus Schleifengang (engster Punkt x={weg[eng][0]:.1f}): {m_db:.1f} dB bei {f_krit:.0f} Hz")
    print("  Anteil je Lautsprecher dort: " + ", ".join(f"{n} {100 * w:.0f}%" for w, n in anteile[:5]))

    start = np.floor(m_db) - 4
    ohne, _ = hoechste(hs, s, start, a.fs)
    print(f"ohne Auslöscher stabil bis   {ohne} dB")
    for art in ("nlms", "pem", "kalman"):
        k, fehl = hoechste(hs, s, start, a.fs, afc=art, N=a.taps, mu=a.mu, cue=cue, A=a.A)
        if k is None:
            print(f"mit {art:6s} schon bei {start} dB instabil")
        else:
            print(f"mit {art:6s} stabil bis       {k} dB  (+{k - ohne:.0f} dB), Pfadfehler {fehl:.1f} dB")


if __name__ == "__main__":
    main()
