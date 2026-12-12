#!/usr/bin/env bash
# Prints one JSON object with everything the overlay needs to draw group tabs:
#   { clients, monitors, borders: { "<address>": <border_size> }, options: {...} }
#
# Run by shell.qml on every relevant Hyprland event and on a short poll while
# groups are on screen (Hyprland sends no event when a tiled window resizes).
set -u

clients=$(hyprctl -j clients 2>/dev/null) || clients='[]'
monitors=$(hyprctl -j monitors 2>/dev/null) || monitors='[]'

# Border size per visible grouped window. Group borders can differ from the
# global border (a window rule sets them), so ask Hyprland per window.
borders='{}'
for addr in $(jq -r '.[] | select((.grouped | length) > 0 and .visible) | .address' <<<"$clients" 2>/dev/null); do
  size=$(hyprctl -j getprop "address:$addr" border_size 2>/dev/null | jq '.border_size // 0' 2>/dev/null)
  borders=$(jq -c --arg a "$addr" --argjson b "${size:-0}" '. + {($a): $b}' <<<"$borders")
done

opt() { hyprctl -j getoption "$1" 2>/dev/null | jq -c 'if has("bool") then (if .bool then 1 else 0 end) else (.int // .float // 0) end' 2>/dev/null || echo 0; }

jq -cn \
  --argjson clients "$clients" \
  --argjson monitors "$monitors" \
  --argjson borders "$borders" \
  --argjson gapsIn "$(opt group:groupbar:gaps_in)" \
  --argjson gapsOut "$(opt group:groupbar:gaps_out)" \
  --argjson keepUpperGap "$(opt group:groupbar:keep_upper_gap)" \
  --argjson indicatorHeight "$(opt group:groupbar:indicator_height)" \
  --argjson indicatorGap "$(opt group:groupbar:indicator_gap)" \
  --argjson height "$(opt group:groupbar:height)" \
  --argjson gradients "$(opt group:groupbar:gradients)" \
  --argjson renderTitles "$(opt group:groupbar:render_titles)" \
  --argjson stacked "$(opt group:groupbar:stacked)" \
  --argjson enabled "$(opt group:groupbar:enabled)" \
  '{clients: $clients, monitors: $monitors, borders: $borders,
    options: {gapsIn: $gapsIn, gapsOut: $gapsOut, keepUpperGap: $keepUpperGap,
              indicatorHeight: $indicatorHeight, indicatorGap: $indicatorGap,
              height: $height, gradients: $gradients, renderTitles: $renderTitles,
              stacked: $stacked, enabled: $enabled}}'
