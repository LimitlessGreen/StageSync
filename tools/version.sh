# Einbinden mit „. tools/version.sh“: setzt VER (ohne „v“) und BUILD (steigende Zahl für Android, iOS, macOS)
VER=${STAGESYNC_VERSION:-$(git describe --tags --match 'v[0-9]*' 2>/dev/null || echo 0.0.0)}
VER=${VER#v}
export STAGESYNC_VERSION=$VER
IFS=. read -r _a _b _c <<<"${VER%%-*}"
BUILD=$((10#${_a:-0} * 1000000 + 10#${_b:-0} * 1000 + 10#${_c:-0}))
