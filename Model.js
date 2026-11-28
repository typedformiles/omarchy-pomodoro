// Pomodoro timer decisions, kept free of QML so tests/model.test.js can run
// them under node. A running timer is stored as the wall-clock moment it ends
// rather than as a countdown, so it survives a shell reload and stays right
// across suspend.

var PHASES = ["work", "short", "long"]
var MAX_MS = 24 * 60 * 60 * 1000

function clampInt(value, min, max, fallback) {
  var n = Math.round(Number(value))
  if (!isFinite(n)) return fallback
  return Math.max(min, Math.min(max, n))
}

// Settings arrive from shell.json, which the user edits by hand.
function config(raw) {
  raw = raw || {}
  return {
    workMinutes: clampInt(raw.workMinutes, 1, 180, 25),
    shortBreakMinutes: clampInt(raw.shortBreakMinutes, 1, 60, 5),
    longBreakMinutes: clampInt(raw.longBreakMinutes, 1, 120, 15),
    longBreakEvery: clampInt(raw.longBreakEvery, 1, 12, 4),
    autoStart: raw.autoStart === true
  }
}

function dayKey(now) {
  var d = new Date(now)
  return d.getFullYear() * 10000 + (d.getMonth() + 1) * 100 + d.getDate()
}

function fresh(now) {
  return { v: 1, phase: "work", running: false, endsAt: 0, remainingMs: -1, completed: 0, day: dayKey(now) }
}

function duration(phase, cfg) {
  var minutes = phase === "short" ? cfg.shortBreakMinutes
    : phase === "long" ? cfg.longBreakMinutes
    : cfg.workMinutes
  return minutes * 60000
}

// The state file is outside the plugin's control: anything in it that is not
// a sane value falls back rather than reaching the display.
function sanitize(raw, now) {
  var state = fresh(now)
  if (!raw || typeof raw !== "object" || Array.isArray(raw)) return state
  if (PHASES.indexOf(raw.phase) !== -1) state.phase = raw.phase
  state.running = raw.running === true
  state.endsAt = clampInt(raw.endsAt, 0, now + MAX_MS, 0)
  state.remainingMs = clampInt(raw.remainingMs, -1, MAX_MS, -1)
  if (state.running && state.endsAt <= 0) state.running = false
  if (!state.running) state.endsAt = 0
  // The session count is a daily tally.
  var day = clampInt(raw.day, 0, 99991231, 0)
  state.completed = day === state.day ? clampInt(raw.completed, 0, 999, 0) : 0
  return state
}

function parse(text, now) {
  var raw = null
  try { raw = JSON.parse(String(text || "")) } catch (e) { raw = null }
  return sanitize(raw, now)
}

function remaining(state, now, cfg) {
  var full = duration(state.phase, cfg)
  if (state.running) return Math.max(0, Math.min(MAX_MS, state.endsAt - now))
  if (state.remainingMs >= 0) return Math.min(state.remainingMs, MAX_MS)
  return full
}

// 0..1 of the current phase already spent.
function progress(state, now, cfg) {
  var full = duration(state.phase, cfg)
  if (full <= 0) return 0
  return Math.max(0, Math.min(1, 1 - remaining(state, now, cfg) / full))
}

// Mid-session: started at some point and not yet finished, running or not.
function inSession(state) {
  return state.running || state.remainingMs >= 0
}

function expired(state, now) {
  return state.running && now >= state.endsAt
}

function copy(state, changes) {
  var next = {}
  for (var key in state) next[key] = state[key]
  for (var change in changes) next[change] = changes[change]
  return next
}

function start(state, now, cfg) {
  if (state.running) return state
  return copy(state, { running: true, endsAt: now + remaining(state, now, cfg), remainingMs: -1, day: dayKey(now) })
}

function pause(state, now, cfg) {
  if (!state.running) return state
  return copy(state, { running: false, endsAt: 0, remainingMs: remaining(state, now, cfg) })
}

function toggle(state, now, cfg) {
  return state.running ? pause(state, now, cfg) : start(state, now, cfg)
}

// Back to the top of the current phase, stopped.
function reset(state) {
  return copy(state, { running: false, endsAt: 0, remainingMs: -1 })
}

function nextPhase(state, cfg, completed) {
  if (state.phase !== "work") return "work"
  return completed > 0 && completed % cfg.longBreakEvery === 0 ? "long" : "short"
}

// Work sessions left before the next long break.
function untilLongBreak(state, cfg) {
  return cfg.longBreakEvery - (state.completed % cfg.longBreakEvery)
}

// Leave the current phase without finishing it; a skipped focus session does
// not count toward the tally.
function skip(state, cfg) {
  return copy(state, { phase: nextPhase(state, cfg, state.completed), running: false, endsAt: 0, remainingMs: -1 })
}

// The running phase reached its end. Every bar instance (one per monitor)
// works this out for itself, so the result depends only on the stored state:
// the next phase is timed from when this one ended, not from when each
// instance happened to notice. After a long gap (a suspend) the next phase
// waits to be started by hand instead.
function complete(state, now, cfg) {
  if (!expired(state, now)) return state
  var completed = state.phase === "work" ? Math.min(999, state.completed + 1) : state.completed
  var phase = nextPhase(state, cfg, completed)
  var next = copy(state, { phase: phase, completed: completed, running: false, endsAt: 0, remainingMs: -1 })
  if (cfg.autoStart && now - state.endsAt < 60000) {
    next.running = true
    next.endsAt = state.endsAt + duration(phase, cfg)
  }
  return next
}

function same(a, b) {
  return JSON.stringify(a) === JSON.stringify(b)
}

// "24:59", or "1:05:00" past an hour. `formatNumber` localizes the digits.
function format(ms, formatNumber) {
  var fmt = typeof formatNumber === "function" ? formatNumber : function(n) { return String(n) }
  var total = Math.max(0, Math.ceil(ms / 1000))
  var hours = Math.floor(total / 3600)
  var minutes = Math.floor((total % 3600) / 60)
  var seconds = total % 60
  function pad(n) { return n < 10 ? fmt(0) + fmt(n) : fmt(n) }
  return hours > 0 ? fmt(hours) + ":" + pad(minutes) + ":" + pad(seconds) : pad(minutes) + ":" + pad(seconds)
}

// Nerd Font Material Design glyphs: coffee for a break, pause, timer-outline.
function icon(state) {
  if (state.phase !== "work") return String.fromCodePoint(0xF0176)
  if (!state.running && state.remainingMs >= 0) return String.fromCodePoint(0xF03E4)
  return String.fromCodePoint(0xF051B)
}
