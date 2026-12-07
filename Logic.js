.pragma library

// The bar widget's decisions, kept out of QML so tests/test_logic.js can run
// them under node: which device to show, how to read the helpers' output,
// when to alert, how often to poll. Nothing here touches Quickshell.

var LOW_DEFAULT = 20
var DPI_MIN = 50
var DPI_MAX = 44000
var PRESETS_DEFAULT = [400, 800, 1200, 1600, 2400, 3200, 6400]
var MAX_LINE = 120

function plain(value, maxLen) {
  var text = String(value == null ? "" : value)
  text = text.replace(/[<>&\u0000-\u001F\u007F-\u009F\u200E\u200F\u202A-\u202E\u2066-\u2069]/g, "")
  if (text.length > maxLen) text = text.slice(0, maxLen)
  return text
}

function numOrNaN(raw) {
  if (raw === null || raw === undefined || typeof raw === "boolean") return NaN
  if (typeof raw === "string" && raw.replace(/^\s+|\s+$/g, "") === "") return NaN
  return Number(raw)
}

function lowPercent(raw) {
  var n = numOrNaN(raw)
  if (!isFinite(n)) return LOW_DEFAULT
  n = Math.round(n)
  if (n < 1 || n > 99) return LOW_DEFAULT
  return n
}

function dpiPresets(raw) {
  var out = []
  if (!raw || typeof raw === "string" || typeof raw.length !== "number") return out
  for (var i = 0; i < raw.length && out.length < 24; i++) {
    var n = Math.round(numOrNaN(raw[i]))
    if (isFinite(n) && n >= DPI_MIN && n <= DPI_MAX && out.indexOf(n) < 0) out.push(n)
  }
  out.sort(function(a, b) { return a - b })
  return out
}

// Presets outside the sensor's range are dropped; the current DPI is always
// offered, so the dropdown can show it even when it is not a preset.
function dpiOptions(presets, dpi, min, max) {
  var list = []
  for (var i = 0; i < presets.length; i++) {
    var n = presets[i]
    if (max > 0 && (n < min || n > max)) continue
    list.push(n)
  }
  if (dpi > 0 && list.indexOf(dpi) < 0) list.push(dpi)
  list.sort(function(a, b) { return a - b })
  var opts = []
  for (var j = 0; j < list.length; j++)
    opts.push({ value: String(list[j]), label: list[j] + " DPI" })
  return opts
}

// UPower devices arrive as {kind, present, ready, percentage (0-1), state, model},
// with state one of "charging", "full", "pending", "empty", "discharging",
// "unknown". Returns the live one of `kind` with the least charge, or null.
function lowest(devices, kind) {
  var best = null
  for (var i = 0; devices && i < devices.length; i++) {
    var d = devices[i]
    if (!d || d.kind !== kind || d.present !== true || d.ready === false) continue
    var raw = numOrNaN(d.percentage)
    if (!isFinite(raw) || raw < 0 || raw > 1) continue
    // Quickshell hands UPower's level over as a 0-1 fraction (0.74 is 74%),
    // the same scale Omarchy's own battery service multiplies by 100.
    var pct = Math.round(raw * 100)
    if (best && pct >= best.percent) continue
    best = { percent: pct, state: String(d.state || "unknown"), model: plain(d.model, 48) }
  }
  return best
}

function onCharger(state) {
  return state === "charging" || state === "full" || state === "pending"
}

function stateWord(state, pct, low) {
  if (state === "full") return "full"
  if (state === "charging") return "charging"
  if (state === "pending") return "waiting to charge"
  if (state === "empty" || pct <= low) return "charge it"
  return "in use"
}

function parseJsonLine(line) {
  if (typeof line !== "string" || !line || line.length > MAX_LINE) return null
  var data
  try {
    data = JSON.parse(line)
  } catch (e) {
    return null
  }
  return data && typeof data === "object" && !Array.isArray(data) ? data : null
}

function parseBatteryLine(line) {
  var data = parseJsonLine(line)
  if (!data || typeof data.percent !== "number" || !isFinite(data.percent)) return null
  var pct = Math.round(data.percent)
  if (pct < 0 || pct > 100) return null
  return { data: data, percent: pct }
}

// One line from bin/hs80-battery.py.
function parseHeadset(line) {
  var p = parseBatteryLine(line)
  if (!p) return null
  return { percent: p.percent, charging: p.data.charging === true, full: p.data.full === true, wired: p.data.wired === true }
}

// One line from bin/steam-controller-battery.py.
function parseController(line) {
  var p = parseBatteryLine(line)
  if (!p) return null
  return { percent: p.percent, charging: p.data.charging === true, full: p.data.full === true }
}

// One line from bin/headsetcontrol-battery.py.
function parseHeadsetControl(line) {
  var p = parseBatteryLine(line)
  if (!p) return null
  return { percent: p.percent, charging: p.data.charging === true, name: plain(p.data.name, 48) || "Headset" }
}

// The first source in priority order that has a reading, or null. Each
// source is {percent, charging, full, name, ...}; percent -1 means none.
function firstLive(sources) {
  for (var i = 0; i < sources.length; i++)
    if (sources[i] && sources[i].percent >= 0) return sources[i]
  return null
}

// A device that reports no state while its level climbs is on a charger
// (a Logitech mouse on its cable reports "unknown"). history is the last
// readings as {t, percent}; the rise has to be at least 2 points within
// 20 minutes, so a reading that wobbles by one never counts.
var ESTIMATE_WINDOW_MS = 20 * 60 * 1000

function rememberReading(history, percent, nowMs) {
  var out = []
  for (var i = 0; history && i < history.length; i++) {
    var age = nowMs - history[i].t
    if (age >= 0 && age <= ESTIMATE_WINDOW_MS) out.push(history[i])
  }
  if (percent >= 0 && (out.length === 0 || out[out.length - 1].percent !== percent))
    out.push({ t: nowMs, percent: percent })
  return out.slice(-12)
}

function risingCharge(history, percent) {
  if (!history || percent < 0) return false
  var lowest = 101
  for (var i = 0; i < history.length; i++) lowest = Math.min(lowest, history[i].percent)
  return lowest <= 100 && percent - lowest >= 2
}

// One line from bin/logi-dpi.py. onboard: 1 on the mouse's own profile,
// 0 in host mode, -1 when unknown.
function parseDpi(line) {
  var data = parseJsonLine(line)
  if (!data || typeof data.dpi !== "number") return null
  var dpi = Math.round(data.dpi)
  if (!isFinite(dpi) || dpi < 1 || dpi > 65535) return null
  var lo = typeof data.min === "number" ? Math.round(data.min) : 0
  var hi = typeof data.max === "number" ? Math.round(data.max) : 0
  var min = isFinite(lo) && lo > 0 ? lo : 0
  return {
    dpi: dpi,
    min: min,
    max: isFinite(hi) && hi >= min ? hi : 0,
    onboard: data.onboard === true ? 1 : (data.onboard === false ? 0 : -1)
  }
}

// The readers' exit codes: 2 no access, 3 present but off or asleep, any
// other failure means nothing to report.
function readerState(exitCode) {
  if (exitCode === 2) return "noaccess"
  if (exitCode === 3) return "off"
  return "none"
}

// The controller reader listens up to 4 s for a report, so it runs once a
// minute while the controller answers and every 2 minutes once it has been
// off for three tries. With no puck or cable at all it is a sysfs scan.
function controllerPollMs(misses, state) {
  if (misses < 3) return 60000
  return state === "none" ? 300000 : 120000
}

// 30 s while the headset answers. Every read of a receiver whose headset is
// off still writes one request to it, so after three misses that drops to
// 2 minutes. A missing or unreadable receiver costs only a sysfs scan, but
// nothing is likely to change there soon either.
function headsetPollMs(misses, state) {
  if (misses < 3) return 30000
  if (state === "noaccess") return 30000
  return 120000
}

// Whether a slot's reading proves a charger. A charge that is only
// estimated from a rising level does not: a mouse at the threshold whose
// level wobbles up two points and back would re-arm the low alert and fire
// it again. A real charge still re-arms it by climbing 5 above `low`.
function confirmedCharger(now) {
  if (!now) return false
  return now.done === true || (now.charging === true && now.estimated !== true)
}

// One low alert per discharge: it fires when the charge reaches `low` off
// the charger, and re-arms once the device charges or climbs 5 above.
function trackLow(warned, pct, charging, low) {
  if (pct < 0) return { warned: warned, notify: false }
  if (charging || pct > low + 5) return { warned: false, notify: false }
  if (pct <= low && !warned) return { warned: true, notify: true }
  return { warned: warned, notify: false }
}

// One charged alert when a device that was seen charging below full
// reaches full. A device already full at start-up stays quiet.
function trackFull(filling, pct, charging, done) {
  if (pct < 0) return { filling: filling, notify: false }
  if (!charging) return { filling: false, notify: false }
  if (!done) return { filling: true, notify: false }
  return { filling: false, notify: filling }
}

function chip(glyph, pct, charging, vertical, chargeGlyph) {
  if (vertical) return glyph + "\n" + pct
  return glyph + " " + pct + "%" + (charging ? chargeGlyph : "")
}

// Only plain paths are handed to the terminal launcher, which runs its
// argument through bash.
function safeScriptPath(path) {
  return typeof path === "string" && /^\/[A-Za-z0-9._\/-]+$/.test(path) && path.indexOf("..") < 0
}

function parseAccel(line) {
  var v = String(line || "").replace(/^\s+|\s+$/g, "").toLowerCase()
  return v === "flat" || v === "adaptive" ? v : ""
}
