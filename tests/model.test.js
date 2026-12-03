#!/usr/bin/env node
// Run with: node tests/model.test.js
// Model.js is a QML script, not a module, so it is evaluated into a sandbox.
const fs = require("fs")
const path = require("path")
const vm = require("vm")
const assert = require("assert")

const M = {}
vm.createContext(M)
vm.runInContext(fs.readFileSync(path.join(__dirname, "..", "Model.js"), "utf8"), M)

const cfg = M.config({})
const T = new Date(2026, 10, 28, 10, 0, 0).getTime()
const MIN = 60000
let passed = 0
function check(name, fn) { fn(); passed++; console.log("ok  " + name) }

check("defaults and clamped settings", () => {
  assert.strictEqual(cfg.workMinutes, 25)
  const odd = M.config({ workMinutes: "<b>9</b>", shortBreakMinutes: -4, longBreakMinutes: 1e9, longBreakEvery: 0, autoStart: "yes" })
  assert.deepStrictEqual({ ...odd }, { workMinutes: 25, shortBreakMinutes: 1, longBreakMinutes: 120, longBreakEvery: 1, autoStart: false, chime: true })
})

check("the chime is on by default and picks a sound per phase", () => {
  assert.strictEqual(cfg.chime, true)
  assert.strictEqual(M.config({ chime: "no" }).chime, true)
  const work = M.fresh(T)
  const rest = { ...work, phase: "short" }
  assert.ok(M.chime(work, cfg).endsWith("/complete.oga"))
  assert.ok(M.chime(rest, cfg).endsWith("/bell.oga"))
  assert.strictEqual(M.chime(work, M.config({ chime: false })), "")
})

check("start, pause and resume keep the time left", () => {
  let s = M.start(M.fresh(T), T, cfg)
  assert.strictEqual(s.endsAt, T + 25 * MIN)
  assert.strictEqual(M.remaining(s, T + 10 * MIN, cfg), 15 * MIN)
  s = M.pause(s, T + 10 * MIN, cfg)
  assert.strictEqual(s.running, false)
  assert.strictEqual(M.remaining(s, T + 50 * MIN, cfg), 15 * MIN)
  s = M.start(s, T + 60 * MIN, cfg)
  assert.strictEqual(s.endsAt, T + 75 * MIN)
  assert.strictEqual(M.reset(s).remainingMs, -1)
  assert.strictEqual(M.remaining(M.reset(s), T, cfg), 25 * MIN)
})

check("four focus sessions lead to a long break", () => {
  let s = M.fresh(T)
  let now = T
  const seen = []
  for (let i = 0; i < 8; i++) {
    s = M.start(s, now, cfg)
    now = s.endsAt
    s = M.complete(s, now, cfg)
    seen.push(s.phase)
  }
  assert.deepStrictEqual(seen, ["short", "work", "short", "work", "short", "work", "long", "work"])
  assert.strictEqual(s.completed, 4)
  assert.strictEqual(s.running, false)
})

check("completing is the same answer from every instance", () => {
  const s = M.start(M.fresh(T), T, M.config({ autoStart: true }))
  const auto = M.config({ autoStart: true })
  const a = M.complete(s, s.endsAt + 100, auto)
  const b = M.complete(s, s.endsAt + 900, auto)
  assert.ok(M.same(a, b))
  assert.strictEqual(a.running, true)
  assert.strictEqual(a.endsAt, s.endsAt + 5 * MIN)
  // Noticed long after the fact (a suspend): wait to be started by hand.
  assert.strictEqual(M.complete(s, s.endsAt + 10 * MIN, auto).running, false)
  // Not yet due: nothing changes.
  assert.ok(M.same(M.complete(s, s.endsAt - 1, auto), s))
})

check("a skipped focus session is not counted", () => {
  const s = M.skip(M.start(M.fresh(T), T, cfg), cfg)
  assert.strictEqual(s.phase, "short")
  assert.strictEqual(s.completed, 0)
  assert.strictEqual(M.skip(s, cfg).phase, "work")
})

check("a hostile or broken state file falls back to sane values", () => {
  for (const text of ["", "not json", "[]", "null", '{"phase":"<img src=x>","completed":"<b>","endsAt":"1e999","running":true}']) {
    const s = M.parse(text, T)
    assert.ok(["work", "short", "long"].includes(s.phase))
    assert.strictEqual(typeof s.completed, "number")
    assert.strictEqual(s.running, false)
    assert.ok(/^[0-9:]+$/.test(M.format(M.remaining(s, T, cfg))))
  }
  const far = M.parse(JSON.stringify({ phase: "work", running: true, endsAt: T + 1e15, day: M.dayKey(T) }), T)
  assert.ok(M.remaining(far, T, cfg) <= 24 * 60 * MIN)
})

check("the tally starts over each day", () => {
  const saved = JSON.stringify({ ...M.fresh(T), completed: 6 })
  assert.strictEqual(M.parse(saved, T).completed, 6)
  assert.strictEqual(M.parse(saved, T + 24 * 60 * MIN).completed, 0)
})

check("stepping a setting snaps to its grid and stays in range", () => {
  assert.strictEqual(M.stepSetting("workMinutes", 25, 1), 30)
  assert.strictEqual(M.stepSetting("workMinutes", 25, -1), 20)
  assert.strictEqual(M.stepSetting("workMinutes", 23, 1), 25)
  assert.strictEqual(M.stepSetting("workMinutes", 23, -1), 20)
  assert.strictEqual(M.stepSetting("workMinutes", 1, 1), 5)
  assert.strictEqual(M.stepSetting("workMinutes", 5, -1), 1)
  assert.strictEqual(M.stepSetting("workMinutes", 180, 1), 180)
  assert.strictEqual(M.stepSetting("shortBreakMinutes", 5, 1), 6)
  assert.strictEqual(M.stepSetting("longBreakEvery", 1, -1), 1)
  assert.strictEqual(M.stepSetting("longBreakEvery", 12, 1), 12)
  assert.strictEqual(M.stepSetting("workMinutes", "<b>", 1), 30)
})

check("presets are recognised only on an exact match", () => {
  assert.strictEqual(M.presetIndex(cfg), 0)
  assert.strictEqual(M.presetIndex(M.config(M.PRESETS[2])), 2)
  assert.strictEqual(M.presetIndex(M.config({ ...M.PRESETS[1], longBreakEvery: 4 })), -1)
  for (const p of M.PRESETS) assert.deepStrictEqual({ ...M.config(p) }, { ...M.config(p), ...p })
})

check("changing the settings mid-session keeps the current phase as started", () => {
  const longer = M.config({ workMinutes: 50 })
  let s = M.start(M.fresh(T), T, cfg)
  assert.strictEqual(s.totalMs, 25 * MIN)
  assert.strictEqual(M.remaining(s, T + 5 * MIN, longer), 20 * MIN)
  assert.ok(Math.abs(M.progress(s, T + 5 * MIN, longer) - 0.2) < 1e-9)
  s = M.pause(s, T + 5 * MIN, longer)
  assert.ok(Math.abs(M.progress(s, T + 9 * MIN, longer) - 0.2) < 1e-9)
  s = M.parse(JSON.stringify(s), T + 9 * MIN)
  assert.strictEqual(s.totalMs, 25 * MIN)
  // A phase that has not started yet follows the new settings.
  assert.strictEqual(M.remaining(M.reset(s), T, longer), 50 * MIN)
  assert.strictEqual(M.start(M.reset(s), T, longer).endsAt, T + 50 * MIN)
  // An idle state file carries no stale length.
  assert.strictEqual(M.parse(JSON.stringify({ ...M.fresh(T), totalMs: 5 * MIN }), T).totalMs, 0)
})

check("time formatting", () => {
  assert.strictEqual(M.format(25 * MIN), "25:00")
  assert.strictEqual(M.format(59001), "01:00")
  assert.strictEqual(M.format(999), "00:01")
  assert.strictEqual(M.format(0), "00:00")
  assert.strictEqual(M.format(65 * MIN), "1:05:00")
})

console.log(passed + " checks passed")
