#!/usr/bin/env bash
# Startet die StageSync-App unter Linux. Mit dem NVIDIA-Treiber zeichnet Flutters GTK-Fenster verschoben/zu groß
# (Zeichenfläche und Fenster uneins); dann über Mesa (llvmpipe) zeichnen – für die App reicht das.
#   STAGESYNC_GL=mesa|system  erzwingt die eine oder andere Art (Standard: mesa nur bei NVIDIA)
# Aufruf aus dem Paket: ./start-app.sh   ·   im Repo: tools/start_app.sh (nimmt app/build/…/release, sonst debug)
here="$(cd "$(dirname "$0")" && pwd)"
for b in "$here/app" "$here/../app/build/linux/x64/release/bundle" "$here/../app/build/linux/x64/debug/bundle"; do
  [ -x "$b/theatre_companion_app" ] && { bin="$b/theatre_companion_app"; break; }
done
[ -n "${bin:-}" ] || { echo "App nicht gefunden (erst: cd app && flutter build linux --release)"; exit 1; }
gl=${STAGESYNC_GL:-}
if [ -z "$gl" ]; then
  [ -e /proc/driver/nvidia/version ] && gl=mesa || gl=system
fi
mesa_egl=/usr/share/glvnd/egl_vendor.d/50_mesa.json
if [ "$gl" = mesa ] && [ -f "$mesa_egl" ]; then
  export __GLX_VENDOR_LIBRARY_NAME=mesa __EGL_VENDOR_LIBRARY_FILENAMES=$mesa_egl
fi
exec "$bin" "$@"
