#!/usr/bin/env bash
# Startet die StageSync-App unter Linux. Mit dem NVIDIA-Treiber zeichnet Flutters GTK-Fenster verschoben/zu groß
# (Zeichenfläche und Fenster uneins); dann ohne Grafikkarte zeichnen – für die App reicht das.
#   STAGESYNC_GL=software|mesa|system  erzwingt eine Art (Standard: software nur bei NVIDIA)
#   software = Skia auf dem Prozessor, etwa ein Zehntel der Rechenzeit von mesa (Impeller über llvmpipe)
# Aufruf aus dem Paket: ./start-app.sh   ·   im Repo: tools/start_app.sh (nimmt app/build/…/release, sonst debug)
here="$(cd "$(dirname "$0")" && pwd)"
for b in "$here/app" "$here/../app/build/linux/x64/release/bundle" "$here/../app/build/linux/x64/debug/bundle"; do
  [ -x "$b/stagesync" ] && { bin="$b/stagesync"; break; }
done
[ -n "${bin:-}" ] || { echo "App nicht gefunden (erst: cd app && flutter build linux --release)"; exit 1; }
# Einstellungen aus der Zeit, als die App noch theatre_companion_app hieß, einmal übernehmen
share=${XDG_DATA_HOME:-$HOME/.local/share}
if [ -d "$share/com.example.theatre_companion_app" ] && [ ! -e "$share/de.stagesync.app" ]; then
  cp -r "$share/com.example.theatre_companion_app" "$share/de.stagesync.app"
fi
gl=${STAGESYNC_GL:-}
if [ -z "$gl" ]; then
  [ -e /proc/driver/nvidia/version ] && gl=software || gl=system
fi
mesa_egl=/usr/share/glvnd/egl_vendor.d/50_mesa.json
[ "$gl" = software ] && export FLUTTER_LINUX_RENDERER=software
if [ "$gl" != system ] && [ -f "$mesa_egl" ]; then
  export __GLX_VENDOR_LIBRARY_NAME=mesa __EGL_VENDOR_LIBRARY_FILENAMES=$mesa_egl
fi
exec "$bin" "$@"
