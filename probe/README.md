# Machbarkeitsprobe (Schritt 2 aus PLAN_FUSION.md)

Eine Szene (`scene/hafen.json`), ein Rust-Kern (`../core/`), zwei Wirte: nativ gegen scsynth (`native/`) und im Browser
gegen SuperSonic (`web/`). Beide laden dieselben Klangdefinitionen (`defs/*.scsyndef`, gebaut aus `defs/build.scd`).

## Bauen
```
export PATH=$HOME/.cargo/bin:$PATH
QT_QPA_PLATFORM=offscreen sclang defs/build.scd            # Klangdefinitionen
mkdir -p web/samples/brandung web/samples/moewen            # Klänge mono 48 kHz
ffmpeg -i ../samples/lib/brandung_textur/01.wav -ac 1 -ar 48000 web/samples/brandung/01.wav
for f in ../samples/lib/moewen/*.wav; do ffmpeg -i $f -ac 1 -ar 48000 web/samples/moewen/$(basename $f); done
(cd .. && cargo build --release)                            # Kern + nativer Wirt, landet in ../target
wasm-pack build ../core --release --target web --out-dir ../probe/web/pkg -- --features wasm
(cd web && npm install && mkdir -p defs scene && cp ../defs/*.scsyndef defs/ && cp ../scene/hafen.json scene/)
```

## Laufen lassen
```
../target/release/probe-native hash  scene/hafen.json 30                       # Prüfsumme der Ereignisse
../target/release/probe-native score scene/hafen.json web/samples defs 30 /tmp/hafen.osc 15 moewen density 1.0
scsynth -N /tmp/hafen.osc _ /tmp/hafen.wav 48000 WAV int16 -o 2              # offline rendern
../target/release/probe-native play  scene/hafen.json web/samples defs 30 57110 # live gegen laufenden scsynth (ungetestet)
(cd web && python3 -m http.server 8090)                                      # dann http://localhost:8090
../.venv/bin/python test_web.py                                              # Browser-Test ohne Bildschirm
```

## Ergebnis 2026-11-12
- Nativ (scsynth offline): 30 s gerendert, Ton vorhanden (Spitze 0,41).
- Browser (Chromium ohne Bildschirm, SuperSonic 0.97 im postMessage-Modus, also ohne Sonder-Header): Engine, eigene
  Klangdefinitionen und 12 Klangdateien laden; Ton vorhanden; Dichte-Regler ändert die Ereignisrate (0,83 → 1,17 → 0 je s),
  Pegel-Regler wirkt; keine Konsolenfehler.
- Prüfsumme der ersten 30 s ist nativ und als WebAssembly gleich (`04e98c11555234e2`): der Kern rechnet bitgleich.
- Nicht geprüft: Anhören, Wellenform-Vergleich nativ gegen Browser, Live-Modus `play`, CPU-Last bei großen Szenen,
  Safari/Firefox/Handy, UGens außerhalb von PlayBuf/LPF/Pan2/FreeVerb2/EnvGen.
- SuperSonic steht unter **AGPL-3.0-or-later** (nicht GPL-3).
