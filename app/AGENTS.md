# AGENTS.md – StageSync-App

Flutter-Bedienplatz (Linux, Windows, macOS, Android, iOS) für den Rust-Server `../server` (Kern in `../core`).
Der Server ist die einzige Stelle, die Show und Klang führt: Die App schickt Befehle und zeigt, was zurückkommt.
Gesamtplan und Stand: `../PLAN_FUSION.md`. Der alte Go-Server liegt nur noch in `../legacy/`.

## Verbindung

- HTTP (8080): `/cfg`, `/layout`, `/catalog`, `/midiports`, `/upload`. WebSocket (8765): JSON `{"addr", "args"}`,
  dasselbe Protokoll wie das Browser-Pult in `../ui/` – Änderungen müssen dort weiter funktionieren.
- `lib/stage/stage_link.dart` hält den letzten Stand (`StageLink`, `ChangeNotifier`, Provider `stageLinkProvider`).
  Bildschirme lesen nur und rufen `send`/`op`/`go`/`pause` auf.
- Der Server meldet sich 10-mal je Sekunde. 2,5 s Stille = Verbindung verloren. Gleiche Meldungen werden
  verworfen, Pegel laufen über `meterTick`: Mit NVIDIA-Treiber zeichnet die App auf dem Prozessor, den der Ton
  braucht. Also nichts dauernd neu zeichnen, was sich nicht sichtbar ändert.

## Aufbau (`lib/stage/`)

| Datei | Inhalt |
|---|---|
| `stage_shell.dart` | Rahmen: breit (ab 1000×560) Leiste links, Statuszeile, Transportleiste; sonst Leiste unten. Tasten |
| `transport.dart` | GO, Zeiger, Anhalten, Stopp, Alles aus, laufende Cues |
| `show_view.dart` | Show (breit), GO (Handy), Inspizienz |
| `cue_editor.dart`, `sound_picker.dart` | Cue-Liste bearbeiten, Inspektor, Klangwahl mit Hochladen |
| `mixer.dart`, `meters.dart` | Kanalzüge, Ausgangspegel |
| `stage_map.dart`, `scene_panel.dart`, `prop_cards.dart`, `motion.dart` | Bühne, Szene/Raum/Effekte, Big Ben/Lok, Bewegungen |
| `graph_editor.dart`, `timeline.dart` | Steuergraph und Timeline |
| `status_bar.dart`, `alerts.dart`, `stage_menu.dart`, `settings_screen.dart` | Kopfzeile, Show-Modus, Prüfung/Protokoll, Shows und frühere Stände, Einstellungen |

## Regeln für die Bedienung

- Farben haben feste Bedeutung (`ScColors`): Blau `next` = als Nächstes, Grün `active` = läuft/GO, Gelb `warn` =
  wartet/Warnung, Rot `error` = Fehler/Alles aus. Auswahl ist neutral (`selected`).
- GO ist überall erreichbar und wird nie verdeckt; Meldungen erscheinen oben. „Alles aus“ steht mit Abstand zum GO
  und fragt nach (Tastatur: zweimal Esc).
- Ein GO nennt den Cue, auf dem der Zeiger hier steht, und die Serverzeit: Der Server verwirft es, wenn es zu spät
  kommt oder der Zeiger woanders ist.
- Show-Modus (`locked`): Bearbeiten gesperrt (`canEdit`), Fahren, Regler und Szenenwechsel bleiben frei. Der Server
  prüft das selbst.
- Texte und Kommentare auf Deutsch, kurz und ohne Fachjargon.

## Bauen und prüfen

```bash
export PATH=$HOME/opt/flutter/bin:$PATH
flutter analyze --fatal-infos && flutter test
STAGE_TEST_HOST=localhost:18080 flutter test test/stage/stage_link_live_test.dart   # nur gegen einen Testserver, ändert Shows
flutter build linux --release && ../tools/start_app.sh
```

Tests bedienen die Ansichten über `Key`s mit `FakeLink` (`test/stage/stage_shell_test.dart`); die Verbindung prüft
`link_test.dart` gegen einen kleinen echten WebSocket-Server.
