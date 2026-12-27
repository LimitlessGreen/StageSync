# Fusionsplan: StageSync + Soundscape-Pult + Website-Player

Stand: 2026-11-12. Ziel: eine Show-Software nach QLab-Vorbild mit eingebetteter Raumklang-Engine,
Bedienplatz und Handy-App im StageSync-Design, und abspielbaren Soundscapes im Mitgliederbereich der Website.

## Ausgangslage

| Projekt | Ort | Bringt ein | Problem |
|---|---|---|---|
| Soundscape-Pult | `BIRD-Workspace/experiments/soundscape-80tage` | Raumklang-Engine (SuperCollider), Mikro-Matrix, Tracking (PSN), Hall, VST3, Steuer- und Ton-Graph, Timeline, Lok, Big Ben, Showrunner (Cues, MA3, MIDI, MSC, MTC, Backup) | Logik in sclang + Python, läuft nicht im Browser; nie an echter Hardware gehört |
| StageSync | `Website-Theater/Companion-App` (GitHub `LimitlessGreen/StageSync`) | Flutter-App mit Design-System, Sitzungen/Rollen, Medien-Sync, Talkback, Clip-Grid/APC Mini, Go-Server | Backend insgesamt nicht vertrauenswürdig (Ton, Synchronität, Stabilität, Codequalität) |
| Website | GitHub `Schlossparktheater-Altrossthal/Website` | Mitgliederbereich (Next.js 16, Prisma, Socket.io), Rechte, Audio-Player für Memos | lokale Kopie auf der Windows-Partition veraltet (Payload-Zweig vom Mai, 1019 Commits zurück) |

## Entscheidungen (2026-11-12)

- **Website-Zweck**: zu Hause anhören/üben und Proben ohne Technik. Keine Fernbedienung der Show über die Website.
- **Browser-Player**: echte Engine im Browser (SuperSonic = scsynth als WebAssembly), damit die Soundscapes dort genauso
  generativ und variabel sind wie in der Show. Ausweichweg, falls die Machbarkeitsprobe scheitert: Einzelklänge + Regeln
  mit Web Audio.
- **Kern-Sprache**: Rust. Ein Kern für Show-Rechner (nativ), Browser (WebAssembly) und Flutter-App.
- **Go-Server wird abgelöst**, nicht repariert. Übernommen werden Design-System, Bildschirme und Protokoll-Ideen.
- **Verteilte, synchrone Wiedergabe entfällt.** In der Show spielt ein Rechner an der PA. Es bleiben: Backup-Rechner im
  Mitlauf (Kabel) und eigenständige Player (Handy/Laptop spielen ein Export-Paket für sich).
- **Bleibt aus StageSync**: Talkback, Clip-Grid/APC Mini, schlanke Sitzungen/Rollen (GO-Fernbedienung, Inspizienz, Mischer).
- **Handy-App**: GO-Fernbedienung, Inspizienz (nur lesen), Mischer, Soundscape-Player (auch ohne Netz).
- **Show-Rechner-OS offen** → Kern und Server für Linux und Windows bauen.
- **Termin**: Frühjahr 2027 zuverlässig in einer Probe. Bis zur Ablösung bleibt das jetzige Pult das lauffähige System
  und wird nicht umgebaut.

## Architektur

```
                 ┌──────────────── Oberflächen ────────────────┐
                 │ Flutter: Bedienplatz, Handy-App             │
                 │ Website: Player im Mitgliederbereich (Next) │
                 └──────────────┬──────────────────────────────┘
                                │ Befehle / Zustand
   ┌────────────────────────────┴───────────────────────────┐
   │ Rust-Server (nur Show-Betrieb)                         │
   │ Sitzungen/Rollen · Medien · MA3/MIDI/MSC/MTC · Backup  │
   │ Talkback · Geräte/Verkabelung                          │
   └────────────────────────────┬───────────────────────────┘
   ┌────────────────────────────┴───────────────────────────┐
   │ Rust-Kern (nativ + WebAssembly, ohne Ein-/Ausgabe)     │
   │ Show-Format · Szenen · Zufall/Dichte · Bewegungen      │
   │ Lok-Physik · Big-Ben-Schlagwerk · Steuergraph          │
   │ Cue-Maschine · Clip-Grid                               │
   └────────────────────────────┬───────────────────────────┘
                                │ OSC (scsynth-Befehle)
   ┌────────────────────────────┴───────────────────────────┐
   │ scsynth: nativ (JACK/ASIO) | SuperSonic (AudioWorklet) │
   │ dieselben .scsyndef-Dateien, zur Bauzeit erzeugt       │
   └────────────────────────────────────────────────────────┘
```

Grundsätze:
- Der Kern rechnet nur und gibt OSC-Pakete mit Zeitstempel aus; er kennt weder Netz noch Dateien noch Uhr. Dadurch ist er
  im Browser lauffähig und ohne Ton testbar (gleiche Eingabe + gleicher Zufalls-Startwert = gleiche Ausgabe).
- sclang bleibt nur als Bauwerkzeug für die Klangdefinitionen, nicht mehr zur Laufzeit.
- Ton läuft immer in einem eigenen Prozess (scsynth); stürzt Server oder Oberfläche ab, klingt die Szene weiter.
- Mikroports gehen nie durch Rust-Code im Netzpfad, nur durch scsynth. Spätere Module (Feedback-Unterdrücker) sind
  Bausteine im Mikro-Kanalzug der Engine, als SuperCollider-Erweiterung oder Rust-Plugin.
- Export-Paket für Website/Handy: Show-Ausschnitt (Szenen, Regeln, freigegebene Regler) + Klänge (Opus) + Klangdefinitionen.

Unterschiede im Browser: keine VST3-Plugins, keine Mikroports, kein Tracking; Ausgabe Stereo/Kopfhörer statt
Lautsprecher-Layout. SuperSonic läuft im postMessage-Modus ohne Sonder-Header (COOP/COEP nur für den schnelleren SAB-Modus). SuperSonic steht
unter AGPL-3.0-or-later → für die im Browser ausgelieferte Engine muss das zur Website-Lizenz passen (vor Schritt 5 klären).

## Ablage

Monorepo unter StageSync:
```
engine/     SuperCollider-Klangdefinitionen + Bauskript  (aus soundscape-80tage/engine)
core/       Rust-Kern (Bibliothek, nativ + wasm)
server/     Rust-Server
app/        Flutter-App (aus theatre_companion_app, ohne altes Backend)
web/        Player-Paket für die Website (wasm + TypeScript), wird im Website-Repo eingebunden
tools/      Python-Werkzeuge (Klänge holen, Analyse, KI-Geräusche) – bleiben Python
legacy/     Go-Server und altes Pult zum Nachschlagen, bis abgelöst
```

## Schritte

1. **Sichern** – Soundscape committen (ohne Schlüssel, Samples, Renders), StageSync pushen, Website frisch klonen.
2. **Machbarkeitsprobe** – Hafen-Szene mit Rust-Kern: einmal nativ gegen scsynth, einmal im Browser gegen SuperSonic.
   Bestanden, wenn beide aus derselben Szenendatei und denselben .scsyndef hörbar dasselbe spielen und ein Regler
   (z. B. Möwen-Dichte) live wirkt. Zu klären dabei: welche UGens SuperSonic kann, Samples laden, CPU im Browser.
3. **Kern** – Show-Format (ein Schema für beide Cue-Modelle), Szenen/Generatoren aus sclang portieren (samples, control,
   loco, bigben, audiograph), Cue-Maschine aus `tools/cues.py`; Vergleichstests gegen das alte Pult.
4. **Server + Bedienplatz** – Rust-Server, Flutter-App daran, Show-Ein-/Ausgänge (MA3, MIDI, MSC, MTC), Backup, Editor
   (Bühne/Graph/Timeline) zunächst als Webansicht, dann im Flutter-Design.
5. **Website-Player + Handy-App** – Export-Paket, Player-Seite mit Rechten, Handy-Rollen.
6. **Danach** – Talkback, Clip-Grid, Feedback-Unterdrücker, Faltungshall.

## Offen

- Lizenzfrage AGPL-3 (SuperSonic) im Browser gegen die Website-Lizenz.
- Lokaler Payload-Zweig der Website: aufgegeben?
- Handy-Player: SuperSonic in einer Webansicht oder scsynth nativ für Android/iOS.
- Rust-Fassungen von SuperCollider (Clausters, Hadron) sind Drittprojekte ohne Bedeutung für jetzt; die OSC-Grenze
  hält den Austausch der Engine offen.

## Stand

- 2026-11-12: Schritt 1 erledigt (Soundscape committet, StageSync gepusht, Website frisch in `~/Workspace/Website-Theater`).
- 2026-11-12: Schritt 2 bestanden, mit Lücken – siehe `probe/README.md`. Nächster Schritt: 3 (Kern).
- 2026-11-12: Schritt 3 begonnen. Kern liegt jetzt in `core/` (Cargo-Workspace im Repo-Stamm).
  - **3a Cue-Maschine fertig** (`core/src/show.rs`, portiert aus `tools/cues.py`): Show-Format, Bearbeiten mit Rückgängig,
    alle 15 Cue-Arten, Ketten, Gruppen, Fernsteuerung (QLab-OSC, MIDI-Auslöser, Timecode-Marken), Mitlauf. Zeitgesteuert
    statt mit Aufgaben: der Wirt ruft `command`/`tick` mit der Zeit auf. Dateien, Netz und MIDI-Ports bleiben beim Wirt.
    Vergleichstest `cargo test -p stagecore`: 102 Ausgaben eines Szenarios stimmen mit dem alten Pult überein
    (Vergleichsbasis neu erzeugen: `.venv/bin/python tools/show_golden.py`).
  - **3b Klang-Ebene fertig** (`core/src/stage.rs`, portiert aus `engine.scd`, `samples.scd` und den Pult-Befehlen aus
    `live.scd`): Layout und Geometrie, Objekte mit allen Befehlen, Bewegungen, Klangbibliothek (Schleife, Textur, gestreut,
    Einzelton), Mikroports, Hall-Presets, Lautsprecher-Trim/Stumm/Test, Kopfhörer-Vorschau, Szenen laden/speichern,
    `/cue/add`, `/panic`. `core/src/desk.rs` verbindet Cue-Liste und Klang-Ebene. Klangdefinitionen als Dateien:
    `engine/defs/build.scd`. Tests: Geometrie gegen das alte Pult (11 Positionen), Pult-Tests, Rendern nativ und im
    Browser – Ergebnisse in `probe/README.md`. SuperSonic kann alle Klangdefinitionen der Engine.
  - Abweichungen vom alten Pult: Lautsprecher liegen ab Bus `spk`, Vorschau auf `out` (für den Browser);
    Szenen nur noch als JSON (`scenes/kern/hafen.json` statt `hafen.scd`; salon, seefahrt, zug fehlen noch);
    Klänge werden erst geladen, wenn eine Szene oder Show sie braucht, nicht alle beim Start.
  - **3c Steuergraph und Timeline fertig** (`core/src/graph.rs`, portiert aus `engine/control.scd`): alle 19 Knotentypen,
    Ziele Objekt/Raum/Master, Timeline-Schleife mit `/tl/play|seek|len`, `/graph/set`, Graph in Szenen-Dateien.
    Getaktet 30-mal pro Sekunde in Stage-Zeit (deterministisch, nativ und WebAssembly bitgleich: `testhafen` 20 s
    `3a407dd2ed3541c2`). Vergleichstest: 400 Takte aller Knoten ohne Zufall gegen `control.scd` in sclang
    (Vergleichsbasis neu erzeugen: `python3 tools/graph_golden.py`); Zufallsknoten mit eigenem Zufallsgenerator,
    geprüft auf Grenzen und Takt.
    Zwei Fehler im alten Pult gefunden, im Kern behoben, `control.scd` unverändert:
    `~pathAt` nahm wegen der Links-nach-rechts-Auswertung von sclang (`x ? n - 1` = `(x ? n) - 1`) das vorherige
    Teilstück und rechnete darüber hinaus (Sprünge an Ecken ohne Glättung); `parseJSON` liefert `true`/`false` als
    Zeichenketten, deshalb wirkten die Schalter `closed`, `smooth`, `wrap`, `clamp` nie (Pfade nie geschlossen, immer
    geglättet). Keine gespeicherte Szene setzt diese Schalter; sie laufen im Kern wie im alten Pult.
    Noch nicht angebunden: Effekt-Parameter `fx.<id>.<nr>` (kommt mit 3e), `follow` auf die Lok-Spur (3d).
  - **3d Lok und Big Ben fertig** (`core/src/props.rs`, portiert aus `loco.scd` und `bigben.scd`; Anbindung in
    `stage.rs`): Lok-Physik mit Strecke und Spurhöhe, Pfeife, Auspuffschläge aus Aufnahmen; Big Ben mit allen
    14 Anlässen inkl. Uhr und Totengeläut, Tempo, Dämpfung, drei Klangarten (Aufnahme/Hybrid/Synthese), Abdämpfen,
    getrennte und kreisende Glocken, alles in Szenen gespeichert. Klangdefinitionen `src_loco`, `src_bigben`,
    `src_bbpart`, `bb_smp` in `engine/defs/build.scd` (laufen alle in SuperSonic). Zusatzklänge (Lok-Schläge,
    Glocken) stehen in `samples/extra.json` → `set_extra_samples`; Uhrzeit für „jetzt“ gibt der Wirt (`set_wall_clock`).
    Vergleichstest `tools/props_golden.py`: 1240 Lok-Takte und die Schlagzeiten von 11 Anlässen stimmen mit dem
    alten Pult überein (Läut-Routine dafür mit `.next` schrittweise weitergeschaltet, ohne Echtzeit).
    Nativ = WebAssembly mit Lok: `testhafen` 20 s `2ba07d57a59e24d6`.
    Abweichungen: kreisende Glocken im 30-Hz-Takt statt 20 Hz (gleiche Winkelgeschwindigkeit); Lok-Werte gehen nur bei
    Änderung an die Quelle; wird eine getrennte Glocke einzeln gelöscht, klingt sie wieder über Big Ben (altes Pult
    schrieb weiter in den freigegebenen Bus); Meldung `/bigben/strike` ans Pult fehlt noch (kommt mit dem Server).
  - **3e-1 Ton-Graph fertig** (aus `audiograph.scd`, in `stage.rs`): Ton-Knoten Hall/Echo/Filter (Effektkette als
    Hülle für 3e-2), Ton-Verbindungen zwischen Objekten, Knoten, Raumhall und „out“ (diffus auf die Hall-Lautsprecher),
    Insert über den Ton-Eingang eines Objekts, Regler aus dem Steuergraphen (nur Änderungen), Neuaufbau nur bei
    geänderter Struktur oder wenn Objekte kommen/gehen. Neue Gruppen `G_AG`/`G_AGOUT`, deshalb neue Prüfsummen
    (Hafen `816618a65e0e3719`, Testhafen `e4223d2a576da4a6`, nativ = WebAssembly). Offline gerendert: Echo → diffus
    hebt nur die Hall-Lautsprecher (−43…−56 → −26 dB), Insert mit Filter −90 dB senkt das Objekt um genau 90 dB;
    SuperSonic läuft mit allen 30 Klangdefinitionen.
  - **3e-2 Effekte VST3 fertig** (`core/src/fx.rs`, aus `fx.scd`/`fx_vst.scd`; nur nativ): Ketten je Objekt, im Raum
    (hinter dem Hall, parallel) und als Ton-Knoten „fxchain“; add/remove/bypass/mix/param/editor/refresh/up, Regler aus
    dem Steuergraphen (`fx.<fid>.<nr>`), Presets in Szenen (`/program_write`/`/program_read`), Plugin-Liste aus
    `/vst_search` (`set_plugins`). Der Wirt reicht Antworten von scsynth mit `engine_reply` herein und liest/schreibt
    keine Plugin-Dateien selbst – das tut scsynth. `fxVst`/`fxRoomVst` stehen in defs.json unter „native“ (der Browser
    überspringt sie), mit Stelle der VSTPlugin-UGen („vstIndex“). Offline gegen scsynth mit Dragonfly Hall gerendert:
    Effekt wirkt (−45,5 → −47,1 dB), „Dry Level“ 0 → nur Hall (−56,3 dB), Mischung 0 → wieder genau trocken (−45,5 dB);
    Raum-Effekt hebt nur die Hall-Lautsprecher (hinten +6 dB). Offline antwortet scsynth nicht, der native Wirt meldet
    `/open` deshalb selbst als gelungen. Noch nicht geprüft: Plugin-Fenster (`/vis`), Automation im Fenster
    (`/vst_auto`) und Presets im Live-Betrieb – das geht erst mit dem Live-Wirt (3g).
  - **3f Show-Betrieb fertig** (aus `show.scd`): Abläufe in `core/src/seq.rs` (`/seq/rec|run|stop|delete`, Dateiformat
    wie bisher, Schritte kommen zu ihrer aufgezeichneten Zeit, auch aus Seq-Cues der Cue-Liste), automatische Sicherung
    und Wiederherstellen (`Desk::set_autosave`, `restore`; erstmals nach 4 s, dann alle 3 s, nur bei Änderung),
    Mitschnitt aller Lautsprecher und der Kopfhörer-Vorschau (`/rec/start|stop [bin] [Namensteil]`, neue
    Klangdefinitionen `recSpk`/`recBin` unter „native“), MIDI-Fader (`set_midi_map`, `midi_cc`), `/engine/restart`.
    Dateien und Neustart bleiben beim Wirt: `Desk::take_host` liefert die Aufträge (Ablauf speichern/löschen,
    Sicherung schreiben, Neustart); Ordner für Mitschnitte und Sicherungs-Presets setzt der Wirt (`set_rec_dir`,
    `set_state_fx_dir`). Stand für die Bedienplätze: `Desk::io_state`.
    Geprüft: 4 neue Pult-Tests; offline gegen scsynth (Hafen, 20 s): Mitschnitt 15 Kanäle/24 Bit stimmt mit dem
    Rendern überein (Differenz 3·10⁻⁵, 1 Sample Versatz), Vorschau-Mitschnitt Stereo, beide in voller Länge;
    Ablauf „Master −20 dB für 4 s“ senkt den Pegel von −36 auf −58 dB und zurück. Prüfsummen unverändert.
    Abweichungen: Mitschnitt-Datei wird erst 0,5 s nach dem Stoppen geschlossen (bei 0,05 s fehlte offline der letzte
    Block); Ablauf-Namen mit Pfadzeichen werden abgelehnt; Dateiname des Mitschnitts aus dem Namensteil des Befehls,
    sonst aus der Uhrzeit des Wirts (das Datum hängt der Wirt an). Der Wächter „Server weg → Neustart“ gehört zum Wirt.
  - **Plan 3g Live-Wirt** (`server/`, Programm `stageserver`; Keim des Rust-Servers aus Schritt 4), in drei Teilen:
    - 3g-1 Echtzeit: startet scsynth als eigenen Prozess (stirbt der Server, klingt nichts weiter unkontrolliert; stirbt
      scsynth, startet der Server ihn neu und spielt die Sicherung ein), lädt Klangdefinitionen, Layout, Bibliothek,
      Szenen, Abläufe, Show; taktet den Kern alle 5 ms und schickt dessen Befehle als Bündel mit Zeitstempel und festem
      Vorlauf; lädt Klänge und wartet auf die Engine, bevor abhängige Befehle hinausgehen; reicht Antworten der Engine
      in den Kern; erledigt die Aufträge des Kerns (Abläufe, Sicherung, Neustart, Szene speichern). Befehle kommen
      vorerst als OSC über UDP (dieselben Adressen wie am alten Pult). Eigene Daten unter `kerndata/` (Sicherung,
      Abläufe, Show, Mitschnitte), damit das alte Pult unberührt bleibt; Szenen in `scenes/kern/`.
    - 3g-2 Bedienplätze: WebSocket + HTTP mit dem Nachrichtenformat der bisherigen Brücke, damit das vorhandene
      Browser-Pult (`ui/`) direkt am Rust-Server läuft; Zustand/Pegel an die Bedienplätze; Verkabelung der Ausgänge.
    - 3g-3 Show-Ein-/Ausgänge: MIDI (Fader, Auslöser, MSC, MTC), Tracking (PSN), Backup-Mitlauf – das ist Schritt 4.
  - **3g-1 Live-Wirt fertig** (`server/src/main.rs`, Programm `stageserver`; neu im Kern: `osc::decode`/`unbundle`):
    `target/release/stageserver --scene hafen` startet scsynth (über `pw-jack`, sonst `--audio jack`), Befehle als OSC
    an UDP 57150, Zustand mit `/dump`, Szene speichern mit `/scene/save <name>`. Ohne Async-Laufzeit, nur
    Standardbibliothek. Stumm geprüft (Ausgänge nicht verkabelt, Ergebnis über den Mitschnitt gemessen): Hafen mit
    8 Objekten läuft; Live-Mitschnitt 15 Kanäle und Vorschau je 15,8 s ohne NaN und ohne Sprünge; Ablauf live
    aufgenommen und abgespielt (Master −20 dB für 3 s, im Mitschnitt zweimal zu sehen); scsynth hart beendet →
    Neustart nach rund 2 s mit allen 8 Objekten, geändertem Objektpegel und Lautsprecher-Trim; `/engine/restart`
    ebenso; nach `/quit` und nach Abbruch des Wirts bleibt kein scsynth übrig; Plugin-Suche liefert die Liste.
    Noch nicht geprüft: hörbare Ausgabe (keine Verkabelung), VST3-Fenster und Automation, MIDI-Fader, Dauerlauf,
    Windows. Die Cue-Liste überlebt einen Engine-Neustart, laufende Cues werden aber nicht neu angestoßen.
  - **3g-2 Bedienplätze fertig** (`server/src/net.rs`, `ui.rs`, `wire.rs`): `stageserver` liefert das Pult aus `ui/`
    unter http://localhost:8080 (HTTP: `/cfg`, `/layout`, `/audio`, `/upload`, `/libdel`, `/lib/…`) und spricht WebSocket
    auf 8765 im Format der Brücke (`{"addr", "args"}`); im Netz `PULT_HOST=0.0.0.0` + `PULT_PIN`. Meldungen wie
    `engine/live.scd` (`/setup/…`, `/state/…` 10-mal je Sekunde, `/meters`, `/show/…`, Graph, Effekte, Hall); neue
    Bedienplätze bekommen sofort den letzten Stand. Show-Dateien öffnen/neu/speichern unter/löschen, Hall-Presets
    speichern (`kerndata/rooms.json`), Layout ändern (gleiche Lautsprecher live, sonst Klangdefinitionen neu bauen und
    Engine neu starten), Klänge hochladen über `tools/soundlib.py`. Verkabelung über PipeWire wie `tools/audio_io.py`,
    Abgleich alle 2 s (kommt nach Engine-Neustart von selbst wieder); `SC80_WIRE=0` schaltet sie ab.
    Geprüft stumm: Pult und Fernbedienung laden ohne JS-Fehler, Master, Objektposition, Lautsprecher-Stumm, Show-GO,
    Szene laden wirken und kommen im Zustand zurück; Pegel kommen an. Beim Start meldet scsynth einmalig ~100× „late“
    (Ladestoß), danach nicht mehr. Noch nicht geprüft: hörbare Ausgabe über die Verkabelung, Upload, Layout-Neubau.
  - **Plan 3g-3 Show-Ein-/Ausgänge** (portiert aus `tools/showio.py`, `tools/psn.py`, Backup-Teil von `tools/bridge.py`):
    - `server/src/showio.rs`: OSC-Fernsteuerung auf dem Port aus den Show-Einstellungen (`oscIn`, QLab-Adressen →
      `Runner::on_osc`); MIDI über `midir` (ALSA/Windows): alle Eingänge offen für die Fader aus `config/midi.json`,
      der gewählte Eingang (`midiIn`) zusätzlich für GO-Belegung (`midiMap`), Cue-Auslöser, MSC und MTC; `Out::Midi`
      an den gewählten Ausgang (`midiOut`); Anschlüsse alle 2 s neu suchen (Einstecken während der Show); `/midiports`.
    - `server/src/psn.rs`: PosiStageNet-Empfang nach `config/tracking.json` → `/mic/<n>/pos`, gedrosselt wie bisher.
    - `server/src/mirror.rs`: Backup wie bisher (`SHOW_ROLE=backup SHOW_PRIMARY=<host>[:8765]`, `SHOW_TAKEOVER` 2,5 s):
      Hauptrechner schickt Show (`/mirror/doc`), Transport (`/mirror/cmd` aus `Out::Mirror`), Pult-Befehle
      (`/mirror/eng`), Herzschlag (`/mirror/hb`) – neu: beim Anmelden den ganzen Klangzustand (`/mirror/state`, wie die
      Sicherung). Backup übernimmt, wenn der Hauptrechner verstummt, oder von Hand; `/show/standby` zurück in den Mitlauf.
    - `/show/state` bekommt `role`, `peers`, `out` wie beim alten Pult.
    - Prüfung: MIDI über ein virtuelles ALSA-Gerät (`snd-virmidi` bzw. eigener Testanschluss), MSC/MTC/Noten aus einem
      Testskript; PSN mit `tools/psn.py send --to 127.0.0.1`; Backup mit zwei Servern auf einem Rechner (andere Ports),
      Hauptrechner hart beenden.
  - **3g-3 Show-Ein-/Ausgänge fertig** (`server/src/showio.rs`, `psn.rs`, `mirror.rs`; im Kern `Desk::with_runner`,
    `Stage::has_obj`). Geprüft live mit einer Testshow in eigenem Datenordner und virtuellen MIDI-Anschlüssen (mido):
    Note 1 60 als GO-Belegung schaltet weiter; GO auf einem MIDI-Cue kommt als Note am Ausgang an; Auslöser „cc 1 20“
    startet seinen Cue; Fader CC 7 = 64 setzt Master auf −22 dB; MSC GO 4 startet Cue 4; MTC-Viertelbilder über
    00:00:02:00 starten den Cue mit dieser Marke; OSC `/cue/6/start` startet einen MSC-Cue, dessen SysEx richtig
    ankommt. PSN-Testsender bewegt `mic1` auf seiner Kreisbahn (Tracker ohne Mikroport werden still übergangen).
    Backup: meldet sich an, Hauptrechner und Backup zeigen sich gegenseitig als Gegenstelle, Master und GO laufen mit,
    GO am Backup im Mitlauf wird abgewiesen; Hauptrechner mit `kill -9` → Backup übernimmt nach 0,5 s, GO geht dann
    am Backup; ein belegter OSC-Port wird alle 2 s erneut versucht (nach Übernahme sofort frei).
    Tests: `cargo test -p stageserver` (MIDI-Deutung inkl. MSC/MTC, PSN-Paket).
    Neu: `SC80_TRACKING=<datei>` statt `config/tracking.json`. Nicht geprüft: echtes MIDI-Gerät, OpenFollow,
    Backup über zwei Rechner im Netz mit PIN, „Übernehmen“/„Zurück in den Mitlauf“ von Hand, Windows.
  - Schritt 3 damit vollständig. Weiter mit Schritt 4: Flutter-App am Rust-Server, MA3, Editor im Flutter-Design.
- 2026-11-12: **Plan Schritt 4** (Entscheidungen des Nutzers: App spricht WebSocket/JSON im Brücken-Format, kein gRPC;
  Monorepo jetzt bauen; zuerst das App-Grundgerüst am Server):
  - **4a Monorepo**: frischer Klon von StageSync nach `~/Workspace/StageSync` (Linux-Dateisystem). Dieses Repo mit
    ganzer Historie hineinführen (Stamm-Layout bleibt: `core/ server/ engine/ ui/ tools/ config/ scenes/ …`), App nach
    `app/`, Go-Server nach `legacy/stagesync-server/`. Proben, Samples und `kerndata/` bleiben ungetrackt (Samples per
    Verweis auf dieses Repo). Dieses Repo bleibt das laufende alte Pult. Die 37 uncommitteten Dateien in der
    Windows-Kopie werden nicht übernommen (gehören zum Go-Backend bzw. dessen gRPC-Anbindung).
  - **4b Flutter** installieren (Linux-Desktop + Web), App unverändert bauen als Ausgangspunkt.
  - **4c App am Rust-Server**: neue Verbindungsschicht `StageLink` (WebSocket, `{"addr","args"}`, PIN, Wiederverbinden,
    Server über Adresse/QR, später mDNS); Riverpod-Provider für Show-Zustand (`/show/state`, Cue-Liste), Klangzustand,
    Pegel. Bildschirme: Cue-Liste mit GO/Stopp/Panik (Design-System und Cue-Liste der App weiterverwenden), Mischer
    (Master, Objekte, Lautsprecher), Inspizienz (nur lesen), Rollen über PIN. gRPC, eingebetteter Go-Server, Knoten-
    und Medien-Sync fliegen aus der App; BLE-Mesh und Talkback bleiben liegen (Schritt 6).
  - **4d MA3**: OSC-Cues an einen Mitleser prüfen (Adresse/Patch wie altes Pult); Einstellungen in der App.
  - **4e Editor** im Flutter-Design: Cue-Inspektor, dann Bühne (Objekte/Lautsprecher), Graph, Timeline; bis dahin bleibt
    das Browser-Pult `ui/` am Server die Bearbeitungsansicht.
  - Prüfung je Teil: App (Linux-Desktop) gegen `stageserver` auf eigenen Ports, Befehle kommen im `/dump` an.
  - **4a Monorepo fertig**: `~/Workspace/StageSync`, Zweig `fusion` (noch nicht gepusht). App in `app/`, Go-Server in
    `legacy/stagesync-server/`, Soundscape-Historie per Merge übernommen; Arbeit ab jetzt hier. Ungetrackte Teile als
    Hardlinks aus dem alten Repo: `samples/`, `engine/defs/out/`; `.venv` als Verweis. `cargo test -p stagecore` grün,
    `stageserver` startet hier (Hafen, Pult per HTTP). Das alte Repo `soundscape-80tage` bleibt das laufende alte Pult.
  - **4b fertig**: Flutter 3.50 in `~/opt/flutter`, App baut für Linux.
  - **4c erster Teil fertig** (`app/lib/stage/`): `StageLink` (WebSocket, PIN, Wiederverbinden), Verbinden-Seite,
    GO / Inspizienz / Mischer wie `ui/remote.html`, Hinweis Haupt/Backup. Alter Einstieg in `main_legacy.dart`.
    Tests: `flutter test test/stage` (Widget-Tests; Live-Test mit `STAGE_TEST_HOST=localhost:18080`) grün; echte
    Linux-App am stageserver geprüft (GO startet Cue, Fader und Stumm wirken). Offen in 4c: altes gRPC/Go-Backend aus
    der App entfernen, Show öffnen/wechseln, mDNS/QR, Handy-Build; dann 4d MA3, 4e Editor.
  - **4c gRPC entfernt**: Alles, was der neue Einstieg nicht braucht (162 Dateien: gRPC, Drift, Knoten/Medien-Sync,
    Talkback, BLE-Mesh, Clip-Grid, alte Cue-Bausteine, `native/`, `local_packages/`), liegt jetzt in `legacy/app-go/`.
    `app/` hat noch 26 Dart-Dateien (Design-System ohne Domänen-Bausteine, `stage/`) und 8 Abhängigkeiten.
    `flutter analyze --fatal-infos` sauber (Hinweis zu `material.dart` unter Flutter 3.50 abgeschaltet), CI auf 3.50.0,
    Linux-Build und alle Tests grün, Live-Test am stageserver (`--scene hafen`) grün.
    Offen: `release.yml` baut noch die Go-DLL ein → beim Paketieren (stageserver + scsynth) neu schreiben.
    Weiter in 4c: Show öffnen/wechseln, mDNS/QR, Handy-Build.
- 2026-11-13: **4c Show wechseln, Server finden, QR, Android**:
  - Server (`server/src/find.rs`): kündigt sich im Netz als mDNS-Dienst `_stagesync._tcp` an (nur mit
    `PULT_HOST` ≠ 127.0.0.1; `SC80_MDNS=0` schaltet ab; TXT: `ws`, `pin`, `role`); `/cfg` liefert zusätzlich `name`,
    `http`, `addrs` (Netz-Adressen ohne Docker-Brücken; leer, wenn nur lokal erreichbar). Neue Abhängigkeiten:
    `mdns-sd`, `if-addrs` (beide ohne Async-Laufzeit).
  - App: Menü oben rechts (`app/lib/stage/stage_menu.dart`) mit „Show öffnen …“ (Liste vom Server, Nachfrage bei
    laufenden Cues, im Backup-Mitlauf gesperrt), „Handy verbinden …“ (QR-Code `stagesync://adresse:port?pin=…`, bei
    mehreren Netzen wählbar) und „Trennen“. Verbinden-Seite listet gefundene Server (`discovery*.dart`, Suche alle 4 s,
    im Browser leer) und hat auf dem Handy „QR-Code scannen“ (`qr_scan_screen.dart`).
  - Android: Manifest und Gradle auf das Nötige (Netz, Multicast-Sperre für mDNS in `MainActivity.kt`, Kamera,
    Klartext-HTTP im Show-Netz); Foreground-Service und miniaudio-CMake nach `legacy/app-go/android/`.
    Android-SDK in `~/opt/android-sdk` (Plattform 36). iOS: `Info.plist` repariert (doppelter Dateischluss),
    Schlüssel für lokales Netz/Bonjour ergänzt.
  - Geprüft: `flutter analyze --fatal-infos` sauber; `flutter test test/stage` 10 Tests grün, davon live am
    stageserver (`PULT_HOST=0.0.0.0 PULT_PIN=…`, eigene Ports): Server per mDNS gefunden, über den QR-Verweis mit PIN
    verbunden, Show gewechselt und zurück. Release-APK gebaut
    (`app/build/app/outputs/flutter-apk/app-release.apk`, 68 MB, arm64/armv7/x86_64, mit Debug-Schlüssel signiert);
    dafür Gradle-Dateien auf den Stand von Flutter 3.50 (Gradle 9.5, AGP 9.3.1, Kotlin 2.4.20), `minSdk` jetzt
    Flutter-Vorgabe statt 33. Linux-Build grün.
    Nicht geprüft: App auf einem echten Handy (mDNS im WLAN, Kamera-Scan), iOS-Build (auf iOS braucht mDNS über
    eigene Sockets eine Multicast-Freigabe von Apple – sonst dort QR oder Adresse), Web-Build (kein Chrome hier).
    Der QR-Code enthält die PIN im Klartext: nur am Bedienplatz zeigen.
    Damit ist 4c fertig. Weiter: 4d MA3, 4e Editor.
- 2026-11-13: **4d MA3 und Show-Einstellungen in der App**:
  - Kern: neuer Befehl `/show/patchtest <Ziel> <Befehl>` schickt eine MA3-Kommandozeile zur Probe an ein Ziel
    (`/<Präfix>/cmd`, ohne Präfix `/cmd`), ohne einen Cue anzulegen; im Backup-Mitlauf abgewiesen.
  - App: Menü → „Einstellungen …“ (`app/lib/stage/settings_screen.dart`), wie die Show-Einstellungen im Browser-Pult:
    Ziele (Name, IP, Port, MA3-Präfix, Probe-Befehl mit „Senden“, Nachfrage beim Entfernen eines benutzten Ziels),
    MIDI-Aus-/Eingang (Liste vom Show-Rechner über `/midiports`), MIDI-Belegung, MSC/MTC, OSC-Port, Zeit für
    „Alles aus“. Jede Änderung geht als `/show/op settings` hinaus; im Backup-Mitlauf gesperrt.
  - Geprüft: `cargo test` (neu `probe_an_ein_ziel`), `flutter analyze --fatal-infos` sauber, `flutter test test/stage`
    11 Tests grün, Linux-Build grün. Live am stageserver (eigene Ports und Datenordner, stumm) mit
    `STAGE_TEST_OSC=<Port>` als Mitleser: Ziel aus der App angelegt (Präfix `/gma3/` → `gma3`), Probe kommt als
    `/gma3/cmd "Go+ Sequence 7"` an, ein MA3-Cue per `/show/fire` als `/gma3/cmd "Goto Cue 3 Sequence 1"`,
    MIDI-Anschlüsse werden gelistet.
    Nicht geprüft: echte grandMA3 oder onPC (Präfix, Port, „Receive Command“) – OSC über UDP gibt keine
    Rückmeldung, ob ein Befehl wirkt, zeigt nur das Pult.
    Damit ist 4d fertig. Weiter: 4e Editor (Cue-Inspektor zuerst).
- 2026-11-13: **4e-1 Cue-Editor in der App** (`app/lib/stage/cue_editor.dart`, Formular-Bausteine in `fields.dart`):
  - Vierte Ansicht „Cues“: Liste mit Zeiger (Tipp auf ▶ setzt ihn), Nummer, Art, Name/Notiz, Wirkung, Vorlauf bzw.
    Laufzeit, Folge-/Auslöser-Marke; Verschieben am Griff (`move`, übernimmt die Gruppe der Zielstelle); unten
    „＋ Cue“ (alle 15 Arten; Fade/Stopp/Start/Gehe-zu zielen auf den gewählten Cue, MA3/OSC nehmen das erste Ziel),
    neu nummerieren, rückgängig (`undo` aus `/show/state`).
  - Inspektor wie im Browser-Pult: Nr./Name/Notiz, Felder je Cue-Art (Klänge, Szenen, Abläufe aus `/setup/…`,
    Objekte aus der Szene, Ziele aus den Einstellungen), Ablauf (Vorlauf, Danach, Gruppe, scharf), Auslöser
    (MIDI, Timecode), Farbe, Starten/Anhalten, Duplizieren, Löschen (Nachfrage bei Gruppen). Ab 820 px Breite
    rechts neben der Liste, sonst als eigene Seite. Im Backup-Mitlauf und ohne Verbindung gesperrt.
  - `StageLink`: `op`, `setCue`, `addCue` (mit Marke des Bedienplatzes; `/show/added` wählt den eigenen neuen Cue),
    `sources`, `scenes`, `seqs`, `undo`.
  - Geprüft: `flutter analyze --fatal-infos` sauber, `flutter test test/stage` 13 Tests grün (Editor breit und
    schmal), Live-Test am stageserver (Cue anlegen, ändern, verschieben, rückgängig, löschen). Linux-App in einem
    unsichtbaren Bildschirm (Xvfb) am Server bedient: Cue gewählt, Name geändert, Anlege-Menü – Layout stimmt.
    Nicht geprüft: Verschieben per Griff von Hand, Handy (Touch, Tastatur über den Feldern).
  - Abweichungen vom Browser-Pult: kein Doppelklick zum Starten (würde jeden Tipp um 0,3 s verzögern; Starten im
    Inspektor), Felder übernehmen mit Enter oder beim Verlassen statt beim Tippen, keine Tastenkürzel
    (Leertaste/Esc/Entf) – die kommen mit dem Bedienplatz-Layout.
    Weiter in 4e: Tastenkürzel und Show-Verwaltung (neu, Kopie), dann Bühne (Objekte/Lautsprecher), Graph, Timeline.
- 2026-11-13: **4e-2 Tastenkürzel und Show-Verwaltung in der App**:
  - Tastenkürzel wie im Browser-Pult (`stage_shell.dart`, `cue_editor.dart`): Leertaste GO, Esc Stopp, zweimal Esc
    innerhalb 0,6 s „Alles aus“, ↑↓ Zeiger (in den Ansichten GO und Cues), 1–4 Ansicht; in „Cues“ zusätzlich Entf
    löschen, Enter Zeiger auf den gewählten Cue, Strg+Z rückgängig, Strg+D duplizieren. Keine Kürzel, solange in ein
    Feld getippt wird oder ein Dialog/eine Seite darüber liegt (`keysFree` in `fields.dart`); im Mischer gehören
    Leertaste und Pfeile den Reglern. Die Tasten werden vor dem Fokusbaum abgefangen
    (`FocusManager.addEarlyKeyEventHandler`) – mit `HardwareKeyboard.addHandler` drückte die Leertaste zusätzlich den
    Knopf, der gerade den Fokus hat.
  - Menü → „Shows …“ (vorher „Show öffnen …“): öffnen, „Neu“ (leere Show), „Kopie“ (geöffnete Show unter neuem
    Namen), löschen mit Nachfrage (nicht die geöffnete). Namen werden schon in der App geprüft (Regel des Servers,
    keine Umlaute/Leerzeichen; vorhandener Name abgelehnt). Öffnen, Neu und Kopie fragen nach, wenn Cues laufen.
  - Server: `/show/saveas` auf einen vorhandenen Namen wird jetzt abgelehnt (überschrieb vorher die andere Show
    ohne Nachfrage – das betrifft auch „Kopie“ im Browser-Pult).
  - Geprüft: `cargo test` grün, `flutter analyze --fatal-infos` sauber, `flutter test` 16 Tests grün (neu: Show neu/
    Kopie/löschen, Tastenkürzel inkl. Textfeld und Dialog, Mitlauf), Linux-Build grün. Live am stageserver (eigene
    Ports und Datenordner, stumm): Kopie, neue Show, Ablehnung des vorhandenen Namens und des Löschens der geöffneten
    Show, löschen.
    Linux-App im unsichtbaren Bildschirm (Xvfb) am Server: Taste 1 wechselt zu GO, Leertaste startet Cue 1.
    Nicht geprüft: Handy.
- 2026-11-13: **4e-3 Bühne in der App, erster Teil** (`app/lib/stage/stage_map.dart`, fünfte Ansicht „Bühne“, Taste 5):
  - Karte wie im Browser-Pult: Raster, Zonen (Gelände/Bühne/Publikum aus `/layout`), Lautsprecher mit Pegel,
    Stumm- und Test-Farbe, Abhörplatz, Objekte in ihren Farben mit Breite; Objekte außerhalb des Ausschnitts
    bleiben am Rand mit Entfernung stehen. Leere Stelle ziehen = Karte verschieben, Mausrad oder zwei Finger =
    Zoom auf die Stelle, Knopf „Ganzes Gelände zeigen“.
  - Objekt ziehen = Position (`/obj/<id>/pos` bzw. `/mic/<n>/pos`, höchstens 30-mal je Sekunde, am Ende der genaue
    Ort). „＋ Objekt“ setzt einen Klang aus der Bibliothek in die Kartenmitte (`/add`).
  - Inspektor (breit rechts, am Handy unter der Karte): Objekt mit Auslösen, Stumm, Entfernen (mit Nachfrage, weil
    es kein Rückgängig gibt), x/y, allen Reglern aus `PARAMS` (Höhen/Tiefen logarithmisch; dieselben
    Ausblend-Regeln je Klangart, Mikroport nur Pegel); Lautsprecher mit Testrauschen, Stumm, Trim.
    Tasten: Esc Auswahl aufheben, M stumm, T auslösen, Entf entfernen.
  - `StageLink`: Objekte mit allen 17 Feldern, `speakers`, `spkTrim/Mute/Test`, `zones`, `listener`, `monitor`,
    `driven` (Objekte, deren Position der Steuergraph bewegt, aus `/graph/state`).
  - Geprüft: `flutter analyze --fatal-infos` sauber, `flutter test` 18 Tests grün (Bühne breit und Handy),
    Linux-Build grün. Linux-App im unsichtbaren Bildschirm am stageserver (Hafen, stumm): Karte mit 15
    Lautsprechern und 8 Objekten, Objekt mit der Maus gezogen (bleibt nach dem Stand des Servers am neuen Ort),
    Lautsprecher gewählt. Dabei gefunden und behoben: bei schnellem Ziehen wurde die Karte statt des Objekts
    verschoben (Treffer wird jetzt am Aufsetzpunkt geprüft).
    Nicht geprüft: Touch und Zwei-Finger-Zoom am Handy, Regler und „＋ Objekt“ an der echten App (nur Widget-Tests).
  - Noch nicht in der App (weiter im Browser-Pult): Bewegungen (Pfad, Kreis, Fläche, Wandern) samt Griffen auf
    der Karte – vom Graphen bewegte Objekte zeigen den Punkt und lassen sich nicht ziehen; Gleiten beim Ziehen;
    Abhörplatz verschieben; Effekte (VST3), Lok und Big Ben im Inspektor; Raumhall; „Einrichten“ (Zonen,
    Lautsprecher, Hörbezug); Klang hochladen. Beim Entfernen eines Objekts bleiben seine Graph-Verbindungen
    stehen (das Browser-Pult räumt sie mit auf) – kommt mit dem Graph-Teil.
    Weiter in 4e: Bewegungen und Abhörplatz auf der Karte, Szene/Raumhall, dann Graph, Timeline.
- 2026-11-13: **4e-4 Bewegungen und Abhörplatz in der App** (`app/lib/stage/motion.dart`, `stage_map.dart`):
  - `StageLink` hält jetzt den ganzen Steuergraphen (`GraphDoc`, roh als JSON, damit unbekannte Knoten und die
    Lage im Graph-Editor unverändert zurückgehen) und schickt Änderungen als `/graph/set <json> <Marke>:<Nr>`
    (60 ms verzögert, beim Loslassen sofort). Das eigene Echo wird erkannt; während des Ziehens werden fremde
    Stände nicht übernommen. Gesendet wird erst nach dem ersten Stand vom Server.
  - Inspektor: „Bewegung“ wie im Browser-Pult – fest, Pfad abfahren, Kreisen, Zufallspositionen, Umherwandern,
    Folgen (andere Graph-Knoten erscheinen als „vom Graphen (…)“). Felder je Bewegung (Dauer, Ablauf,
    geschlossen, weich, Radien, Umlaufzeit, Richtung, Abstand, Gleitzeit, Fläche, Ziel …); im Graphen verbundene
    Eingänge zeigen „aus dem Graphen“. Zufallspositionen schalten den Doppler ab und verbinden bei Auslöse-Klängen
    den Sprung mit dem Auslöser (wie `setMotion` im Browser-Pult).
  - Karte: Bewegung des gewählten Objekts gestrichelt mit Griffen (Pfadpunkte, Mittelpunkt, Radien, Flächengröße).
    Pfad: zweimal auf die Linie tippen = Punkt einfügen, „Punkt anhängen“ im Inspektor, Punkt lange drücken
    (ohne Bewegung) oder Rechtsklick = löschen (mindestens zwei bleiben). Getriebenes Objekt ziehen = ganze
    Bewegung verschieben. 🎧 ziehen = Abhörplatz (`/monitor/pos`).
  - Objekt entfernen räumt jetzt seine Graph-Verbindungen mit auf (Lücke aus 4e-3 geschlossen).
  - Geprüft: `flutter analyze --fatal-infos` sauber, `flutter test test/stage` 19 Tests grün (neu: Bewegungen
    wählen, Feld und Griff ändern, verschieben, Pfadpunkte einfügen/anhängen/löschen, fest, Doppler,
    Abhörplatz), Linux-Build grün. Live am stageserver (eigene Ports und Datenordner, stumm): Kreisen aus der
    App gesetzt → Objekt wandert, „fest“ → steht, Abhörplatz kommt zurück. Live-Test wartet jetzt auf den
    Rückgängig-Zähler (kam gelegentlich nach dem Verschieben an und ließ den Test fehlschlagen).
    Nicht geprüft: Bedienung von Hand in der echten App (nur Widget-Tests und Live-Test), Touch am Handy.
  - Noch nicht in der App: Gleiten beim Ziehen, Effekte (VST3), Lok und Big Ben im Inspektor, Raumhall/Szene,
    „Einrichten“, Klang hochladen. Weiter in 4e: Szene/Raumhall, dann Graph, Timeline.
- 2026-11-13: **4e-5 Graph-Editor in der App, erster Teil** (Bedienung nach Blender; sechste Ansicht „Graph“, Taste 6):
  - **Knotenkatalog im Kern** (`core/src/catalog.json`, `catalog.rs`): Knotenarten, Ein-/Ausgänge mit Vorgabe und
    Bereich, feste Ziele (Klang, Mikroport, Hall, Lautsprecher diffus, Master; Regler der Klänge in Gruppen
    Klang/Filter/Raum). Der Server liefert ihn unter `/catalog` aus. Einmalig aus `ui/js/nodes.js` erzeugt;
    `nodes.js` liest ihn jetzt vom Server, die App ebenfalls – keine dritte Kopie. Tests im Kern: Ton-Knoten
    passen zu `AG_KEYS`, jeder Steuer-Knoten des Katalogs wird gerechnet und liefert seine Ausgänge.
  - **App** (`app/lib/stage/graph_editor.dart`, `graph_layout.dart`, `graph_fields.dart`, `catalog.dart`):
    Knoten mit Feldern in den Anschlüssen (unverbunden: Zahlenfeld zum Ziehen, Umschalt = fein, Antippen =
    eintippen; verbunden: nur Name, bei Klängen mit laufendem Wert), Auswahl/Schalter ohne Anschluss oben.
    Klang-Knoten zeigen Ton, Position, Pegel, Auslösen; die übrigen Regler in einklappbaren Gruppen, verbundene
    bleiben sichtbar. Ziele liegen nur im Graphen, wenn sie verbunden oder hineingelegt sind (`ui[<ziel>]`).
    Verbinden: Ausgang auf Eingang (oder umgekehrt) ziehen, vom Eingang wegziehen löst, ins Leere ziehen öffnet
    das Menü mit passenden Knoten und verbindet gleich. Ton-Eingänge addieren (länglicher Anschluss), Schleifen
    und falsche Typen werden abgelehnt. Tasten: Umschalt+A hinzufügen (Suche, danach Greifen), G greifen,
    X/Entf löschen (Ziele nur aus dem Graphen), Umschalt+D duplizieren, H einklappen, A/Alt+A Auswahl, M stumm,
    Strg+Z / Strg+Umschalt+Z (Rückgängig je Bedienplatz, nur Graph-Dokument), Strg+Rechtsziehen schneidet
    Verbindungen, Rahmenauswahl, Mausrad Zoom, mittlere Taste schieben, Pos1 alles zeigen, N Seitenleiste.
    Touch: ein Finger schiebt, zwei zoomen. Seitenleiste (ab 900 px): Felder des gewählten Knotens bzw. der
    Objekt-Inspektor der Bühne, Verbindung lösen per Knopf. Eingeklappt (`uc` am Knoten, `ui.fold` bei Zielen)
    wird mit dem Dokument gespeichert; das Format von `/graph/set` ist sonst unverändert.
  - `StageLink`: `catalog`/`loadCatalog`, Raumhall aus `/state/room`; `GraphDoc`: Ton-Verbindungen addieren,
    `sndCycle`, `linksInto`, `addRaw`.
  - Geprüft: `cargo test` grün, `flutter analyze --fatal-infos` sauber, `flutter test` 24 Tests grün (5 neu:
    Felder, Verbinden/Lösen/Gruppen/Rückgängig, Hinzufügen/Löschen/Tasten, Ton-Summe und Schleife, Handy).
    Am stageserver (eigene Ports, stumm): `/catalog`, Browser-Pult lädt ohne JS-Fehler und legt Knoten an;
    Linux-App im unsichtbaren Bildschirm: Graph mit Hall-Send und Schwingung auf Pegel, Feld gezogen,
    Verbindung mit der Maus gezogen, Umschalt+A mit Suche und Greifen, Rahmenauswahl, H.
    Nicht geprüft: Touch am Handy, Strg+Rechtsziehen und G von Hand, Hören.
  - Noch nicht: Plugin-Knoten (Effektkette zeigt nur „Plugins am Browser-Pult“), Kurven (Timeline), Rahmen zum
    Gruppieren, Knoten stummschalten, Rückgängig über Bedienplätze hinweg.
- 2026-11-13: **4e-6 Stimmen-Bündel, Ausgang „Bühne“, Fader als Trim** (Nutzer: beiden Empfehlungen gefolgt):
  - **Fader als Trim** (`core/src/stage.rs`, `Obj::amp`, `master_amp`): Ist „Pegel“ eines Klangs oder des Masters
    im Graphen verbunden, liefert der Graph den Wert und der Fader (`gain_db`, wie bisher in Szene und
    `/state/objs`) kommt in dB dazu. Der Graph überschreibt den Fader nicht mehr; ohne Verbindung gilt der
    Fader allein, Stumm bleibt stumm. App: verbundener Pegel zeigt „Trim …“, Inspektor und Mischer nennen den
    Regler dann Trim.
  - **Stimmen-Bündel** (`ag_build`): Auf einer Ton-Verbindung liegen Stimmen (Klänge mit Position) oder eine
    Summe. Knoten aus `PER_VOICE` (bisher „Filter / Pegel“, im Katalog `"voices": true`) bekommen je Klang eine
    eigene Instanz samt Bus in der Gruppe des Knotens; Regler gehen als `/n_set` an die Gruppe und wirken auf
    alle Instanzen. Hall, Echo und Effektkette mischen wie bisher. Engine-Definitionen unverändert.
  - **Ziel „Bühne“** (`stage`): jede ankommende Stimme wird an der Stelle ihres Klangs verräumlicht; eine Summe
    wird dort abgewiesen (Hinweis im Protokoll, die App verbindet sie gar nicht erst). Gruppe = „Klänge →
    Filter/Pegel → Bühne“, ein Abzweig in einen Hall ist der Gruppenhall.
  - **Regel**: Ein Klang ohne Ton-Verbindung spielt direkt. Sobald sein Ton ab- oder eingehend verbunden ist,
    liest sein Spatializer nur noch den Graph-Eingang (gilt jetzt auch für Mikroports). Szenen ohne `"v": 2` im
    Graphen werden beim Laden ergänzt: Klang mit abgehendem, aber ohne eingehenden Ton bekommt eine Verbindung
    zur Bühne (klingt wie vorher); gespeichert wird mit `"v": 2`.
  - App: Bündel als Doppelader gezeichnet, Summe einfach; Klang mit verbundenem Ton ohne Weg zur Bühne zeigt
    „nicht auf der Bühne“. Browser-Pult kennt das Ziel „Bühne“.
  - Geprüft: `cargo test` grün (neu: Fader-Trim, Gruppe/Bühne/Send/Summe, Migration, Katalog gegen `PER_VOICE`),
    `flutter analyze` sauber, `flutter test` 25 grün. Am echten scsynth (stumm, eigene Ports): Gruppe aus zwei
    Klängen mit Schwingung auf dem Gruppen-Pegel, Abzweig in Hall, dritter Klang nur im Hall – keine
    Engine-Fehler; Pult und Linux-App zeigen den Graphen. Nicht geprüft: Hören (Pegel, Knackser beim Umbau),
    Mikroport durch einen Filter-Knoten mit echtem Eingang, CPU bei vielen Stimmen.
  - Noch nicht: Gruppen-Fader im Mischer, Stumm je Gruppe, Rahmen; im Browser-Pult keine Sperre für
    „Summe → Bühne“ (der Kern weist sie ab).
  - **Als Nächstes**: VST3 mit echtem Plugin prüfen; dann ein Plugin je Knoten mit freigegebenen Reglern als
    Anschlüssen und Schalter „auf die Summe / je Stimme“; Latenzausgleich und Sidechain ungeklärt.
- 2026-11-14: **4e-7 VST3 live geprüft** (stageserver stumm auf eigenen Ports, unsichtbarer Bildschirm; Dragonfly 3.2.10
  und neu installiert LSP 1.2.16 aus `lsp-plugins-vst3`, zusammen 182 Plugins in `/usr/lib/vst3`):
  - Geht live: Plugin an einen Klang hängen (`/vst_open` kommt an, Reglernamen und -werte stehen in `/state/fx`),
    Regler setzen und vom Plugin zurücklesen (Decay 0,7 → Fenster zeigt 7,0 s), Plugin-Fenster öffnen und
    schließen (`/vis`), Regler im Fenster ziehen → Wert kommt über `/vst_auto` an (Size 0,28 → 0,58), Szene
    speichern schreibt `.vstpreset`, Szene laden stellt beide Werte wieder her. Im Mitschnitt (15 Kanäle, kein
    NaN): Bypass −40,6 dB, Hall an −43,7 dB, nur Hall (Dry 0) −53,8 dB, Mischung 0 −44,7 dB (Wellen schwanken
    selbst um einige dB, die Zahlen zeigen nur die Richtung).
  - **Absturz gefunden und behoben**: Der harte Bypass von VSTPlugin (`bypass` = 1) bringt Dragonfly Hall im
    Audio-Thread zum Absturz (Segfault in `DragonflyHallReverb.so`, scsynth weg, 1–2 s nach dem Umschalten, in 5
    von 6 Versuchen; LSP Limiter nicht betroffen). `fxVst`/`fxRoomVst` geben jetzt `bypass * 2` weiter (weicher
    Bypass: Plugin läuft weiter, VSTPlugin blendet über) → 8× umgeschaltet ohne Absturz. Definitionen neu gebaut
    (nur diese beiden geändert, `vstIndex` jetzt 5/4). Preis: ein umgangenes Plugin kostet weiter Rechenzeit.
  - **Sicherung**: Die automatische Sicherung verwies auf Preset-Dateien, die für unveränderte Plugins nie
    geschrieben wurden (Fehlermeldung beim Engine-Neustart). Jetzt wird jedes Plugin einmal gesichert; nach
    `kill -9` auf scsynth kommen Dragonfly (Decay 0,6) und LSP Limiter wieder.
  - **Für die Plugin-Knoten geklärt**: (1) Latenz: VSTPlugin meldet `/vst_latency <Knoten> <Stelle> <Samples>`
    (LSP Limiter: 240 Samples = 5 ms); der Kern wertet das noch nicht aus. (2) Sidechain: `VSTPlugin.ar` nimmt
    mehrere Eingangsbusse (Ref auf ein Array von Bussen); Test-Definition mit LSP „Sidechain Compressor Stereo“,
    „Sidechain type“ = External: lautes Signal am zweiten Bus senkt den Hauptweg um 6,1 dB, ohne Signal 0 dB.
    Das braucht eine eigene Klangdefinition mit zweitem Eingang. (3) Bus-Aufbau je Plugin steht im Suchergebnis
    (`[inputs]`/`[outputs]`), wird in `fx.rs` noch nicht gelesen.
  - Offen: LSP-Plugins melden über VSTPlugin kein Fenster (`editor` = false), Ursache ungeprüft – Bedienung dort
    nur über Regler. scsynth lässt höchstens 4 angemeldete Gegenstellen zu (`-l 4`). Beim Start meldet scsynth
    rund 100× „late“ (nicht untersucht). Nicht geprüft: Hören, Plugin im Raum und im Knoten „Effektkette“ live,
    Regler aus dem Steuergraphen live, Windows.
  - **Als Nächstes**: Plugin-Knoten im Graphen (ein Plugin je Knoten, freigegebene Regler als Anschlüsse, Schalter
    „auf die Summe / je Stimme“, Sidechain-Eingang bei Plugins mit zweitem Bus, Latenz anzeigen).
- 2026-11-14: **4e-8 Plugin-Knoten – Plan** (festgelegt in 4e-6: ein Plugin je Knoten, nur freigegebene Regler als
  Anschlüsse, Schalter „auf die Summe / je Stimme“):
  - Knotenart `vst` („Plugin“) im Katalog: Ton ein/aus, Eingänge Mischung und Umgehen; im Dokument stehen
    `p.plugin` (Schlüssel aus der Plugin-Liste), `p.voices` (je Stimme) und `p.show` (freigegebene Regler-Nummern).
    Freigegebene Regler sind Eingänge `fx.p.<nr>` (wie bei der Effektkette, feste Kennung `p`). Unverbundene
    Reglerwerte stehen im Plugin selbst (Preset in Szene und Sicherung), nicht im Dokument.
  - Kern: der Knoten hält immer eine Instanz auf seinem Summen-Bus (sie trägt Zustand, Fenster und Preset). „Je
    Stimme“ legt für jeden ankommenden Klang eine weitere Instanz an, die der ersten folgt: Regler vom Pult, aus dem
    Graphen und aus dem Plugin-Fenster gehen an alle. Zustand außerhalb der Regler wird nicht gespiegelt.
  - Latenz aus `/vst_latency` im Zustand, die App zeigt sie am Knoten; kein Ausgleich.
  - App: Plugin wählen (Liste mit Suche), Regler freigeben (Liste mit Suche; im Fenster bewegte Regler stehen oben),
    Felder der freigegebenen Regler am Knoten, Fenster öffnen, Schalter „je Stimme“.
  - Danach eigener Schritt: Sidechain-Eingang (zweite Klangdefinition mit zweitem Bus).
- 2026-11-14: **4e-8 Plugin-Knoten fertig (ohne Sidechain)**:
  - **Kern** (`stage.rs` `vst_sync`, `fx.rs` `Mirror`, `graph.rs` `AG_KEYS`, `catalog.json` Knoten `vst`): wie im
    Plan oben. Das Plugin steht als einziges Glied (`fid` = `p`) in der Kette des Knotens; Mischung und Umgehen
    gehen als `/n_set` an die Gruppe und damit an alle Instanzen. „Je Stimme“: je ankommendem Klang ein Bus und
    eine Instanz; nach dem Öffnen bekommt sie alle Reglerwerte der ersten, danach jeden gesetzten, vom Graphen
    gelieferten oder im Fenster bewegten Wert. Ohne gewähltes Plugin lässt der Knoten den Ton durch. Anderes
    Plugin gewählt → alle Instanzen schließen und neu öffnen. `/state/fx` trägt je Plugin jetzt `latency`
    (Samples), `voices` (Zahl der Stimmen-Instanzen), `touched` (im Fenster zuletzt bewegte Regler) und bis zu
    256 Regler (vorher 64).
  - **App**: `StageLink` liest `/setup/plugins` und `/state/fx`. Am Knoten: Zeile mit dem Plugin (antippen →
    Liste mit Suche, nach Kategorie), „Regler freigeben …“ (Liste mit Suche und Haken, im Fenster bewegte oben
    mit Vermerk), freigegebene Regler als Eingänge mit Feld (0…1, Wert geht direkt ans Plugin) und Anschluss,
    „Fenster öffnen“ (nur wenn das Plugin eines hat), Latenz in ms und Zahl der Stimmen. Freigabe zurücknehmen
    oder Plugin wechseln löst die Verbindungen in diese Regler. Mit „je Stimme“ darf der Knoten an die „Bühne“.
  - Geprüft: `cargo test` 32 grün (neu `plugin_knoten_summe_und_je_stimme`), `flutter analyze` sauber,
    `flutter test` 26 grün (neu: Plugin-Knoten). Am echten scsynth (stumm): Dragonfly als Summe und je Stimme
    (2 Instanzen), Decay gesetzt und zurückgelesen, Schwingung steuert Decay (0,21…0,80), Szene speichern und
    laden bringt Plugin und beide Stimmen wieder, LSP Limiter meldet 240 Samples. Mitschnitt mit zwei Stimmen:
    −40,5 dB, nach Dry/Early/Late = 0 völlige Stille → beide Stimmen-Instanzen folgen.
  - Nicht geprüft: Hören, die App von Hand am Server (nur Widget-Tests), Touch, mehr als zwei Stimmen, CPU.
  - Offen: Browser-Pult zeigt den Knoten aus dem Katalog, kann aber kein Plugin wählen (ungeprüft). Reglerfelder
    zeigen 0…1 statt der Einheit des Plugins. Beim Lesen/Schreiben eines Presets meldet VSTPlugin
    „temporarily suspended“ – das Plugin setzt dabei kurz aus (Szene speichern im laufenden Betrieb!), Dauer und
    Hörbarkeit ungeprüft. Zustand außerhalb der Regler wird nicht auf die Stimmen gespiegelt. Kein
    Latenzausgleich. Sidechain-Eingang fehlt noch.
  - **Als Nächstes**: Sidechain-Eingang am Plugin-Knoten; dann Gruppen-Fader/Stumm im Mischer oder zurück zu
    Szene/Raumhall und Timeline.
- 2026-11-18: **4e-9 Sidechain-Eingang am Plugin-Knoten**:
  - **Engine**: neue Klangdefinition `fxVstSc` (`build.scd`): wie `fxVst`, aber `VSTPlugin.ar` bekommt zwei
    Eingangsbusse (Hauptweg, Stereo-Bus `sc`). Unbeschrieben liefert der Bus Stille. `vstIndex` jetzt fxVst 5,
    fxVstSc 6, fxRoomVst 4. Ohne `fxVstSc` in defs.json laufen Plugin-Knoten wie bisher (ohne Sidechain).
  - **Kern**: Katalog-Eingang `sc` („Sidechain“, Typ Ton) am Knoten `vst`. Jeder Plugin-Knoten hat einen eigenen
    Sidechain-Bus; alles, was hineingeht (Klänge, Summen, Stimmen), wird darauf addiert (`agPatch` an den Kopf der
    Knoten-Gruppe). Summen- und Stimmen-Instanzen lesen denselben Bus. Sidechain-Verbindungen zählen bei der
    Reihenfolge der Knoten mit; der Steuergraph übergeht sie. Eine Verbindung nur in den Sidechain ist ein
    **Abgriff**: der Klang spielt weiter direkt (sonst würde ein Mikro, das nur duckt, verstummen).
    `/u_cmd`-Stellen kommen jetzt je Halter aus der Definition (`vst_def`); nebenbei behoben: `fx_close_all`
    schickte beim Raum `/close` an die Stelle von `fxVst` (5 statt 4).
  - Plugin-Liste: `[inputs]` wird gelesen, `/setup/plugins` meldet `sidechain` (ab zwei Eingangsbussen).
  - **App**: Sidechain-Eingang addiert wie „Ton ein“, zählt bei der Schleifenprüfung; Hinweis „Plugin hat keinen
    Sidechain-Eingang“, wenn verbunden und das Plugin nur einen Eingang hat.
  - Geprüft: `cargo test` 36 grün (neu `plugin_knoten_mit_sidechain`, `plugin_liste_meldet_sidechain`),
    `flutter analyze` sauber, `flutter test` 27 grün (neu: Sidechain). Am echten scsynth (stumm, eigene Ports):
    LSP „Sidechain Compressor Stereo“ (meldet `stereo_in` + `sidechain_in`), Wellen durch den Kompressor,
    Motor (stumm geschaltet) in den Sidechain, Schwelle ganz unten, Ratio ganz oben: mit Verbindung −69 dB,
    ohne −31,5 dB, Umgehen −34 dB, wieder verbunden −62 dB; „je Stimme“ mit/ohne −75,6/−37,4 dB. Kein NaN,
    kein Absturz. „Sidechain type“ (Regler 6): 0 und 1 ducken voll, 0,5 nur auf −47 dB – Zuordnung der Werte
    zu Internal/External/Link ungeprüft.
  - Nicht geprüft: Hören, realistische Einstellungen (Schwelle/Ratio), App von Hand, Plugins mit Mono-Sidechain.
  - **Als Nächstes**: Gruppen-Fader/Stumm im Mischer oder zurück zu Szene/Raumhall und Timeline.
- 2026-11-18: **4e-10 Timeline in der App** (Nutzer: „ja perfekt, fang damit an“; Kern hatte sie seit 3c):
  - **Leiste unter dem Graphen** (`app/lib/stage/timeline.dart`, Teil von `graph_editor.dart`): Abspielen/Anhalten
    (Knopf und Leertaste wie in Blender), an den Anfang, laufende Zeit, Schleifenlänge als Zahlenfeld (steht im
    Graph-Dokument, also mit Rückgängig), „+ Kurve“. Breit aufgeklappt (ein gutes Drittel der Höhe, höchstens
    260 px), am Handy eingeklappt; Pfeil klappt um. Lineal: Klick oder Ziehen springt (`/tl/seek`).
  - **Spuren** wie im Browser-Pult: Kurven-Knoten mit Ziel und Wertebereich des verbundenen Reglers (sonst
    „Anzeige von/bis“), Knoten mit Periode (Pfad, Kreisen, Schwingung, Zufall …) als Balken; waagerecht ziehen
    ändert die Dauer. Kopf der Spur wählt den Knoten im Graphen.
  - **Kurvenpunkte** (Rauten wie die Schlüsselbilder in Blender): Doppelklick setzt einen weichen Punkt, ziehen
    verschiebt Zeit und Wert (gegriffen wird, wo der Finger aufsetzt), Klick wählt; T wechselt den Übergang
    (weich → gerade → Stufe), X/Entf löscht den gewählten Punkt (vor dem Knoten), Esc hebt die Wahl auf;
    Rechtsklick oder langes Drücken: Menü mit Übergang und Löschen. Alles über das Rückgängig des Graphen.
  - `StageLink`: `/state/tl` (Stelle, Länge, läuft) mit Weiterrechnen zwischen den Meldungen (`tlNow`),
    `tlPlay`, `tlSeek`. `curveEval` in Dart rechnet wie `curve_eval` im Kern (eigener Test).
  - Geprüft: `flutter analyze` sauber, `flutter test` 30 grün (neu: Kurve rechnet wie der Kern; Spuren/Abspielen/
    Springen/Länge/Periode; Punkte setzen/ziehen/Übergang/löschen/Menü/Rückgängig). Zwei ältere Tests klickten
    in den Bereich, den jetzt die Timeline belegt (einer klappt sie ein, einer wischt höher). Linux-App im
    unsichtbaren Bildschirm am Testserver (eigene Ports, stumm): Spuren für Kurve (Pegel), Schwingung (Höhen)
    und Kreisen, Abspielkopf läuft, Doppelklick setzt Punkt, Ziehen und T wirken, Leertaste hält an; die
    Sicherung des Servers enthält die geänderten Punkte.
  - Nicht geprüft: Touch am Handy (langes Drücken, Ziehen), mehrere Bedienplätze gleichzeitig, Hören.
  - Offen (nach Blender): mehrere Kurven übereinander in einer Spur, Marker, Zoom/Ausschnitt der Zeitachse,
    mehrere Punkte wählen (Rahmen) und gemeinsam verschieben, Griffe für Bézier-Übergänge.
  - **Als Nächstes**: Gruppen-Fader/Stumm im Mischer oder Szene/Raumhall; Timeline-Ausbau nach Bedarf.
- 2026-11-18: **4e-11 Gruppen-Fader und Stumm im Mischer** (Nutzer: „ja weiter mit 1“):
  - **Gruppe** = Knoten „Filter / Pegel“ (wie in 4e-6 festgelegt). Der Mischer der App zeigt zwischen Master und
    Klängen je solchem Knoten einen Streifen „Gruppe <id>“ mit den Klängen, die hineingehen.
  - **Fader**: Ist der Pegel des Knotens unverbunden, stellt der Fader genau diesen Pegel (dasselbe Feld wie im
    Graphen). Ist er verbunden, stellt der Fader `p.trim` (dB, kommt dazu – gleiche Regel wie „Fader als Trim“ bei
    Klängen). **M** setzt `p.mute` (−90 dB, Untergrenze von `agFilter`). Alles im Graph-Dokument, also in Szene und
    Sicherung; gerechnet in `graph.rs` (`group_gain`), der Kern schickt wie bisher `/n_set gain` an die Gruppe.
  - Graph-Editor: Kopf des Knotens zeigt „stumm“ bzw. „Trim … dB“.
  - Geprüft: `cargo test` grün (neu `gruppen_fader_trim_und_stumm`: Pegel+Trim, verbunden+Trim, Stumm, Trim negativ),
    `flutter analyze` sauber, `flutter test` 30 grün (Gruppen-Test erweitert: Streifen, Mitglieder, M, Fader).
  - Nicht geprüft: am echten scsynth, Hören, Touch. Mischer-Änderungen laufen nicht über das Rückgängig des
    Graph-Editors. Browser-Pult hat keine Gruppen-Streifen. Gruppen haben keinen eigenen Namen (nur Kennung).
  - **Nachgezogen** (Nutzer: „erst das, was noch fehlt“):
    - **Namen**: `p.name` am Knoten; im Mischer Stift-Knopf (App) bzw. Doppelklick (Pult), im Graphen ersetzt der Name
      den Titel „Filter / Pegel“. Leer → wieder „Gruppe <id>“.
    - **Rückgängig gemeinsam**: Die Stapel liegen jetzt in `StageLink` (`graphUndo`/`graphRedo`, `snapGraph`); der
      Mischer merkt den Stand vor Ziehen, Stumm und Umbenennen → Strg+Z im Graph-Editor nimmt auch das zurück.
    - **Browser-Pult** (`ui/js/side.js`): Gruppen-Streifen oben in „Objekte“ mit Fader (Pegel bzw. Trim), M, Doppelklick
      zum Benennen. Das Pult hat für den Graphen weiterhin kein Rückgängig.
    - Geprüft: App-Test erweitert (Umbenennen, Titel im Graphen, Strg+Z nimmt den Namen zurück), `flutter test` 30
      grün. Pult am Testserver (eigene Ports, JACK-Dummy, stumm) mit Playwright: Streifen „Gruppe f1 / a, b“, M,
      Umbenennen „Chor“, Fader −12 landen in `p`; keine Fehler auf der Seite.
  - **Rückgängig im Browser-Pult** (Nutzer: „dann erstmal das Rückgängig“; `ui/js/graphdoc.js`): zentral in
    `commit()` statt an den 38 Änderungsstellen. Der erste commit eines Schritts legt den Stand nach dem letzten
    Schritt auf den Stapel; was dicht folgt, gehört dazu, bis 500 ms Ruhe sind und nicht gezogen wird (`setBusy`).
    Stände anderer Bedienplätze werden übernommen, ohne eigener Schritt zu sein (sie schließen einen offenen ab).
    Strg+Z, Strg+Umschalt+Z / Strg+Y (nicht in Textfeldern), 60 Schritte. Gilt für Graph-Editor, Karte, Timeline,
    Inspektor und Gruppen-Streifen. Der Graph-Editor des Pults zeigt jetzt auch den Gruppennamen als Titel.
  - Geprüft am Testserver (JACK-Dummy, eigene Ports) mit Playwright: Fader-Zug = ein Schritt, M = ein Schritt, dann
    Anlegen zurück, Wiederholen; zweite Seite sieht den zurückgenommenen Stand vom Server. Knoten über 1,2 s
    langsam gezogen = ein Schritt, Strg+Z/Strg+Y. Keine Fehler auf der Seite.
  - Nicht geprüft: Rückgängig über Bedienplätze hinweg (jeder Platz hat seinen eigenen Verlauf; nimmt einer zurück,
    überschreibt er auch fremde Änderungen, die danach kamen).
  - **Als Nächstes**: Szene/Raumhall oder Timeline-Ausbau; M-Taste am Knoten im Graph-Editor (Blender) nach Bedarf.
- 2026-11-18: **4e-12 Szene und Raumhall in der App** (Nutzer: „Szene/Raumhall“):
  - **Szenen-Inspektor** (`app/lib/stage/scene_panel.dart`) wie `buildScene` und Szenen-Menü im Browser-Pult: breit
    rechts, wenn nichts gewählt ist; am Handy über den neuen Knopf auf der Karte (Regler-Symbol, Schließen oben).
    Szene laden (Chips, Überblendzeit 0–10 s), aktuellen Stand speichern (Name wie `clean` im Pult bereinigt,
    vorhandener Name fragt nach), Raum-Presets (`/setup/rooms`, neu in `StageLink.rooms`), fünf Hall-Regler
    (im Graphen verbundene zeigen „Graph“ und sind gesperrt), als Raum speichern, Hall-Plugins, „Kurz erklärt“.
  - **`FxSection`** (Effektkette eines Halters: hinzufügen mit Suche `PluginPicker`, Ein/Aus, Fenster, entfernen,
    Anteil und Regler aufklappbar) – allgemein für `room`, `obj:<id>`, `ag:<id>`; im Objekt-Inspektor noch nicht
    eingebaut. Ohne ◆ (Kurve in der Timeline) und ohne „in der Kette nach vorn“.
  - `ParamSlider`: Namensspalte 84 statt 62 px („Dämpfung“, „Early Level“ brachen um).
  - Geprüft: `flutter analyze` sauber, `flutter test` 32 grün (neu: Szene/Raum/Plugins breit, Knopf am Handy).
    Live-Test `Szene und Raumhall am stageserver` gegen Testserver (eigene Wurzel mit kopiertem `scenes/`, eigener
    Datenordner, JACK-Dummy): Preset, Nachhall 3,3 s, Raum speichern, Szene speichern/laden bringt den Hall
    zurück, Dragonfly als Hall-Plugin laden, aus, Anteil, entfernen. Linux-App im unsichtbaren Bildschirm:
    Inspektor, Plugin-Suche, Dragonfly mit 18 Reglern, Entfernen.
  - Nicht geprüft: Hören, Touch am Handy, Plugin-Fenster öffnen aus der App.
  - **Als Nächstes**: Effekte im Objekt-Inspektor (mit `FxSection`), Timeline-Ausbau oder M-Taste am Knoten.
- 2026-11-18: **4e-13 Effekte im Objekt-Inspektor** (Nutzer: „ja Objekt inspektor“):
  - `ObjInspector` hat unten „Effekte (VST3)“ (`FxSection` aus 4e-12, nicht bei Mikroports – wie im Pult).
  - `FxSection` ergänzt: „In der Kette nach vorn“ (`up`, nicht beim Raum und nicht am ersten Glied) und ◆ je
    Plugin-Regler wie `toggleCurve` im Pult: legt einen Kurven-Knoten (ein Punkt mit dem aktuellen Wert, 0…1) an und
    verbindet ihn mit `fx.<fid>.<nr>` am Objekt bzw. Knoten; nochmal ◆ löst ihn (die Kurve fliegt mit raus). Über
    `snapGraph` im gemeinsamen Rückgängig; verbundener Regler ist gesperrt. Beim Raum kein ◆ (wie im Pult).
  - Geprüft: `flutter test` 33 grün (neu: Kette, nach vorn, Ein, ◆ an/aus, Sperre, Rückgängig, hinzufügen). Live
    (Testserver, JACK-Dummy): Dragonfly am Objekt „dampfer“, Kurve auf Regler 1, Timeline läuft → der Plugin-Regler
    folgt (0,60…0,67 im fallenden Abschnitt), Kurve lösen, Plugin entfernen.
  - Nicht geprüft: Hören, Touch. Im Test gefunden und behoben: Bei Verbindungen von Knoten, die es nicht gibt, vergab
    `addNode` deren Kennung neu (die neue Kurve hing dann an der fremden Verbindung); `_newId` meidet jetzt auch
    Kennungen aus Verbindungen (eigener Test).
  - **Als Nächstes**: Timeline-Ausbau oder M-Taste am Knoten.
- 2026-11-18: **4e-14 Timeline-Ausbau: Zoom und Rahmenauswahl** (Nutzer: „ja weiter“ → Timeline):
  - **Zoom/Ausschnitt** (`tlA`/`tlB` am Graph-Editor, `tlView`, `tlZoom`): Strg+Mausrad über den Spuren bzw. Mausrad über
    dem Lineal zoomt um die Maus, Umschalt+Mausrad schiebt; zwei Finger auf dem Lineal zoomen und schieben (ein Finger
    springt wie bisher). Pos1 wirkt auf den Bereich unter der Maus (über der Timeline: ganze Schleife), Knopf „Ganze
    Schleife zeigen“ erscheint, sobald gezoomt ist. Lineal-Schritte ab 0,1 s; Punkte, Perioden und Abspielkopf außerhalb
    des Ausschnitts werden nicht gezeichnet.
  - **Mehrfachauswahl** (`tlSel`, Punkt-Listen selbst; `tlKey` bleibt der aktive): Ziehen auf freier Fläche einer
    Kurven-Spur zieht einen Rahmen über alle Spuren (Umschalt: dazu), Umschalt+Klick nimmt einen Punkt dazu/heraus,
    Ziehen an einem gewählten Punkt verschiebt alle gewählten um dieselbe Zeit und dieselben Bildpunkte in der Höhe
    (auch über Spuren mit verschiedenen Bereichen). T setzt den Übergang aller gewählten nach dem aktiven, X löscht alle
    (je Kurve bleibt einer), Esc hebt auf. Hinweis in der Leiste nennt die Zahl; Hilfe im Graph-Inspektor ergänzt.
  - Nebenbei behoben: „+ Kurve“ legte den neuen Knoten genau auf einen vorhandenen; jetzt rückt er nach unten, bis sein
    Kasten frei ist (im Test geprüft).
  - Geprüft: `flutter analyze` sauber, `flutter test` 36 grün (neu: Zoom/Ausschnitt, Rahmen/Umschalt/gemeinsam
    ziehen/T/X/Esc/Rückgängig). Linux-App am Testserver: Strg+Mausrad, Rahmen, Umschalt-Rahmen, zwei Punkte aus zwei
    Spuren gemeinsam gezogen, neue Kurve frei platziert.
  - Nicht geprüft: Touch am Handy (zwei Finger, Rahmen mit dem Finger), viele Spuren mit Bildlauf während des Rahmens.
  - Offen (Timeline): mehrere Kurven übereinander in einer Spur, Marker, Bézier-Griffe.
- 2026-11-21: **4f Paketieren** (Abschluss Schritt 4: echter Probelauf vor weiteren Timeline-Extras):
  - `tools/package_linux.sh [--samples] [--no-app]` → `dist/stagesync-<ver>-linux-<arch>.tar.gz`: `bin/stageserver`,
    `app/` (Flutter), `engine/defs/{out,build.scd}`, `config/`, `scenes/kern/`, `shows/`, `ui/`, `samples/` (ohne
    `--samples` nur `index.json`, ~12 MB statt ~450 MB), `start-show.sh` (Daten in `~/.local/share/stagesync`,
    Neustart mit `--restore`), `check-deps.sh`. scsynth, VSTPlugin und pw-jack bleiben Systempakete.
  - Server: `SC80_SCSYNTH` bzw. mitgeliefertes `scsynth/scsynth[.exe]` neben dem Programm, sonst PATH; Standard-Audio
    `pw` nur unter Linux (Commit 83d839d).
  - Synthdefs brauchen nur Kern-UGens + VSTPlugin (geprüft: scsynth nur mit Kern-Plugins lädt alles außer den
    VST-Defs) → unter Windows reichen `scsynth.exe` + `plugins/*.scx` aus dem offiziellen Zip (SC 3.14.1).
  - `release.yml` neu: Job `defs` baut die Synthdefs mit sclang (+ VSTPlugin) als Artefakt; Linux = Paketskript;
    Windows = NSIS-Benutzerinstallation nach `%LOCALAPPDATA%\StageSync\app` mit App, `bin\stageserver.exe`,
    `scsynth\`, `start-show.cmd`; macOS nur App; Go-DLL und Go-Server-Job entfernt (AppImage/deb/rpm/arm64 vorerst weg).
  - Geprüft: Paket entpackt in leerem Ordner, stumm auf eigenen Ports: Pult 200, Hafen geladen, keine fehlenden
    Klänge, Mitschnitt 15 Kanäle −34 dBFS RMS; Attrappe für mitgeliefertes scsynth wird genommen; Synthdefs aus
    sauberem Checkout headless gebaut; `cargo check` für x86_64-pc-windows-msvc grün.
  - Nicht geprüft: Workflow auf GitHub (Zweig nicht gepusht), Windows-Installer und scsynth unter Windows
    (PortAudio, 24 Ausgänge am Standardgerät?), VSTPlugin unter Windows fehlt im Installer.
  - **Als Nächstes** (braucht den Nutzer): Höreindruck über die echte PA aus dem Paket; App am Handy (Touch-Timeline,
    zwei Finger/Rahmen); Workflow per Zweig/Tag auf GitHub laufen lassen.
- 2026-11-21: **4e-15 Timeline fertig: Bézier-Griffe, Marker, mehrere Kurven in einer Spur** (Nutzer: „Mach erst
  einmal die Timeline fertig“, vor dem PA-Probelauf):
  - **Bézier** (Übergang `bez`, T-Folge weich → gerade → Stufe → Bézier): Punkt `[t, v, "bez", [dt,dv] aus, [dt,dv] ein]`,
    Griffe relativ zum Punkt; ohne Griff ein Drittel des Abschnitts, flach. `bez_eval` im Kern (Griffzeiten in den
    Abschnitt geklemmt, u per 40 Halbierungen), gleich in App (`bezEval`) und Browser-Pult (`graphdoc.js`); gemeinsame
    Sollwerte (unabhängig mit scipy nachgerechnet: 1.094973 / 1.4375 / 1.291405, über die Schleifengrenze 0.144194).
    App: am gewählten Punkt Griff „aus“ (wenn er Bézier ist) und „ein“ (wenn der Punkt davor Bézier ist), ziehen hält
    den Gegengriff auf einer Linie (Alt: einzeln), Griffwerte dürfen über den Bereich hinaus; Bézier-Punkte rund;
    Menü „Griffe zurücksetzen“.
  - **Marker** (`ui.markers` im Graph-Dokument, `[[Zeit, Name]]`, mit Rückgängig): Knopf in der Leiste oder M über der
    Timeline setzt einen an der Abspielstelle (M1, M2 …); am Lineal Dreieck + Name, gestrichelte Linie über die Spuren;
    Klick springt genau hin, ziehen verschiebt, Rechtsklick/langes Drücken: umbenennen, löschen.
  - **Gemeinsame Spur**: Kurven auf denselben Ziel-Knoten liegen übereinander (`TlRow`), je Kurve eine Farbe und ihr
    Name im Kopf (antippen wählt sie); die gewählte liegt oben und bekommt Doppelklick-Punkte, Treffer nimmt den
    nächsten Punkt aller Kurven. Pfeil im Kopf zeigt sie einzeln (`tlSplit`, nicht gespeichert).
  - Nebenbei behoben (im neuen Code, vor dem Commit): senkrechtes Ziehen an Punkt/Griff ließ die Spurenliste blättern
    (Liste jetzt gesperrt, solange gegriffen); Marker griff erst nach der Ziehschwelle (Aufsetzstelle per Listener);
    Namensdialog verwarf seinen Controller während des Ausblendens; neue Punkte als `List<Object>` vertrugen keinen
    Griff (jetzt `List<dynamic>`).
  - Geprüft: `cargo test --workspace` grün (neu `bez_tests`), Browser-Rechnung mit node gegen dieselben Zahlen,
    `flutter analyze` sauber, `flutter test` 40 grün (neu: Bézier-Zahlen, Griffe ziehen/ausgerichtet/zurücksetzen,
    gemeinsame Spur/einzeln, Marker setzen/M/ziehen/anspringen/umbenennen/löschen/rückgängig). Linux-App (Xvfb,
    `GDK_BACKEND=x11` nötig, sonst geht das Fenster auf den Wayland-Bildschirm) am stummen Testserver: drei Kurven
    auf „dampfer“ in einer Spur, Griff gezogen → Sicherung des Servers enthält `[9.158, 50.889]`, Marker per M und
    Ziehen, nach Neustart alles wieder da, einzeln/zusammen.
  - Nicht geprüft: Touch am Handy (Griffe mit dem Finger, langes Drücken auf Marker), Hören der Bézier-Übergänge.
  - **Als Nächstes**: der Probelauf aus 4f (PA-Hörtest aus dem Paket, Handy-Touch, Workflow auf GitHub).
- 2026-11-21: **Start unter Linux nachgebessert** (Nutzer-Test am Arbeitsplatz):
  - `stageserver` hatte keine Hilfe und überging unbekannte Optionen still (`--port` wirkte nicht, Ports nur über
    Umgebung). Jetzt `parse_args`: `--help`/`-h`, `--version`, `--port`, `--ws-port`, `--host`, `--pin` (Umgebung
    bleibt Vorgabe, Option geht vor), `--opt=wert`; unbekannte Option, fehlender Wert, ungültiger Port oder
    unbekannte Audio-Art → Meldung und Ende mit 2. Test `cli_tests`.
  - `start-show.sh` gab bei `--dummy` `--audio off` weiter (gab es nie; scsynth lief dann direkt) – jetzt JACK mit
    Dummy-Treiber wie im alten `start.sh`; weitere Angaben gehen an den Server; Ende mit 2 startet nicht neu.
  - App mit NVIDIA-Treiber (RTX 2060 SUPER, 595.99): Bild verschoben nach unten links, auch mit `GDK_BACKEND=x11`
    und ohne Impeller; über Mesa (`__GLX_VENDOR_LIBRARY_NAME=mesa`, `__EGL_VENDOR_LIBRARY_FILENAMES=…50_mesa.json`)
    richtig (vom Nutzer bestätigt). `tools/start_app.sh` (im Paket `start-app.sh`) nimmt Mesa, wenn
    `/proc/driver/nvidia/version` da ist; `STAGESYNC_GL=mesa|system` erzwingt.
  - Geprüft: Paket (`--no-app`) in leerem Ordner: `--prot` endet sofort mit 2; `--port 18090 --ws-port 18795 --scene
    hafen` → `/cfg` meldet die Ports; Auswahl Mesa/System im App-Starter trocken geprüft.
  - Offen: Ursache bei NVIDIA (Flutter-Engine/GTK) eingrenzen, damit die App auch mit Hardware-Grafik läuft.
- 2026-12-24: **Showfest** (Nutzer: Oberfläche und Bedienung „bei weitem noch nicht produktionstauglich“):
  - **Server**: öffnet nach dem Start die letzte Show, nach einem Absturz mit Zeiger, Sperre und laufenden Klängen
    (`state/session.json`); Doppel-GO-Schutz (`goLock`, 0,3 s); GO mit erwartetem Cue und Serverzeit, zu spät (> 2,5 s)
    oder am falschen Cue wird verworfen; `/show/pause [id]`; Show-Modus `/show/lock`; `/show/check` (Prüfung der
    Cue-Liste); Protokoll `logs/<Tag>.log`; frühere Stände `shows/.verlauf/`; Schleifen in Cue-Ketten brechen ab.
  - **Fehler behoben**: Ein Szenen-Cue schaltete laufende Audio-Cues stumm ab (die Liste zeigte sie weiter als laufend);
    beim Show-Wechsel meldete der Server seinen eigenen OSC-Port als belegt; kam die
    Ton-Engine nicht mehr hoch (JACK weg), reagierte er minutenlang nicht auf „Beenden“.
  - **App**: neue Oberfläche (Aufbau in `app/AGENTS.md`), Show-Ansicht, GO in jeder Ansicht, Kanalzüge, Prüfung und
    Protokoll, Klangwahl mit Suche, erkennt tote Verbindungen, verbindet sich nach Neustart selbst.
  - **Rechenzeit**: Bei NVIDIA-Treiber zeichnet die App jetzt mit Skia auf dem Prozessor statt Impeller über Mesa
    (`FLUTTER_LINUX_RENDERER=software`, Impeller aus): 1600×900 mit laufendem Cue 220–350 % → 26–57 %, Leerlauf 18 %.
    Zurück mit `STAGESYNC_GL=mesa`.
  - Geprüft: `cargo test`, `flutter analyze`, `flutter test`, Live-Tests am stummen Testserver (JACK-Dummy), `kill -9`
    während laufender Klänge, Ausfall der Ton-Engine, Bildschirmfotos breit/Tablet/Handy (Xvfb), Android-Debug-Bau, Backup-Server
    daneben (führt Zeiger, Pause, Sperre mit; übernimmt nach `kill -9` des Hauptservers).
  - Nicht geprüft: Hören (Pause, Fortsetzen nach Absturz), echtes Fenster unter Wayland/NVIDIA mit Skia, echtes Handy,
    grandMA3 und MIDI-Geräte, Backup auf eigenem Rechner, Windows/macOS.
  - Offen: Solange die Ton-Engine neu startet, steht auch die Cue-Liste (MA3, MIDI) still. Das VST-Modul hängt am
    Bildschirm: Stirbt die Desktop-Sitzung, fällt die Engine aus (kommt dann von selbst wieder).
- 2026-12-27: **Versionen und Updates** (Bedienung, Ordner, Veröffentlichen: `UPDATES.md`):
  - Neuer Starter `stagectl` (`update/`): Versionen liegen nebeneinander, Updates sind unterschrieben (minisign), der
    Rückweg geht mit einem Klick und von selbst, wenn die neue Version nicht startet. Gesperrt im Show-Modus.
  - Beim installierten Paket liegen Layout, Szenen und eigene Klänge jetzt unter `<Daten>/ort` statt im Programmordner
    (`server/src/venue.rs`); vorher hätte ein Update sie überschrieben. Aus dem Repo gestartet bleibt alles wie bisher.
  - Version kommt überall aus dem Tag. Pakete enthalten keine Show mehr, eine neue Installation beginnt leer.
  - Fehler behoben: Ein Bildrechner, der zum Backup gewechselt war, kam nie zum Show-Rechner zurück (`video/src/link.rs`).
  - Geprüft: Show-Rechner, Backup und Bildrechner auf einem Rechner (stumm): Update, kaputte Version, gefälschte Liste,
    Rückweg; App-Seite im echten Paket durchgeklickt. Windows 11 in einer VM: Installer, Server mit scsynth, Update bei
    laufendem Server, Rückweg, App-Start, Deinstallation (Daten bleiben).
  - Die App heißt überall StageSync statt „theatre_companion_app“ (Dart-Paket, Programme, Linux-Kennung `de.stagesync.app`);
    `tools/start_app.sh` übernimmt alte Einstellungen einmal.
  - Nicht geprüft: echte getrennte Rechner, echtes Handy, macOS.
