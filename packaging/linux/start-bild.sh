#!/bin/sh
# Bildausgabe auf einem weiteren Rechner (am Showrechner selbst startet der Server sie: App → Bildausgabe).
#   ./start-bild.sh                                    Server im Netz suchen
#   ./start-bild.sh --server 192.168.1.10 --pin 1234   (alle Angaben: stagevideo --help)
command -v ffmpeg >/dev/null || { echo "FEHLT: ffmpeg  →  sudo apt install ffmpeg"; exit 1; }
exec "$(dirname "$0")/stagectl" bild "$@"
