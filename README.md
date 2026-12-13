# hypr-grouptabs

Custom tab bar for Hyprland window groups, drawn with Quickshell. Built for
Omarchy (Hyprland 0.57, Quickshell 0.3).

Hyprland's own group bar only styles a tab as "active" while that window has
keyboard focus. In a group you're not working in, every tab looks the same, so
you can't tell which window is on top. This overlay fixes that:

- **App icon** on every tab (desktop entry, Omarchy web app icon, or the TUI's name).
- **Dot + outline + underline on the current tab**, whether or not the group
  has focus.
- **Brighter style** (blue fill, orange dot) when the group itself is focused.
- Solid tab backgrounds, so grouped windows stand out from single windows.

**Group not focused:** the current tab still stands out.

![Four group tabs with app icons; the current tab, btop, is purple with a light dot](assets/unfocused.png)

**Group focused:** the current tab turns blue with an orange dot.

![The same four tabs; the current tab, btop, is blue with an orange dot](assets/focused.png)

## How it works

1. `hypr/grouptabs.lua` keeps Hyprland's group bar but makes it invisible: no
   titles, no fills, transparent colors, 24px tall. Hyprland still reserves
   that strip above each group and still handles clicks in it (switch tab,
   middle-click close, drag a tab out), because it picks the tab from the click
   position.
2. `shell.qml` runs in Quickshell and draws the tabs into that strip:
   - Tiled groups are drawn on the **bottom** layer, under all windows. They
     show through Hyprland's transparent strip, and floating windows still
     cover them correctly.
   - Tiled groups on a special workspace (scratchpad) are drawn in a see-through
     **window** on that workspace, kept below its floating windows, so those
     cover the tabs too. A layer can't do this: it's either below or above the
     whole workspace. The window rule in `hypr/grouptabs.lua` makes the window
     ignore clicks and focus.
   - Floating groups are drawn on the **top** layer. That layer is above every
     window, so the overlay cuts out the parts that floating windows stacked
     above the group cover.
   - The overlay never takes input (`mask: Region {}`).
3. `shell.qml` reads windows, monitors and options straight from Hyprland's
   request socket, without starting any programs. The current tab is the group
   member Hyprland reports as `visible: true`.
4. `scripts/icon-index.sh` indexes hicolor and pixmap icons, which Quickshell's
   themed lookup can miss (Omarchy web app icons live in
   `~/.local/share/icons/hicolor`).

How often it checks, because Hyprland sends no event when a tiled window is
resized or a floating one is dragged:

| On screen | Checks |
|-----------|--------|
| Anything | On every Hyprland event, and a few more times right after (windows animate) |
| No groups | Every 3 seconds |
| Groups | Every `pollMs` (400 ms) |
| A floating group | Also every 50 ms, positions only |
| A floating group, while it or a window above it moves | Also every 8 ms, until a second after it stops |

Tab geometry mirrors Hyprland's `CHyprGroupBarDecoration::draw`: the bar box
spans the window plus its border, and tab *i* starts at
`i * (tabWidth + gaps_in)`, where `tabWidth = (width - gaps_in * (n - 1)) / n`.

## Requirements

- Hyprland with a Lua config (built on 0.57)
- [Quickshell](https://quickshell.org) (`qs`, built on 0.3)
- `bash`, and `gawk` as `awk` (other awks can't run the icon index)

Only tested on Omarchy. Nothing in the overlay depends on it, but other setups
are untested.

## Install

1. Clone the repo. The steps below assume this path; change it in both config
   lines if you put it somewhere else.

   ```bash
   git clone https://github.com/jefflord/hypr-grouptabs.git ~/Projects/hypr-grouptabs
   ```

2. Load the Hyprland side, **after** any group bar settings of your own so it
   overrides them. On Omarchy, add this to the end of
   `~/.config/hypr/looknfeel.lua`; otherwise use `~/.config/hypr/hyprland.lua`.

   ```lua
   local grouptabs = os.getenv("HOME") .. "/Projects/hypr-grouptabs/hypr/grouptabs.lua"
   if io.open(grouptabs, "r") then
     dofile(grouptabs)
   end
   ```

3. Start the overlay at login. On Omarchy, add this to
   `~/.config/hypr/autostart.lua`:

   ```lua
   o.launch_on_start("qs -p " .. os.getenv("HOME") .. "/Projects/hypr-grouptabs")
   ```

   Otherwise, add this to `~/.config/hypr/hyprland.lua`:

   ```lua
   hl.on("hyprland.start", function()
     hl.exec_cmd("qs -p " .. os.getenv("HOME") .. "/Projects/hypr-grouptabs")
   end)
   ```

4. Run `hyprctl reload`, check `hyprctl configerrors`, then start the overlay
   without logging out:

   ```bash
   setsid qs -p ~/Projects/hypr-grouptabs >/dev/null 2>&1 &
   ```

To restart it later:

```bash
pkill -f "^qs -p $HOME/Projects/hypr-grouptabs"; setsid qs -p ~/Projects/hypr-grouptabs >/dev/null 2>&1 &
```

After updating, run `hyprctl reload` and restart the overlay, since
`hypr/grouptabs.lua` may have changed too.

## Customize

Edit `settings.json`; it hot-reloads. Colors are `#AARRGGBB` or `#RRGGBB`.

| Key | Meaning |
|-----|---------|
| `tabColor`, `tabTextColor` | Other tabs |
| `currentTab*`, `currentDotColor` | Current tab of a group that doesn't have focus |
| `focusedTab*`, `focusedDotColor` | Current tab of the focused group |
| `showIcons`, `iconSize` | App icons |
| `showDot`, `dotSize` | Dot on the current tab |
| `underlineHeight` | Underline on the current tab (0 = off) |
| `radius`, `fontFamily`, `fontSize` | Tab shape and text |
| `pollMs` | Poll interval while groups are on screen |
| `noTitlebarClasses` | Regex of window classes that get no hyprbars title bar when floating. The default matches Omarchy's rules |
| `yOffset` | Nudge tabs up/down if they don't line up |

The tab height and the gap between tabs come from `hypr/grouptabs.lua`
(`indicator_height`, `gaps_in`, `gaps_out`); the overlay reads them from
Hyprland, so edit them there and reload Hyprland.

## Remove

1. Delete the lines you added in steps 2 and 3 of the install.
2. `hyprctl reload` and stop the overlay (`pkill -f "^qs -p .*hypr-grouptabs"`).

Hyprland's own tab bar comes back.

## Known limits

- If the overlay isn't running, the group bar area is empty (Hyprland's bar is
  invisible). Restart the overlay, or remove the lines from install step 2.
- Scratchpad tabs are drawn in a window of class `hypr-grouptabs`, one per
  scratchpad with tiled groups, so window switchers that list every window show
  it. Omarchy's dock doesn't.
- On a scratchpad, a menu that opens from a tiled window over another group's
  tabs appears behind those tabs.
- Tabs jump to their new position when a window moves instead of animating with
  it, and don't slide with workspace-switch animations.
- Stacked group bars (`group:groupbar:stacked`) aren't supported; the overlay
  draws nothing then.
- When you drag a floating window over the tabs of a floating
  group, a small gap opens in the tabs around it, and closes when it stops. The
  overlay draws about two frames behind the window, and the gap keeps the tabs
  from showing on top of it. They still can for a moment when a drag starts or
  on very fast shakes.
- Hyprland doesn't report which windows have a hyprbars title bar, so the
  overlay works it out from Omarchy's rules. If your rules differ, set
  `noTitlebarClasses`; otherwise cutouts and floating groups' tabs can be off by
  the height of a title bar.
- Colors are fixed (Tokyo Night) and don't follow Omarchy theme changes.

## License

[MIT](LICENSE)
