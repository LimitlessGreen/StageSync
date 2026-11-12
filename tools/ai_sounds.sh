#!/usr/bin/env bash
# KI-Geräusche über Kaggle (Stable Audio 3 Small SFX, GPU T4).  Prompts und Modellwahl stehen in kaggle/gen/main.py.
#   tools/ai_sounds.sh token    config/hf_token als privates Kaggle-Dataset „hf-token“ hochladen (einmalig)
#   tools/ai_sounds.sh push     Lauf starten
#   tools/ai_sounds.sh status
#   tools/ai_sounds.sh pull     Ergebnisse holen (samples/raw/ai/) und in die Bibliothek importieren („KI …“)
# Danach im Pult vorhören (♪) und Unbrauchbares löschen (✕). Auf Anachronismen achten (Motoren, Verkehr).
cd "$(dirname "$0")/.."
k() { uvx -q --with six kaggle "$@"; }
USER_ID=$(sed -n 's/.*"id": "\([^/]*\)\/.*/\1/p' kaggle/gen/kernel-metadata.json)
KERNEL="$USER_ID/soundscape-80tage-gen"
case "${1:-}" in
  token)
    [ -s config/hf_token ] || { echo "config/hf_token fehlt (eine Zeile: hf_…)"; exit 1; }
    T=$(mktemp -d); cp config/hf_token "$T/hf_token.txt"
    printf '{"title": "hf-token", "id": "%s/hf-token", "licenses": [{"name": "other"}]}\n' "$USER_ID" > "$T/dataset-metadata.json"
    if k datasets files "$USER_ID/hf-token" >/dev/null 2>&1; then k datasets version -p "$T" -m "token" 2>&1 | tail -2
    else k datasets create -p "$T" 2>&1 | tail -2; fi
    rm -rf "$T" ;;
  push)   k kernels push -p kaggle/gen ;;
  status) k kernels status "$KERNEL" ;;
  pull)
    mkdir -p samples/raw/ai && k kernels output "$KERNEL" -p samples/raw/ai >/dev/null || exit 1
    M=$(find samples/raw/ai -name manifest.json | head -1); [ -n "$M" ] || { echo "kein manifest.json – Lauf fertig? (status)"; exit 1; }
    .venv/bin/python - "$M" <<'PY'
import json, pathlib, sys
sys.path.insert(0, "tools"); import soundlib
m = pathlib.Path(sys.argv[1])
for e in json.load(open(m)):
    name = f"KI {e['id'].replace('_', ' ')} {e['variant']}"
    sid, x = soundlib.add([m.parent / e["file"]], name, e["mode"], meta={
        "license": f"KI-generiert ({e.get('model', 'Stable Audio')}, Stability AI Community License)", "author": "Stable Audio",
        "source": "prompt: " + e["prompt"]})
    print(f"lib:{sid}  {x['mode']}  {x['seconds']} s")
PY
    echo "Engine läuft? Dann im Pult neu laden lassen: OSC /lib/rescan (oder Engine-Neustart ⟳)" ;;
  *) sed -n '2,7p' "$0" ;;
esac
