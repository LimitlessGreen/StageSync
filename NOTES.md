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

## Offene Fragen
- Sprache/Plattform der Cue-Software, spricht sie OSC?
- Audio-Interface / OS des Show-Rechners?
- Abstände/Winkel der Lautsprecher im Saal (für VBAP-Kalibrierung, Delays)

## Stand
- 2026-11-07: Workspace angelegt, Brainstorming.
