#!/usr/bin/env bash
# Gleicht alles, was der Backup-Rechner zum Mitspielen braucht, vom Hauptrechner dorthin ab:
# Klangbibliothek, Szenen, Abläufe, Shows, Lautsprecher-Layout, Hall-Presets.
#   tools/sync_backup.sh benutzer@backup-rechner [Zielordner, Vorgabe: derselbe Pfad wie hier]
# Läuft dort das Paket, ist der Zielordner der Spielort: .local/share/stagesync/ort
# Die Cue-Liste selbst wandert im Betrieb von allein mit; Klänge und Szenen nicht – nach jedem Import neu abgleichen.
set -e
cd "$(dirname "$0")/.."
[ -n "$1" ] || { echo "Aufruf: tools/sync_backup.sh benutzer@backup-rechner [Zielordner]"; exit 1; }
DEST="${2:-$PWD}"
rsync -av --delete samples/lib/ "$1:$DEST/samples/lib/"
for d in scenes seq shows; do [ -d "$d" ] && rsync -av "$d/" "$1:$DEST/$d/"; done
for f in config/layout.json config/rooms.json; do [ -f "$f" ] && rsync -av "$f" "$1:$DEST/config/"; done
echo "Abgleich fertig. Auf dem Backup-Rechner die Engine neu starten, falls Klänge dazugekommen sind."
