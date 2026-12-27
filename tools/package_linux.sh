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
# Ergebnis: dist/StageSync-<version>-linux-<arch>.tar.gz mit einem Ordner stagesync/:
#   stagectl, start-show.sh, start-app.sh, start-bild.sh, aktuell, LIESMICH.txt
#   versionen/<version>/  bin/{stageserver,stagevideo}, app/ (Flutter-Bundle), engine/defs/{out,build.scd},
#                         engine/bigben_model.scd, config/, scenes/kern/, shows/, ui/, samples/, tools/soundlib.py,
#                         start-app.sh, check-deps.sh
# Dasselbe Paket dient zum Installieren und zum Aktualisieren (update/src/home.rs).
# Die Version kommt aus STAGESYNC_VERSION, sonst aus dem letzten Tag.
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
. tools/version.sh
ARCH=$(uname -m)
NAME=StageSync-$VER-linux-$ARCH
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
TOP=$TMP/stagesync
STAGE=$TOP/versionen/$VER
mkdir -p "$STAGE"/{bin,engine/defs,scenes,samples/lib,tools}

echo "== Server, Bildausgabe, Starter (release), Version $VER"
cargo build --release -p stageserver -p stagevideo -p stageupdate
BIN=${CARGO_TARGET_DIR:-target}/release
cp "$BIN/stageserver" "$BIN/stagevideo" "$STAGE/bin/"
cp "$BIN/stagectl" "$TOP/"
strip "$STAGE"/bin/* "$TOP/stagectl"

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
  (cd app && flutter build linux --release --build-name "$VER" --build-number "$BUILD" --dart-define=STAGESYNC_VERSION="$VER")
  cp -r app/build/linux/x64/release/bundle "$STAGE/app"
fi

cp tools/start_app.sh "$STAGE/start-app.sh"
cp packaging/linux/start-*.sh "$TOP/"
echo "$VER" > "$TOP/aktuell"
cat > "$STAGE/check-deps.sh" <<'EOF'
#!/usr/bin/env bash
# Prüft, ob die Systemteile da sind, die nicht im Paket stecken.
ok=1
command -v scsynth >/dev/null || { echo "FEHLT: scsynth  →  sudo apt install supercollider-server sc3-plugins-server"; ok=0; }
command -v ffmpeg >/dev/null || { echo "FEHLT: ffmpeg (Audio-, Film- und Bilddateien)  →  sudo apt install ffmpeg"; ok=0; }
command -v curl >/dev/null || echo "Hinweis: curl fehlt – ohne geht kein Update  →  sudo apt install curl"
command -v pw-jack >/dev/null || echo "Hinweis: pw-jack fehlt (nur für --jack/--dummy egal)  →  sudo apt install pipewire-jack"
[ -d "$HOME/.local/share/SuperCollider/Extensions/VSTPlugin" ] || [ -d /usr/share/SuperCollider/Extensions/VSTPlugin ] \
  || echo "Hinweis: VSTPlugin fehlt – VST3-Effekte aus  →  tools/install_vstplugin.sh im Quell-Repo"
KLANG=${STAGESYNC_DATA:-$HOME/.local/share/stagesync}/ort/samples/lib
n=$(find "$KLANG" samples/lib -name '*.wav' -o -name '*.flac' 2>/dev/null | wc -l); [ "$n" -gt 0 ] \
  || echo "Hinweis: keine Klänge in $KLANG – mit tools/sync_backup.sh vom Arbeitsrechner holen"
[ $ok = 1 ]
EOF
chmod +x "$STAGE"/check-deps.sh "$STAGE"/start-app.sh "$TOP"/start-*.sh
cat > "$TOP/LIESMICH.txt" <<EOF
StageSync – Show-Paket für Linux ($ARCH)

Diesen Ordner irgendwohin legen, wo du schreiben darfst (nicht mit sudo).
1. Systemteile: versionen/$VER/check-deps.sh  (scsynth ist Pflicht, VSTPlugin und pw-jack je nach Einsatz)
2. Server:      ./start-show.sh   → Browser-Pult http://localhost:8080   (Angaben siehe in der Datei)
3. Bedienplatz: ./start-app.sh    (oder die Handy-App, Server per Adresse/QR)
4. Weitere Bildrechner für Beamer: Paket dort auspacken, ./start-bild.sh

Aktualisieren:  in der App unter „Version und Updates“ oder ./stagectl install; zurück mit ./stagectl zurueck
Ohne Internet:  Paket, SHA256SUMS und SHA256SUMS.minisig auf einen Stick, dann ./stagectl install --von /pfad/zum/stick

Daten liegen in ~/.local/share/stagesync (STAGESYNC_DATA): Shows, und in ort/ Layout, Szenen und Klänge.
Ein Update fasst sie nicht an und legt vorher eine Kopie in sicherungen/ ab.
EOF

mkdir -p "$OUT"
tar -C "$TMP" -czf "$OUT/$NAME.tar.gz" stagesync
ls -lh "$OUT/$NAME.tar.gz"
