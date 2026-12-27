#!/bin/sh
# Startet den Show-Server und hält ihn am Laufen.
#   ./start-show.sh            über PipeWire
#   ./start-show.sh --jack     an laufenden JACK-Server (z. B. WING)
#   ./start-show.sh --dummy    ohne Ton (Test): JACK mit Dummy-Treiber
# Weitere Angaben gehen an den Server, z. B. ./start-show.sh --port 9000 --scene hafen
# Netz freigeben: ./start-show.sh --host 0.0.0.0 --pin 1234  (oder PULT_HOST/PULT_PIN)
# Backup-Rechner: SHOW_ROLE=backup SHOW_PRIMARY=<IP> PULT_HOST=0.0.0.0 PULT_PIN=1234 ./start-show.sh
exec "$(dirname "$0")/stagectl" show "$@"
