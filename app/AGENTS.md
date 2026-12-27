# AGENTS.md – StageSync-App

Flutter-Bedienplatz (Linux, Windows, macOS, Android, iOS) für den Rust-Server `../server` (Kern in `../core`).
Der Server ist die einzige Stelle, die Show und Klang führt: Die App schickt Befehle und zeigt, was zurückkommt.
Gesamtplan und Stand: `../PLAN_FUSION.md`. Der alte Go-Server liegt nur noch in `../legacy/`.

## Verbindung

- HTTP (8080): `/cfg`, `/layout`, `/catalog`, `/midiports`, `/upload` (Klangbibliothek), `/media`, `/mediadel`,
  `/media/peaks`, `/media/thumb` (Dateien der Show), `/video/preview` (Kontrollbild eines Ausgangs). WebSocket (8765): JSON `{"addr", "args"}`,
  dasselbe Protokoll wie das Browser-Pult in `../ui/` – Änderungen müssen dort weiter funktionieren.
- `lib/stage/stage_link.dart` hält den letzten Stand (`StageLink`, `ChangeNotifier`, Provider `stageLinkProvider`).
  Bildschirme lesen nur und rufen `send`/`op`/`go`/`pause` auf.
- Bild: `/video/rig` (Aufbau), `/video/players` (Bildrechner), `/video/fonts` kommen vom Server; `/video/set` schickt den
  ganzen Aufbau zurück, `/video/test` schaltet das Testbild, `/show/pic` verstellt ein laufendes Bild, ohne die Show zu ändern.
- Der Server meldet sich 10-mal je Sekunde. 2,5 s Stille = Verbindung verloren. Gleiche Meldungen werden
  verworfen, Pegel laufen über `meterTick`: Mit NVIDIA-Treiber zeichnet die App auf dem Prozessor, den der Ton
  braucht. Also nichts dauernd neu zeichnen, was sich nicht sichtbar ändert.

## Aufbau (`lib/stage/`)

| Datei | Inhalt |
|---|---|
| `stage_shell.dart` | Rahmen: breit (ab 1000×560) Kopfzeile, Ansichten als Segmente, Transportleiste mit GO links unten; am Handy GO/Cues/Mischer/Bühne/Mehr und überall ein GO-Streifen. Tasten |
| `pills.dart` | Bausteine des Stils: Segmente, Karten, senkrechter Fader |
| `fields.dart` | Felder und Auswahl; Einrichtungsseiten aus `SetupPage` und `SetupCard` (breit zwei Spalten) |
| `transport.dart` | GO, Zeiger, Anhalten, Stopp, Alles aus, laufende Cues |
| `show_view.dart` | Show (breit), GO (Handy), Inspizienz |
| `cue_editor.dart`, `cue_inspector.dart` | Cue-Liste mit Zeitbalken ab GO (Mehrfachauswahl, Ziehen, Tasten), rechts Palette zum Anlegen; Inspektor links mit Kanalzug |
| `cue_text.dart` | Texte, Farben, Symbole und Zeitbalken der Cues |
| `cue_lists.dart` | Leiste der Listen, Cart (Knopftafel) |
| `wave_editor.dart` | Wellenform: Ausschnitt, Abschnitte, Lautstärkekurve |
| `cue_clip.dart` | Kopieren und Einfügen, Eigenschaften übertragen |
| `media.dart`, `media_screen.dart`, `sound_picker.dart` | Audio-Dateien: Hochladen, Wellenform holen, verwalten; Klangwahl |
| `video.dart` | Bild: Stand der Ausgabe (`VideoLink`), Lage und Größe auf der Leinwand, Quellen |
| `pic_editor.dart`, `pic_picker.dart` | Bild auf der Leinwand ziehen, Film oder Bild wählen |
| `video_screen.dart`, `warp_editor.dart` | Bildausgabe (Bildrechner, Leinwände, Ausgänge), Ausrichten (Ecken, Gitter, Masken, Überlappung) |
| `soundcheck.dart`, `soundcheck_screen.dart` | Soundcheck der Darsteller: einrichten, freigeben, Ergebnisse (`../SOUNDCHECK.md`) |
| `mixer.dart`, `meters.dart` | Kanalzüge, „Griffbereit“ (angeheftete Regler, je Show auf diesem Gerät), Ausgangspegel |
| `stage_map.dart`, `scene_panel.dart`, `prop_cards.dart`, `motion.dart` | Bühne, Szene/Raum/Effekte, Big Ben/Lok, Bewegungen |
| `graph_editor.dart`, `timeline.dart` | Steuergraph und Timeline |
| `update.dart`, `update_screen.dart`, `update_io.dart` (`update_stub.dart` im Browser) | Versionen aller Rechner, Updates suchen, installieren, zurück (`../UPDATES.md`) |
| `status_bar.dart`, `alerts.dart`, `stage_menu.dart`, `settings_screen.dart` | Kopfzeile, Show-Modus, Prüfung/Protokoll, Shows und frühere Stände, Einstellungen |

## Regeln für die Bedienung

- Farben haben feste Bedeutung (`ScColors`): Blau `next` = als Nächstes, Grün `active` = läuft/GO, Gelb `warn` =
  wartet/Warnung, Rot `error` = Fehler/Alles aus. Auswahl ist neutral (`selected`).
- Rahmen und Regler sind grau, Farbe gehört dem Inhalt (Cue-Arten in `cue_text.dart`). Schrift ist Geist; gezeichnete
  Texte (`TextPainter`) brauchen `ScText.font` ausdrücklich. Die Browserseiten in `../ui/` haben dieselben Farben in
  `stil.css`: Änderungen an beiden Stellen. Fahransichten sind fast schwarz (`stage`).
- Fader ändern sich nur beim Ziehen, ein Antippen verstellt nichts.
- GO ist überall erreichbar und wird nie verdeckt; Meldungen erscheinen oben. „Alles aus“ steht mit Abstand zum GO
  und braucht zwei Drücke (Tastatur: zweimal Esc), ohne Fenster dazwischen.
- Ein GO nennt den Cue, auf dem der Zeiger hier steht, und die Serverzeit: Der Server verwirft es, wenn es zu spät
  kommt oder der Zeiger woanders ist.
- Show-Modus (`locked`): Bearbeiten gesperrt (`canEdit`), Fahren, Regler und Szenenwechsel bleiben frei. Der Server
  prüft das selbst.
- Cues über `listCues`/`cuesOf` lesen, nicht über `cues`: Das sind alle Cues aller Listen. Ein offener Cart gilt nur
  für diesen Bedienplatz (`cart`), GO bleibt bei der Liste (`list`).
- Zusatzfelder fehlen im Cue, solange sie die Vorgabe haben (`extras` in `core/src/show/cue.rs`); beim Lesen Vorgabe angeben.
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
