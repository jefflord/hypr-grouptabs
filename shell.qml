//@ pragma UseQApplication
//@ pragma AppId hypr-grouptabs
// hypr-grouptabs: draws Hyprland group tabs with app icons and a dot on the
// current tab, including in groups that don't have focus.
//
// Run with:  qs -p ~/Projects/hypr-grouptabs
//
// Hyprland's own group bar is kept but made invisible (see hypr/grouptabs.lua),
// so it still reserves the strip above each group and still handles clicks.
// This overlay only paints; it never takes input.

import QtQuick
import QtQuick.Effects
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import Quickshell.Hyprland

ShellRoot {
  id: root

  readonly property string repoDir: Quickshell.shellDir

  // Groups currently on screen, each:
  // { key, monitor, workspace, layer: "top"|"bottom"|"special", gapsIn, focused,
  //   tabs: [{ address, title, cls, current }] }
  property var groups: []

  // Where each group's tab strip is, by group key: { key: { x, y, w, h } }, and
  // the parts of top-layer strips that windows above them cover, relative to the
  // strip: { key: [{ x, y, w, h, r }] }. Both are kept apart from `groups` so
  // moving windows doesn't rebuild the tabs.
  property var strips: ({})
  property var covers: ({})

  // Special workspaces (scratchpads) with tiled groups, open or not, and the
  // area of the monitor each is on: { name: { x, y, w, h } }.
  property var specialWorkspaces: []
  property var specialAreas: ({})

  // Whether any group is on screen now.
  property bool groupsShown: false

  // Class and title prefix of this overlay's own windows (see "Drawing").
  readonly property string ownClass: "hypr-grouptabs"
  readonly property string ownTitle: "hypr-grouptabs:"

  // ---- Settings (settings.json, hot-reloaded) ----------------------------

  FileView {
    id: settingsFile
    path: root.repoDir + "/settings.json"
    watchChanges: true
    onFileChanged: reload()
    onAdapterUpdated: writeAdapter()

    JsonAdapter {
      id: settings
      property string fontFamily: ""
      property int fontSize: 11
      property int radius: 6
      property bool showIcons: true
      property int iconSize: 14
      property bool showDot: true
      property int dotSize: 7
      property int pollMs: 400
      property int yOffset: 0
      property int underlineHeight: 2
      property string noTitlebarClasses: "((google-)?[cC]hrom(e|ium)|[bB]rave-(browser|origin)|[mM]icrosoft-edge|Vivaldi-stable|helium|WebcamOverlay-.*)"

      property string tabColor: "#f21f2335"
      property string tabTextColor: "#a9b1d6"

      property string currentTabColor: "#ff2a3150"
      property string currentTabTextColor: "#c0caf5"
      property string currentTabBorderColor: "#bb9af7"
      property string currentDotColor: "#bb9af7"

      property string focusedTabColor: "#ff3d59a1"
      property string focusedTabTextColor: "#ffffff"
      property string focusedTabBorderColor: "#7aa2f7"
      property string focusedDotColor: "#ff9e64"
    }
  }

  // ---- Reading Hyprland state ---------------------------------------------

  // Everything comes straight from Hyprland's request socket, without starting
  // any programs, so it's cheap enough to follow a window being dragged.
  //
  // Hyprland closes the connection after each request, so requests run one at a
  // time, and each is a batch ending in a short extra command: its separator
  // marks the end of the last real reply. Closing from this side at that point
  // avoids a warning per request.
  readonly property string replySeparator: "\n\n\n"
  property var requestQueue: []
  property var request: null   // { commands, replies, done }

  function send(commands, done) {
    requestQueue.push({ commands: commands, replies: [], done: done })
    startNextRequest()
  }

  function startNextRequest() {
    if (request || socket.connected || requestQueue.length === 0) return
    request = requestQueue.shift()
    requestTimeout.restart()
    socket.connected = true
  }

  function finishRequest(ok) {
    var finished = request
    if (!finished) return
    request = null
    requestTimeout.stop()
    socket.connected = false
    try { finished.done(ok ? finished.replies : null) }
    catch (e) { console.warn("hypr-grouptabs:", e, e.stack) }
    Qt.callLater(startNextRequest)
  }

  Socket {
    id: socket
    path: Hyprland.requestSocketPath
    parser: SplitParser {
      splitMarker: root.replySeparator
      onRead: data => {
        if (!root.request) return
        root.request.replies.push(data)
        if (root.request.replies.length === root.request.commands.length) root.finishRequest(true)
      }
    }
    onConnectedChanged: {
      if (connected && root.request) {
        write("[[BATCH]]" + root.request.commands.concat("j/submap").join(";"))
        flush()
      } else if (!connected) {
        if (root.request) root.finishRequest(false)
        else root.startNextRequest()
      }
    }
    onError: root.finishRequest(false)
  }

  Timer {
    id: requestTimeout
    interval: 1000
    onTriggered: root.finishRequest(false)
  }

  // Errors, such as options of a plugin that isn't loaded, aren't JSON.
  function parseReply(text) {
    try { return JSON.parse(text) } catch (e) { return null }
  }

  readonly property var optionNames: ({
    gapsIn: "group:groupbar:gaps_in",
    gapsOut: "group:groupbar:gaps_out",
    keepUpperGap: "group:groupbar:keep_upper_gap",
    indicatorHeight: "group:groupbar:indicator_height",
    indicatorGap: "group:groupbar:indicator_gap",
    height: "group:groupbar:height",
    gradients: "group:groupbar:gradients",
    renderTitles: "group:groupbar:render_titles",
    stacked: "group:groupbar:stacked",
    enabled: "group:groupbar:enabled",
    // Title bars from the hyprbars plugin (Omarchy ships a version of it).
    titlebars: "plugin:hyprbars:enabled",
    titlebarHeight: "plugin:hyprbars:bar_height",
    titlebarTag: "plugin:hyprbars:workspace_tag"
  })

  function optionValue(reply) {
    if (!reply) return 0
    if (reply.bool !== undefined) return reply.bool ? 1 : 0
    return reply.int ?? reply.float ?? reply.str ?? 0
  }

  // The last full read: { clients, monitors, options, frames }, where frames is
  // { address: { border, rounding } } for visible grouped or floating windows.
  property var desktop: null
  property string lastClientsReply: ""

  function needsFrame(c) { return c.class !== ownClass && c.visible && (c.grouped.length > 0 || c.floating) }

  // Full read: on every relevant event and on the safety poll.
  property bool refreshing: false
  property bool refreshQueued: false

  function refresh() {
    if (refreshing) { refreshQueued = true; return }
    refreshing = true
    var names = Object.keys(optionNames)
    send(["j/clients", "j/monitors"].concat(names.map(n => "j/getoption " + optionNames[n])), replies => {
      var clients = replies && parseReply(replies[0])
      var monitors = replies && parseReply(replies[1])
      if (!clients || !monitors) { refreshDone(); return }
      var options = {}
      names.forEach((n, i) => options[n] = optionValue(parseReply(replies[i + 2])))

      // Window rules can change a window's border and rounding, so ask for them
      // per window instead of reading the global options.
      var addresses = clients.filter(needsFrame).map(c => c.address)
      var finish = props => {
        var frames = {}
        addresses.forEach((a, i) => {
          var border = props && parseReply(props[i * 2])
          var rounding = props && parseReply(props[i * 2 + 1])
          frames[a] = { border: border?.border_size ?? 0, rounding: rounding?.rounding ?? 0 }
        })
        lastClientsReply = replies[0]
        desktop = { clients: clients, monitors: monitors, options: options, frames: frames }
        try { layoutGroups() } finally { refreshDone() }
      }
      if (addresses.length === 0) { finish([]); return }
      var commands = []
      for (var a of addresses) commands.push("j/getprop address:" + a + " border_size",
                                             "j/getprop address:" + a + " rounding")
      send(commands, props => { if (props) finish(props); else refreshDone() })
    })
  }

  function refreshDone() {
    refreshing = false
    if (refreshQueued) { refreshQueued = false; refresh() }
  }

  // Quick read: window positions only, to follow a drag.
  function track() {
    if (request || refreshing || requestQueue.length > 0 || !desktop) return
    send(["j/clients"], replies => {
      if (!replies) return
      if (replies[0] === lastClientsReply) {
        if (padded) layoutGroups()   // close the gap once the window stops
        return
      }
      var clients = parseReply(replies[0])
      if (!clients) return
      lastClientsReply = replies[0]
      if (clients.some(c => needsFrame(c) && !desktop.frames[c.address])) { refresh(); return }
      desktop.clients = clients
      layoutGroups()
    })
  }

  // Hyprland events: refresh now, then a couple more times while windows
  // animate into place (positions are reported mid-animation).
  property int burstLeft: 0
  Timer {
    id: burst
    interval: 120
    repeat: true
    onTriggered: {
      root.refresh()
      if (--root.burstLeft <= 0) stop()
    }
  }

  Connections {
    target: Hyprland
    function onRawEvent(event) {
      // Ignore chatty events that never move windows.
      var n = event.name
      if (n === "activelayout" || n === "screencast" || n === "bell" || n === "urgent") return
      root.refresh()
      root.burstLeft = 4
      burst.restart()
    }
  }

  // Safety poll: tiled resizes don't emit events. Faster while groups are on
  // screen.
  Timer {
    interval: root.groupsShown ? Math.max(100, settings.pollMs) : 3000
    repeat: true
    running: true
    onTriggered: root.refresh()
  }

  // Drags don't emit events either, and a floating window dragged over top-layer
  // tabs has to cover them right away. So while such a window is on screen (or a
  // floating group, whose tabs move with it), check positions often enough to
  // notice a drag, and faster than the screen refreshes while something moves.
  property bool tracking: false
  property bool moving: false
  property string lastFloats: ""
  Timer {
    interval: root.moving ? 8 : 50
    repeat: true
    running: root.tracking
    onTriggered: root.track()
  }
  Timer {
    id: movingStopped
    interval: 1000
    onTriggered: root.moving = false
  }

  // What's drawn is always a frame or two behind the window, so an exact cutout
  // would leave a sliver of tab on top of a moving window. While a window moves,
  // cut out a little more than it covers, plus how far each edge can get before
  // the next cutout shows.
  readonly property int padMargin: 16
  readonly property real padSeconds: 0.06
  readonly property int padHoldMs: 100
  property bool padded: false
  property var motion: ({})   // { address: { edges, changed, steps: [{ t, speeds }] } }

  // How much to grow a window's cutout on each side: [left, top, right, bottom],
  // or null if it isn't moving.
  function motionPad(address, box) {
    var now = Date.now()
    // Measured outward, so a growing number means that edge moves outward.
    var edges = [-box.x, -box.y, box.x + box.w, box.y + box.h]
    var m = motion[address]
    if (!m) { motion[address] = { edges: edges, changed: now, steps: [] }; return null }
    if (edges.some((e, i) => e !== m.edges[i])) {
      var seconds = Math.min(50, Math.max(16, now - m.changed)) / 1000
      m.steps.push({ t: now, speeds: edges.map((e, i) => (e - m.edges[i]) / seconds) })
      m.edges = edges
      m.changed = now
    }
    m.steps = m.steps.filter(s => now - s.t < padHoldMs)
    if (m.steps.length === 0) return null
    return edges.map((e, i) =>
      Math.round(padMargin + padSeconds * Math.max(0, ...m.steps.map(s => s.speeds[i]))))
  }

  Component.onCompleted: refresh()

  // Height of the title bar the hyprbars plugin draws above a window (inside its
  // border), or 0. Hyprland reports neither the bar nor the rule that turns it
  // off, so this follows Omarchy's rules: bars go on floating windows with the
  // plugin's tag, except `noTitlebarClasses` and picture-in-picture.
  function titlebarHeight(c, o) {
    if (!o.titlebars) return 0
    var tags = (c.tags || []).map(t => t.replace(/\*$/, ""))
    if (o.titlebarTag && (!c.floating || tags.indexOf(o.titlebarTag) === -1)) return 0
    if (tags.indexOf("pip") !== -1) return 0
    try {
      if (settings.noTitlebarClasses !== ""
          && new RegExp("^(?:" + settings.noTitlebarClasses + ")$").test(c.class)) return 0
    } catch (e) { console.warn("hypr-grouptabs: noTitlebarClasses:", e) }
    return o.titlebarHeight
  }

  // Keeps the windows that draw scratchpad tabs where they belong: on their
  // workspace, filling the monitor, and below all other floating windows.
  function placeOwnWindows(clients) {
    clients.forEach((c, i) => {
      if (c.class !== ownClass || c.title.indexOf(ownTitle) !== 0) return
      var workspace = c.title.slice(ownTitle.length)
      var area = specialAreas[workspace]
      if (!area) return
      var target = "window = \"address:" + c.address + "\""
      if (c.workspace.name !== workspace) {
        Hyprland.dispatch("hl.dsp.window.move({ workspace = " + JSON.stringify(workspace)
                          + ", follow = false, " + target + " })")
        refresh()
        return
      }
      if (c.size[0] !== area.w || c.size[1] !== area.h)
        Hyprland.dispatch("hl.dsp.window.resize({ x = " + area.w + ", y = " + area.h + ", " + target + " })")
      if (c.at[0] !== area.x || c.at[1] !== area.y)
        Hyprland.dispatch("hl.dsp.window.move({ x = " + area.x + ", y = " + area.y + ", " + target + " })")
      if (clients.some((f, j) => j < i && f.floating && f.workspace.name === workspace))
        Hyprland.dispatch("hl.dsp.window.alter_zorder({ mode = \"bottom\", " + target + " })")
    })
  }

  // Works out groups, strips and covers from `desktop`.
  function layoutGroups() {
    var o = root.desktop.options
    var data = { monitors: root.desktop.monitors, frames: root.desktop.frames,
                 clients: root.desktop.clients.filter(c => c.class !== root.ownClass) }
    if (!o.enabled || o.stacked) {
      root.groups = []
      root.lastGroupsJson = ""
      root.specialWorkspaces = []
      root.groupsShown = false
      root.tracking = false
      return
    }

    var extents = o.gapsOut * (1 + o.keepUpperGap) + o.indicatorHeight + o.indicatorGap
                  + ((o.gradients || o.renderTitles) ? o.height : 0)

    var monitors = {}
    for (var m of data.monitors) monitors[m.id] = m

    // A window's outer box: border, title bar and (if grouped) tab strip.
    function outerBox(c) {
      var frame = data.frames[c.address] || { border: 0, rounding: 0 }
      var b = frame.border
      var rounding = frame.rounding
      var above = b + root.titlebarHeight(c, o) + (c.grouped.length > 0 ? extents : 0)
      return { x: c.at[0] - b, y: c.at[1] - above,
               w: c.size[0] + 2 * b, h: c.size[1] + above + b,
               r: rounding > 0 ? rounding + b : 0 }
    }

    var byAddress = {}
    var stacking = {}
    var floats = []
    var fullscreenWs = {}   // by name: special workspaces have no id
    for (var i = 0; i < data.clients.length; i++) {
      var c = data.clients[i]
      byAddress[c.address] = c
      stacking[c.address] = i
      if (c.floating && c.visible && c.mapped && !c.hidden) floats.push(c)
      if (c.fullscreen === 2 || c.fullscreen === 3) fullscreenWs[c.workspace.name] = c.address
    }

    // Whether floating window f is drawn above group member c. Hyprland draws
    // tiled, then floating, then pinned windows, each in list order.
    function isAbove(f, c) {
      if (f.address === c.address || f.monitor !== c.monitor) return false
      if (f.pinned !== c.pinned) return f.pinned
      if (!f.pinned && f.workspace.name !== c.workspace.name) return false
      return !c.floating || stacking[f.address] > stacking[c.address]
    }

    var pads = {}
    for (var f of floats) pads[f.address] = root.motionPad(f.address, outerBox(f))
    for (var a in root.motion) if (pads[a] === undefined) delete root.motion[a]
    root.padded = Object.values(pads).some(p => p !== null)

    var seen = {}
    var out = []
    var strips = {}
    var covers = {}
    var specialAreas = {}
    var shown = false
    var floatBoxes = []
    for (var c of data.clients) {
      if (!c.grouped || c.grouped.length === 0 || !c.visible || !c.mapped || c.hidden) continue
      var key = c.grouped.join(",")
      if (seen[key]) continue
      seen[key] = true

      var mon = monitors[c.monitor]
      if (!mon) continue
      var special = mon.specialWorkspace && mon.specialWorkspace.name ? mon.specialWorkspace.name : ""
      var onSpecial = special !== "" && c.workspace.name === special
      var onActive = special === "" && c.workspace.name === mon.activeWorkspace.name
      // Scratchpad tabs are part of their workspace, so keep them ready while
      // it's closed: then they open and close with it.
      var inSpecial = c.workspace.name.indexOf("special:") === 0 && !c.floating
      if (onSpecial || onActive) shown = true
      else if (!inSpecial) continue

      var layer = c.floating ? "top" : inSpecial ? "special" : "bottom"
      // A fullscreen window on this workspace either covers the group or is
      // the group (Hyprland hides the bar then): draw nothing.
      if (fullscreenWs[c.workspace.name]) continue

      var box = outerBox(c)
      var boxX = box.x - mon.x
      var boxY = box.y - mon.y
      var boxW = box.w
      var top = boxY + o.gapsOut * o.keepUpperGap
      var bottom = boxY + extents - o.gapsOut

      var tabs = []
      var focused = false
      for (var addr of c.grouped) {
        var w = byAddress[addr]
        if (!w) continue
        if (w.focusHistoryID === 0) focused = true
        tabs.push({ address: addr, title: w.title || w.class || "", cls: w.class || "",
                    current: addr === c.address })
      }

      if (layer === "special") {
        var turned = mon.transform % 2 === 1
        specialAreas[c.workspace.name] = {
          x: mon.x, y: mon.y,
          w: Math.round((turned ? mon.height : mon.width) / mon.scale),
          h: Math.round((turned ? mon.width : mon.height) / mon.scale)
        }
      }

      out.push({ key: key, monitor: mon.name, workspace: c.workspace.name, layer: layer, gapsIn: o.gapsIn,
                 focused: focused, tabs: tabs })
      var strip = { x: boxX, y: top + settings.yOffset, w: boxW, h: Math.max(1, bottom - top) }
      strips[key] = strip

      // The top layer is above every window, so cut out what windows stacked
      // above this group should cover.
      if (layer !== "top") continue
      if (c.floating) floatBoxes.push(box)
      var cuts = []
      for (var f of floats) {
        if (!isAbove(f, c)) continue
        var fb = outerBox(f)
        floatBoxes.push(fb)
        var pad = pads[f.address] || [0, 0, 0, 0]
        var cut = { x: fb.x - mon.x - strip.x - pad[0], y: fb.y - mon.y - strip.y - pad[1],
                    w: fb.w + pad[0] + pad[2], h: fb.h + pad[1] + pad[3], r: fb.r }
        if (cut.x < strip.w && cut.x + cut.w > 0 && cut.y < strip.h && cut.y + cut.h > 0) cuts.push(cut)
      }
      if (cuts.length > 0) covers[key] = cuts
    }

    root.groupsShown = shown
    if (JSON.stringify(specialAreas) !== JSON.stringify(root.specialAreas)) root.specialAreas = specialAreas
    var specials = Object.keys(specialAreas).sort()
    if (specials.join() !== root.specialWorkspaces.join()) root.specialWorkspaces = specials
    root.placeOwnWindows(root.desktop.clients)

    root.tracking = floatBoxes.length > 0
    var floatsJson = JSON.stringify(floatBoxes)
    if (floatsJson !== root.lastFloats) {
      root.lastFloats = floatsJson
      root.moving = root.tracking
      if (root.moving) movingStopped.restart()
    }

    if (JSON.stringify(strips) !== JSON.stringify(root.strips)) root.strips = strips
    if (JSON.stringify(covers) !== JSON.stringify(root.covers)) root.covers = covers

    var json = JSON.stringify(out)
    if (json !== root.lastGroupsJson) {
      root.lastGroupsJson = json
      root.groups = out
    }
  }
  property string lastGroupsJson: ""

  // ---- Icons ----------------------------------------------------------------

  property var iconCache: ({})
  property var iconIndex: ({})
  property int iconSerial: 0

  // Desktop entries load asynchronously; re-resolve icons when they change.
  Connections {
    target: DesktopEntries.applications
    function onValuesChanged() {
      root.iconCache = {}
      root.iconSerial++
    }
  }

  Process {
    id: iconIndexProc
    command: ["bash", root.repoDir + "/scripts/icon-index.sh"]
    running: true
    stdout: StdioCollector { id: iconIndexOut }
    onExited: {
      var map = {}
      for (var line of iconIndexOut.text.split("\n")) {
        var tab = line.indexOf("\t")
        if (tab > 0) map[line.slice(0, tab)] = line.slice(tab + 1)
      }
      root.iconIndex = map
      root.iconCache = {}
      root.iconSerial++
    }
  }

  function stripBrowser(s) {
    return String(s || "").toLowerCase().replace(/^(msedge|chrome|chromium|brave|vivaldi)-/, "")
  }

  function entryIcon(entry) {
    if (!entry || !entry.icon) return ""
    var icon = String(entry.icon)
    if (icon.charAt(0) === "/") return "file://" + icon
    if (iconIndex[icon]) return "file://" + iconIndex[icon]
    return Quickshell.iconPath(icon, true)
  }

  function iconFor(cls, title) {
    var key = cls + "\u0000" + (title || "")
    if (iconCache[key] !== undefined) return iconCache[key]
    var result = ""
    var lower = String(cls).toLowerCase()
    var bare = stripBrowser(cls)
    var apps = DesktopEntries.applications.values
    // 1. Desktop entry whose StartupWMClass matches (web apps launched in a
    //    different Chromium browser match on the part after the prefix).
    for (var i = 0; i < apps.length && !result; i++) {
      var sc = String(apps[i].startupClass || "").toLowerCase()
      if (sc && (sc === lower || stripBrowser(sc) === bare)) result = entryIcon(apps[i])
    }
    // 2. Desktop entry with the same id.
    if (!result) {
      var e = DesktopEntries.byId(cls)
      if (e) result = entryIcon(e)
    }
    // 3. Heuristic lookup, only if the id it found is related.
    if (!result) {
      var g = DesktopEntries.heuristicLookup(cls)
      var gid = g ? String(g.id || "").toLowerCase() : ""
      if (gid && (gid.indexOf(lower) !== -1 || lower.indexOf(gid) !== -1)) result = entryIcon(g)
    }
    // 4. Themed icon named after the class, then the browser for web apps.
    if (!result) result = Quickshell.iconPath(cls, true)
    if (!result && /^msedge-/i.test(cls)) result = Quickshell.iconPath("microsoft-edge", true)
    if (!result && /^(chrome|chromium)-/i.test(cls)) result = Quickshell.iconPath("google-chrome", true)
    if (!result && /^brave-/i.test(cls)) result = Quickshell.iconPath("brave-browser", true)
    // 5. Generic classes (Omarchy TUIs run as TUI.tile/TUI.float): try the
    //    first word of the title, e.g. "btop".
    if (!result && title) {
      var word = String(title).split(/[\s:@]/)[0].toLowerCase()
      if (word && iconIndex[word]) result = "file://" + iconIndex[word]
      else if (word) result = Quickshell.iconPath(word, true)
    }

    // Mutate in place: reassigning would re-trigger every icon binding.
    iconCache[key] = result
    return result
  }

  // ---- Drawing --------------------------------------------------------------

  // One group's tabs.
  Component {
    id: groupTabs

    Item {
      id: groupItem
      required property var modelData
      readonly property var strip: root.strips[modelData.key] || { x: 0, y: 0, w: 0, h: 0 }
      x: strip.x
      y: strip.y
      width: strip.w
      height: strip.h

      // Cut out the areas covered by windows above this group.
      readonly property var covers: root.covers[modelData.key] || []
      layer.enabled: covers.length > 0
      layer.effect: MultiEffect {
        maskEnabled: true
        maskInverted: true
        maskThresholdMin: 0.5
        maskSpreadAtMin: 1
        maskSource: coverMask
      }

      Item {
        id: coverMask
        anchors.fill: parent
        visible: false
        layer.enabled: groupItem.covers.length > 0

        Repeater {
          model: groupItem.covers
          Rectangle {
            required property var modelData
            x: modelData.x
            y: modelData.y
            width: modelData.w
            height: modelData.h
            radius: modelData.r
            color: "black"
          }
        }
      }

      readonly property int count: modelData.tabs.length
      readonly property real tabWidth: (width - modelData.gapsIn * (count - 1)) / Math.max(1, count)

      Repeater {
        model: groupItem.modelData.tabs

        Rectangle {
          id: tab
          required property var modelData
          required property int index
          readonly property bool current: modelData.current
          readonly property bool focusedTab: current && groupItem.modelData.focused

          x: Math.round(index * (groupItem.tabWidth + groupItem.modelData.gapsIn))
          width: Math.round(groupItem.tabWidth)
          height: groupItem.height
          radius: settings.radius
          color: focusedTab ? settings.focusedTabColor : current ? settings.currentTabColor : settings.tabColor
          border.width: current ? 1 : 0
          border.color: focusedTab ? settings.focusedTabBorderColor : settings.currentTabBorderColor

          // Underline marker on the current tab.
          Rectangle {
            visible: tab.current && settings.underlineHeight > 0
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            anchors.leftMargin: settings.radius
            anchors.rightMargin: settings.radius
            height: settings.underlineHeight
            radius: height / 2
            color: tab.focusedTab ? settings.focusedTabBorderColor : settings.currentTabBorderColor
          }

          Row {
            id: content
            anchors.centerIn: parent
            width: Math.min(implicitWidth, parent.width - 16)
            spacing: 6

            Rectangle {
              visible: settings.showDot && tab.current
              anchors.verticalCenter: parent.verticalCenter
              width: settings.dotSize
              height: settings.dotSize
              radius: settings.dotSize / 2
              color: tab.focusedTab ? settings.focusedDotColor : settings.currentDotColor
            }

            Image {
              id: icon
              visible: settings.showIcons && status === Image.Ready
              anchors.verticalCenter: parent.verticalCenter
              width: settings.iconSize
              height: settings.iconSize
              sourceSize: Qt.size(settings.iconSize * 2, settings.iconSize * 2)
              fillMode: Image.PreserveAspectFit
              smooth: true
              asynchronous: true
              source: settings.showIcons && root.iconSerial >= 0 ? root.iconFor(tab.modelData.cls, tab.modelData.title) : ""
            }

            Text {
              id: label
              anchors.verticalCenter: parent.verticalCenter
              text: tab.modelData.title
              color: tab.focusedTab ? settings.focusedTabTextColor
                   : tab.current ? settings.currentTabTextColor : settings.tabTextColor
              font.pixelSize: settings.fontSize + 2
              font.family: settings.fontFamily !== "" ? settings.fontFamily : Qt.application.font.family
              font.bold: tab.current
              elide: Text.ElideRight
              width: Math.min(implicitWidth,
                              tab.width - 16
                              - (settings.showDot && tab.current ? settings.dotSize + 6 : 0)
                              - (icon.visible ? settings.iconSize + 6 : 0))
            }
          }
        }
      }
    }
  }

  // Where the tabs go depends on what has to be able to cover them:
  //
  // - Tiled groups on normal workspaces: the bottom layer, under all windows.
  //   They show through Hyprland's transparent bar strip.
  // - Tiled groups on special workspaces (scratchpads): a see-through window on
  //   that workspace, kept below its other floating windows. Layers can't do
  //   this, as they're either below or above the whole workspace. The window
  //   rule in hypr/grouptabs.lua makes it ignore clicks and focus.
  // - Floating groups: the top layer, with what covers them cut out.
  //
  // Hyprland does the stacking for all but floating groups.
  Variants {
    model: root.specialWorkspaces

    FloatingWindow {
      id: specialWin
      required property string modelData
      readonly property var area: root.specialAreas[modelData] || { x: 0, y: 0, w: 1, h: 1 }
      title: root.ownTitle + modelData
      color: "transparent"
      implicitWidth: area.w
      implicitHeight: area.h
      mask: Region {}

      // Closed from outside, such as by a "close all windows" shortcut.
      onClosed: reopen.start()
      Timer {
        id: reopen
        interval: 500
        onTriggered: {
          specialWin.visible = false
          specialWin.visible = true
        }
      }

      Repeater {
        model: root.groups.filter(g => g.layer === "special" && g.workspace === specialWin.modelData)
        delegate: groupTabs
      }
    }
  }

  Variants {
    model: Quickshell.screens

    Scope {
      id: perScreen
      required property var modelData

      Variants {
        model: ["bottom", "top"]

        PanelWindow {
          id: layerWin
          required property string modelData
          screen: perScreen.modelData
          color: "transparent"
          anchors { top: true; bottom: true; left: true; right: true }
          exclusionMode: ExclusionMode.Ignore
          WlrLayershell.namespace: "hypr-grouptabs-" + modelData
          WlrLayershell.layer: modelData === "top" ? WlrLayer.Top : WlrLayer.Bottom
          WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
          mask: Region {}

          readonly property var myGroups: root.groups.filter(g => g.monitor === perScreen.modelData.name
                                                              && g.layer === layerWin.modelData)
          visible: myGroups.length > 0

          Repeater {
            model: layerWin.myGroups
            delegate: groupTabs
          }
        }
      }
    }
  }
}
