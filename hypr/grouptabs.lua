-- hypr-grouptabs: Hyprland side.
--
-- Hyprland keeps its group bar, but invisible: no titles, no fills, and fully
-- transparent colors. It still reserves the strip above each group and still
-- handles clicks there (switch tab, middle-click close, drag out), because it
-- picks the tab from the click position. The Quickshell overlay draws the
-- visible tabs into that strip.
--
-- Loaded from ~/.config/hypr/looknfeel.lua. Remove that line (and stop the
-- overlay) to get Hyprland's own tab bar back.

local clear = "rgba(00000000)"

hl.config({
  group = {
    groupbar = {
      enabled = true,
      stacked = false,
      render_titles = false,
      gradients = false,
      blur = false,
      rounding = 0,
      -- The overlay's tab row: indicator_height is the tab height.
      indicator_height = 24,
      indicator_gap = 0,
      gaps_in = 4,     -- space between tabs (the overlay reads this)
      gaps_out = 3,    -- space between the tabs and the window border
      keep_upper_gap = false,
      col = {
        active = clear,
        inactive = clear,
        locked_active = clear,
        locked_inactive = clear,
      },
    },
  },
})

-- Tabs on special workspaces (scratchpads) are drawn in a see-through window, so
-- that Hyprland stacks them under floating windows. It must ignore clicks and
-- focus and look like nothing. It opens on a hidden workspace of its own, and
-- the overlay then moves it to the right one.
hl.window_rule({
  name = "hypr-grouptabs",
  match = { class = "^hypr-grouptabs$" },
  workspace = "special:hypr-grouptabs silent",
  float = true,
  size = "monitor_w monitor_h",
  move = "0 0",
  no_focus = true,
  no_initial_focus = true,
  no_anim = true,
  no_blur = true,
  no_dim = true,
  no_shadow = true,
  decorate = false,
  border_size = 0,
  rounding = 0,
  opacity = "1.0 override 1.0 override",
  suppress_event = "fullscreen maximize activate activatefocus",
})
