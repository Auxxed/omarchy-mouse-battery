import QtQuick
import Quickshell.Io
import Quickshell.Services.UPower
import qs.Ui

// Mouse charge comes from UPower. The HS80 receiver does not, so a short
// reader talks to its vendor HID interface and this file only formats the
// number that comes back.
BarWidget {
  id: root
  moduleName: "auxxed.mouse-battery"

  readonly property string mouseGlyph: "\u{F037D}"
  readonly property string headsetGlyph: "\u{F02CE}"
  readonly property int lowPercent: {
    var n = Number(setting("lowPercent", 20))
    if (!isFinite(n)) return 20
    n = Math.round(n)
    if (n < 1 || n > 99) return 20
    return n
  }
  readonly property string pluginDir: {
    var url = String(Qt.resolvedUrl("."))
    if (url.indexOf("file://") === 0)
      url = url.slice(7)
    if (url.length && url.charAt(url.length - 1) === "/")
      url = url.slice(0, url.length - 1)
    return url
  }
  readonly property string helper: pluginDir + "/bin/hs80-battery.py"
  readonly property string dpiHelper: pluginDir + "/bin/logi-dpi.py"

  // DPI state from logi-dpi.py. dpiMin/dpiMax come from the mouse itself so
  // presets outside its range never reach the dropdown.
  property int dpi: -1
  property int dpiMin: 0
  property int dpiMax: 0
  property string dpiNote: ""
  property int pendingDpi: -1
  readonly property var dpiPresets: {
    var raw = setting("dpiPresets", [400, 800, 1200, 1600, 2400, 3200, 6400])
    var out = []
    if (!raw || typeof raw.length !== "number") return out
    for (var i = 0; i < raw.length && out.length < 24; i++) {
      var n = Math.round(Number(raw[i]))
      if (isFinite(n) && n >= 50 && n <= 44000 && out.indexOf(n) < 0) out.push(n)
    }
    return out
  }
  readonly property var dpiOptions: {
    var list = []
    for (var i = 0; i < dpiPresets.length; i++) {
      var n = dpiPresets[i]
      if (dpiMax > 0 && (n < dpiMin || n > dpiMax)) continue
      list.push(n)
    }
    if (dpi > 0 && list.indexOf(dpi) < 0) list.push(dpi)
    list.sort(function(a, b) { return a - b })
    var opts = []
    for (var j = 0; j < list.length; j++)
      opts.push({ value: String(list[j]), label: list[j] + " DPI" })
    return opts
  }

  readonly property var charge: {
    var list = UPower.devices && UPower.devices.values ? UPower.devices.values : []
    var bestPct = 101
    var bestModel = ""
    var bestState = UPowerDeviceState.Unknown
    var found = false
    for (var i = 0; i < list.length; i++) {
      var device = list[i]
      if (!device || device.type !== UPowerDeviceType.Mouse) continue
      var present = device.isPresent === true
      var ready = device.ready !== false
      var raw = Number(device.percentage)
      var state = device.state
      var model = device.model
      if (!present || !ready || !isFinite(raw) || raw < 0) continue
      var pct = raw <= 1 ? Math.round(raw * 100) : Math.round(raw)
      if (pct < 0 || pct > 100 || pct >= bestPct) continue
      found = true
      bestPct = pct
      bestState = state
      bestModel = String(model || "")
    }
    return {
      found: found,
      percent: found ? bestPct : -1,
      state: bestState,
      model: bestModel
    }
  }

  readonly property int percent: charge.percent
  readonly property bool charging: charge.found && (
    charge.state === UPowerDeviceState.Charging
    || charge.state === UPowerDeviceState.FullyCharged
    || charge.state === UPowerDeviceState.PendingCharge
  )

  property int headsetPercent: -1
  property bool headsetCharging: false
  property bool headsetFull: false
  property int headsetMisses: 0

  function plain(value, maxLen) {
    var text = String(value == null ? "" : value)
    text = text.replace(/[<>&\u0000-\u001F\u007F-\u009F\u200E\u200F\u202A-\u202E\u2066-\u2069]/g, "")
    if (text.length > maxLen) text = text.slice(0, maxLen)
    return text
  }

  function isLeader() {
    var items = bar && typeof bar.moduleWidgets === "function"
      ? bar.moduleWidgets(moduleName) : null
    if (!items || !items.length) return true
    return items[0] === root
  }

  function publishHeadset() {
    var items = bar && typeof bar.moduleWidgets === "function"
      ? bar.moduleWidgets(moduleName) : null
    if (!items) return
    for (var i = 0; i < items.length; i++) {
      var item = items[i]
      if (!item || item === root) continue
      item.headsetPercent = headsetPercent
      item.headsetCharging = headsetCharging
      item.headsetFull = headsetFull
      item.headsetMisses = headsetMisses
    }
  }

  function refreshHeadset() {
    if (!isLeader() || helper === "" || proc.running) return
    proc.running = true
  }

  function stateWord(deviceState, pct, isCharging) {
    if (isCharging && deviceState === UPowerDeviceState.FullyCharged) return "full"
    if (deviceState === UPowerDeviceState.Charging) return "charging"
    if (deviceState === UPowerDeviceState.FullyCharged) return "full"
    if (deviceState === UPowerDeviceState.PendingCharge) return "waiting to charge"
    if (deviceState === UPowerDeviceState.Empty || pct <= lowPercent) return "charge it"
    return "in use"
  }

  readonly property string label: {
    var parts = []
    if (percent >= 0)
      parts.push(vertical ? String(percent) : mouseGlyph + " " + percent + "%")
    if (headsetPercent >= 0)
      parts.push(vertical ? String(headsetPercent) : headsetGlyph + " " + headsetPercent + "%")
    return vertical ? parts.join("\n") : parts.join("  ")
  }

  readonly property string tip: {
    var lines = []
    if (percent >= 0) {
      var name = plain(charge.model, 48)
      if (!name) name = "Mouse"
      lines.push(name + "  " + percent + "%  " + stateWord(charge.state, percent, charging))
    }
    if (headsetPercent >= 0) {
      var headsetState = "in use"
      if (headsetFull && headsetPercent >= 95) headsetState = "full"
      else if (headsetCharging) headsetState = "charging"
      else if (headsetPercent <= lowPercent) headsetState = "charge it"
      lines.push("HS80  " + headsetPercent + "%  " + headsetState)
    }
    return lines.join("\n")
  }

  readonly property bool low: (
    percent >= 0 && percent <= lowPercent && !charging
  ) || (
    headsetPercent >= 0 && headsetPercent <= lowPercent && !headsetCharging && !(headsetFull && headsetPercent >= 95)
  )

  visible: label !== ""
  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  function refreshDpi() {
    if (dpiProc.running) return
    dpiProc.command = ["/usr/bin/python3", "-I", "-S", root.dpiHelper]
    dpiProc.running = true
  }

  function setDpi(value) {
    var n = Math.round(Number(value))
    if (!isFinite(n) || n < 50 || n > 44000) return
    if (dpiProc.running) {
      pendingDpi = n
      return
    }
    dpiProc.command = ["/usr/bin/python3", "-I", "-S", root.dpiHelper, "set", String(n)]
    dpiProc.running = true
  }

  // Bar.findPanelWidget needs open/close/opened on this root; the popup
  // coordinator tracks this widget, not the nested panel.
  property var panelItem: null
  readonly property bool opened: panelItem ? panelItem.opened === true : false
  readonly property bool popoutSwitchClosing: panelItem ? panelItem.popoutSwitchClosing === true : false
  function open() { if (panelItem) panelItem.open() }
  function close() { if (panelItem) panelItem.close() }
  function togglePanel() { if (panelItem) panelItem.toggle() }
  function closeForPopoutSwitch() { if (panelItem) panelItem.closeForPopoutSwitch() }

  function injectPanel() {
    var target = panelLoader.item
    if (!target) return
    panelItem = target
    if ("bar" in target) target.bar = root.bar
    if ("settings" in target) target.settings = root.settings
    if ("anchorItem" in target) target.anchorItem = button
    if ("hostWidget" in target) target.hostWidget = root
  }

  onBarChanged: injectPanel()
  onSettingsChanged: injectPanel()

  Loader {
    id: panelLoader
    active: true
    source: Qt.resolvedUrl("DpiPanel.qml")
    visible: false
    onLoaded: {
      root.injectPanel()
      Qt.callLater(root.injectPanel)
    }
  }

  Component.onCompleted: {
    refreshHeadset()
    refreshDpi()
  }
  Component.onDestruction: {
    if (proc.running) proc.signal(15)
    if (dpiProc.running) dpiProc.signal(15)
  }

  Process {
    id: dpiProc
    clearEnvironment: true
    environment: ({
      "PATH": "/usr/bin",
      "LANG": "C.UTF-8"
    })
    onRunningChanged: {
      if (running) {
        dpiStallTimer.restart()
        return
      }
      dpiStallTimer.stop()
      if (root.pendingDpi > 0) {
        var n = root.pendingDpi
        root.pendingDpi = -1
        root.setDpi(n)
      }
    }
    onExited: function(exitCode) {
      if (exitCode === 0) return
      root.dpi = -1
      root.dpiNote = exitCode === 2
        ? "No access to the Logitech receiver. Run setup-battery.sh once."
        : "Mouse not answering. Wake it and reopen."
    }
    stdout: SplitParser {
      onRead: function(line) {
        if (!line || line.length > 120) return
        var data
        try {
          data = JSON.parse(line)
        } catch (e) {
          return
        }
        if (!data || typeof data !== "object") return
        var n = Math.round(Number(data.dpi))
        if (!isFinite(n) || n < 1 || n > 65535) return
        var lo = Math.round(Number(data.min))
        var hi = Math.round(Number(data.max))
        root.dpiMin = isFinite(lo) && lo > 0 ? lo : 0
        root.dpiMax = isFinite(hi) && hi >= root.dpiMin ? hi : 0
        root.dpi = n
        root.dpiNote = ""
      }
    }
  }

  Timer {
    id: dpiStallTimer
    interval: 4000
    onTriggered: dpiProc.signal(15)
  }

  Process {
    id: proc
    command: ["/usr/bin/python3", "-I", "-S", root.helper]
    clearEnvironment: true
    environment: ({
      "PATH": "/usr/bin",
      "LANG": "C.UTF-8"
    })
    onRunningChanged: {
      if (running) stallTimer.restart()
      else stallTimer.stop()
    }
    onExited: function(exitCode) {
      if (exitCode === 0) return
      root.headsetMisses += 1
      if (root.headsetMisses >= 3) {
        root.headsetPercent = -1
        root.headsetCharging = false
        root.headsetFull = false
      }
      root.publishHeadset()
    }
    stdout: SplitParser {
      onRead: function(line) {
        if (!line || line.length > 80) return
        var data
        try {
          data = JSON.parse(line)
        } catch (e) {
          return
        }
        if (!data || typeof data !== "object") return
        var pct = Number(data.percent)
        if (!isFinite(pct)) return
        pct = Math.round(pct)
        if (pct < 0 || pct > 100) return
        root.headsetPercent = pct
        root.headsetCharging = data.charging === true
        root.headsetFull = data.full === true
        root.headsetMisses = 0
        root.publishHeadset()
      }
    }
  }

  Timer {
    id: stallTimer
    interval: 4000
    onTriggered: proc.signal(15)
  }

  Timer {
    interval: 30000
    running: true
    repeat: true
    onTriggered: root.refreshHeadset()
  }

  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: root.label
    tooltipText: root.tip
    active: root.low || root.opened
    onPressed: function(b) {
      if (b === Qt.LeftButton) root.togglePanel()
    }
  }
}
