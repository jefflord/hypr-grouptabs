#!/usr/bin/env bash
# Prints one JSON object with everything the overlay needs to draw group tabs:
#   { clients, monitors, options: {...},
#     borders: { "<address>": <border_size> },
#     roundings: { "<address>": <rounding> } }
#
# `clients` keeps Hyprland's order, which is also its stacking order: of two
# overlapping floating windows, the later one is on top.
#
# Run by shell.qml on every relevant Hyprland event and on a short poll while
# groups are on screen (Hyprland sends no event when a tiled window resizes or a
# floating one is dragged). It asks for everything in two batches to stay fast.
set -u

# Sends hyprctl commands (one per argument) as a batch and prints one JSON value
# per command. Errors, such as options of a plugin that isn't loaded, are null.
batch() {
  local IFS=';'
  hyprctl -j --batch "$*" 2>/dev/null |
    sed -E 's/^(no such option|window not found|prop not found)$/null/'
}

options=(
  gapsIn=group:groupbar:gaps_in
  gapsOut=group:groupbar:gaps_out
  keepUpperGap=group:groupbar:keep_upper_gap
  indicatorHeight=group:groupbar:indicator_height
  indicatorGap=group:groupbar:indicator_gap
  height=group:groupbar:height
  gradients=group:groupbar:gradients
  renderTitles=group:groupbar:render_titles
  stacked=group:groupbar:stacked
  enabled=group:groupbar:enabled
  # Title bars from the hyprbars plugin (Omarchy ships a version of it).
  titlebars=plugin:hyprbars:enabled
  titlebarHeight=plugin:hyprbars:bar_height
  titlebarTag=plugin:hyprbars:workspace_tag
)

state=$(batch clients monitors "${options[@]/#*=/getoption }" |
  jq -cs --arg names "${options[*]%%=*}" '
    def value: if . == null then 0
               elif has("bool") then (if .bool then 1 else 0 end)
               else (.int // .float // .str // 0) end;
    . as $all
    | {clients: $all[0], monitors: $all[1],
       options: ($names | split(" ") | to_entries
                 | map({key: .value, value: ($all[.key + 2] | value)}) | from_entries)}') || exit 1
[ -n "$state" ] || exit 1

# Border and rounding of each visible grouped or floating window. Window rules
# can change both, so ask Hyprland per window instead of reading the globals.
mapfile -t addrs < <(jq -r '.clients[]
  | select(.visible and ((.grouped | length) > 0 or .floating)) | .address' <<<"$state")

props=()
for addr in "${addrs[@]}"; do
  props+=("getprop address:$addr border_size" "getprop address:$addr rounding")
done

{
  printf '%s\n' "$state"
  [ ${#props[@]} -gt 0 ] && batch "${props[@]}"
} | jq -cs --arg addrs "${addrs[*]}" '
  .[1:] as $props
  | ($addrs | split(" ")) as $a
  | .[0] + {
      borders: ([$a | to_entries[] | {key: .value, value: ($props[.key * 2].border_size // 0)}] | from_entries),
      roundings: ([$a | to_entries[] | {key: .value, value: ($props[.key * 2 + 1].rounding // 0)}] | from_entries)
    }'
