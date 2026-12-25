# Soundscapes „In 80 Tagen um die Welt“ – Arbeitsnotizen

## Ziel
Räumliche, in Echtzeit steuerbare Soundscapes (Dampfer, Züge, Restaurant, Hafen, …),
inkl. Distanz („weit weg“), volle Kontrolle pro Element.

## Architektur-Idee (Schichten)
1. **Quellen**: Einzel-Layer statt fertiger Atmos (Feldaufnahmen/Freesound, Synthese, KI-generiert)
2. **Objekte**: jede Quelle = Objekt mit Position, Distanz, Lautstärke, Variation
3. **Raum/Distanz**: Pegel ~1/r, Luftdämpfung (Tiefpass mit Distanz), Direkt/Hall-Verhältnis,
   frühe Reflexionen weg, Vorverzögerung, ggf. Doppler (Zug-Vorbeifahrt)
4. **Rendering**: Ambisonics (HOA) → Dekodierung auf Theater-Lautsprecher (oder Binaural zum Proben)
5. **Steuerung**: OSC/MIDI aus QLab o.ä., Szenen-Presets, Fader pro Layer

## Werkzeug-Kandidaten (frei)
- Echtzeit-Engine: Pure Data / SuperCollider (ATK), alternativ Reaper + IEM Plug-in Suite
- Spatial: IEM Plug-ins (MultiEncoder, RoomEncoder, AllRADecoder), SPARTA, SoundScape Renderer (WFS/VBAP)
- Steuerung: Open Stage Control, TouchOSC; Cue-Software QLab / Linux: Show Cue Systems
- KI: Stable Audio Open, AudioLDM2 / AudioGen (Text→Geräusch), Demucs/Source-Separation zum Säubern,
  ggf. RAVE (Timbre-Modelle, echtzeitfähig in Pd/Max)

## Entscheidungen (2026-11-07)
- Setup: 5.1 ohne Höhe – L, C, R, Ls, Rs + Sub → 2D-Panning (horizontal), kein 3D-Ambisonics nötig
- Eigene Cue-Software vorhanden → Engine bekommt saubere **OSC-API**, Cue-Software ist Master
- Epochentreu (~1872): Dampf, Segel, Pferde, Gaslicht-Ära; keine Motoren/Diesel
- Eigener Code ausdrücklich ok

## Architektur-Vorschlag v1
- Engine: SuperCollider (scsynth = Echtzeit-Audio, sclang = Logik/OSC). C++ nur falls nötig.
- Panning: VBAP 2D auf 5 Lautsprecher (Positionen eingemessen) ODER 2D-Ambisonics 3. Ordnung + Decoder;
  Vorschlag: VBAP für scharfe Quellen, Ambisonics/Diffus für Flächen-Atmos
- Center-Behandlung: Atmos meist ohne/leise Center (Sprache der Darsteller frei halten), punktuelle Effekte dürfen rein
- Sub: Bass-Management (Crossover ~80 Hz) + eigener LFE-Send (Dampfmaschine, Schiffshorn, Zug)
- Distanzmodell pro Objekt: Pegel, Luft-Tiefpass, Direkt/Hall, Pre-Delay, Doppler, Breite (fern = schmal + diffus)
- Hall: gemeinsamer Raum pro Szene (Hafen offen, Restaurant Saal, Bahnhofshalle), mehrkanalig dekorreliert
- Monitoring: binaurale Vorschau (virtuelles 5.0 über HRTF) zum Arbeiten am Schreibtisch

## OSC-Entwurf (Skizze)
/scene/load   <name> <fadeSec>
/obj/<id>/pos     <azimutDeg> <distM>       (oder x y)
/obj/<id>/move    <az> <dist> <sec>         (Fahrt, z.B. Zug-Vorbeifahrt)
/obj/<id>/gain    <dB> <fadeSec>
/obj/<id>/density <0..1>                    (z.B. Möwen-Häufigkeit, Gemurmel-Dichte)
/obj/<id>/trigger                           (Einzelereignis: Horn, Glocke)
/room/<name>/mix  <0..1>
Rückkanal: /status, Pegel-Meter → Cue-Software

## Erweiterung: Mikroports + Tracking + Raumakustik (2026-11-07)
- Cue-Software spricht OSC ✔ · Interface: Behringer WING (USB 48x48, ASIO; unter Linux class-compliant → JACK/PipeWire) · OS egal
- Mikroports laufen durch die Engine → **Latenz kritisch** (Ziel: Roundtrip < ~10 ms, Puffer 64–128 @48 kHz)
- Tracking → **quellorientierte Beschallung**: Pegel + Delay-Matrix pro Darsteller, sodass der erste Wellenfront-Eindruck
  vom Darsteller kommt (Präzedenzeffekt), statt hartem Panning. Bühnen-Delay-Referenz beachten.
- Raumakustik: Faltungshall mit mehrkanaligen IRs (latenzfreie, partitionierte Faltung) + algorithmischer Hall (FDN) als Ergänzung
  - Historische Räume (Dampfer-Salon, Reform Club, Bahnhofshalle 1870) existieren kaum → IRs **simulieren**
    (z.B. pyroomacoustics / eigene Image-Source + Ray-Tracing in Python), oder vergleichbare reale Räume messen (Sweep)
  - Gleicher Raum für Mikros UND Atmos → Darsteller und Geräusche „stehen im selben Raum“
- Risiko: Feedback bei Hall auf Mikros über 5 Lautsprecher → Hall eher spät/diffus, Ls/Rs vorsichtig, EQ/Gain-Struktur, Tests im Saal
- Arbeitsteilung: WING macht Kanalzug (Gain, EQ, Dynamik) der Mikros, Engine macht Raum/Position (seit 2026-12-25 kann der Kanalzug auch in der Engine liegen: SOUNDCHECK.md)

## Rahmen: Outdoor Schlosspark 25x45 m (2026-11-07)
- Tracking: OpenFollow (Ausgabeprotokoll noch klären) · 3–6 Mikroports, selten >10
- Outdoor = kein eigener Raumhall → künstliche Raumakustik ist der EINZIGE Raum; Engine liefert komplette Räumlichkeit
  - Vorteil: weniger Feedback-Probleme durch Raumresonanzen, Hall auf Mikros besser kontrollierbar
  - „Weit weg“ funktioniert outdoor besonders gut (keine Wände verraten die Lautsprecher)
- 45 m Tiefe: Schall braucht ~130 ms → Lautsprecher-Delays auf Publikum ausrichten; Präzedenz-Ortung gilt nur für Teil der Fläche
- 5 Lautsprecher für 25x45 m sind dünn: hinten L/R ggf. weit von vorderen Reihen weg → evtl. Delay-Linie/Frontfills prüfen
- Wetter/Wind: Höhenverluste über Distanz, Wind verweht HF; Temperatur ändert Schallgeschwindigkeit (Delays leicht nachführbar)
- Software-Strategie: Prototyp SuperCollider; falls Grenzen (Latenz, Wartbarkeit, GUI) → Spezialsoftware (C++/JUCE oder Rust), gleiche OSC-API

## Offene Fragen
- OpenFollow: welches Ausgabeprotokoll/Koordinaten? Update-Rate?
- Wo stehen Bühne, Publikum, Lautsprecher auf den 25x45 m? (Skizze)
- Lautsprechertypen/Leistung; Erweiterung möglich?
- Abstände/Winkel der Lautsprecher im Saal (für VBAP-Kalibrierung, Delays)

## Stand
- 2026-11-07: Workspace angelegt, Brainstorming. Volles Protokoll: SESSION_2026-11-07.md

## Layout v1 (2026-11-07) – tools/sim_layout.py → renders/layout_v1.png
- Vorschlag: Main L/C/R an Bühnenkante (geflogen/hoch), 4 Frontfills, Delay-Linie 3x bei y=20 m,
  Surround: Seiten SL/SR (~y=24) + hinten RL/RR, Subs mittig vor Bühne (später Cardioid/End-fire prüfen)
- Tracking-Protokoll: PSN bevorzugt (für Bühnentracking gemacht, 3D, feste Rate), OSC als Fallback
- Ergebnisse (grobes Freifeld-Modell, Kugelstrahler!): Front 90%-Spanne 11.5 dB (hinten zu leise),
  Ortung <15°: 71 % (Darsteller Mitte), 51 % (Darsteller seitlich). Schwachstelle: Zone direkt um Delay-Linie.
- Nächste Iteration: Richtcharakteristik einbauen, Delay-Linie höher/weiter, ggf. 2 Delay-Linien, Pegel optimieren

## Prototyp v0.1 (2026-11-08) – engine/
- SuperCollider 3.13 installiert, headless Test mit JACK-Dummy läuft fehlerfrei, CPU ~20 % (14 Ausgänge, 8 Objekte, 1 Mikro, FDN)
- Details/OSC-Tabelle: engine/README.md; Szene scenes/hafen.scd; Test engine/test_hafen.scd
- Erkenntnisse: Limiter.ar hat ~10 ms Lookahead → Begrenzer ohne Lookahead; Atmos braucht feste Zeitausrichtung
  (Delay-Linie sonst ~60 ms zu früh), Mikros haben eigene Matrix und umgehen sie
- Kopfhörer-Vorschau: tools/binaural.py (vereinfacht, ohne HRTF) → renders/test_hafen_binaural_*.wav
- Nächste Schritte: Anhören/Feedback, echte Samples, PSN-Eingang, Faltungshall + Raumsimulation, Latenz am WING messen

## Live-Pult v0.2 (2026-11-08)
- Wunsch: volle Live-Kontrolle per UI, Test-Stimme raus (klang furchtbar) → src_voice gelöscht
- ./start.sh startet JACK (Dummy-Takt) + Engine + Brücke; Pult http://localhost:8080 (Details engine/README.md)
- WSL: JACK kann nicht direkt auf WSLg-Pulse (kein mmap, alsa_out crasht) → eigene Brücke tools/jack2pulse.py (pacat, ~60 ms, nur Vorschau)
- Neue Szenen: seefahrt, salon (scenes/)
- Getestet: Headless-Browser (Szene laden, Trigger, Fader, Ziehen, Objekt anlegen), Pegel kommen an
- Offen: Klangqualität der Synth-Platzhalter → echte Samples; Pult-Szenen speichern; MIDI-Fader; WING statt Dummy

## Dampflok v0.3 (2026-11-08)
- Synthetische Lok mit Bedienung im Pult (Regler, Füllung, Bremse, Soll-Tempo, Physik, Strecke, Hähne, Ventil, Injektor, Pfeife/Leertaste)
- Vorgehen wie Spiele (Open Rails/TSW): schlaggenau pro Radumdrehung, Schichten nach Zustand; Samples austauschbar (samples/loco/chuff/)
- Test: 0 → 23,5 km/h in 26 s (danach Zugkraft erhöht), Bremsen ok, CPU ~6 %, keine NaN/Übersteuerung; Spektrogramm plausibel
- Nächster Qualitätssprung: echte Einzelschläge (Freesound schneiden / Museumsbahn-Aufnahmetag); Anfahrt-Schläge gesondert

## v0.4 (2026-11-10): Aufnahmen statt Synthese, Breite, Szenen-Dateien
- Rechner ist jetzt natives Ubuntu (PipeWire): start.sh nutzt pw-jack, keine WSL-Brücke mehr (tools/jack2pulse.py ist überflüssig)
- Klangbibliothek + Import (tools/soundlib.py, Upload im Pult), Modi loop/textur/scatter/oneshot; tools/fetch_commons.py für freie Aufnahmen
- Engine: Breite je Objekt (4 dekorrelierte Teilquellen), Laufzeit je Lautsprecher von der Quelle aus statt fester Bühnenausrichtung,
  Hall-Anteil wächst mit Entfernung, Sub-Ausgang, Filter/Tonhöhe je Objekt, Lautsprecher-Test/Trim/Stumm, Layout aus config/layout.json,
  Szenen speichern/laden als JSON
- Startmaterial (Wikimedia Commons, nur zum Ausprobieren, Qualität gemischt): Brandung, Möwen, Raddampfer-Pfeife, Lokpfeife P8
- Offen: gutes Quellmaterial (Freesound/Sonniss/eigene Aufnahmen), Abhören und Feinabstimmung, PSN, Faltungshall, Cue-Anbindung testen

## v0.5 (2026-11-10): Show-Betrieb
- Abläufe (aufgezeichnete Steuerbewegungen, /seq/run), Sicherung + automatischer Neustart mit Wiederherstellen, Mitschnitt,
  MIDI-Fader, PSN-Tracking (tools/psn.py), Layout-Editor im Pult, Sperre, PIN/Netzfreigabe (engine/show.scd, tools/bridge.py)
- Freesound-Anbindung (tools/fetch_freesound.py, Schlüssel in config/freesound.key – nicht in Git); Startbibliothek geladen
- KI-Geräusche: kaggle/gen/main.py (Stable Audio 3 Small SFX, Rückfall Stable Audio Open 1.0; GPU T4 – TPU geht dafür nicht) + tools/ai_sounds.sh;
  braucht Hugging-Face-Token (Modell ist zugangsbeschränkt, Lizenz: Stability Community, kommerziell bis 1 Mio. $ Umsatz).
  TangoFlux wäre ohne Token nutzbar, ist aber nur für nicht-kommerzielle Forschung lizenziert → nicht für die Aufführung
- Offen: Faltungshall/frühe Reflexionen, PSN gegen OpenFollow, Latenz am WING, Abhören und Aussortieren der Bibliothek

## v0.6 (2026-11-11): neue Oberfläche, Steuergraph, Timeline, VST3, Geräte, Eingänge
- Pult neu (ui/index.html, ui/app.css, ui/js/*): Symbolleiste + Inspektor statt langer Seitenleiste, Bühne/Graph/geteilt, Timeline unten;
  altes Pult bleibt unter /classic.html
- Engine: engine/control.scd (Steuergraph + Schleife, 30 Hz), engine/fx.scd + fx_vst.scd (VST3 über VSTPlugin), externe Eingänge `in:n`,
  Hall-Werte einzeln stellbar + eigene Presets (config/rooms.json), Layout mit Zonen, Positionsänderungen live (/layout/reload)
- Brücke: tools/audio_io.py (Geräte/Eingänge über PipeWire oder JACK, config/audio.json), /layout, /audio, /cfg; start.sh verkabelt nicht mehr selbst
- Getestet (stumme Zweitinstanz, Headless-Browser): Szene laden, Objekt ziehen, Bewegungen + Griffe, Kurven zeichnen, Knoten verbinden,
  Lautsprecher live verschieben, Eingang als Objekt, Szene mit Graph speichern/laden
- Offen: VST3 mit installierter Erweiterung testen (Laden, Fenster, Zustand speichern); Geräte-Umschaltung mit Ton abhören;
  freies Audio-Routing im Graph (Quelle → Effekt → Objekt als Knoten) – bisher feste Kette je Objekt; Bewegung aufzeichnen → Pfad;
  Objekte umbenennen/duplizieren; Mehrfachauswahl

## v0.7 (2026-11-11): Ton-Routing im Graph
- Graph hat jetzt Ton-Anschlüsse (Ein-/Ausgang je Objekt und Knoten): Effekte (VST3), Hall, Echo, Filter/Pegel als Knoten;
  Ziele Raumhall und „Lautsprecher diffus“ (engine/audiograph.scd, Stereo-Busse, Reihenfolge topologisch, Umbau nur bei Strukturänderung)
- Getestet: zweite Engine-Instanz (Insert, Hall → diffus, LFO auf Nachhall, Szene speichern/laden), Pult headless (Verbinden, Schleife/Typ abgelehnt)
- Offen: VST-Knoten mit echtem Plugin; Anhören; ggf. Sends mit eigenem Pegel je Verbindung

## Big Ben (2026-11-11) – engine/bigben.scd
- Synthetisch (Modalsynthese): Viertelglocken G#4 F#4 E4 B3 + Große Glocke E3, Westminster-Folgen, Stundenschläge alle 4,6 s
- Quelle „Big Ben (synth.)“ im Pult; Inspektor: Anlass wählen (Jetzt, Viertel/Halb/Dreiviertel/Voll, Foggs Abreise/Rückkehr 20:45,
  Mittag, Mitternacht, Uhr läuft ab Showzeit, Totengeläut, Einzelschlag, Glockenprobe), Gedämpft, Tempo, Läuten/Stopp
- Test: engine/test_bigben.scd → renders/test_bigben.wav (trocken, mono). Offen: Abhören, Zustand wird noch nicht in Szenen gespeichert

### Big Ben v3 (2026-11-11) – Glockenmodell aus der Aufnahme
- `tools/bigben_model.py [--plot]` analysiert Freesound 833107 (CC0, sehr sauber, 37 s freier Ausklang): Teiltöne je Glocke
  (Frequenz, Pegel, Abklingzeit, Schwebungspaare) → `engine/bigben_model.scd`, `engine/data/bigben_model.json/.png`,
  Einzelschläge `samples/bigben/b0…4.wav` (voller Ausklang 25–37 s) und Anschlag-Reste `r0…4.wav`
- Klangarten: **sampler** (Einzelschläge überlagern sich, nichts abgeschnitten; Standard), **hybrid** (echter Hammerschlag +
  Modalsynthese), **synth** (nur Modalsynthese). Alle drei sind je Glocke auf ±1 dB pegelgleich
- Schlagabstände wie gemessen (ungleichmäßiges Schlagwerk), 10,2 s Pause vor dem ersten Stundenschlag, Stundenschläge alle 4,2 s
  (`~bb.ioi / hourGap / hourBeat` in bigben.scd; Tempo-Regler skaliert alles)
- Neu: `damp` (anhalten + abdämpfen), `strike <glocke>` (Einzelglocke); Engine meldet jeden Schlag als `/bigben/strike`
- Pult: Big-Ben-Karte neu (Glocken-Tasten leuchten beim Schlag, ¼ ½ ¾ Voll, Anlässe als Chips, Vorschau mit Dauer, Klangart)
- Ersetzt: bigben_measured.scd, bigben_samples.scd, tools/bigben_slices.py (gelöscht); Stand davor: engine/bigben_v2.scd.bak
- Test: `BB_MODE=sampler|hybrid|synth BB_OUT=… sclang engine/test_bigben.scd` → renders/test_bigben_<mode>.wav/.mp3
- Offen: Abhören im Raum; Zustand wird noch nicht in Szenen gespeichert; gespeicherte Szenen mit mode hybrid bleiben hybrid

## v0.8 (2026-11-12): Showrunner – Cue-Liste nach QLab-Vorbild
- Ziel geändert: die bisherige eigene Cue-Software entfällt, das Pult wird selbst zur Show-Steuerung (Details: engine/README.md → Showrunner)
- Neu: tools/cues.py (Cue-Liste, Abspielen, Show-Dateien shows/), tools/showio.py (OSC-Ziele, grandMA3 per OSC-Kommandozeile, MIDI, MSC,
  OSC-Fernsteuerung, MIDI-Timecode-Eingang), Ansicht „Cues“ (ui/js/cues.js, showcore.js), Handy-/Tablet-Ansichten (ui/remote.html),
  Backup-Rechner im Mitlauf mit automatischer Übernahme (bridge.py, start.sh --backup, tools/sync_backup.sh)
- Engine: `/cue/add` (Audio-Cue), `/panic <fade> 1` lässt die Mikroports offen; „Alles aus“ im Pult nutzt das jetzt
- Licht: kein eigenes DMX – die MA3 wird nur angewiesen (Go+, Goto Cue, Macro …)
- Getestet: tools/test_show.py; zwei stumme Instanzen (Haupt + Backup) mit Headless-Browser: Cues anlegen, GO, MA3-Attrappe empfängt
  `/gma3/cmd`, Backup spielt dieselben Objekte, Handy-GO, Ausfall der Haupt-Brücke → Backup aktiv, Handy wechselt nach 5 s
- Nicht getestet: echte MA3, echte MIDI-Hardware, zwei getrennte Rechner im Netz, Hören

