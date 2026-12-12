//@ pragma UseQApplication
// hypr-grouptabs: draws Hyprland group tabs with app icons and a dot on the
// current tab, including in groups that don't have focus.
//
// Run with:  qs -p ~/Projects/hypr-grouptabs
//
// Hyprland's own group bar is kept but made invisible (see hypr/grouptabs.lua),
// so it still reserves the strip above each group and still handles clicks.
// This overlay only paints; it never takes input.

import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import Quickshell.Hyprland

ShellRoot {
  id: root

  readonly property string repoDir: Quickshell.shellDir
  readonly property string snapshotScript: repoDir + "/scripts/snapshot.sh"

  // Groups currently on screen, each:
  // { monitor, layer: "top"|"bottom", x, y, w, h, gapsIn, focused,
  //   tabs: [{ address, title, cls, current }] }
  property var groups: []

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

  property bool snapshotQueued: false

  Process {
    id: snapshot
    command: ["bash", root.snapshotScript]
    stdout: StdioCollector { id: snapshotOut }
    onExited: (code, status) => {
      if (code !== 0) return
      try { root.applySnapshot(snapshotOut.text) } catch (e) { console.warn("hypr-grouptabs:", e, e.stack) }
    }
    onRunningChanged: {
      if (!running && root.snapshotQueued) {
        root.snapshotQueued = false
        running = true
      }
    }
  }

  function refresh() {
    if (snapshot.running) snapshotQueued = true
    else snapshot.running = true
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

  // Safety poll: tiled resizes don't emit events. Fast while groups are on
  // screen, slow otherwise.
  Timer {
    interval: root.groups.length > 0 ? Math.max(100, settings.pollMs) : 3000
    repeat: true
    running: true
    onTriggered: root.refresh()
  }

  Component.onCompleted: refresh()

  function applySnapshot(text) {

    var data
    try { data = JSON.parse(text) } catch (e) { return }
    if (!data || !data.clients) return

    var o = data.options || {}
    if (!o.enabled || o.stacked) { root.groups = []; return }

    var extents = o.gapsOut * (1 + o.keepUpperGap) + o.indicatorHeight + o.indicatorGap
                  + ((o.gradients || o.renderTitles) ? o.height : 0)

    var monitors = {}
    for (var m of data.monitors) monitors[m.id] = m

    var byAddress = {}
    var fullscreenWs = {}
    for (var c of data.clients) {
      byAddress[c.address] = c
      if (c.fullscreen === 2 || c.fullscreen === 3) fullscreenWs[c.workspace.id] = c.address
    }

    var seen = {}
    var out = []
    for (var c of data.clients) {
      if (!c.grouped || c.grouped.length === 0 || !c.visible || !c.mapped || c.hidden) continue
      var key = c.grouped.join(",")
      if (seen[key]) continue
      seen[key] = true

      var mon = monitors[c.monitor]
      if (!mon) continue
      var special = mon.specialWorkspace && mon.specialWorkspace.name ? mon.specialWorkspace.name : ""
      var onSpecial = special !== "" && c.workspace.name === special
      var onActive = special === "" && c.workspace.id === mon.activeWorkspace.id
      if (!onSpecial && !onActive) continue

      var layer = (onSpecial || c.floating) ? "top" : "bottom"
      // A fullscreen window on this workspace either covers the group or is
      // the group (Hyprland hides the bar then): draw nothing.
      if (fullscreenWs[c.workspace.id]) continue

      var b = (data.borders && data.borders[c.address] !== undefined) ? data.borders[c.address] : 0
      var boxX = c.at[0] - b - mon.x
      var boxY = c.at[1] - b - extents - mon.y
      var boxW = c.size[0] + 2 * b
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

      out.push({ monitor: mon.name, layer: layer, x: boxX, y: top + settings.yOffset,
                 w: boxW, h: Math.max(1, bottom - top), gapsIn: o.gapsIn,
                 focused: focused, tabs: tabs })
    }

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

  // Two click-through layers per monitor: tiled groups go under windows (they
  // show through Hyprland's transparent bar strip, and floating windows still
  // cover them correctly); floating and special-workspace groups go on top.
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

            Item {
              id: groupItem
              required property var modelData
              x: modelData.x
              y: modelData.y
              width: modelData.w
              height: modelData.h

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
        }
      }
    }
  }
}
