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
- Arbeitsteilung: WING macht Kanalzug (Gain, EQ, Dynamik) der Mikros, Engine macht Raum/Position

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
