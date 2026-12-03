# Pomodoro

A Pomodoro focus timer for the Omarchy bar: focus sessions, short and long
breaks, a countdown beside the bar icon, and a notification and chime when each
one ends.

## Install

Requires [Omarchy](https://omarchy.org/) with the Omarchy shell.

```bash
omarchy plugin add https://github.com/typedformiles/omarchy-pomodoro --enable
```

That installs it to `~/.config/omarchy/plugins/tim.pomodoro/` and puts it
beside the clock. To move it or turn it off:

```bash
omarchy plugin enable tim.pomodoro --section centerEnd --index 0   # right of the clock
omarchy plugin disable tim.pomodoro
```

## Using it

| Where | Input | What it does |
|---|---|---|
| Bar icon | left-click | open or close the panel |
| Bar icon | right-click | start or pause |
| Panel | Space / Enter | start or pause (or press the button under the cursor) |
| Panel | `r` | reset the current phase |
| Panel | `s` | skip to the next phase |
| Panel | `t` | open or close the timings drawer |
| Panel | arrows, `h` `j` `k` `l` | move between the buttons and rows |
| Panel | Tab / Shift+Tab | switch to the neighbouring bar panel |
| Panel | Esc | close |

The bar shows only an icon while idle. Once a session has started it shows the
time left next to it: a timer during focus, a coffee cup during a break, and a
pause mark while paused. On a vertical bar it stays icon-only.

After every `longBreakEvery` focus sessions the break is a long one. A skipped
focus session does not count toward the tally, and the tally starts over each
day.

## Settings

Open **Timings** at the foot of the panel to change them there. Pick one of
three presets, or set each value with its − and + buttons:

| Preset | Focus | Short break | Long break | Long break every |
|---|---|---|---|---|
| 25 / 5 | 25 | 5 | 15 | 4 |
| 50 / 10 | 50 | 10 | 30 | 3 |
| 90 / 20 | 90 | 20 | 30 | 2 |

Focus and long-break lengths step by 5 minutes, short breaks by 1. A change
made while a phase is under way leaves that phase as it was started; the new
lengths apply from the next one, or straight away after a reset.

The panel saves to the plugin's entry in `~/.config/omarchy/shell.json`. You
can also set the values there by hand (finer than the panel's steps); the bar
reloads on save.

```json
{ "id": "tim.pomodoro", "workMinutes": 50, "shortBreakMinutes": 10, "autoStart": true }
```

| Key | Default | Range | Meaning |
|---|---|---|---|
| `workMinutes` | 25 | 1–180 | focus session length |
| `shortBreakMinutes` | 5 | 1–60 | short break length |
| `longBreakMinutes` | 15 | 1–120 | long break length |
| `longBreakEvery` | 4 | 1–12 | focus sessions before a long break |
| `autoStart` | false | | start the next phase automatically when one ends |
| `chime` | true | | play a sound when a phase ends |

Out-of-range or malformed values fall back to the default or the nearest limit.
With `autoStart` on, a phase that ended more than a minute ago (for example
across a suspend) still waits to be started by hand.

The chime is played with `pw-play` from the freedesktop sound theme:
`complete.oga` when a focus session ends, `bell.oga` when a break ends. It
stays quiet while do-not-disturb is on, and skipping or resetting a phase plays
nothing. Turn it off with the switch at the foot of the Timings drawer.

## Scripting and keybindings

```bash
omarchy-shell tim.pomodoro <method>
```

| Method | What it does |
|---|---|
| `startPause` | start, pause or resume |
| `start` / `pause` | one direction only |
| `reset` | back to the top of the current phase, stopped |
| `skip` | move to the next phase, stopped |
| `toggle` / `open` / `close` | the panel |

Bind one in `~/.config/hypr/bindings.lua` to drive the timer from the keyboard.

## How it works

- `Panel.qml` is the bar widget and its panel.
- `Model.js` holds every timer decision as plain functions, with no QML.
- `i18n/en.json` holds the strings. Add `<language>.json` beside it to
  translate; missing strings fall back to English.

The bar creates one widget per monitor, so the timer lives in a state file all
of them read and write: `~/.local/state/tim.pomodoro/state.json` (or under
`$XDG_STATE_HOME`). A running timer is stored as the moment it ends, not as a
countdown, which keeps it right across a shell reload or a suspend. Everything
read from that file is validated before it is displayed.

When a phase ends, each monitor's widget notices. They race to create a
`claim-<end time>` directory next to the state file, and only the winner plays
the chime and sends the notification, so you get one of each.

To clear the timer and today's tally, reset it from the panel or delete the
state directory and reload the shell with `omarchy restart shell`.

The plugin makes no network requests.

## Tests

```bash
node tests/model.test.js
omarchy plugin validate ~/.config/omarchy/plugins/tim.pomodoro
```

The model tests cover the phase cycle, pause and resume, auto-start, the daily
tally, presets and setting steps, settings changed mid-session, time
formatting, and broken or markup-shaped state files and settings.
