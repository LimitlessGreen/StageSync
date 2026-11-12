# Engine v0.8 (SuperCollider) + Showrunner

## Start
`./start.sh` → Browser auf **http://localhost:8080**. Beenden: Strg+C.
- `./start.sh` – Arbeitsplatz: Kopfhörer-Vorschau (Ausgänge 23/24) über PipeWire auf das Standard-Ausgabegerät
- `./start.sh --dummy` – ohne Ton (Tests)
- `./start.sh --jack` – an laufenden JACK-Server (Show/WING), Lautsprecher = Ausgänge 1..n in der Reihenfolge von `config/layout.json`
- Voraussetzungen (Ubuntu): `sudo apt install supercollider-language supercollider-server sc3-plugins-server pipewire-jack jackd2 ffmpeg`,
  Python: `uv venv .venv && uv pip install --python .venv/bin/python websockets python-osc numpy scipy soundfile playwright`
- Komponenten: engine/engine.scd (Kern) · engine/samples.scd (Aufnahmen) · engine/loco.scd (Dampflok) · engine/bigben.scd (Big Ben) · engine/live.scd (Pult-Anbindung,
  Vorschau) · tools/bridge.py (HTTP 8080, WebSocket 8765, OSC-Rückkanal 57130, Import) · ui/index.html

## Pult (v0.6 – neue Oberfläche, ui/index.html + ui/js/)
Aufbau: Kopfzeile (Szene, Schleife ▶/⏸ + Länge, Master, Vorhören, Mitschnitt, Sperre, Alles aus) · Symbolleiste links
(Objekte / Klänge / Abläufe / Einrichten) · Mitte **Bühne**, **Graph** oder beides (Tasten 1/2/3) · unten **Timeline** ·
rechts **Inspektor** (zeigt, was gewählt ist; ohne Auswahl: Szene, Raum/Hall, Hall-Plugins). Das alte Pult: /classic.html.
- **Objekte**: Mischerliste (Pegel, Stumm, Auslösen). Anklicken → Inspektor: Position, Bewegung, Pegel & Klang, Effekte, Dampflok.
  Tasten: M stumm, T auslösen, Entf entfernen, Leertaste Schleife Start/Pause, P Pfeife (Lok).
- **Klänge**: Suche + Filter; Klang auf die Karte ziehen oder ＋. ♪ = Vorhören im Browser, Rechtsklick = löschen.
  **Externer Eingang** (mono/stereo) legt Live-Ton als Objekt in den Raum. Import: Datei ins Fenster ziehen.
- **Bewegung** (Inspektor): Pfad abfahren · Kreisen · Zufallspositionen · Umherwandern · Folgen. Pfadpunkte, Mittelpunkt, Radien und
  Flächen direkt auf der Karte ziehen (Doppelklick auf die Pfadlinie = neuer Punkt, Rechtsklick = Punkt löschen).
  Ein bewegtes Objekt ziehen verschiebt die ganze Bewegung. Zufallspositionen lösen Einzeltöne bei jedem Sprung aus.
- **◆ neben einem Regler**: Automationskurve in der Timeline (Doppelklick = Punkt, ziehen, Klick = Übergang weich/gerade/Stufe,
  Rechtsklick = löschen). Bewegungen und Taktgeber erscheinen als Spuren mit ihrer Dauer (rechten Rand des ersten Blocks ziehen).
- **Graph**: dieselben Dinge als Knoten (wie Geometry Nodes): Ausgang auf Eingang ziehen = verbinden, Verbindung anklicken = lösen,
  Doppelklick = Knoten hinzufügen. Knoten: Pfad, Kreisen, Zufallsposition, Umherwandern, Folgen, Versetzen, x/y ↔ Position ·
  Kurve, Zeit, Takt · Schwingung, Zufall weich/Stufen, Zahl · Rechnen, Bereich umrechnen. Ziele: Objekt-Parameter, Hall, Master,
  automatisierte Plugin-Regler. Gerechnet wird in der Engine (engine/control.scd, 30-mal je Sekunde) – läuft auch ohne Browser
  und wird mit der Szene gespeichert.
- **Ton im Graph** (engine/audiograph.scd): türkise, eckige Anschlüsse = Ton, runde = Steuerwerte. Jedes Objekt hat rechts
  **Ton aus** (Quelle nach ihrer Effektkette) und links **Ton ein** (was verräumlicht wird; unverbunden = eigene Quelle,
  verbunden = nur die Summe der verbundenen Signale). Ton-Knoten (Kategorie „Ton“): **Effekte (VST3)** (Plugin-Kette, Plugins im
  Inspektor), **Hall** (eigener Stereo-FDN), **Echo**, **Filter / Pegel** – Eingang links, Ausgang rechts, Regler per Graph/Kurve
  automatisierbar. Ziele: **Hall → Ton → Raumhall** (in den Szenen-Hall schicken), **Lautsprecher diffus** (ohne Position auf die
  Hall-Lautsprecher). Mehrere Verbindungen in einen Ton-Eingang werden addiert, ein Ausgang darf mehrfach abgehen; Schleifen werden
  abgelehnt. Beispiele: mehrere Objekte → Hall → Lautsprecher diffus (gemeinsamer Hall) · Objekt → Echo → dasselbe Objekt (Insert) ·
  Mikroport → Hall → Objekt hinten links (Hall mit eigener Position). Test: `pw-jack sclang engine/test_audiograph.scd`.
- **Effekte (VST3)**: je Objekt eine Kette zwischen Quelle und Verräumlichung, im Raum Hall-Plugins parallel zum eingebauten Hall.
  Regler im Inspektor, „Fenster“ öffnet die Plugin-Oberfläche am Engine-Rechner. Voraussetzung einmalig: `tools/install_vstplugin.sh`
  (SuperCollider-Erweiterung VSTPlugin); Plugins in ~/.vst3 oder /usr/lib/vst3 (z. B. `sudo apt install dragonfly-reverb-vst3`).
  Zustände werden mit der Szene gespeichert (scenes/NAME.fx/). **Stand: geschrieben, aber noch nicht mit installierter Erweiterung getestet.**
- **Einrichten**: Bühne/Publikum/Gelände (Zonen) und Lautsprecher auf der Karte ziehen, Maße im Inspektor, „Übernehmen“.
  Nur Positionen geändert → live ohne Unterbrechung; Anzahl/Namen/Rollen → Engine-Neustart. Hörbezugspunkt ebenso.
  **Geräte**: Wiedergabegerät für die Lautsprecher-Ausgänge (ab Kanal …), Gerät fürs Vorhören, Eingänge ← Aufnahmegeräte oder
  laufende Programme/JACK-Clients (config/audio.json, tools/audio_io.py; PipeWire oder JACK). Die Brücke hält die Verkabelung.
- **Szene** (oben links): laden mit Überblendzeit, aktuellen Stand speichern (inkl. Graph, Hall-Werte, Effekte).
- **Abläufe**: wie bisher (aufgezeichnete Steuerbewegungen, `/seq/run NAME`).

## Showrunner (Cue-Liste, v0.8)
Ansicht **Cues** (Taste 4) im Pult; die Cue-Logik läuft in der Brücke (tools/cues.py, tools/showio.py), nicht im Browser –
alle Bedienplätze sehen denselben Stand, die Show läuft ohne offenen Browser weiter. Show-Dateien: `shows/NAME.json`
(jede Änderung wird sofort gespeichert, ↶ nimmt bis zu 60 Schritte zurück).
- **Fahren**: GO / Leertaste startet den Cue am Zeiger ▶, der Zeiger rückt weiter (Ketten aus „↓ startet mit“ und „⤓ folgt danach“
  werden übersprungen). ↑↓ Zeiger, Klick in die linke Spalte = Zeiger setzen, Doppelklick = Cue sofort starten,
  Esc = alle Cues anhalten (Szene bleibt), zweimal Esc oder **Alles aus** = Cues, Abläufe und Szene ausblenden – **Mikroports bleiben offen**.
- **Cue-Arten**: Audio (Klang aus der Bibliothek als Objekt `cue_<id>` im Raum; Einzelton spielt einmal durch, Schleife/Textur bis Stopp) ·
  Szene · Fade (Audio-Cue, Szenen-Objekt oder Master; optional danach anhalten) · Stopp · Engine (beliebiger OSC-Befehl der Tabelle unten) ·
  Ablauf · **MA3** (Kommandozeile der grandMA3 über OSC `/<Präfix>/cmd`) · OSC · MIDI · MSC · Warten · Notiz · Gruppe · Start · Gehe zu.
- **Je Cue**: Nummer, Name, Notiz, Vorlauf, Danach, Gruppe, scharf, Farbe, Auslöser (MIDI „note 1 60“, Timecode-Marke).
- **⚙ Einstellungen**: Ziele (Name, IP, Port, MA3-Präfix), MIDI-Aus-/Eingang, MIDI-Belegung für GO/Stopp/…, MSC und MIDI-Timecode annehmen,
  OSC-Fernsteuerung (Port 53000, Adressen wie QLab: `/go /stop /panic /next /prev /cue/NR/start /cue/NR/stop /playhead/NR`).
- **Handy/Tablet**: `http://<IP>:8080/remote.html` – GO-Fernbedienung, Inspizienz (nur lesen, Uhr, Notizen), Mischer.
  Fest auf eine Rolle: `?rolle=go|inspizienz|mischer`. Voraussetzung: `PULT_HOST=0.0.0.0 PULT_PIN=… ./start.sh`.
- **Backup-Rechner**: zweiter Rechner mit derselben Installation: `PULT_HOST=0.0.0.0 PULT_PIN=… ./start.sh --backup <IP Hauptrechner>`.
  Er übernimmt die Cue-Liste laufend, führt jeden Befehl (GO, Regler, Szenen) mit eigener Engine und eigener Tonausgabe mit aus und
  schickt nichts an MA3/MIDI. Antwortet der Hauptrechner 2,5 s nicht, übernimmt er (Ausgabe an fremde Geräte an); Bedienplätze wechseln
  nach ca. 5 s von selbst. Zurück: Hauptrechner starten, am Backup „Zurück in den Mitlauf“. Klänge/Szenen/Layout vorher abgleichen:
  `tools/sync_backup.sh benutzer@backup`. Das Backup muss **vor** dem ersten Cue laufen (bereits laufende Cues holt es nicht nach).
- **Test ohne Engine**: `.venv/bin/python tools/test_show.py` (38 Prüfungen: Ketten, Gruppen, Fades, MA3/OSC, MIDI/MSC, Timecode, Mitlauf).
- **Noch offen**: gegen echte grandMA3 prüfen (Präfix, Port) · Timecode senden (MTC/LTC) · Pause/Fortsetzen · Audio-Cue ab Zeitpunkt X ·
  Cue-Liste drucken · Mehrfachauswahl · mehrere Cue-Listen je Show · Schreibschutz/Rollenrechte (bisher eine PIN für alle).

## Show-Betrieb
- **Sicherung**: Zustand (Objekte, Mikros, Szene, Master, Lautsprecher-Trim/Stumm) alle 3 s nach state/autosave.json.
  Endet die Engine (Absturz, ⟳, Layout-Wechsel), startet start.sh sie neu und stellt den Zustand wieder her (~10 s Tonpause).
  Bei einem frischen `./start.sh` kommen nur Trim/Stumm zurück.
- **Zugang**: Pult standardmäßig nur von diesem Rechner. Im Netz: `PULT_HOST=0.0.0.0 PULT_PIN=1234 ./start.sh`
- **MIDI-Fader**: config/midi.json `{"master": 7, "objects": [1,2,…]}` (CC-Nummern; Objekt-Fader in alphabetischer Reihenfolge der
  Objekte, kein Soft-Takeover). Controller vor dem Start anschließen.
- **Tracking (PSN)**: config/tracking.json `"enabled": true`, Tracker-ID → Mikroport-Nummer, Ursprung/Maßstab/Drehung.
  Test ohne Tracker: `.venv/bin/python tools/psn.py send --to 127.0.0.1`. Firewall: `sudo ufw allow 56565/udp`.
  Geprüft gegen den eigenen Test-Sender, noch nicht gegen OpenFollow.
- **Echtzeit-Rechte** (Show-Rechner): Benutzer in Gruppe `audio`, rtprio/memlock in /etc/security/limits.d – sonst Aussetzer unter Last

## Klangbibliothek (tools/soundlib.py, samples/lib/)
| Modus | Wofür | Aufbereitung / Wiedergabe |
|---|---|---|
| loop | Atmo-Flächen (Brandung, Hafen, Saal) | ruhigster Ausschnitt (max. 90 s), Ende in Anfang überblendet → nahtlos; zufälliger Einstieg |
| textur | Teppich aus kurzer Aufnahme | Granular (1–2 s Körner, zufällige Stellen) → endlos ohne hörbare Wiederholung; Dichte = Körnung |
| scatter | Einzelereignisse (Möwen, Rufe, Hufe) | Pool aus Dateien oder `--slice` (lange Aufnahme wird zerlegt); zufällig gestreut in Zeit, Pegel, Tonhöhe und über die Breite |
| oneshot | Signal auf Auslösen (Pfeife, Glocke) | bei mehreren Dateien zufällige Auswahl |

```
.venv/bin/python tools/soundlib.py add aufnahme.wav --name "Hafen Kai" --mode loop --license CC0 --author "…"
.venv/bin/python tools/soundlib.py add moewen_lang.mp3 --name "Möwen" --mode scatter --slice
.venv/bin/python tools/soundlib.py list | remove ID | gain ID dB
.venv/bin/python tools/fetch_freesound.py search "paddle steamer" [--cc0]     # Schlüssel: config/freesound.key
.venv/bin/python tools/fetch_freesound.py get 509117 --name "Raddampfer Maschine" --mode loop   # mehrere IDs = ein Pool
tools/ai_sounds.sh token | push | status | pull      # KI-Geräusche über Kaggle (Prompts: kaggle/gen/main.py)
.venv/bin/python tools/fetch_commons.py search "steam whistle"      # Wikimedia Commons, mit Lizenzangabe
.venv/bin/python tools/fetch_commons.py get "File:….ogg" --name "…" --mode oneshot
```
Alles wird nach 48 kHz/24 bit gewandelt, unter 25 Hz bereinigt, Stille beschnitten; Lizenz/Urheber/Quelle stehen in `samples/lib/index.json`
(CC-BY/-SA → Nennung im Programmheft). Nach Änderungen von Hand: OSC `/lib/rescan`.

## Signalfluss
Quellen (Aufnahmen / Synthese / Mikro) → Objekt-Spatializer
- Atmos-Objekt: Laufzeit+Doppler (zur Publikumsmitte), Luft-Tiefpass + eigene Filter, Pegel 1/r, DBAP-Panning
  (ferne Objekte auf Richtung projiziert), **Breite**: 4 dekorrelierte Teilquellen im Radius um die Position
  (Stereo-Aufnahmen: links/rechts vom Hörer aus), **Laufzeit je Lautsprecher von der virtuellen Quelle aus**
  (`~cfg.objAlign = \source`; `\stage` = alte feste Ausrichtung auf die Bühne), Hall-Send (wächst mit der Entfernung), Sub-Send
- Mikroports: quellorientierte Delay-/Pegel-Matrix (Zonen main/ff/delay) → direkt raus (keine Zusatzlatenz)
- Hall: 8-Kanal-FDN (Hadamard), Raum-Presets open/salon/club/bahnhof → auf die Bühne zeitausgerichtet
- Sub: Summe der Sub-Sends, Tiefpass 90 Hz (`~cfg.subXover`); die Mains laufen voll durch (Trennung im Controller/Pult)
→ Master, Trim/Stumm/Test je Lautsprecher, Sicherheitsbegrenzer (ohne Lookahead)

## Layout
`config/layout.json`: Lautsprecher in Kanalreihenfolge (name, x, y, role = main | ff | delay | surr | sub) und Hörbezugspunkt.
Koordinaten in m: x quer (0 = Mitte), y Tiefe (0 = Bühnenkante, Publikum y > 0).

## OSC (Port 57120)
| Adresse | Argumente |
|---|---|
| /scene/load | name fadeSec |
| /scene/save | name (aktueller Zustand → scenes/name.json) |
| /room/preset | name |
| /obj/<id>/pos | x y (m) |
| /obj/<id>/posad | azimut° (0=Bühne, +rechts) distanz (m ab Publikumsmitte) |
| /obj/<id>/move | x y sec |
| /obj/<id>/gain | dB fadeSec |
| /obj/<id>/density | 0..1 |
| /obj/<id>/trigger | – |
| /obj/<id>/width | Radius m (0 = Punkt) |
| /obj/<id>/rev | Hall-Anteil 0..4 (1 = normal) |
| /obj/<id>/lpf, /hpf | Hz |
| /obj/<id>/pitch | 0.25..4 (Aufnahmen) |
| /obj/<id>/lfe | Sub-Anteil 0..2 |
| /obj/<id>/doppler | 0..1.5 (Laufzeit/Doppler-Anteil; 0 = aus, 1 = physikalisch; Regler "Doppler" im Pult) |
| /obj/<id>/mute | 0/1 |
| /obj/<id>/remove | fadeSec |
| /add | src x y gainDb (src = `lib:<id>`, SynthDef-Name oder `in:3` / `in:3+4` = externer Eingang mono/stereo; id automatisch) |
| /obj/<id>/bigben | play <anlass> [stunde] [minute] · stop · damp (abdämpfen) · strike <glocke 0..4> [stärke] · muffle 0..1 · tempo 0.5..2 · mode sampler\|hybrid\|synth (Anlässe: jetzt viertel halb dreiviertel voll schlaege abreise ankunft mittag mitternacht uhr trauer einzel probe) |
| /mic/<n>/on | Eingang |
| /mic/<n>/pos, /move, /gain | wie obj |
| /spk/<name>/test, /mute | 0/1 |
| /spk/<name>/trim | dB |
| /lib/rescan | – |
| /seq/rec | name (Aufnahme starten) · `stop` (speichern → seq/name.json) |
| /seq/run, /seq/stop, /seq/delete | name (stop ohne Name = alle) |
| /rec/start, /rec/stop | Mitschnitt |
| /engine/restart | Neustart mit Wiederherstellen |
| /master/gain | dB |
| /monitor/pos, /monitor/gain | x y · dB (Kopfhörer-Vorschau) |
| /obj/<id>/fx, /room/fx | add <plugin> · remove <fid> · bypass <fid> 0/1 · mix <fid> 0..1 · param <fid> <nr> 0..1 · editor <fid> 1 · up <fid> |
| /room/set, /room/save | t60\|size\|damp\|pre\|amp wert · name (Preset → config/rooms.json) |
| /graph/set | json [tag] (Steuergraph ersetzen, s. engine/control.scd) |
| /tl/play, /tl/seek, /tl/len | 0/1 · sek · sek (Schleife) |
| /layout/reload, /vst/scan | – |
| /panic | fadeSec (alles aus, Testrauschen aus) |
| /ui/hello | rückPort → Engine schickt /setup/*, /state/objs, /state/meta, /state/spk, /state/show, /meters |
| /status | → /status/reply szene anzahlObjekte peakCPU avgCPU |

## Tests (ohne Ton)
`jackd -d dummy -r 48000 -p 256 &` dann `sclang engine/test_lib.scd` (Bibliothek, Breite, Szenen-Dateien),
`engine/test_hafen.scd`, `engine/test_loco.scd` → renders/*.wav (alle Lautsprecherkanäle);
Kopfhörer-Fassung: `.venv/bin/python tools/binaural.py renders/test_lib.wav out.wav [x y]`

## Bekannte Grenzen v0.5
- CPU: ~1,5 % eines Kerns je Objekt (gemessen ohne Echtzeit-Priorität auf belastetem Rechner) → 40 Objekte ≈ 60 %.
  Für die Show: Echtzeit-Rechte (Gruppe `audio`, rtprio) und ggf. supernova (Mehrkern)
- /pos-Sprünge bei weit entfernten Objekten → hörbarer Tonhöhen-Rutsch (Laufzeit gleitet); doppler 0 oder Fade nutzen
- Hall algorithmisch (FDN), kein Faltungshall, keine frühen Reflexionen – braucht Abhören an der Anlage
- Systemlatenz (~cfg.sysLatency) noch nicht am WING gemessen
- Freesound liefert mit Schlüssel nur die HQ-Vorschau (OGG); Originale von Hand laden und im Pult importieren
- PIN-Schutz ist einfach (Klartext im lokalen Netz) → nur im Show-Netz betreiben

## Dampflok (engine/loco.scd, v0.3)
Prinzip wie im Zugsimulator: Zustand → Einzelschichten. Auspuffschläge exakt 4 pro Treibradumdrehung
(Ø 1,75 m), ungleichmäßige Schläge, Länge/Schärfe aus Füllung, Stärke aus Regler; bei hohem Tempo verschmelzen sie.
Schichten: Schläge, Zylinderhähne, Stangenklappern, Schienenstöße (11 Achsen, 9-m-Schienen), Rollen,
Sicherheitsventil, Injektor, Bremsquietschen, Kessel, Pfeife (Glockenpfeife, halten).
Physik (30 Hz): Zugkraft aus Regler·Füllung, fällt mit Tempo; Widerstand, Bremse. Oder Tempo von Hand (Soll km/h).
„Strecke“: Lok fährt quer (x = ±700 m) auf ihrer y-Linie → Vorbeifahrt mit Doppler/Entfernung.
Echte Schläge: mono-WAVs (je ein Auspuffschlag, max. 8) nach samples/loco/chuff/ → beim Start geladen, Regler „Sample“.
| /obj/<id>/loco | reg·cutoff·brake 0..1 · target m/s · cocks·safety·injector·physics·track 0/1 · dir ±1 · sampleMix 0..1 |
| /obj/<id>/whistle | 1 / 0 (halten) |
Szenen: zug (Vorbeifahrt 60 m hinter der Bühne), bahnhof (Lok steht, Ventil bläst ab). Test: engine/test_loco.scd
