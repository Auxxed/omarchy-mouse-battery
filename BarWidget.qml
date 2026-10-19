import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Services.UPower
import qs.Ui
import "Logic.js" as Logic

// Mice and headsets come from UPower. The Corsair HS80 never shows up there,
// so a short reader talks to its vendor HID interface (receiver or USB
// cable), and a second one reads and sets a Logitech mouse's DPI. One
// instance, the first in moduleWidgets, runs both readers and copies results
// to the others, so the bars on several monitors never poll or write the
// same receiver at once. The decisions live in Logic.js, which has tests.
BarWidget {
  id: root
  moduleName: "auxxed.mouse-battery"

  readonly property string mouseGlyph: "\u{F037D}"
  readonly property string headsetGlyph: "\u{F02CE}"
  readonly property string chargeGlyph: "\u{F0241}"
  readonly property int lowPercent: Logic.lowPercent(setting("lowPercent", Logic.LOW_DEFAULT))
  readonly property bool notifyLow: setting("notifyLow", true) !== false
  readonly property bool notifyFull: setting("notifyFull", true) !== false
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
  readonly property string setupScript: pluginDir + "/setup-battery.sh"
  readonly property bool canRunSetup: Logic.safeScriptPath(setupScript)

  // DPI state from logi-dpi.py. dpiMin/dpiMax come from the mouse itself so
  // presets outside its range never reach the dropdown. dpiOnboard is 1 on
  // the mouse's own profile, 0 in host mode, -1 when unknown. dpiState is
  // "" until the first read, then "ready", "noaccess", "off" (asleep) or
  // "none" (no Logitech mouse with adjustable DPI), which hides the picker.
  property int dpi: -1
  property int dpiMin: 0
  property int dpiMax: 0
  property int dpiOnboard: -1
  property bool dpiBusy: false
  property string dpiState: ""
  property var pendingDpiArgs: null
  readonly property var dpiPresets: Logic.dpiPresets(setting("dpiPresets", Logic.PRESETS_DEFAULT))
  readonly property var dpiOptions: Logic.dpiOptions(dpiPresets, dpi, dpiMin, dpiMax)

  function stateName(s) {
    if (s === UPowerDeviceState.Charging) return "charging"
    if (s === UPowerDeviceState.FullyCharged) return "full"
    if (s === UPowerDeviceState.PendingCharge) return "pending"
    if (s === UPowerDeviceState.Empty) return "empty"
    if (s === UPowerDeviceState.Discharging || s === UPowerDeviceState.PendingDischarge) return "discharging"
    return "unknown"
  }

  // Mice and headsets as plain objects for Logic.js. Reading each property
  // here makes the binding follow UPower's change signals.
  readonly property var upDevices: {
    var list = UPower.devices && UPower.devices.values ? UPower.devices.values : []
    var out = []
    for (var i = 0; i < list.length; i++) {
      var d = list[i]
      if (!d) continue
      var kind = d.type === UPowerDeviceType.Mouse ? "mouse"
        : (d.type === UPowerDeviceType.Headset || d.type === UPowerDeviceType.Headphones) ? "headset" : ""
      if (kind === "") continue
      out.push({
        kind: kind,
        present: d.isPresent === true,
        ready: d.ready !== false,
        percentage: d.percentage,
        state: stateName(d.state),
        model: d.model
      })
    }
    return out
  }

  readonly property var mouse: Logic.lowest(upDevices, "mouse")
  readonly property int percent: mouse ? mouse.percent : -1
  readonly property bool charging: mouse ? Logic.onCharger(mouse.state) : false
  readonly property bool mouseDone: mouse !== null && (mouse.state === "full" || (charging && percent >= 100))
  readonly property string mouseName: (mouse && mouse.model) || "Mouse"

  // UPower drops a switched-off mouse to an untyped device, so the last
  // reading is kept for the panel.
  property int mouseLast: -1
  property string mouseLastModel: ""

  // The HS80 reader's last answer.
  property int hsPercent: -1
  property bool hsCharging: false
  property bool hsFull: false
  property bool hsWired: false
  property int hsMisses: 0
  property int hsLast: -1
  // "" while reading or answering, "off" when the receiver has no headset,
  // "noaccess" when a headset node is not readable yet, "none" with no
  // HS80 at all.
  property string hsState: ""
  property bool hsBatch: false

  // The headset shown on the bar: the HS80 while it answers, otherwise the
  // UPower headset (Bluetooth and the like) with the least charge.
  readonly property var upHeadset: Logic.lowest(upDevices, "headset")
  readonly property bool hsLive: hsPercent >= 0
  readonly property int headsetPercent: hsLive ? hsPercent : (upHeadset ? upHeadset.percent : -1)
  readonly property bool headsetCharging: hsLive ? hsCharging
    : (upHeadset ? (upHeadset.state === "charging" || upHeadset.state === "pending") : false)
  readonly property bool headsetDone: hsLive
    ? ((hsFull && hsPercent >= 95) || (hsCharging && hsPercent >= 100))
    : (upHeadset !== null && upHeadset.state === "full")
  readonly property string headsetName: hsLive
    ? (hsWired ? "HS80 (USB cable)" : "HS80")
    : ((upHeadset && upHeadset.model) || "Headset")
  readonly property string headsetState: {
    if (headsetDone) return "full"
    if (headsetCharging) return "charging"
    if (headsetPercent <= lowPercent) return "charge it"
    if (hsLive && hsWired) return "on cable"
    return "in use"
  }

  property bool mouseWarned: false
  property bool headsetWarned: false
  property bool mouseFilling: false
  property bool headsetFilling: false

  readonly property bool mouseLow: percent >= 0 && percent <= lowPercent && !charging
  readonly property bool headsetLow: headsetPercent >= 0 && headsetPercent <= lowPercent
    && !headsetCharging && !headsetDone
  readonly property bool low: mouseLow || headsetLow
  readonly property bool needsAccess: hsState === "noaccess" || dpiState === "noaccess"

  readonly property string label: {
    var parts = []
    if (percent >= 0)
      parts.push(Logic.chip(mouseGlyph, percent, charging, vertical, chargeGlyph))
    if (headsetPercent >= 0)
      parts.push(Logic.chip(headsetGlyph, headsetPercent, headsetCharging || headsetDone, vertical, chargeGlyph))
    else if (hsState === "noaccess")
      parts.push(headsetGlyph + (vertical ? "\n?" : " ?"))
    return parts.join(vertical ? "\n" : "  ")
  }

  // Nothing is reporting: the widget stays on the bar as a dimmed glyph, so
  // the panel (last readings, DPI, settings) is still one click away.
  readonly property bool idle: label === ""

  readonly property string tip: {
    if (idle) return "Mouse and headset are off or asleep"
    var lines = []
    if (percent >= 0)
      lines.push(mouseName + "  " + percent + "%  " + Logic.stateWord(mouse.state, percent, lowPercent))
    if (headsetPercent >= 0)
      lines.push(headsetName + "  " + headsetPercent + "%  " + headsetState)
    else if (hsState === "noaccess")
      lines.push("HS80 plugged in but not readable. Open this to allow access.")
    return lines.join("\n")
  }

  // One entry per device for the panel, live or last seen.
  readonly property var devices: {
    var out = []
    if (percent >= 0) {
      out.push({
        glyph: mouseGlyph, name: mouseName, percent: percent,
        status: Logic.stateWord(mouse.state, percent, lowPercent),
        low: mouseLow, charging: charging
      })
    } else if (mouseLastModel !== "" || dpiState === "off") {
      // UPower lost it, or the Logitech receiver says it is paired but
      // not linked.
      out.push({
        glyph: mouseGlyph, name: mouseLastModel || "Mouse", percent: -1,
        status: "Off or asleep" + (mouseLast >= 0 ? ", last seen at " + mouseLast + "%" : "")
          + ". Move it to wake it.",
        low: false, charging: false
      })
    }
    if (headsetPercent >= 0) {
      out.push({
        glyph: headsetGlyph, name: headsetName, percent: headsetPercent,
        status: headsetState, low: headsetLow, charging: headsetCharging || headsetDone
      })
    } else if (hsState === "noaccess") {
      out.push({
        glyph: headsetGlyph, name: "HS80", percent: -1,
        status: "Plugged in, but this account can't read it yet.",
        low: false, charging: false
      })
    } else if (hsState === "off") {
      out.push({
        glyph: headsetGlyph, name: "HS80", percent: -1,
        status: "Off or out of range" + (hsLast >= 0 ? ", last seen at " + hsLast + "%" : ""),
        low: false, charging: false
      })
    }
    return out
  }

  function leader() {
    var items = bar && typeof bar.moduleWidgets === "function"
      ? bar.moduleWidgets(moduleName) : null
    if (!items || !items.length) return root
    return items[0]
  }

  function isLeader() {
    return leader() === root
  }

  function siblings() {
    var items = bar && typeof bar.moduleWidgets === "function"
      ? bar.moduleWidgets(moduleName) : null
    var out = []
    if (!items) return out
    for (var i = 0; i < items.length; i++)
      if (items[i] && items[i] !== root) out.push(items[i])
    return out
  }

  // Takes every HS80 field at once, so the low and full tracking never sees
  // a half-applied reading (charging cleared before full is set).
  function applyHeadset(pct, isCharging, isFull, isWired, misses, last, state) {
    hsBatch = true
    hsCharging = isCharging
    hsFull = isFull
    hsWired = isWired
    hsPercent = pct
    hsMisses = misses
    hsLast = last
    hsState = state
    hsBatch = false
    trackHeadset()
  }

  function publishHeadset() {
    var items = siblings()
    for (var i = 0; i < items.length; i++)
      items[i].applyHeadset(hsPercent, hsCharging, hsFull, hsWired, hsMisses, hsLast, hsState)
  }

  function publishDpi() {
    var items = siblings()
    for (var i = 0; i < items.length; i++) {
      var item = items[i]
      item.dpi = dpi
      item.dpiMin = dpiMin
      item.dpiMax = dpiMax
      item.dpiOnboard = dpiOnboard
      item.dpiBusy = dpiBusy
      item.dpiState = dpiState
    }
  }

  function refreshHeadset() {
    var lead = leader()
    if (lead !== root) {
      lead.refreshHeadset()
      return
    }
    if (proc.running) return
    proc.running = true
  }

  function trackMouse() {
    var low = Logic.trackLow(mouseWarned, percent, charging, lowPercent)
    mouseWarned = low.warned
    if (low.notify && notifyLow && isLeader())
      sendNotice(true, "Mouse battery low", "At " + percent + "%. Time to put it on the charger.")
    var full = Logic.trackFull(mouseFilling, percent, charging, mouseDone)
    mouseFilling = full.filling
    if (full.notify && notifyFull && isLeader())
      sendNotice(true, "Mouse charged", "Full. You can unplug it.")
  }

  function trackHeadset() {
    if (hsBatch) return
    var onCharger = headsetCharging || headsetDone
    var low = Logic.trackLow(headsetWarned, headsetPercent, onCharger, lowPercent)
    headsetWarned = low.warned
    if (low.notify && notifyLow && isLeader())
      sendNotice(false, "Headset battery low", "At " + headsetPercent + "%. Time to put it on the charger.")
    var full = Logic.trackFull(headsetFilling, headsetPercent, onCharger, headsetDone)
    headsetFilling = full.filling
    if (full.notify && notifyFull && isLeader())
      sendNotice(false, "Headset charged", "Full. You can unplug it.")
  }

  function sendNotice(isMouse, headline, body) {
    Quickshell.execDetached([
      "/usr/bin/omarchy-notification-send",
      "-g", isMouse ? mouseGlyph : headsetGlyph,
      "-u", "normal",
      headline,
      body
    ])
  }

  onPercentChanged: {
    if (percent >= 0) {
      mouseLast = percent
      mouseLastModel = mouseName
    }
    trackMouse()
  }
  onChargingChanged: trackMouse()
  onMouseDoneChanged: trackMouse()
  onHeadsetPercentChanged: trackHeadset()
  onHeadsetChargingChanged: trackHeadset()
  onHeadsetDoneChanged: trackHeadset()
  onLowPercentChanged: {
    trackMouse()
    trackHeadset()
  }

  // Settings changed from the panel. The whole entry is written back, the
  // same way auxxed.lights does it, so keys this widget does not know about
  // survive.
  function saveSettings(values) {
    var entry = { id: moduleName }
    var src = settings || {}
    for (var key in src) if (key !== "id") entry[key] = src[key]
    for (var name in values) entry[name] = values[name]
    settings = entry
    if (bar && bar.shell && typeof bar.shell.updateEntryInline === "function")
      bar.shell.updateEntryInline(moduleName, entry)
  }

  function saveDpiPresets(values) {
    saveSettings({ dpiPresets: Logic.dpiPresets(values) })
  }

  // Opens a terminal that installs the udev rules (it asks for the admin
  // password), then re-reads every few seconds until access shows up.
  function runSetup() {
    if (!canRunSetup) return
    Quickshell.execDetached([
      "/usr/bin/omarchy-launch-floating-terminal-with-presentation",
      "/usr/bin/bash " + setupScript
    ])
    var lead = leader()
    lead.setupPolls = 0
    lead.setupWatchRunning = true
  }

  property int setupPolls: 0
  property bool setupWatchRunning: false

  Timer {
    interval: 5000
    repeat: true
    running: root.setupWatchRunning
    onTriggered: {
      root.setupPolls += 1
      if (!root.needsAccess || root.setupPolls > 36) {
        root.setupWatchRunning = false
        return
      }
      if (root.hsState === "noaccess") root.refreshHeadset()
      if (root.dpiState === "noaccess") root.refreshDpi()
    }
  }

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  // All DPI traffic goes through the leader. A set or onboard request that
  // arrives mid-run waits for the next run; a plain refresh does not.
  function runDpi(args) {
    var lead = leader()
    if (lead !== root) {
      lead.runDpi(args)
      return
    }
    if (dpiProc.running) {
      if (args.length) pendingDpiArgs = args
      return
    }
    dpiProc.command = ["/usr/bin/python3", "-I", "-S", root.dpiHelper].concat(args)
    dpiBusy = true
    publishDpi()
    dpiProc.running = true
  }

  function refreshDpi() {
    runDpi([])
  }

  function setDpi(value) {
    var n = Math.round(Number(value))
    if (!isFinite(n) || n < Logic.DPI_MIN || n > Logic.DPI_MAX) return
    runDpi(["set", String(n)])
  }

  function restoreOnboard() {
    runDpi(["onboard"])
  }

  // The popup coordinator tracks this widget, not the nested panel, so
  // open/close/opened live on this root.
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
    // Siblings may not be registered yet; settle leadership first.
    Qt.callLater(function() {
      if (!root.isLeader()) return
      root.refreshHeadset()
      root.refreshDpi()
    })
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
      root.dpiBusy = false
      root.publishDpi()
      if (root.pendingDpiArgs) {
        var args = root.pendingDpiArgs
        root.pendingDpiArgs = null
        root.runDpi(args)
      }
    }
    onExited: function(exitCode) {
      if (exitCode === 0) return
      root.dpi = -1
      root.dpiOnboard = -1
      root.dpiState = Logic.readerState(exitCode)
      root.publishDpi()
    }
    stdout: SplitParser {
      onRead: function(line) {
        var reading = Logic.parseDpi(line)
        if (!reading) return
        root.dpiMin = reading.min
        root.dpiMax = reading.max
        root.dpiOnboard = reading.onboard
        root.dpi = reading.dpi
        root.dpiState = "ready"
        root.publishDpi()
      }
    }
  }

  Timer {
    id: dpiStallTimer
    interval: 8000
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
      var misses = root.hsMisses + 1
      var state = Logic.readerState(exitCode)
      if (misses >= 3) {
        var last = root.hsPercent >= 0 ? root.hsPercent : root.hsLast
        root.applyHeadset(-1, false, false, false, misses, last, state)
      } else {
        root.applyHeadset(root.hsPercent, root.hsCharging, root.hsFull,
          root.hsWired, misses, root.hsLast, state)
      }
      root.publishHeadset()
    }
    stdout: SplitParser {
      onRead: function(line) {
        var reading = Logic.parseHeadset(line)
        if (!reading) return
        root.applyHeadset(reading.percent, reading.charging, reading.full,
          reading.wired, 0, reading.percent, "")
        root.publishHeadset()
      }
    }
  }

  Timer {
    id: stallTimer
    interval: 6000
    onTriggered: proc.signal(15)
  }

  Timer {
    interval: Logic.headsetPollMs(root.hsMisses, root.hsState)
    running: true
    repeat: true
    onTriggered: if (root.isLeader()) root.refreshHeadset()
  }

  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: root.idle ? root.mouseGlyph : root.label
    tooltipText: root.tip
    dimmed: root.idle
    active: root.low
    onPressed: function(b) {
      if (b === Qt.LeftButton) root.togglePanel()
    }
  }
}
