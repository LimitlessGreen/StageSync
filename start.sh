#!/usr/bin/env bash
# Startet Live-Betrieb: Engine + Pult-Brücke.  Pult: http://localhost:8080   ·  Beenden: Strg+C
#   ./start.sh           über PipeWire (Arbeitsplatz); Geräte wählt man im Pult unter „Einrichten → Geräte“
#   ./start.sh --dummy   ohne Ton (Tests): JACK mit Dummy-Treiber
#   ./start.sh --jack    an einen laufenden JACK-Server (Show, z. B. WING:
#                        jackd -R -d alsa -d hw:WING -r 48000 -p 64 -n 2) – Verkabelung dann mit qjackctl/jack_connect
# Pult im Netz freigeben:  PULT_HOST=0.0.0.0 PULT_PIN=1234 ./start.sh   (ohne PULT_HOST nur von diesem Rechner aus)
# Die Engine wird überwacht: endet sie (Absturz oder „Neustart“ im Pult), startet sie neu und stellt den
# letzten Zustand aus state/autosave.json wieder her.
# Backup-Rechner (zweiter Rechner, läuft synchron mit und übernimmt bei Ausfall):
#   PULT_HOST=0.0.0.0 PULT_PIN=1234 ./start.sh --backup <IP des Hauptrechners> [--jack|--dummy]
#   Der Hauptrechner muss dafür ebenfalls mit PULT_HOST=0.0.0.0 und derselben PIN laufen.
#   Klänge, Szenen und Layout vorher abgleichen: tools/sync_backup.sh <IP des Backup-Rechners>
cd "$(dirname "$0")"
if [ "$1" = "--backup" ]; then
  [ -n "$2" ] || { echo "Aufruf: ./start.sh --backup <IP des Hauptrechners> [--jack|--dummy]"; exit 1; }
  export SHOW_ROLE=backup SHOW_PRIMARY="$2"; shift 2
fi
MODE="${1:-pipewire}"
trap 'kill $(jobs -p) 2>/dev/null; pkill -x sclang 2>/dev/null; pkill -x scsynth 2>/dev/null' EXIT
pkill -x sclang 2>/dev/null; pkill -x scsynth 2>/dev/null; sleep 0.3
export SC_JACK_DEFAULT_OUTPUTS="" SC_JACK_DEFAULT_INPUTS="" QT_QPA_PLATFORM=offscreen
# Verkabelung (Lautsprecher-Gerät, Vorhören, Eingänge) übernimmt die Brücke: Pult → Einrichten → Geräte (config/audio.json)
case "$MODE" in --dummy) export SC80_AUDIO=off;; --jack) export SC80_AUDIO=jack;; *) export SC80_AUDIO=pw;; esac

[ "$MODE" = "--dummy" ] && ! pgrep -x jackd >/dev/null && { jackd -d dummy -r 48000 -p 256 >/tmp/sc80_jack.log 2>&1 & sleep 1.5; }

( export SC80_RESTORE=0
  while true; do
    if [ "$MODE" = "--dummy" ] || [ "$MODE" = "--jack" ]; then
      sclang engine/live.scd </dev/null 2>&1 | grep --line-buffered -v "Bad file descriptor" | sed -u 's/^/[engine] /'
    else
      PIPEWIRE_LATENCY="256/48000" pw-jack sclang engine/live.scd </dev/null 2>&1 \
        | grep --line-buffered -v "Bad file descriptor" | sed -u 's/^/[engine] /'
    fi
    echo "[start] Engine beendet – Neustart mit letztem Zustand"
    pkill -x scsynth 2>/dev/null; sleep 1
    export SC80_RESTORE=1
  done ) &
.venv/bin/python -u tools/bridge.py &
wait
