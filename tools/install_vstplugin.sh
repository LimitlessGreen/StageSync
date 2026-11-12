#!/usr/bin/env bash
# Installiert die SuperCollider-Erweiterung „VSTPlugin“ (IEM, https://git.iem.at/pd/vstplugin) – damit kann die
# Engine VST3-Plugins laden. Danach Engine neu starten (⟳ im Pult oder ./start.sh).
# Freie VST3-Plugins zum Ausprobieren:  sudo apt install dragonfly-reverb-vst3   (liegen dann in /usr/lib/vst3)
set -e
VER=v0.6.2
URL="https://git.iem.at/-/project/485/uploads/7dcb287f5cc882fd3aa6f157cdc7bb5d/vstplugin_${VER}_Linux.zip"
DST="$HOME/.local/share/SuperCollider/Extensions"
TMP=$(mktemp -d)
curl -fL -o "$TMP/v.zip" "$URL"
unzip -q "$TMP/v.zip" -d "$TMP"
mkdir -p "$DST"
rm -rf "$DST/VSTPlugin"
cp -r "$TMP/sc/VSTPlugin" "$DST/"
rm -rf "$TMP"
echo "VSTPlugin $VER installiert nach $DST/VSTPlugin"
