#!/usr/bin/env bash
# Unterschreibt den Entwurf, den release.yml für einen Tag angelegt hat, und veröffentlicht ihn. Ab dann bieten installierte
# Fassungen dieses Update an.
#
#   tools/publish_release.sh 0.2.0            prüfen, unterschreiben, nach Rückfrage veröffentlichen
#   tools/publish_release.sh 0.2.0 --entwurf  nur unterschreiben, Entwurf bleibt Entwurf
#
# Braucht gh, minisign, das Android-SDK (apksigner) und zwei Schlüssel, die weder ins Repo noch auf GitHub gehören:
#   ~/.minisign/stagesync.key      Updates (Gegenstück: update/key.pub)
#   ~/.android-keys/stagesync.p12  Android-App, Kennwort in ~/.android-keys/stagesync.pass
# Gehen sie verloren, können sich installierte Fassungen nicht mehr aktualisieren. Nur weil sie nicht auf GitHub liegen,
# schützt die Unterschrift auch dann, wenn jemand das GitHub-Konto übernimmt.
set -euo pipefail
cd "$(dirname "$0")/.."

V=${1:?Aufruf: tools/publish_release.sh <Version> [--entwurf]}
KEY=${STAGESYNC_SIGN_KEY:-$HOME/.minisign/stagesync.key}
AND=${STAGESYNC_ANDROID_KEYS:-$HOME/.android-keys}
SIGNER=$(ls "${ANDROID_HOME:-$HOME/Android/Sdk}"/build-tools/*/apksigner | sort -V | tail -1)
for f in "$KEY" "$AND/stagesync.p12" "$AND/stagesync.pass"; do [ -r "$f" ] || { echo "Schlüssel fehlt: $f"; exit 1; }; done
[ "$(gh release view "v$V" --json isDraft --jq .isDraft)" = true ] || { echo "v$V ist kein Entwurf"; exit 1; }

D=$(mktemp -d)
trap 'rm -rf "$D"' EXIT
gh release download "v$V" --dir "$D"
rm -f "$D/SHA256SUMS.minisig" # von einem früheren Versuch
cd "$D"
sha256sum --check --strict --quiet SHA256SUMS
for f in linux-x86_64.tar.gz windows-x64.tar.gz windows-x64-setup.exe macos.dmg macos-bildausgabe.tar.gz android.apk ios.ipa; do
  [ -f "StageSync-$V-$f" ] && cut -d' ' -f3- SHA256SUMS | grep -qxF "StageSync-$V-$f" || { echo "Im Entwurf fehlt StageSync-$V-$f"; exit 1; }
done

APK=StageSync-$V-android.apk
"$SIGNER" sign --ks "$AND/stagesync.p12" --ks-pass "file:$AND/stagesync.pass" "$APK"
"$SIGNER" verify --print-certs "$APK" | head -2
sha256sum StageSync-* > SHA256SUMS
minisign -S -s "$KEY" -m SHA256SUMS -t "StageSync $V"
minisign -V -p "$OLDPWD/update/key.pub" -m SHA256SUMS
rm -f ./*.idsig
cd "$OLDPWD"
gh release upload "v$V" "$D/$APK" "$D/SHA256SUMS" "$D/SHA256SUMS.minisig" --clobber
ls -lh "$D"
[ "${2:-}" = --entwurf ] && { echo "Unterschrieben, noch nicht veröffentlicht."; exit 0; }

read -rp "StageSync $V für alle veröffentlichen? [j/N] " A
[ "$A" = j ] || { echo "Entwurf bleibt."; exit 1; }
gh release edit "v$V" --draft=false --latest
