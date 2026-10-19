import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Services.UPower
import qs.Ui

// Mouse charge comes from UPower. The HS80 never shows up there, so a short
// reader talks to its vendor HID interface (receiver or USB cable) and this
// file only formats the number that comes back. One instance, the first in
// moduleWidgets, runs both readers and copies results to the others, so the
// bars on several monitors never poll or write the same receiver at once.
BarWidget {
  id: root
  moduleName: "auxxed.mouse-battery"

  readonly property string mouseGlyph: "\u{F037D}"
  readonly property string headsetGlyph: "\u{F02CE}"
  readonly property string chargeGlyph: "\u{F0241}"
  readonly property int lowPercent: {
    var n = Number(setting("lowPercent", 20))
    if (!isFinite(n)) return 20
    n = Math.round(n)
    if (n < 1 || n > 99) return 20
    return n
  }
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

  // DPI state from logi-dpi.py. dpiMin/dpiMax come from the mouse itself so
  // presets outside its range never reach the dropdown. dpiOnboard is 1 on
  // the mouse's own profile, 0 in host mode, -1 when unknown.
  property int dpi: -1
  property int dpiMin: 0
  property int dpiMax: 0
  property int dpiOnboard: -1
  property bool dpiBusy: false
  property string dpiNote: ""
  property var pendingDpiArgs: null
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
      // UPower reports 0-100 for every device type, so 1 means 1%.
      var pct = Math.round(raw)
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

  // UPower drops a switched-off mouse to an untyped device, so the last
  // reading is kept for the panel.
  property int mouseLast: -1
  property string mouseLastModel: ""

  property int headsetPercent: -1
  property bool headsetCharging: false
  property bool headsetFull: false
  property bool headsetWired: false
  property int headsetMisses: 0
  property int headsetLast: -1
  // "" while reading or with no receiver, "off" when the receiver has no
  // headset, "noaccess" when a headset node is not readable yet.
  property string headsetNote: ""
  property bool headsetBatch: false

  property bool mouseWarned: false
  property bool headsetWarned: false
  // Set while a device charges below full, so a device that was already full
  // when the shell started does not announce itself.
  property bool mouseFilling: false
  property bool headsetFilling: false

  function plain(value, maxLen) {
    var text = String(value == null ? "" : value)
    text = text.replace(/[<>&\u0000-\u001F\u007F-\u009F‎‏‪-‮⁦-⁩]/g, "")
    if (text.length > maxLen) text = text.slice(0, maxLen)
    return text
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

  // Takes every headset field at once, so the low and full tracking never
  // sees a half-applied reading (charging cleared before full is set).
  function applyHeadset(pct, isCharging, isFull, isWired, misses, last, note) {
    headsetBatch = true
    headsetCharging = isCharging
    headsetFull = isFull
    headsetWired = isWired
    headsetPercent = pct
    headsetMisses = misses
    headsetLast = last
    headsetNote = note
    headsetBatch = false
    trackHeadset()
  }

  function publishHeadset() {
    var items = siblings()
    for (var i = 0; i < items.length; i++)
      items[i].applyHeadset(headsetPercent, headsetCharging, headsetFull, headsetWired,
        headsetMisses, headsetLast, headsetNote)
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
      item.dpiNote = dpiNote
    }
  }

  function refreshHeadset() {
    var lead = leader()
    if (lead !== root) {
      lead.refreshHeadset()
      return
    }
    if (helper === "" || proc.running) return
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

  readonly property bool mouseDone: percent >= 0 && (
    charge.state === UPowerDeviceState.FullyCharged || (charging && percent >= 100)
  )
  readonly property bool headsetDone: headsetPercent >= 0 && (
    (headsetFull && headsetPercent >= 95) || (headsetCharging && headsetPercent >= 100)
  )
  readonly property string headsetState: {
    if (headsetDone) return "full"
    if (headsetCharging) return "charging"
    if (headsetPercent <= lowPercent) return "charge it"
    if (headsetWired) return "on cable"
    return "in use"
  }
  readonly property string headsetName: headsetWired ? "HS80 (USB cable)" : "HS80"

  readonly property bool mouseLow: percent >= 0 && percent <= lowPercent && !charging
  readonly property bool headsetLow: headsetPercent >= 0 && headsetPercent <= lowPercent
    && !headsetCharging && !headsetDone
  readonly property bool low: mouseLow || headsetLow

  function chip(glyph, pct, onCharger) {
    if (vertical) return String(pct)
    return glyph + " " + pct + "%" + (onCharger ? chargeGlyph : "")
  }

  readonly property string label: {
    var parts = []
    if (percent >= 0)
      parts.push(chip(mouseGlyph, percent, charging))
    if (headsetPercent >= 0)
      parts.push(chip(headsetGlyph, headsetPercent, headsetCharging || headsetDone))
    else if (headsetNote === "noaccess")
      parts.push(vertical ? "?" : headsetGlyph + " ?")
    return vertical ? parts.join("\n") : parts.join("  ")
  }

  readonly property string mouseName: plain(charge.model, 48) || "Mouse"

  // Nothing is reporting: the widget stays on the bar as a dimmed glyph, so
  // the panel (last readings, DPI, settings) is still one click away.
  readonly property bool idle: label === ""

  readonly property string tip: {
    if (idle) return "Mouse and headset are off or asleep"
    var lines = []
    if (percent >= 0)
      lines.push(mouseName + "  " + percent + "%  " + stateWord(charge.state, percent, charging))
    if (headsetPercent >= 0)
      lines.push(headsetName + "  " + headsetPercent + "%  " + headsetState)
    else if (headsetNote === "noaccess")
      lines.push("HS80 plugged in but not readable. Run setup-battery.sh once.")
    return lines.join("\n")
  }

  // One entry per device for the panel, live or last seen.
  readonly property var devices: {
    var out = []
    if (percent >= 0) {
      out.push({
        glyph: mouseGlyph, name: mouseName, percent: percent,
        status: stateWord(charge.state, percent, charging),
        low: mouseLow, charging: charging
      })
    } else if (mouseLastModel !== "") {
      out.push({
        glyph: mouseGlyph, name: plain(mouseLastModel, 48) || "Mouse", percent: -1,
        status: "Off or asleep" + (mouseLast >= 0 ? ", last seen at " + mouseLast + "%" : ""),
        low: false, charging: false
      })
    }
    if (headsetPercent >= 0) {
      out.push({
        glyph: headsetGlyph, name: headsetName, percent: headsetPercent,
        status: headsetState, low: headsetLow, charging: headsetCharging || headsetDone
      })
    } else if (headsetNote === "noaccess") {
      out.push({
        glyph: headsetGlyph, name: "HS80", percent: -1,
        status: "Plugged in but not readable. Run setup-battery.sh once to allow it.",
        low: false, charging: false
      })
    } else if (headsetNote === "off") {
      out.push({
        glyph: headsetGlyph, name: "HS80", percent: -1,
        status: "Off or out of range" + (headsetLast >= 0 ? ", last seen at " + headsetLast + "%" : ""),
        low: false, charging: false
      })
    }
    return out
  }

  // One notification each time a device drops to lowPercent off the
  // charger. It re-arms once the device charges or climbs 5% above.
  function trackLow(isMouse) {
    var pct = isMouse ? percent : headsetPercent
    if (pct < 0) return
    var onCharger = isMouse ? charging : (headsetCharging || headsetDone)
    var warned = isMouse ? mouseWarned : headsetWarned
    if (onCharger || pct > lowPercent + 5) {
      warned = false
    } else if (pct <= lowPercent && !warned) {
      warned = true
      if (notifyLow && isLeader()) sendLowNotice(isMouse, pct)
    }
    if (isMouse) mouseWarned = warned
    else headsetWarned = warned
  }

  // One notification when a device that was charging reaches full. It
  // re-arms once the device leaves the charger.
  function trackFull(isMouse) {
    var pct = isMouse ? percent : headsetPercent
    if (pct < 0) return
    var done = isMouse ? mouseDone : headsetDone
    var onCharger = isMouse ? charging : (headsetCharging || headsetDone)
    var filling = isMouse ? mouseFilling : headsetFilling
    if (!onCharger) {
      filling = false
    } else if (!done) {
      filling = true
    } else if (filling) {
      filling = false
      if (notifyFull && isLeader())
        sendNotice(isMouse, isMouse ? "Mouse charged" : "Headset charged", "Full. You can unplug it.")
    }
    if (isMouse) mouseFilling = filling
    else headsetFilling = filling
  }

  function sendLowNotice(isMouse, pct) {
    sendNotice(isMouse, isMouse ? "Mouse battery low" : "Headset battery low",
      "At " + Math.round(pct) + "%. Time to put it on the charger.")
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

  function trackMouse() {
    trackLow(true)
    trackFull(true)
  }

  function trackHeadset() {
    if (headsetBatch) return
    trackLow(false)
    trackFull(false)
  }

  onPercentChanged: {
    if (percent >= 0) {
      mouseLast = percent
      mouseLastModel = String(charge.model || "Mouse")
    }
    trackMouse()
  }
  onChargingChanged: trackMouse()
  onMouseDoneChanged: trackMouse()
  onHeadsetPercentChanged: trackHeadset()
  onHeadsetChargingChanged: trackHeadset()
  onHeadsetDoneChanged: trackHeadset()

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
    var out = []
    for (var i = 0; values && i < values.length && out.length < 24; i++) {
      var n = Math.round(Number(values[i]))
      if (isFinite(n) && n >= 50 && n <= 44000 && out.indexOf(n) < 0) out.push(n)
    }
    out.sort(function(a, b) { return a - b })
    saveSettings({ dpiPresets: out })
  }
  onLowPercentChanged: {
    trackLow(true)
    trackLow(false)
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
    if (!isFinite(n) || n < 50 || n > 44000) return
    runDpi(["set", String(n)])
  }

  function restoreOnboard() {
    runDpi(["onboard"])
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
      if (exitCode === 2)
        root.dpiNote = "No access to the Logitech receiver. Run setup-battery.sh once."
      else if (exitCode === 3)
        root.dpiNote = "Mouse is off or asleep. Move it, then reopen this."
      else
        root.dpiNote = "No Logitech mouse with adjustable DPI answered."
      root.publishDpi()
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
        root.dpiOnboard = data.onboard === true ? 1 : (data.onboard === false ? 0 : -1)
        root.dpi = n
        root.dpiNote = ""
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
      var misses = root.headsetMisses + 1
      var note = exitCode === 2 ? "noaccess" : (exitCode === 3 ? "off" : "")
      if (misses >= 3) {
        var last = root.headsetPercent >= 0 ? root.headsetPercent : root.headsetLast
        root.applyHeadset(-1, false, false, false, misses, last, note)
      } else {
        root.applyHeadset(root.headsetPercent, root.headsetCharging, root.headsetFull,
          root.headsetWired, misses, root.headsetLast, note)
      }
      root.publishHeadset()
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
        var pct = Number(data.percent)
        if (!isFinite(pct)) return
        pct = Math.round(pct)
        if (pct < 0 || pct > 100) return
        root.applyHeadset(pct, data.charging === true, data.full === true,
          data.wired === true, 0, pct, "")
        root.publishHeadset()
      }
    }
  }

  Timer {
    id: stallTimer
    interval: 6000
    onTriggered: proc.signal(15)
  }

  // 30 s while the headset answers. Once it has been off for a few reads
  // the reader backs off, since every read writes to the receiver; opening
  // the panel still reads at once.
  readonly property int headsetPollMs: {
    if (headsetMisses < 3) return 30000
    return headsetNote === "off" ? 120000 : 300000
  }

  Timer {
    interval: root.headsetPollMs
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
