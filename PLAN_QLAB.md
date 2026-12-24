# StageSync als vollwertiger QLab-Ersatz

Stand: 2026-12-24. Ziel des Nutzers: StageSync soll QLab vollständig ersetzen – nicht nur für die Soundscapes, sondern
für jede Show mit Ton, Bild, Licht und Steuerung – und dabei besser und moderner sein.
Vergleichsgrundlage: QLab-Handbuch 5.6.6 (qlab.app/docs/v5, gelesen 2026-12-24). Fusionsplan und Vorgeschichte:
`PLAN_FUSION.md`.

## Was StageSync heute schon besser kann

Läuft unter Linux/Windows statt nur macOS · Bedienung vom Handy · Raumklang mit Bewegung, Hall und Steuergraph ·
Backup-Rechner im Mitlauf · Wiederanlauf nach Absturz mit Zeiger · Doppel-GO-Schutz über mehrere Bedienplätze ·
laufende Prüfung der Cue-Liste · frühere Stände · VST3 statt nur AudioUnits.

## Lücken und Reihenfolge

| Schritt | Inhalt | Stand |
|---|---|---|
| **Q1 Cue-Maschine** | Gruppen: Playlist, Zufall, „nur erster“, verschachtelt · Nachlauf · zweites Auslösen · andere ausblenden · Ducking · Cues Pause, Laden (auf Zeit), Zurücksetzen, Devamp, Ziel, Scharf/Unscharf · Tasten- und Uhrzeit-Auslöser · mehrere Listen und Carts · Sammeländerung, Einfügen, Wiederholen | siehe „Stand“ |
| **Q2 Audio-Dateien** | Datei unverändert abspielen (nicht normalisiert) · Anfang/Ende, Schleifen, Abschnitte mit Wiederholzahl · Tempo mit/ohne Tonhöhe · Lautstärkekurve · Pegelmatrix auf Lautsprecher · Kurvenformen, relative Blenden · Wellenform, Lautheit | siehe „Stand“ |
| **Q3 Bedienung** | Inspektor mit Reitern, Wellenform-Editor, Listen und Carts, Mehrfachauswahl, Tastenauslöser, Eigenschaften einfügen | siehe „Stand“ |
| **Q4 Video** | eigener Ausgabe-Prozess `stagevideo`: Video, Bild, Text, Kamera; Ebenen, Deckkraft, Lage, Überblenden, Bühnen auf mehrere Beamer, Masken, Verzerren, Soft-Edge, NDI | offen |
| **Q5 Licht** | Art-Net/sACN: Patch, Geräte-Definitionen, Gruppen, Licht-Cues mit Blenden, Dashboard, Parken | offen |
| **Q6 Rest** | MIDI-Datei, Timecode senden (MTC/LTC) und LTC lesen, Skript-Cue, Netzwerk-Blenden und Gerätevorlagen, Probehören auf anderem Ausgang, Rechte je Bedienplatz, Show als ein Paket, QLab-Import | offen |

Reihenfolge-Begründung: Q1–Q3 decken das ab, wofür QLab im Theater am häufigsten läuft (Ton). Video und Licht sind eigene
Prozesse und hängen an derselben Cue-Maschine – die muss vorher stehen.

## Besser als QLab (bewusst anders)

- Scharf/Unscharf und Zielwechsel durch Cues gelten nur für den Lauf, nie in der Show-Datei.
- Nach einem Absturz laufen Audio-Dateien an der Stelle weiter, an der sie ohne Absturz wären.
- Tonhöhe halten wird vorab gerechnet statt live: bessere Qualität, keine Last in der Vorstellung.
- Lautheit (LUFS) jeder Datei wird gemessen; Pegel lassen sich danach angleichen.

## Regeln für den Umbau

- Der Kern (`core/`) bleibt ohne Uhr, Netz und Dateien. Neue Cue-Felder heißen „Zusatzfelder“ (`extras` in `show.rs`):
  Sie stehen nur in der Show-Datei, wenn sie vom Vorgabewert abweichen. Alte Shows bleiben Byte für Byte gültig.
- Der Vergleichstest mit dem alten Pult (`core/tests/show_golden.rs`) bleibt grün.

## Audio-Datei: so läuft sie

`src: "file:<Name>"`. Der Kern führt die Stelle in der Datei (`core/src/player.rs`): Abschnitte `[Anfang, Ende, Anzahl]`,
Schleifen, Kurve. Die Klangdefinition `cue_file` springt am Ende des Abschnitts selbst samplegenau zum vorgemerkten
nächsten; der Kern merkt nach jedem Sprung den übernächsten vor (`/cue/seg`) und gleicht seine Uhr mit der Rückmeldung
`/cueseg` ab (Rechneruhr und Soundkarte laufen auseinander).

## Stand

**Q1–Q3 fertig (2026-12-24, Zweig `qlab-ersatz`).** Nur mit stummem Testserver geprüft, noch nicht an einer echten PA.

- **Kern** (`core/src/show/`): alle Gruppenarten, Nachlauf, zweites Auslösen, andere ausblenden/absenken, neue Cue-Arten,
  Listen und Carts, Tasten- und Uhrzeit-Auslöser, Einfügen, Wiederholen, mehrere Änderungen als ein Schritt.
- **Dateien** (`server/src/media.rs`): hochladen oder nach `<data>/media/` kopieren; der Ordner gilt für alle Shows. Gleiche
  Namen überschreiben sich nicht, Gelöschtes und Ersetztes liegt in `media/.geloescht/`.
- **App**: Inspektor in Reitern (gilt auch für mehrere Cues zugleich), Wellenform mit Abschnitten und Kurve, Pegel je
  Lautsprecher, Lautheit angleichen, Listen und Carts, Dateien hineinziehen, Kopieren zwischen Shows, Eigenschaften
  einfügen, Springen und Titelwechsel bei laufenden Cues.
- **Browser-Pult**: kennt die neuen Cue-Arten; Wellenform, Carts und Auslöser bearbeitet man in der App.

Gemessen am stummen Testserver: Schleifen samplegenau (`core/tests/datei_klang.rs`) · Klang-Engine abgestürzt: Datei läuft
nach 1,8 s an der richtigen Stelle weiter · Hauptrechner hart beendet: Backup übernimmt nach 0,2 s, Abspielstelle auf 80 ms
gleich.

Grenzen: Dateien liegen ganz im Arbeitsspeicher (Stereo etwa 23 MB je Minute) · mehr als zwei Kanäle werden zu Stereo
gemischt · auf dem Server muss `ffmpeg` installiert sein.

Offen aus Q1–Q3: Probehören auf anderem Ausgang (steht unter Q6) · Test an echter PA, am Handy und mit dem Dateimanager
(Hineinziehen) durch den Nutzer.
