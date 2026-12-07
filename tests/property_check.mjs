// Property-based tests for Logic.js (node:test).
import test from "node:test"
import assert from "node:assert/strict"
import fs from "node:fs"
import path from "node:path"
import { fileURLToPath } from "node:url"

const __dirname = path.dirname(fileURLToPath(import.meta.url))
const src = fs.readFileSync(path.join(__dirname, "..", "Logic.js"), "utf8").replace(/^\.pragma library\s*/, "")
const exported = "return {" + [...src.matchAll(/^(?:function|var) (\w+)/gm)].map(m => m[1]).join(",") + "}"
const L = new Function(src + "\n" + exported)()

test("lowPercent and lowest reject booleans and whitespace strings", () => {
  for (const bad of [true, false, null, undefined, "", "   ", NaN, Infinity]) {
    assert.equal(L.lowPercent(bad), L.LOW_DEFAULT)
    assert.equal(L.lowest([{ kind: "mouse", present: true, ready: true, percentage: bad, state: "discharging" }], "mouse"), null)
  }
})

test("rememberReading drops future entries after wall-clock rollback", () => {
  let h = L.rememberReading([], 50, 1000000)
  h = L.rememberReading(h, 51, 1060000)
  // Clock jumps backwards by 10 minutes
  h = L.rememberReading(h, 52, 400000)
  assert.equal(h.length, 1)
  assert.equal(h[0].t, 400000)
  assert.equal(h[0].percent, 52)
  assert.equal(L.risingCharge(h, 52), false)
})

test("trackLow fires at most once per discharge even with wobble (commit f13fe0d)", () => {
  for (let low = 5; low <= 40; low += 5) {
    let warned = false
    let alerts = 0
    for (let i = 0; i < 100; i++) {
      const pct = low - 1 + (i % 5) // wobbles between low-1 and low+3 (never > low+5)
      const r = L.trackLow(warned, pct, false, low)
      warned = r.warned
      if (r.notify) alerts++
    }
    assert.equal(alerts, 1)
  }
})

test("trackFull fires once only after seeing charging below full (commit 52863f9)", () => {
  // Already full at startup -> quiet
  assert.deepEqual(L.trackFull(false, 100, true, true), { filling: false, notify: false })
  // Seen charging at 80 -> filling becomes true, then full -> notify once, then quiet
  let s = L.trackFull(false, 80, true, false)
  assert.deepEqual(s, { filling: true, notify: false })
  s = L.trackFull(s.filling, 100, true, true)
  assert.deepEqual(s, { filling: false, notify: true })
  s = L.trackFull(s.filling, 100, true, true)
  assert.deepEqual(s, { filling: false, notify: false })
})
