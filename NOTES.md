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

## Offene Fragen
- Tracking-System + Protokoll? (OSC, PSN, RTTrPM, …) Update-Rate, Koordinatensystem
- Wie viele Mikroports gleichzeitig?
- Saalmaße und Lautsprecherpositionen (für Delays, Kalibrierung)
- Abstände/Winkel der Lautsprecher im Saal (für VBAP-Kalibrierung, Delays)

## Stand
- 2026-11-07: Workspace angelegt, Brainstorming.
