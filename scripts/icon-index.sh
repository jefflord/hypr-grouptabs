#!/usr/bin/env bash
# Prints "name<TAB>path" for app icons in the hicolor theme and pixmaps, largest
# size last so later lines win. Covers icons Quickshell's themed lookup misses,
# such as the ones Omarchy web apps install in ~/.local/share/icons/hicolor.
set -u
dirs=()
for d in "$HOME/.local/share/icons/hicolor" /usr/share/icons/hicolor /usr/share/pixmaps; do
  [ -d "$d" ] && dirs+=("$d")
done
[ ${#dirs[@]} -eq 0 ] && exit 0

find "${dirs[@]}" -type f \( -name '*.png' -o -name '*.svg' \) \
  \( -path '*/apps/*' -o -path '/usr/share/pixmaps/*' \) 2>/dev/null |
  awk '{
    size = 0
    if (match($0, /\/([0-9]+)x[0-9]+\//, m)) size = m[1]
    else if ($0 ~ /\/scalable\//) size = 10000
    else size = 1
    n = $0; sub(/.*\//, "", n); sub(/\.(png|svg)$/, "", n)
    print size "\t" n "\t" $0
  }' | sort -n | cut -f2-
