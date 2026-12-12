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
