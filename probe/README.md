# Probe: Kern gegen scsynth und SuperSonic

Zwei Wirte für denselben Rust-Kern (`../core/`): nativ gegen scsynth (`native/`) und im Browser gegen SuperSonic (`web/`).
Beide laden dieselben Klangdefinitionen (`../engine/defs/out/`, gebaut aus `../engine/defs/build.scd`), dasselbe Layout
(`../config/layout.json`) und dieselben Szenen (`../scenes/`).

## Bauen (im Repo-Stamm)
```
export PATH=$HOME/.cargo/bin:$PATH
QT_QPA_PLATFORM=offscreen sclang engine/defs/build.scd      # 30 Klangdefinitionen → engine/defs/out
cargo build --release                                        # Kern + nativer Wirt
(cd probe && wasm-pack build ../core --release --target web --out-dir ../probe/web/pkg -- --features wasm)
(cd probe/web && npm install && ln -s ../../engine/defs/out defs && ln -s ../../samples/lib samples \
   && ln -s ../../scenes scenes && ln -s ../../config/layout.json layout.json)
```

## Laufen lassen
```
cargo test -p stagecore                                      # Vergleichstests gegen das alte Pult
B=target/release/probe-native
$B hash  config/layout.json samples/lib/index.json scenes/kern/hafen.json 20
$B score config/layout.json samples/lib/index.json samples/lib engine/defs/out scenes/kern/hafen.json 20 /tmp/h.osc \
   4 /obj/glocke/trigger \; 8 /obj/moewen1/move 20 -30 6 \; 14 /room/preset bahnhof
scsynth -N /tmp/h.osc _ /tmp/h.wav 48000 WAV int16 -o 24 -i 12 -m 524288   # Lautsprecher 1–15, Vorschau auf 23/24
(cd probe/web && python3 -m http.server 8090)                # dann http://localhost:8090
(cd probe && ../.venv/bin/python test_web.py kern/hafen)     # Browser-Test ohne Bildschirm (auch: testhafen)
(cd probe && ../.venv/bin/python defs_test.py)               # lädt und startet jede Klangdefinition in SuperSonic
```

Mitschnitt und Abläufe offline: `SC80_REC=<ordner> SC80_SEQ=<ordner mit *.json>` vor `probe-native score`, dann z. B.
`2 /rec/start probe \; 8 /seq/run weg \; 16 /rec/stop` – scsynth schreibt `<ordner>/mitschnitt_probe.wav`.

## Live (Schritt 3g-1)
```
target/release/stageserver --scene hafen          # startet scsynth, spielt den Hafen; Daten unter kerndata/
.venv/bin/python -c "from pythonosc.udp_client import SimpleUDPClient as C; C('127.0.0.1',57150).send_message('/master/gain',[-10.0])"
```
Stumm testen: `SC_JACK_DEFAULT_OUTPUTS="" SC_JACK_DEFAULT_INPUTS=""` davor setzen und mit `/rec/start` mitschneiden.

## Ergebnis 2026-11-12 (Klang-Ebene)
- SuperSonic 0.97 lädt alle 20 Klangdefinitionen der Engine und startet sie ohne Fehler (1019 UGens).
- Nativ offline gerendert (20 s, 24 Kanäle): Hafen (8 synthetische Objekte) und Testhafen (14 Objekte aus Aufnahmen).
  Atmo-Lautsprecher, Sub und Vorschau führen Ton, Frontfills bleiben wie vorgesehen stumm, kein NaN,
  „Alles aus“ endet in Stille. scsynth braucht dafür `-m 524288` (je Objekt rund 2 MB Laufzeit-Speicher).
- Browser (Chromium ohne Bildschirm, ohne Sonder-Header): Hafen startet in 0,6 s, Testhafen in 6,4 s (94 Puffer);
  Master −20 dB senkt den Pegel um rund 20 dB, Raumwechsel und „Alles aus“ wirken, keine Konsolenfehler.
- Prüfsumme der Befehlsfolge (Hafen, 20 s) ist nativ und als WebAssembly gleich (`7b55527baded15ed`).
- Nicht geprüft: Anhören; Vergleich des Klangs mit dem alten Pult; CPU-Last im Browser; Safari/Firefox/Handy;
  Live-Betrieb gegen einen laufenden scsynth (der native Wirt kann bisher nur offline rendern).
- SuperSonic steht unter **AGPL-3.0-or-later**.
