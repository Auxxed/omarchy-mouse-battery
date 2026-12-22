import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Services.UPower
import qs.Ui
import "Logic.js" as Logic

// Three slots: mouse, headset and controller. Each takes the first source
// in its priority order that has a reading:
//   mouse       UPower
//   headset     Corsair HS80 reader, HeadsetControl, UPower
//   controller  Steam Controller reader, UPower
// The readers are short helpers in bin/. One instance, the first in
// moduleWidgets, runs them and copies results to the others, so the bars on
// several monitors never poll or write the same receiver at once. The
// decisions live in Logic.js, which has tests.
BarWidget {
  id: root
  moduleName: "auxxed.mouse-battery"

  readonly property string mouseGlyph: "\u{F037D}"
  readonly property string headsetGlyph: "\u{F02CE}"
  readonly property string controllerGlyph: "\u{F02B4}"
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
  readonly property string accelHelper: pluginDir + "/bin/mouse-accel.py"
  readonly property string controllerHelper: pluginDir + "/bin/steam-controller-battery.py"
  readonly property string headsetControlHelper: pluginDir + "/bin/headsetcontrol-battery.py"
  readonly property string setupScript: pluginDir + "/setup-battery.sh"
  readonly property bool canRunSetup: Logic.safeScriptPath(setupScript)

  // Hyprland pointer acceleration profile ("flat" or "adaptive"), synced
  // across monitors and persisted in ~/.config/hypr/input.lua.
  property string accelProfile: ""
  property bool accelBusy: false
  property var pendingAccelArgs: null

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

  // The readers' last answers, each assigned whole so nothing downstream
  // ever sees a half-applied reading. state is "" while answering, then
  // "off", "noaccess" or "none" (see Logic.readerState).
  property var hs: ({ percent: -1, charging: false, full: false, wired: false, misses: 0, last: -1, state: "" })
  property var hc: ({ percent: -1, charging: false, name: "", state: "" })
  property var sc: ({ percent: -1, charging: false, full: false, misses: 0, last: -1, state: "" })

  function stateName(s) {
    if (s === UPowerDeviceState.Charging) return "charging"
    if (s === UPowerDeviceState.FullyCharged) return "full"
    if (s === UPowerDeviceState.PendingCharge) return "pending"
    if (s === UPowerDeviceState.Empty) return "empty"
    if (s === UPowerDeviceState.Discharging || s === UPowerDeviceState.PendingDischarge) return "discharging"
    return "unknown"
  }

  function kindOf(type) {
    if (type === UPowerDeviceType.Mouse) return "mouse"
    if (type === UPowerDeviceType.Headset || type === UPowerDeviceType.Headphones) return "headset"
    if (type === UPowerDeviceType.GamingInput) return "controller"
    return ""
  }

  // UPower devices as plain objects for Logic.js. Reading each property
  // here makes the binding follow UPower's change signals.
  readonly property var upDevices: {
    var list = UPower.devices && UPower.devices.values ? UPower.devices.values : []
    var out = []
    for (var i = 0; i < list.length; i++) {
      var d = list[i]
      if (!d) continue
      var kind = kindOf(d.type)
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

  readonly property var upMouse: Logic.lowest(upDevices, "mouse")
  readonly property var upHeadset: Logic.lowest(upDevices, "headset")
  readonly property var upController: Logic.lowest(upDevices, "controller")

  // Recent levels of UPower devices that report no state, for the
  // estimated charging check.
  property var history: ({ mouse: [], headset: [], controller: [] })
  function remember(slot, d) {
    var next = {}
    for (var k in history) next[k] = history[k]
    next[slot] = Logic.rememberReading(history[slot], d ? d.percent : -1, Date.now())
    history = next
  }
  onUpMouseChanged: remember("mouse", upMouse)
  onUpHeadsetChanged: remember("headset", upHeadset)
  onUpControllerChanged: remember("controller", upController)

  // A slot's view of one source: percent, charging (on a charger, full
  // included), done (full), name, and an optional status note.
  function fromUPower(d, slot, fallbackName) {
    if (!d) return null
    var estimated = d.state === "unknown" && Logic.risingCharge(history[slot], d.percent)
    return {
      percent: d.percent,
      charging: Logic.onCharger(d.state) || estimated,
      done: d.state === "full" || (Logic.onCharger(d.state) && d.percent >= 100),
      name: d.model || fallbackName,
      note: estimated ? "charging (estimated)" : (d.state === "pending" ? "waiting to charge" : ""),
      estimated: estimated,
      empty: d.state === "empty"
    }
  }

  readonly property var hsSource: hs.percent < 0 ? null : {
    "percent": hs.percent,
    "charging": hs.charging || (hs.full && hs.percent >= 95),
    "done": (hs.full && hs.percent >= 95) || (hs.charging && hs.percent >= 100),
    "name": hs.wired ? "HS80 (USB cable)" : "HS80",
    "note": hs.wired ? "on cable" : "",
    "empty": false
  }
  readonly property var hcSource: hc.percent < 0 ? null : {
    "percent": hc.percent, "charging": hc.charging, "done": false, "name": hc.name, "note": "", "empty": false
  }
  readonly property var scSource: sc.percent < 0 ? null : {
    "percent": sc.percent,
    "charging": sc.charging,
    "done": sc.full,
    "name": "Steam Controller",
    "note": "",
    "empty": false
  }

  readonly property var mouseNow: fromUPower(upMouse, "mouse", "Mouse")
  readonly property var headsetNow: Logic.firstLive([hsSource, hcSource, fromUPower(upHeadset, "headset", "Headset")])
  readonly property var controllerNow: Logic.firstLive([scSource, fromUPower(upController, "controller", "Controller")])

  readonly property var slots: [
    { id: "mouse", glyph: mouseGlyph, label: "Mouse", now: mouseNow },
    { id: "headset", glyph: headsetGlyph, label: "Headset", now: headsetNow },
    { id: "controller", glyph: controllerGlyph, label: "Controller", now: controllerNow }
  ]

  function isLow(now) {
    return !!now && now.percent <= lowPercent && !now.charging && !now.done
  }

  function statusOf(now) {
    if (!now) return ""
    if (now.done) return "full"
    if (now.note === "charging (estimated)" || now.note === "waiting to charge") return now.note
    if (now.charging) return "charging"
    if (now.empty || now.percent <= lowPercent) return "charge it"
    return now.note || "in use"
  }

  readonly property bool low: isLow(mouseNow) || isLow(headsetNow) || isLow(controllerNow)
  readonly property bool needsAccess: hs.state === "noaccess" || dpiState === "noaccess"

  // UPower drops a switched-off mouse to an untyped device, so the last
  // reading is kept for the panel.
  property int mouseLast: -1
  property string mouseLastModel: ""
  onMouseNowChanged: {
    if (mouseNow) {
      mouseLast = mouseNow.percent
      mouseLastModel = mouseNow.name
    }
    track("mouse")
  }
  onHeadsetNowChanged: track("headset")
  onControllerNowChanged: track("controller")
  onLowPercentChanged: {
    track("mouse")
    track("headset")
    track("controller")
  }

  readonly property string label: {
    var parts = []
    for (var i = 0; i < slots.length; i++) {
      var now = slots[i].now
      if (now)
        parts.push(Logic.chip(slots[i].glyph, now.percent, now.charging, vertical, chargeGlyph))
      else if (slots[i].id === "headset" && hs.state === "noaccess")
        parts.push(headsetGlyph + (vertical ? "\n?" : " ?"))
    }
    return parts.join(vertical ? "\n" : "  ")
  }

  // Nothing is reporting: the widget stays on the bar as a dimmed glyph, so
  // the panel (last readings, DPI, settings) is still one click away.
  readonly property bool idle: label === ""

  readonly property string tip: {
    if (idle) return "Mouse, headset and controller are off or asleep"
    var lines = []
    for (var i = 0; i < slots.length; i++) {
      var now = slots[i].now
      if (now) lines.push(now.name + "  " + now.percent + "%  " + statusOf(now))
    }
    if (!headsetNow && hs.state === "noaccess")
      lines.push("HS80 plugged in but not readable. Open this to allow access.")
    return lines.join("\n")
  }

  // One entry per device for the panel, live or last seen.
  readonly property var devices: {
    var out = []
    function row(glyph, now) {
      return { glyph: glyph, name: now.name, percent: now.percent, status: statusOf(now), low: isLow(now), charging: now.charging || now.done }
    }
    function quiet(glyph, name, status) {
      return { glyph: glyph, name: name, percent: -1, status: status, low: false, charging: false }
    }
    if (mouseNow) {
      out.push(row(mouseGlyph, mouseNow))
    } else if (mouseLastModel !== "" || dpiState === "off") {
      // UPower lost it, or the Logitech receiver says it is paired but
      // not linked.
      out.push(quiet(mouseGlyph, mouseLastModel || "Mouse",
        "Off or asleep" + (mouseLast >= 0 ? ", last seen at " + mouseLast + "%" : "") + ". Move it to wake it."))
    }
    if (headsetNow) {
      out.push(row(headsetGlyph, headsetNow))
    } else if (hs.state === "noaccess") {
      out.push(quiet(headsetGlyph, "HS80", "Plugged in, but this account can't read it yet."))
    } else if (hs.state === "off") {
      out.push(quiet(headsetGlyph, "HS80", "Off or out of range" + (hs.last >= 0 ? ", last seen at " + hs.last + "%" : "")))
    }
    if (controllerNow) {
      out.push(row(controllerGlyph, controllerNow))
    } else if (sc.state === "off") {
      out.push(quiet(controllerGlyph, "Steam Controller", "Off or asleep" + (sc.last >= 0 ? ", last seen at " + sc.last + "%" : "")))
    }
    return out
  }

  // ------------------------------------------------------------------ alerts

  // Low and charged alerts per slot, driven by the state machines in
  // Logic.js. Only the leader sends them.
  property var alertState: ({})

  function track(slotId) {
    var now = slotId === "mouse" ? mouseNow : (slotId === "headset" ? headsetNow : controllerNow)
    var st = alertState[slotId] || { warned: false, filling: false }
    var pct = now ? now.percent : -1
    var onCharger = now ? (now.charging || now.done) : false
    var low = Logic.trackLow(st.warned, pct, Logic.confirmedCharger(now), lowPercent)
    var full = Logic.trackFull(st.filling, pct, onCharger, now ? now.done : false)
    var next = {}
    for (var k in alertState) next[k] = alertState[k]
    next[slotId] = { warned: low.warned, filling: full.filling }
    alertState = next
    if (!isLeader()) return
    var title = slotId === "mouse" ? "Mouse" : (slotId === "headset" ? "Headset" : "Controller")
    var glyph = slotId === "mouse" ? mouseGlyph : (slotId === "headset" ? headsetGlyph : controllerGlyph)
    if (low.notify && notifyLow)
      sendNotice(glyph, title + " battery low", "At " + pct + "%. Time to put it on the charger.")
    if (full.notify && notifyFull)
      sendNotice(glyph, title + " charged", "Full. You can unplug it.")
  }

  function sendNotice(glyph, headline, body) {
    Quickshell.execDetached([
      "/usr/bin/omarchy-notification-send",
      "-g", glyph,
      "-u", "normal",
      headline,
      body
    ])
  }

  // -------------------------------------------------------------- leadership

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

  function publish() {
    var items = siblings()
    for (var i = 0; i < items.length; i++) {
      items[i].hs = hs
      items[i].hc = hc
      items[i].sc = sc
    }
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

  function publishAccel() {
    var items = siblings()
    for (var i = 0; i < items.length; i++) {
      items[i].accelProfile = accelProfile
      items[i].accelBusy = accelBusy
    }
  }

  function refreshHeadset() {
    var lead = leader()
    if (lead !== root) {
      lead.refreshHeadset()
      return
    }
    if (!proc.running) proc.running = true
  }

  function refreshController() {
    var lead = leader()
    if (lead !== root) {
      lead.refreshController()
      return
    }
    if (!scProc.running) scProc.running = true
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

  property bool stopping: false
  property int setupPolls: 0
  property bool setupWatchRunning: false

  Timer {
    id: setupWatchTimer
    interval: 5000
    repeat: true
    running: root.setupWatchRunning
    onTriggered: {
      if (!root || root.stopping) return
      root.setupPolls += 1
      if (!root.needsAccess || root.setupPolls > 36) {
        root.setupWatchRunning = false
        return
      }
      if (root.hs.state === "noaccess") root.refreshHeadset()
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

  function runAccel(args) {
    var lead = leader()
    if (lead !== root) {
      lead.runAccel(args)
      return
    }
    if (accelProc.running) {
      if (args.length) pendingAccelArgs = args
      return
    }
    accelProc.command = ["/usr/bin/python3", "-I", "-S", root.accelHelper].concat(args)
    accelBusy = true
    publishAccel()
    accelProc.running = true
  }

  function refreshAccel() {
    runAccel([])
  }

  function setAccel(mode) {
    if (mode !== "flat" && mode !== "adaptive") return
    runAccel(["set", mode])
  }

  function toggleAccel() {
    setAccel(accelProfile === "adaptive" ? "flat" : "adaptive")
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
      if (!root) return
      root.injectPanel()
      // A reload can take the widget apart before this runs.
      Qt.callLater(function() { if (root && typeof root.injectPanel === "function") root.injectPanel() })
    }
  }

  Component.onCompleted: {
    // Siblings may not be registered yet; settle leadership first.
    Qt.callLater(function() {
      if (!root || root.stopping || !root.isLeader()) return
      root.refreshHeadset()
      root.refreshDpi()
      root.refreshAccel()
      root.refreshController()
    })
  }
  Component.onDestruction: {
    stopping = true
    setupWatchTimer.stop()
    dpiStallTimer.stop()
    accelStallTimer.stop()
    stallTimer.stop()
    headsetPollTimer.stop()
    controllerPollTimer.stop()
    if (proc.running) proc.signal(15)
    if (hcProc.running) hcProc.signal(15)
    if (scProc.running) scProc.signal(15)
    if (dpiProc.running) dpiProc.signal(15)
    if (accelProc.running) accelProc.signal(15)
  }

  // ------------------------------------------------------------------ readers

  Process {
    id: dpiProc
    clearEnvironment: true
    environment: ({
      "PATH": "/usr/bin",
      "LANG": "C.UTF-8"
    })
    onRunningChanged: {
      if (!root) return
      if (running) {
        dpiStallTimer.restart()
        return
      }
      dpiStallTimer.stop()
      root.dpiBusy = false
      if (root.stopping) return
      root.publishDpi()
      if (root.pendingDpiArgs) {
        var args = root.pendingDpiArgs
        root.pendingDpiArgs = null
        root.runDpi(args)
      }
    }
    onExited: function(exitCode) {
      if (!root || root.stopping || exitCode === 0) return
      root.dpi = -1
      root.dpiOnboard = -1
      root.dpiState = Logic.readerState(exitCode)
      root.publishDpi()
    }
    stdout: SplitParser {
      onRead: function(line) {
        if (!root || root.stopping) return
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
    onTriggered: if (dpiProc && dpiProc.running) dpiProc.signal(15)
  }

  Process {
    id: accelProc
    onRunningChanged: {
      if (!root) return
      if (running) {
        accelStallTimer.restart()
        return
      }
      accelStallTimer.stop()
      root.accelBusy = false
      if (root.stopping) return
      root.publishAccel()
      if (root.pendingAccelArgs) {
        var args = root.pendingAccelArgs
        root.pendingAccelArgs = null
        root.runAccel(args)
      }
    }
    stdout: SplitParser {
      onRead: function(line) {
        if (!root || root.stopping) return
        var profile = Logic.parseAccel(line)
        if (profile === "") return
        root.accelProfile = profile
        root.publishAccel()
      }
    }
  }

  Timer {
    id: accelStallTimer
    interval: 4000
    onTriggered: if (accelProc && accelProc.running) accelProc.signal(15)
  }

  // Corsair HS80. With no Corsair receiver or cable at all, HeadsetControl
  // gets a turn, so the two never talk to the same device.
  Process {
    id: proc
    command: ["/usr/bin/python3", "-I", "-S", root.helper]
    clearEnvironment: true
    environment: ({
      "PATH": "/usr/bin",
      "LANG": "C.UTF-8"
    })
    onRunningChanged: {
      if (!root) return
      if (running) stallTimer.restart()
      else stallTimer.stop()
    }
    onExited: function(exitCode) {
      if (!root || root.stopping || exitCode === 0) return
      var misses = root.hs.misses + 1
      var state = Logic.readerState(exitCode)
      // A reading survives two misses, so one dropped answer never blanks it.
      root.hs = misses >= 3
        ? { percent: -1, charging: false, full: false, wired: false, misses: misses,
            last: root.hs.percent >= 0 ? root.hs.percent : root.hs.last, state: state }
        : { percent: root.hs.percent, charging: root.hs.charging, full: root.hs.full, wired: root.hs.wired,
            misses: misses, last: root.hs.last, state: state }
      if (state === "none") {
        if (!hcProc.running) hcProc.running = true
      } else if (root.hc.percent >= 0) {
        root.hc = { percent: -1, charging: false, name: "", state: "" }
      }
      root.publish()
    }
    stdout: SplitParser {
      onRead: function(line) {
        if (!root || root.stopping) return
        var reading = Logic.parseHeadset(line)
        if (!reading) return
        root.hs = { percent: reading.percent, charging: reading.charging, full: reading.full,
          wired: reading.wired, misses: 0, last: reading.percent, state: "" }
        root.hc = { percent: -1, charging: false, name: "", state: "" }
        root.publish()
      }
    }
  }

  Timer {
    id: stallTimer
    interval: 6000
    onTriggered: if (proc && proc.running) proc.signal(15)
  }

  Process {
    id: hcProc
    command: ["/usr/bin/python3", "-I", "-S", root.headsetControlHelper]
    clearEnvironment: true
    environment: ({
      "PATH": "/usr/bin",
      "LANG": "C.UTF-8"
    })
    onExited: function(exitCode) {
      if (!root || root.stopping || exitCode === 0) return
      root.hc = { percent: -1, charging: false, name: "", state: Logic.readerState(exitCode) }
      root.publish()
    }
    stdout: SplitParser {
      onRead: function(line) {
        if (!root || root.stopping) return
        var reading = Logic.parseHeadsetControl(line)
        if (!reading) return
        root.hc = { percent: reading.percent, charging: reading.charging, name: reading.name, state: "" }
        root.publish()
      }
    }
  }

  Timer {
    id: headsetPollTimer
    interval: Logic.headsetPollMs(root.hs.misses, root.hs.state)
    running: true
    repeat: true
    onTriggered: if (root && !root.stopping && root.isLeader()) root.refreshHeadset()
  }

  // Steam Controller: a passive, read-only listen for its battery report.
  Process {
    id: scProc
    command: ["/usr/bin/python3", "-I", "-S", root.controllerHelper]
    clearEnvironment: true
    environment: ({
      "PATH": "/usr/bin",
      "LANG": "C.UTF-8"
    })
    onExited: function(exitCode) {
      if (!root || root.stopping || exitCode === 0) return
      var misses = root.sc.misses + 1
      var state = Logic.readerState(exitCode)
      root.sc = misses >= 3
        ? { percent: -1, charging: false, full: false, misses: misses,
            last: root.sc.percent >= 0 ? root.sc.percent : root.sc.last, state: state }
        : { percent: root.sc.percent, charging: root.sc.charging, full: root.sc.full,
            misses: misses, last: root.sc.last, state: state }
      root.publish()
    }
    stdout: SplitParser {
      onRead: function(line) {
        if (!root || root.stopping) return
        var reading = Logic.parseController(line)
        if (!reading) return
        root.sc = { percent: reading.percent, charging: reading.charging, full: reading.full,
          misses: 0, last: reading.percent, state: "" }
        root.publish()
      }
    }
  }

  Timer {
    id: controllerPollTimer
    interval: Logic.controllerPollMs(root.sc.misses, root.sc.state)
    running: true
    repeat: true
    onTriggered: if (root && !root.stopping && root.isLeader()) root.refreshController()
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
