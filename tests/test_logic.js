// Tests for Logic.js, the bar widget's decisions. Run: node tests/test_logic.js
const fs = require("fs")
const path = require("path")
const assert = require("assert")

const src = fs.readFileSync(path.join(__dirname, "..", "Logic.js"), "utf8").replace(/^\.pragma library\s*/, "")
const exported = "return {" + [...src.matchAll(/^(?:function|var) (\w+)/gm)].map(m => m[1]).join(",") + "}"
const L = new Function(src + "\n" + exported)()

let passed = 0
function test(name, fn) {
  try {
    fn()
    passed++
  } catch (e) {
    console.error("FAIL " + name)
    throw e
  }
}

const dev = (kind, percentage, extra) => Object.assign({ kind, percentage, present: true, ready: true, state: "discharging", model: "M" }, extra)

test("Quickshell's 0-1 fraction becomes a whole percent", () => {
  // The real PRO X 2 at 74% arrives as 0.74; reading it as 0-100 showed 1%.
  assert.strictEqual(L.lowest([dev("mouse", 0.74)], "mouse").percent, 74)
  assert.strictEqual(L.lowest([dev("mouse", 0.01)], "mouse").percent, 1)
  assert.strictEqual(L.lowest([dev("mouse", 0.006)], "mouse").percent, 1)
  assert.strictEqual(L.lowest([dev("mouse", 1)], "mouse").percent, 100)
  assert.strictEqual(L.lowest([dev("mouse", 0)], "mouse").percent, 0)
})

test("the device with the least charge of the asked kind wins", () => {
  const list = [dev("mouse", 0.8), dev("headset", 0.05), dev("mouse", 0.3, { model: "B" }), dev("mouse", 0.55)]
  const m = L.lowest(list, "mouse")
  assert.deepStrictEqual([m.percent, m.model], [30, "B"])
  assert.strictEqual(L.lowest(list, "headset").percent, 5)
})

test("absent, unready and nonsense readings are ignored", () => {
  const list = [dev("mouse", 0.1, { present: false }), dev("mouse", 0.11, { ready: false }), dev("mouse", -0.01),
    dev("mouse", 1.01), dev("mouse", 74), dev("mouse", NaN), dev("mouse", null), dev("mouse", ""), null, dev("mouse", 0.7)]
  assert.strictEqual(L.lowest(list, "mouse").percent, 70)
  assert.strictEqual(L.lowest([], "mouse"), null)
  assert.strictEqual(L.lowest(undefined, "mouse"), null)
})

test("model names are cleaned before they reach the bar", () => {
  const m = L.lowest([dev("mouse", 0.5, { model: "<b>PRO</b>\u202E X\n2" + "x".repeat(80) })], "mouse")
  assert.ok(!/[<>\u202E\n]/.test(m.model))
  assert.strictEqual(m.model.length, 48)
  assert.ok(m.model.startsWith("bPRO/b X2"))
})

test("low threshold falls back to 20 outside 1-99", () => {
  assert.strictEqual(L.lowPercent(15), 15)
  assert.strictEqual(L.lowPercent("25"), 25)
  assert.strictEqual(L.lowPercent(14.6), 15)
  for (const bad of [0, 100, -3, "x", null, undefined, "", NaN, Infinity]) assert.strictEqual(L.lowPercent(bad), 20, String(bad))
})

test("DPI presets are deduplicated, bounded, sorted and capped", () => {
  assert.deepStrictEqual(L.dpiPresets([1600, 800, "800", 10, 50000, "x", 1200.4]), [800, 1200, 1600])
  assert.deepStrictEqual(L.dpiPresets("800,1600"), [])
  assert.deepStrictEqual(L.dpiPresets(null), [])
  assert.strictEqual(L.dpiPresets(Array.from({ length: 40 }, (_, i) => 100 + i * 100)).length, 24)
})

test("DPI options keep the sensor range and always offer the current value", () => {
  const opts = L.dpiOptions([400, 800, 1600, 50000], 1250, 100, 25600)
  assert.deepStrictEqual(opts.map(o => o.value), ["400", "800", "1250", "1600"])
  assert.strictEqual(opts[2].label, "1250 DPI")
  // An unknown range (max 0) filters nothing.
  assert.deepStrictEqual(L.dpiOptions([400, 800], -1, 0, 0).map(o => o.value), ["400", "800"])
})

test("the headset reader's line is validated", () => {
  assert.deepStrictEqual(L.parseHeadset('{"percent":39,"charging":true,"full":false,"wired":true}'),
    { percent: 39, charging: true, full: false, wired: true })
  assert.strictEqual(L.parseHeadset('{"percent":"39"}'), null)
  assert.strictEqual(L.parseHeadset('{"percent":101}'), null)
  assert.strictEqual(L.parseHeadset("[39]"), null)
  assert.strictEqual(L.parseHeadset("not json"), null)
  assert.strictEqual(L.parseHeadset('{"percent":39,"pad":"' + "x".repeat(200) + '"}'), null)
  // Only literal true counts.
  assert.strictEqual(L.parseHeadset('{"percent":5,"charging":"yes"}').charging, false)
})

test("the DPI reader's line is validated", () => {
  assert.deepStrictEqual(L.parseDpi('{"dpi":800,"min":100,"max":44000,"onboard":true}'), { dpi: 800, min: 100, max: 44000, onboard: 1 })
  assert.strictEqual(L.parseDpi('{"dpi":800,"onboard":false}').onboard, 0)
  assert.strictEqual(L.parseDpi('{"dpi":800,"onboard":null}').onboard, -1)
  assert.deepStrictEqual(L.parseDpi('{"dpi":800,"min":900,"max":100}'), { dpi: 800, min: 900, max: 0, onboard: -1 })
  assert.strictEqual(L.parseDpi('{"dpi":0}'), null)
  assert.strictEqual(L.parseDpi('{"dpi":70000}'), null)
})

test("reader exit codes", () => {
  assert.strictEqual(L.readerState(2), "noaccess")
  assert.strictEqual(L.readerState(3), "off")
  assert.strictEqual(L.readerState(1), "none")
  assert.strictEqual(L.readerState(-1), "none")
})

test("headset polling backs off only after three misses", () => {
  assert.strictEqual(L.headsetPollMs(0, ""), 30000)
  assert.strictEqual(L.headsetPollMs(2, "off"), 30000)
  assert.strictEqual(L.headsetPollMs(3, "off"), 120000)
  assert.strictEqual(L.headsetPollMs(9, "none"), 120000)
  // Waiting for access costs nothing (open fails), so it stays quick.
  assert.strictEqual(L.headsetPollMs(9, "noaccess"), 30000)
})

test("one low alert per discharge, re-armed by charging or +5", () => {
  let s = { warned: false }
  const step = (pct, charging) => { const r = L.trackLow(s.warned, pct, charging, 20); s = r; return r.notify }
  assert.strictEqual(step(25, false), false)
  assert.strictEqual(step(20, false), true)
  assert.strictEqual(step(19, false), false)
  assert.strictEqual(step(24, false), false) // within 5: still warned
  assert.strictEqual(step(18, false), false)
  assert.strictEqual(step(18, true), false) // on the charger re-arms
  assert.strictEqual(step(18, false), true)
  assert.strictEqual(step(26, false), false) // 26 > 25 re-arms
  assert.strictEqual(step(20, false), true)
  assert.strictEqual(step(-1, false), false) // unknown keeps the state
  assert.strictEqual(s.warned, true)
})

test("a level that wobbles at the threshold never repeats the low alert", () => {
  // A mouse reporting no charge state sits at 19%, reads 21% after a nap
  // (which the widget takes for an estimated charge), then 19% again.
  let s = { warned: false }
  let history = []
  let t = 0
  const read = pct => {
    history = L.rememberReading(history, pct, t += 60000)
    const estimated = L.risingCharge(history, pct)
    const now = { percent: pct, charging: estimated, done: false, estimated: estimated }
    const r = L.trackLow(s.warned, pct, L.confirmedCharger(now), 20)
    s = r
    return { notify: r.notify, estimated: estimated }
  }
  assert.strictEqual(read(19).notify, true)
  const bounce = read(21)
  assert.strictEqual(bounce.estimated, true) // the wobble does read as charging
  assert.strictEqual(bounce.notify, false)
  assert.strictEqual(read(19).notify, false) // and still only one alert
  assert.strictEqual(read(21).notify, false)
  assert.strictEqual(read(19).notify, false)
  // A real charge re-arms it by passing low + 5, estimated or not.
  assert.strictEqual(read(27).notify, false)
  t += 30 * 60000 // the rise ages out of the estimate
  assert.strictEqual(read(20).notify, true)
})

test("only a reported charger or a full device counts as on the charger", () => {
  assert.strictEqual(L.confirmedCharger(null), false)
  assert.strictEqual(L.confirmedCharger({ charging: true, done: false }), true)
  assert.strictEqual(L.confirmedCharger({ charging: true, done: false, estimated: true }), false)
  assert.strictEqual(L.confirmedCharger({ charging: false, done: true, estimated: true }), true)
  assert.strictEqual(L.confirmedCharger({ charging: false, done: false }), false)
})

test("charged alert only after it was seen charging below full", () => {
  let s = { filling: false }
  const step = (pct, charging, done) => { const r = L.trackFull(s.filling, pct, charging, done); s = r; return r.notify }
  assert.strictEqual(step(100, true, true), false) // already full at start-up
  assert.strictEqual(step(100, false, false), false)
  assert.strictEqual(step(60, true, false), false)
  assert.strictEqual(step(99, true, false), false)
  assert.strictEqual(step(100, true, true), true)
  assert.strictEqual(step(100, true, true), false) // once
  assert.strictEqual(step(80, true, false), false)
  assert.strictEqual(step(80, false, false), false) // unplugged early: no alert later
  assert.strictEqual(step(100, true, true), false)
})

test("state words", () => {
  assert.strictEqual(L.stateWord("full", 100, 20), "full")
  assert.strictEqual(L.stateWord("charging", 10, 20), "charging")
  assert.strictEqual(L.stateWord("pending", 50, 20), "waiting to charge")
  assert.strictEqual(L.stateWord("empty", 50, 20), "charge it")
  assert.strictEqual(L.stateWord("discharging", 20, 20), "charge it")
  assert.strictEqual(L.stateWord("discharging", 21, 20), "in use")
  assert.ok(L.onCharger("pending") && L.onCharger("full") && !L.onCharger("discharging"))
})

test("chips keep a glyph on vertical bars", () => {
  assert.strictEqual(L.chip("M", 53, false, false, "+"), "M 53%")
  assert.strictEqual(L.chip("M", 53, true, false, "+"), "M 53%+")
  assert.strictEqual(L.chip("M", 53, true, true, "+"), "M\n53")
})

test("only plain absolute paths go to the terminal launcher", () => {
  assert.ok(L.safeScriptPath("/home/a/.config/omarchy/plugins/auxxed.mouse-battery/setup-battery.sh"))
  for (const bad of ["relative.sh", "/home/a b/s.sh", "/x/$(id)/s.sh", "/x/'/s.sh", "/x/../s.sh", "/x;rm", "", null])
    assert.ok(!L.safeScriptPath(bad), String(bad))
})

test("controller and HeadsetControl lines are validated", () => {
  assert.deepStrictEqual(L.parseController('{"percent":64,"charging":true,"full":false}'), { percent: 64, charging: true, full: false })
  assert.strictEqual(L.parseController('{"percent":120}'), null)
  assert.strictEqual(L.parseController('{"percent":"5"}'), null)
  assert.deepStrictEqual(L.parseHeadsetControl('{"percent":40,"charging":false,"name":"Arctis <Nova>"}'),
    { percent: 40, charging: false, name: "Arctis Nova" })
  assert.strictEqual(L.parseHeadsetControl('{"percent":40,"name":""}').name, "Headset")
  assert.strictEqual(L.parseHeadsetControl("[]"), null)
})

test("a slot takes the first source with a reading", () => {
  assert.strictEqual(L.firstLive([null, { percent: -1 }, { percent: 30, name: "b" }, { percent: 90, name: "c" }]).name, "b")
  assert.strictEqual(L.firstLive([null, { percent: -1 }]), null)
  assert.strictEqual(L.firstLive([]), null)
})

test("charging is estimated from a level that climbs at least 2 points in 20 minutes", () => {
  const t0 = 1_000_000_000
  let h = []
  h = L.rememberReading(h, 40, t0)
  h = L.rememberReading(h, 40, t0 + 60e3) // unchanged: not stored twice
  assert.strictEqual(h.length, 1)
  h = L.rememberReading(h, 41, t0 + 5 * 60e3)
  assert.ok(!L.risingCharge(h, 41)) // one point is a wobble
  h = L.rememberReading(h, 42, t0 + 10 * 60e3)
  assert.ok(L.risingCharge(h, 42))
  h = L.rememberReading(h, 42, t0 + 31 * 60e3) // the early readings have aged out
  assert.ok(!L.risingCharge(h, 42))
  assert.ok(!L.risingCharge(h, -1))
  assert.ok(!L.risingCharge(null, 50))
  assert.ok(L.rememberReading(Array.from({ length: 40 }, (_, i) => ({ t: t0, percent: i })), 99, t0).length <= 12)
})

test("controller polling", () => {
  assert.strictEqual(L.controllerPollMs(0, ""), 60000)
  assert.strictEqual(L.controllerPollMs(3, "off"), 120000)
  assert.strictEqual(L.controllerPollMs(3, "none"), 300000)
})

test("parseAccel accepts flat and adaptive only", () => {
  assert.strictEqual(L.parseAccel("flat\n"), "flat")
  assert.strictEqual(L.parseAccel(" ADAPTIVE "), "adaptive")
  assert.strictEqual(L.parseAccel("custom"), "")
  assert.strictEqual(L.parseAccel(""), "")
  assert.strictEqual(L.parseAccel(null), "")
})

console.log(passed + " passed")
