"""Grobe 2D-Simulation der Lautsprecheranordnung (Outdoor, Freifeld).

Koordinaten: x quer (m, 0 = Mitte), y Tiefe (m, 0 = Bühnenkante, Publikum y>0, Bühne y<0).
Modell: Freifeld 1/r, Luftdämpfung vernachlässigt, Höhen nur für Abstände.
Ortung: Präzedenz mit Pegel-Abtausch (~1 dB/ms, max 10 dB im 1..30-ms-Fenster).
Delays: quellorientiert – jeder Lautsprecher bekommt d(Darsteller, LS)/c + Offset.
"""
import numpy as np
import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt

C = 343.0
EAR = 1.2
W, D, Y0 = 25.0, 45.0, 2.0          # Publikumsrechteck (Breite, Tiefe, erste Reihe)

# name, x, y, Höhe, Pegel dB @1m (relativ), Rolle
SPK = [
    ("L",   -13.5, -1.0, 5.0,  0.0, "main"),
    ("C",     0.0, -1.0, 6.0, -2.0, "main"),
    ("R",    13.5, -1.0, 5.0,  0.0, "main"),
    ("FF1",  -9.0,  0.0, 0.6, -20.0, "ff"),
    ("FF2",  -3.0,  0.0, 0.6, -20.0, "ff"),
    ("FF3",   3.0,  0.0, 0.6, -20.0, "ff"),
    ("FF4",   9.0,  0.0, 0.6, -20.0, "ff"),
    ("D1",   -8.0, 20.0, 4.0, -6.0, "delay"),
    ("D2",    0.0, 20.0, 4.0, -6.0, "delay"),
    ("D3",    8.0, 20.0, 4.0, -6.0, "delay"),
    ("SL",  -14.5, 24.0, 3.0, -8.0, "surr"),
    ("SR",   14.5, 24.0, 3.0, -8.0, "surr"),
    ("RL",  -10.0, 47.0, 3.5, -8.0, "surr"),
    ("RR",   10.0, 47.0, 3.5, -8.0, "surr"),
]
VOICE_DB = -26.0      # unverstärkte Stimme relativ zum Main-Pegel @1m
OFFSET_MS = 5.0       # zusätzliche Verzögerung, damit Darsteller zuerst ankommt

xs = np.linspace(-W / 2, W / 2, 101)
ys = np.linspace(Y0, Y0 + D, 181)
X, Y = np.meshgrid(xs, ys)


def dist(ax, ay, ah, bx, by, bh):
    return np.sqrt((ax - bx) ** 2 + (ay - by) ** 2 + (ah - bh) ** 2)


def spl_map(roles):
    e = np.zeros_like(X)
    for n, x, y, h, g, r in SPK:
        if r in roles:
            e += 10 ** ((g - 20 * np.log10(dist(X, Y, EAR, x, y, h))) / 10)
    return 10 * np.log10(e)


def loc_error(ax, ay):
    """Winkelfehler (Grad) zwischen wahrgenommener Quelle und Darsteller."""
    srcs = [("voice", ax, ay, 1.6, VOICE_DB, 0.0)]
    for n, x, y, h, g, r in SPK:
        if r in ("main", "ff", "delay"):
            dly = dist(ax, ay, 1.6, x, y, h) / C + OFFSET_MS / 1000
            srcs.append((n, x, y, h, g, dly))
    T, L = [], []
    for n, x, y, h, g, dly in srcs:
        d = dist(X, Y, EAR, x, y, h)
        T.append((dly + d / C) * 1000)
        L.append(g - 20 * np.log10(d))
    T, L = np.array(T), np.array(L)
    tfirst = T.min(axis=0)
    score = L - np.clip(T - tfirst, 0, 10) * 1.0 - (T - tfirst > 30) * 100
    win = score.argmax(axis=0)
    sx = np.array([s[1] for s in srcs])[win]
    sy = np.array([s[2] for s in srcs])[win]
    a_true = np.arctan2(ax - X, ay - Y)
    a_perc = np.arctan2(sx - X, sy - Y)
    return np.degrees(np.abs(np.angle(np.exp(1j * (a_perc - a_true)))))


def draw_spk(ax):
    for n, x, y, h, g, r in SPK:
        ax.plot(x, y, "s", color={"main": "k", "ff": "tab:blue", "delay": "tab:red",
                                    "surr": "tab:green"}[r], ms=6)
        ax.annotate(n, (x, y), xytext=(3, 3), textcoords="offset points", fontsize=7)
    ax.add_patch(plt.Rectangle((-W / 2, Y0), W, D, fill=False, ls="--", lw=0.8))
    ax.add_patch(plt.Rectangle((-W / 2, -10), W, 10, color="0.85"))
    ax.text(0, -5, "Bühne", ha="center", fontsize=8)
    ax.set_aspect("equal"); ax.set_xlim(-17, 17); ax.set_ylim(-11, 50)
    ax.invert_yaxis()


fig, axs = plt.subplots(1, 4, figsize=(18, 7))
front = spl_map({"main", "ff", "delay"})
im = axs[0].pcolormesh(X, Y, front - np.median(front), cmap="RdBu_r", vmin=-6, vmax=6)
axs[0].set_title(f"Frontsystem Pegel (dB rel. Median)\nSpanne 90%: "
                 f"{np.percentile(front,95)-np.percentile(front,5):.1f} dB")
plt.colorbar(im, ax=axs[0], shrink=0.6)
surr = spl_map({"surr"})
im = axs[1].pcolormesh(X, Y, surr - np.median(surr), cmap="RdBu_r", vmin=-6, vmax=6)
axs[1].set_title(f"Surround Pegel (dB rel. Median)\nSpanne 90%: "
                 f"{np.percentile(surr,95)-np.percentile(surr,5):.1f} dB")
plt.colorbar(im, ax=axs[1], shrink=0.6)
for k, (px, py) in enumerate([(0, -4), (-9, -3)]):
    err = loc_error(px, py)
    im = axs[2 + k].pcolormesh(X, Y, err, cmap="viridis_r", vmin=0, vmax=45)
    axs[2 + k].plot(px, py, "*", color="orange", ms=14)
    axs[2 + k].set_title(f"Ortungsfehler Darsteller @({px},{py})\n"
                         f"<15° auf {100*np.mean(err<15):.0f}% der Fläche")
    plt.colorbar(im, ax=axs[2 + k], shrink=0.6, label="Grad")
for a in axs:
    draw_spk(a)
fig.tight_layout()
fig.savefig("renders/layout_v1.png", dpi=110)
print("ok")
