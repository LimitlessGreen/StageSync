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

## Offene Fragen
- Lautsprecher-Setup im Theater? Anzahl/Anordnung, Höhenlautsprecher?
- Vorhandene Cue-Software / Tontechnik-Workflow?
- Zeit-/Epochentreue (1872!): Dampf, keine Diesel/E-Loks
- Hardware für Echtzeit (Laptop, OS)?

## Stand
- 2026-11-07: Workspace angelegt, Brainstorming.
