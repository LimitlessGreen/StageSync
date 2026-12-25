#!/usr/bin/env bash
# Baut das Show-Paket für Linux: stageserver + Bedienplatz-App + alles, was der Server zur Laufzeit liest.
#
#   tools/package_linux.sh [--samples] [--no-app] [--out DIR]
#
#   --samples   Klangbibliothek (samples/lib, bigben, loco) mit einpacken (~500 MB); sonst nur index.json –
#               die Klänge kommen dann mit tools/sync_backup.sh oder von Hand nach <Paket>/samples.
#   --no-app    Flutter-App nicht bauen/einpacken (nur Server)
#   --out DIR   Zielordner (Standard: dist/)
#
# Ergebnis: dist/stagesync-<version>-linux-<arch>.tar.gz mit einem Ordner stagesync/:
#   bin/stageserver, bin/stagevideo, app/ (Flutter-Bundle), engine/defs/{out,build.scd}, engine/bigben_model.scd, config/,
#   scenes/kern/, shows/, ui/, samples/, tools/soundlib.py, start-show.sh, check-deps.sh, LIESMICH.txt
# Nicht im Paket (Systempakete): scsynth (supercollider-server), VSTPlugin-Erweiterung, pw-jack/pw-link.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT=$PWD
SAMPLES=0 APP=1 OUT=dist
while [ $# -gt 0 ]; do
  case "$1" in
    --samples) SAMPLES=1;; --no-app) APP=0;; --out) OUT=$2; shift;;
    *) echo "unbekannt: $1"; exit 1;;
  esac; shift
done
export PATH="$HOME/.cargo/bin:$HOME/opt/flutter/bin:$PATH"
VER=$(git describe --tags --always --dirty 2>/dev/null || echo dev)
ARCH=$(uname -m)
NAME=stagesync-$VER-linux-$ARCH
STAGE=$(mktemp -d)/stagesync
trap 'rm -rf "$(dirname "$STAGE")"' EXIT
mkdir -p "$STAGE"/{bin,engine/defs,scenes,samples/lib,tools}

echo "== stageserver und stagevideo (release)"
cargo build --release -p stageserver -p stagevideo
cp target/release/stageserver target/release/stagevideo "$STAGE/bin/"

[ -f engine/defs/out/defs.json ] || { echo "engine/defs/out fehlt – erst engine/defs/build.scd laufen lassen"; exit 1; }
cp -r engine/defs/out engine/defs/build.scd "$STAGE/engine/defs/"
[ -f engine/bigben_model.scd ] && cp engine/bigben_model.scd "$STAGE/engine/"
cp -r config shows ui "$STAGE/"
cp -r scenes/kern "$STAGE/scenes/"
cp samples/extra.json "$STAGE/samples/" 2>/dev/null || true
cp samples/lib/index.json "$STAGE/samples/lib/"
cp tools/soundlib.py "$STAGE/tools/"
if [ $SAMPLES = 1 ]; then
  echo "== Klangbibliothek"
  cp -r samples/lib samples/bigben samples/loco "$STAGE/samples/"
fi

if [ $APP = 1 ]; then
  echo "== Flutter-App (Linux, release)"
  (cd app && flutter build linux --release)
  cp -r app/build/linux/x64/release/bundle "$STAGE/app"
fi

cat > "$STAGE/start-show.sh" <<'EOF'
#!/usr/bin/env bash
# Startet den Show-Server aus diesem Ordner. Daten (Shows, Abläufe, Sicherung, Mitschnitte) liegen in
# $STAGESYNC_DATA (Standard: ~/.local/share/stagesync), damit ein neues Paket sie nicht überschreibt.
#   ./start-show.sh            über PipeWire
#   ./start-show.sh --jack     an laufenden JACK-Server (z. B. WING)
#   ./start-show.sh --dummy    ohne Ton (Test): JACK mit Dummy-Treiber
# Weitere Angaben gehen an den Server, z. B. ./start-show.sh --port 9000 --scene hafen  (alle: bin/stageserver --help)
# Netz freigeben: ./start-show.sh --host 0.0.0.0 --pin 1234  (oder PULT_HOST/PULT_PIN)
# Backup-Rechner: SHOW_ROLE=backup SHOW_PRIMARY=<IP> PULT_HOST=0.0.0.0 PULT_PIN=1234 ./start-show.sh
cd "$(dirname "$0")"
./check-deps.sh || exit 1
DATA=${STAGESYNC_DATA:-$HOME/.local/share/stagesync}
AUDIO=pw
case "${1:-}" in
  --jack) AUDIO=jack; shift;;
  --dummy) AUDIO=jack; shift
    pgrep -x jackd >/dev/null || { jackd -d dummy -r 48000 -p 256 >/tmp/stagesync_jack.log 2>&1 & sleep 1.5; };;
esac
./bin/stageserver --help >/dev/null  # Programm lauffähig?
RESTORE=""
while true; do
  ./bin/stageserver --root . --data "$DATA" --audio "$AUDIO" $RESTORE "$@"; rc=$?
  [ $rc = 0 ] && break
  # falsche Angaben (2) nicht endlos wiederholen
  [ $rc = 2 ] && exit 2
  echo "[start-show] Server beendet ($rc) – Neustart mit letztem Zustand"; sleep 1
  RESTORE=--restore
done
EOF
cat > "$STAGE/check-deps.sh" <<'EOF'
#!/usr/bin/env bash
# Prüft, ob die Systemteile da sind, die nicht im Paket stecken.
ok=1
command -v scsynth >/dev/null || { echo "FEHLT: scsynth  →  sudo apt install supercollider-server sc3-plugins-server"; ok=0; }
command -v ffmpeg >/dev/null || { echo "FEHLT: ffmpeg (Audio-, Film- und Bilddateien)  →  sudo apt install ffmpeg"; ok=0; }
command -v pw-jack >/dev/null || echo "Hinweis: pw-jack fehlt (nur für --jack/--dummy egal)  →  sudo apt install pipewire-jack"
[ -d "$HOME/.local/share/SuperCollider/Extensions/VSTPlugin" ] || [ -d /usr/share/SuperCollider/Extensions/VSTPlugin ] \
  || echo "Hinweis: VSTPlugin fehlt – VST3-Effekte aus  →  tools/install_vstplugin.sh im Quell-Repo"
[ -f samples/lib/index.json ] && n=$(find samples/lib -name '*.wav' -o -name '*.flac' 2>/dev/null | wc -l) && [ "$n" -gt 0 ] \
  || echo "Hinweis: keine Klänge in samples/lib – mit tools/sync_backup.sh vom Arbeitsrechner holen"
[ $ok = 1 ]
EOF
cat > "$STAGE/start-bild.sh" <<'EOF'
#!/usr/bin/env bash
# Bildausgabe auf einem weiteren Rechner (am Showrechner selbst startet der Server sie: App → Bildausgabe).
#   ./start-bild.sh                                    Server im Netz suchen
#   ./start-bild.sh --server 192.168.1.10 --pin 1234   (alle Angaben: bin/stagevideo --help)
cd "$(dirname "$0")"
command -v ffmpeg >/dev/null || { echo "FEHLT: ffmpeg  →  sudo apt install ffmpeg"; exit 1; }
while true; do
  ./bin/stagevideo "$@"; rc=$?
  [ $rc = 0 ] || [ $rc = 2 ] && exit $rc
  echo "[start-bild] Bildausgabe beendet ($rc) – Neustart"; sleep 0.5
done
EOF
cp tools/start_app.sh "$STAGE/start-app.sh"
chmod +x "$STAGE"/start-bild.sh "$STAGE"/start-show.sh "$STAGE"/check-deps.sh "$STAGE"/start-app.sh
cat > "$STAGE/LIESMICH.txt" <<EOF
StageSync $VER – Show-Paket für Linux ($ARCH)

1. Systemteile: ./check-deps.sh  (scsynth ist Pflicht, VSTPlugin und pw-jack je nach Einsatz)
2. Server:      ./start-show.sh   → Browser-Pult http://localhost:8080
3. Bedienplatz: ./start-app.sh  (zeichnet bei NVIDIA-Treiber ohne Grafikkarte, sonst wäre das Fenster verschoben;
                oder die Handy-App, Server per Adresse/QR)
4. Weitere Bildrechner für Beamer: Paket dort auspacken, ./start-bild.sh
Daten liegen in ~/.local/share/stagesync (STAGESYNC_DATA), nicht im Paket.
EOF

mkdir -p "$OUT"
tar -C "$(dirname "$STAGE")" -czf "$OUT/$NAME.tar.gz" stagesync
ls -lh "$OUT/$NAME.tar.gz"
