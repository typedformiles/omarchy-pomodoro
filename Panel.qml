import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Model.js" as Model

// Pomodoro timer: a countdown beside the bar icon and a panel to drive it.
//
// The bar builds one of these per monitor, so the timer itself lives in a
// small state file every instance reads and writes rather than in any one of
// them. That is also what carries a running timer across a shell reload.
Panel {
  id: root
  moduleName: "tim.pomodoro"
  ipcTarget: "tim.pomodoro"
  // This panel owns the target's one handler so it can add the timer methods.
  manageIpc: false

  property var timer: Model.fresh(Date.now())
  property double now: Date.now()
  property string pendingWrite: ""
  property var pendingSettings: null
  property bool settingsOpen: false
  // The keyboard cursor: a row of `rows` and a cell within it.
  property int cursorRow: 0
  property int cursorCol: 0
  property bool cursorActive: false

  readonly property var cfg: Model.config(settings)
  readonly property int presetIndex: Model.presetIndex(cfg)
  readonly property string settingsSummary: strings.t("settings.summary")
    .arg(number(cfg.workMinutes)).arg(number(cfg.shortBreakMinutes))
    .arg(number(cfg.longBreakMinutes)).arg(number(cfg.longBreakEvery))
  // The action buttons, the timings toggle, and the drawer's rows while it
  // is open: presets, one stepper per numeric setting, auto-start, then the chime.
  readonly property var rows: {
    var r = ["actions", "settings"]
    if (!settingsOpen) return r
    r.push("presets")
    for (var i = 0; i < Model.SETTINGS.length; i++) r.push(Model.SETTINGS[i].key)
    r.push("autoStart")
    r.push("chime")
    return r
  }
  readonly property color foreground: bar ? bar.foreground : Commons.Color.foreground
  readonly property color dim: Qt.darker(foreground, 1.4)
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family

  readonly property string stateDir:
    (Quickshell.env("XDG_STATE_HOME") || Quickshell.env("HOME") + "/.local/state") + "/tim.pomodoro"
  // Both scripts take everything as positional parameters; nothing is
  // interpolated into the command text.
  readonly property string writeScript:
    'mkdir -p "$1" && printf %s "$2" > "$1/.state.$$" && mv -f "$1/.state.$$" "$1/state.json"'
  // Each monitor's instance sees a session end. `mkdir` succeeds for exactly
  // one of them, and that one plays the chime ($6, if any) and sends the
  // notification. The chime stays quiet while do-not-disturb is on.
  readonly property string notifyScript:
    'mkdir -p "$1" || exit 0; '
    + 'for d in "$1"/claim-*; do [ "$d" = "$1/claim-$2" ] || rmdir "$d" 2>/dev/null; done; '
    + 'mkdir "$1/claim-$2" 2>/dev/null || exit 0; '
    + 'if [ -n "$6" ] && [ "$(omarchy-shell notifications isDnd 2>/dev/null)" != on ]; then '
    + '(pw-play "$6" >/dev/null 2>&1 &); fi; '
    + 'exec omarchy-notification-send -u normal -g "$3" "$4" "$5"'

  readonly property double remainingMs: Model.remaining(timer, now, cfg)
  readonly property string timeText: Model.format(remainingMs, function(n) { return Commons.I18n.formatNumber(n, 0) })
  readonly property real fraction: Model.progress(timer, now, cfg)
  readonly property bool inSession: Model.inSession(timer)
  readonly property bool paused: !timer.running && timer.remainingMs >= 0
  readonly property bool showLabel: inSession && !button.vertical

  readonly property string phaseLabel: phaseName(timer.phase)
  readonly property string statusLabel: timer.running ? strings.t("status.running")
    : paused ? strings.t("status.paused")
    : strings.t("status.ready")
  readonly property string upNextLabel:
    phaseName(Model.nextPhase(timer, cfg, timer.phase === "work" ? timer.completed + 1 : timer.completed))
  readonly property int untilLong: Model.untilLongBreak(timer, cfg)

  // Nerd Font glyphs: play, pause, restore, skip-next.
  readonly property var actions: [
    {
      id: "toggle",
      icon: String.fromCodePoint(timer.running ? 0xF03E4 : 0xF040A),
      label: timer.running ? strings.t("action.pause") : paused ? strings.t("action.resume") : strings.t("action.start")
    },
    { id: "reset", icon: String.fromCodePoint(0xF0450), label: strings.t("action.reset") },
    { id: "skip", icon: String.fromCodePoint(0xF04AD), label: strings.t("action.skip") }
  ]

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  function phaseName(phase) {
    return phase === "short" ? strings.t("phase.short")
      : phase === "long" ? strings.t("phase.long")
      : strings.t("phase.work")
  }

  function save(next) {
    if (Model.same(next, timer)) return
    timer = next
    pendingWrite = JSON.stringify(next)
    flush()
  }

  function flush() {
    if (writeProc.running || pendingWrite === "") return
    writeProc.command = ["sh", "-c", writeScript, "sh", stateDir, pendingWrite]
    pendingWrite = ""
    writeProc.running = true
  }

  // Take what is on disk, unless a change of our own is still on its way there.
  function adopt(text) {
    if (writeProc.running || pendingWrite !== "") return
    now = Date.now()
    var next = Model.parse(text, now)
    if (!Model.same(next, timer)) timer = next
  }

  function tick() {
    now = Date.now()
    if (Model.expired(timer, now)) finish()
  }

  function finish() {
    var ended = timer
    var next = Model.complete(ended, now, cfg)
    var title = ended.phase === "work" ? strings.t("notify.workDone") : strings.t("notify.breakDone")
    var body = next.phase === "short" ? strings.t("notify.nextShort")
      : next.phase === "long" ? strings.t("notify.nextLong")
      : strings.t("notify.nextWork")
    Util.execArgv(["sh", "-c", notifyScript, "sh", stateDir, String(ended.endsAt), Model.icon(next), title, body,
      Model.chime(ended, cfg)])
    save(next)
  }

  function startPause() { now = Date.now(); save(Model.toggle(timer, now, cfg)) }
  function start() { now = Date.now(); save(Model.start(timer, now, cfg)) }
  function pause() { now = Date.now(); save(Model.pause(timer, now, cfg)) }
  function reset() { now = Date.now(); save(Model.reset(timer)) }
  function skip() { now = Date.now(); save(Model.skip(timer, cfg)) }

  function runAction(id) {
    if (id === "toggle") startPause()
    else if (id === "reset") reset()
    else if (id === "skip") skip()
  }

  function number(n) { return Commons.I18n.formatNumber(n, 0) }

  function settingLabel(key) {
    return key === "workMinutes" ? strings.t("phase.work")
      : key === "shortBreakMinutes" ? strings.t("phase.short")
      : key === "longBreakMinutes" ? strings.t("phase.long")
      : strings.t("settings.every")
  }

  function settingValue(key) {
    var n = cfg[key]
    var form = key === "longBreakEvery" ? "stats.sessions" : "settings.minutes"
    return strings.tn(form, n).arg(number(n))
  }

  // Applied here at once so the panel answers the click, then written to this
  // widget's shell.json entry once the clicking stops; the bar hands the same
  // values back. Without a writable entry the change lasts for the session.
  function persistSettings(values) {
    var entry = { id: root.moduleName }
    for (var existing in root.settings) if (existing !== "id") entry[existing] = root.settings[existing]
    for (var key in values) entry[key] = values[key]
    root.settings = entry
    pendingSettings = entry
    settingsWrite.restart()
  }

  function writeSettings() {
    var entry = pendingSettings
    pendingSettings = null
    settingsWrite.stop()
    if (entry && root.bar && root.bar.shell && typeof root.bar.shell.updateEntryInline === "function")
      root.bar.shell.updateEntryInline(root.moduleName, entry)
  }

  function stepSetting(key, direction) {
    var next = Model.stepSetting(key, cfg[key], direction)
    if (next === cfg[key]) return
    var values = {}
    values[key] = next
    persistSettings(values)
  }

  function applyPreset(index) {
    var preset = Model.PRESETS[index]
    if (preset) persistSettings(preset)
  }

  function toggleAutoStart() { persistSettings({ autoStart: !cfg.autoStart }) }
  function toggleChime() { persistSettings({ chime: !cfg.chime }) }

  function toggleSettings() {
    settingsOpen = !settingsOpen
    if (!settingsOpen && cursorRow > 1) {
      cursorRow = 1
      cursorCol = 0
    }
  }

  function rowCells(row) {
    return row === "actions" ? actions.length
      : row === "presets" ? Model.PRESETS.length
      : Model.limits(row) ? 2
      : 1
  }

  function cursorAt(row, col) {
    return cursorActive && rows[cursorRow] === row && cursorCol === col
  }

  function hoverCursor(row, col) {
    var index = rows.indexOf(row)
    if (index < 0) return
    cursorActive = true
    cursorRow = index
    cursorCol = col
  }

  function moveCursor(dx, dy) {
    if (!cursorActive) { cursorActive = true; return }
    if (dy !== 0) cursorRow = Math.max(0, Math.min(rows.length - 1, cursorRow + dy))
    else cursorCol += dx
    cursorCol = Math.max(0, Math.min(rowCells(rows[cursorRow]) - 1, cursorCol))
  }

  // Space or Enter drives the timer straight away; once the cursor has been
  // moved it presses whatever the cursor is on.
  function activateCursor() {
    if (!cursorActive) { startPause(); return }
    var row = rows[cursorRow]
    if (row === "actions") runAction(actions[cursorCol].id)
    else if (row === "settings") toggleSettings()
    else if (row === "presets") applyPreset(cursorCol)
    else if (row === "autoStart") toggleAutoStart()
    else if (row === "chime") toggleChime()
    else stepSetting(row, cursorCol === 0 ? -1 : 1)
  }

  // The drawer starts closed each time, so the panel opens on the timer.
  onOpenedChanged: {
    if (!opened) return
    settingsOpen = false
    cursorRow = 0
    cursorCol = 0
    cursorActive = false
    now = Date.now()
    stateFile.reload()
  }

  Component.onDestruction: if (pendingSettings) writeSettings()

  Timer {
    id: settingsWrite
    interval: 400
    onTriggered: root.writeSettings()
  }

  ShellIpc {
    target: root.ipcTarget

    function open(): void { root.open() }
    function close(): void { root.close() }
    function show(): void { root.open() }
    function hide(): void { root.close() }
    function toggle(): void { root.toggle() }
    function startPause(): void { root.startPause() }
    function start(): void { root.start() }
    function pause(): void { root.pause() }
    function reset(): void { root.reset() }
    function skip(): void { root.skip() }
  }

  FileView {
    id: stateFile
    path: root.stateDir + "/state.json"
    watchChanges: true
    printErrors: false
    onFileChanged: reload()
    onLoaded: root.adopt(text())
  }

  Process {
    id: writeProc
    onExited: {
      if (root.pendingWrite !== "") root.flush()
      else stateFile.reload()
    }
  }

  // Twice a second so the countdown never visibly skips a number; only a
  // changed label repaints.
  Timer {
    interval: 500
    repeat: true
    running: root.timer.running
    triggeredOnStart: true
    onTriggered: root.tick()
  }

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  TextMetrics {
    id: labelMetrics
    font.family: root.fontFamily
    font.pixelSize: Style.bar.iconFont
    text: root.timeText
  }

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: Model.icon(root.timer)
    labelText: root.showLabel ? root.timeText : ""
    slotSize: Style.bar.iconSlot + (root.showLabel ? Math.ceil(labelMetrics.width) + Style.space(4) : 0)
    tooltipText: root.opened ? "" : strings.t("summary").arg(root.phaseLabel).arg(root.statusLabel)
    onPressed: function(b) {
      if (b === Qt.RightButton) root.startPause()
      else root.toggle()
    }
  }

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: panel.loadedContent
    contentWidth: panel.fittedContentWidth(Style.space(340))
    contentHeight: panel.fittedContentHeight(panel.loadedContentHeight)

    content: PanelKeyCatcher {
      anchors.fill: parent
      implicitHeight: column.implicitHeight
      onMoveRequested: function(dx, dy) { root.moveCursor(dx, dy) }
      onActivateRequested: root.activateCursor()
      onCloseRequested: root.close()
      onTabRequested: function(direction) { root.switchPanel(direction) }
      onTextKey: function(key, modifiers) {
        if (modifiers & (Qt.ControlModifier | Qt.AltModifier | Qt.MetaModifier)) return
        if (key === "r" || key === "R") root.reset()
        else if (key === "s" || key === "S") root.skip()
        else if (key === "t" || key === "T") root.toggleSettings()
      }

      Column {
        id: column
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        spacing: Style.space(14)

        // ---------- Hero: icon · title/status · time left ----------
        Item {
          width: parent.width
          implicitHeight: Math.max(heroIcon.implicitHeight, heroLabels.implicitHeight, heroTime.implicitHeight)

          PlainText {
            id: heroIcon
            text: Model.icon(root.timer)
            font.pixelSize: Style.font.display
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
          }

          Column {
            id: heroLabels
            anchors.left: heroIcon.right
            anchors.leftMargin: Style.space(14)
            anchors.right: heroTime.left
            anchors.rightMargin: Style.space(10)
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(2)

            PlainText {
              text: root.phaseLabel
              font.pixelSize: Style.font.title
              font.bold: true
              elide: Text.ElideRight
              width: parent.width
            }

            PlainText {
              text: root.statusLabel.toUpperCase()
              color: root.dim
              font.pixelSize: Style.font.caption
              font.bold: true
              font.letterSpacing: 1.2
              elide: Text.ElideRight
              width: parent.width
            }
          }

          PlainText {
            id: heroTime
            text: root.timeText
            font.pixelSize: Style.font.displayLarge
            font.bold: true
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
          }
        }

        // ---------- Progress through the current phase ----------
        Item {
          width: parent.width
          implicitHeight: Style.space(8)

          Rectangle {
            id: track
            anchors.fill: parent
            radius: height / 2
            color: Util.alpha(root.foreground, 0.12)
          }

          Rectangle {
            anchors.left: track.left
            anchors.verticalCenter: track.verticalCenter
            height: track.height
            radius: track.radius
            color: root.foreground
            opacity: root.paused ? 0.5 : 1
            visible: root.fraction > 0
            width: Math.max(track.height, track.width * root.fraction)

            // Keeps a reset or a skip from jumping.
            Behavior on width { NumberAnimation { duration: Style.duration(240); easing.type: Easing.OutCubic } }
            Behavior on opacity { NumberAnimation { duration: Style.duration(160); easing.type: Easing.OutCubic } }
          }
        }

        // ---------- Stats ----------
        Column {
          width: parent.width
          spacing: Style.spacing.labelGap

          InfoPair { label: strings.t("stats.completed"); value: Commons.I18n.formatNumber(root.timer.completed, 0) }
          InfoPair { label: strings.t("stats.next"); value: root.upNextLabel }
          InfoPair {
            label: strings.t("stats.untilLong")
            value: strings.tn("stats.sessions", root.untilLong).arg(Commons.I18n.formatNumber(root.untilLong, 0))
          }
        }

        PanelSeparator { foreground: root.foreground }

        // ---------- Controls ----------
        Row {
          id: actionRow
          width: parent.width
          spacing: Style.space(6)

          readonly property real cellWidth: (width - spacing * (root.actions.length - 1)) / root.actions.length

          Repeater {
            model: root.actions
            Button {
              required property var modelData
              required property int index
              width: actionRow.cellWidth
              iconText: modelData.icon
              iconSize: Style.font.title
              text: modelData.label
              fontSize: Style.font.bodySmall
              foreground: root.foreground
              fontFamily: root.fontFamily
              horizontalPadding: Style.spacing.controlPaddingX
              verticalPadding: Style.spacing.controlPaddingY + Style.space(2)
              bordered: true
              active: modelData.id === "toggle" && root.timer.running
              hasCursor: root.cursorAt("actions", index)
              onClicked: root.runAction(modelData.id)
              onHovered: function(h) { if (h) root.hoverCursor("actions", index) }
            }
          }
        }

        // ---------- Timings: a quiet row that opens the drawer ----------
        Button {
          id: settingsToggle
          width: parent.width
          implicitHeight: Math.max(Style.spacing.controlHeight,
            settingsTitle.implicitHeight + Style.spacing.controlPaddingY * 2)
          foreground: root.foreground
          fontFamily: root.fontFamily
          hasCursor: root.cursorAt("settings", 0)
          onClicked: root.toggleSettings()
          onHovered: function(h) { if (h) root.hoverCursor("settings", 0) }

          PlainText {
            id: settingsTitle
            text: strings.t("settings.title")
            anchors.left: parent.left
            anchors.leftMargin: Style.spacing.controlPaddingX
            anchors.verticalCenter: parent.verticalCenter
          }

          PlainText {
            text: root.settingsSummary
            color: root.dim
            opacity: root.settingsOpen ? 0 : 1
            elide: Text.ElideLeft
            horizontalAlignment: Text.AlignRight
            anchors.left: settingsTitle.right
            anchors.leftMargin: Style.space(8)
            anchors.right: chevron.left
            anchors.rightMargin: Style.space(8)
            anchors.verticalCenter: parent.verticalCenter
            Behavior on opacity { NumberAnimation { duration: Style.duration(160); easing.type: Easing.OutCubic } }
          }

          // Nerd Font chevron-down, turned over while the drawer is open.
          PlainText {
            id: chevron
            text: String.fromCodePoint(0xF0140)
            color: root.dim
            rotation: root.settingsOpen ? 180 : 0
            anchors.right: parent.right
            anchors.rightMargin: Style.spacing.controlPaddingX
            anchors.verticalCenter: parent.verticalCenter
            Behavior on rotation { NumberAnimation { duration: Style.duration(200); easing.type: Easing.OutCubic } }
          }
        }

        // ---------- The drawer ----------
        Column {
          width: parent.width
          spacing: Style.space(12)
          visible: root.settingsOpen
          opacity: root.settingsOpen ? 1 : 0
          Behavior on opacity { NumberAnimation { duration: Style.duration(200); easing.type: Easing.OutCubic } }

          // Presets, labelled focus / break; the tooltip spells out the rest.
          Row {
            id: presetRow
            width: parent.width
            spacing: Style.space(6)

            readonly property real cellWidth: (width - spacing * (Model.PRESETS.length - 1)) / Model.PRESETS.length

            Repeater {
              model: Model.PRESETS
              Button {
                required property var modelData
                required property int index
                width: presetRow.cellWidth
                text: strings.t("settings.preset").arg(root.number(modelData.workMinutes)).arg(root.number(modelData.shortBreakMinutes))
                tooltipText: strings.t("settings.presetTip")
                  .arg(root.number(modelData.workMinutes)).arg(root.number(modelData.shortBreakMinutes))
                  .arg(root.number(modelData.longBreakMinutes)).arg(root.number(modelData.longBreakEvery))
                fontSize: Style.font.bodySmall
                foreground: root.foreground
                fontFamily: root.fontFamily
                bordered: true
                selected: root.presetIndex === index
                hasCursor: root.cursorAt("presets", index)
                onClicked: root.applyPreset(index)
                onHovered: function(h) { if (h) root.hoverCursor("presets", index) }
              }
            }
          }

          // One stepper per length, plus how often the long break comes.
          Column {
            width: parent.width
            spacing: Style.space(4)

            Repeater {
              model: Model.SETTINGS
              Stepper {
                required property var modelData
                key: modelData.key
                label: root.settingLabel(modelData.key)
                valueText: root.settingValue(modelData.key)
                atMin: root.cfg[modelData.key] <= modelData.min
                atMax: root.cfg[modelData.key] >= modelData.max
              }
            }
          }

          Item {
            width: parent.width
            implicitHeight: Math.max(autoStartLabel.implicitHeight, autoStartSwitch.implicitHeight)

            PlainText {
              id: autoStartLabel
              text: strings.t("settings.autoStart")
              opacity: 0.6
              elide: Text.ElideRight
              anchors.left: parent.left
              anchors.right: autoStartSwitch.left
              anchors.rightMargin: Style.space(8)
              anchors.verticalCenter: parent.verticalCenter
            }

            ToggleSwitch {
              id: autoStartSwitch
              checked: root.cfg.autoStart
              foreground: root.foreground
              hasCursor: root.cursorAt("autoStart", 0)
              anchors.right: parent.right
              // Its own width pads for the cursor ring; line the track up instead.
              anchors.rightMargin: -cursorPad
              anchors.verticalCenter: parent.verticalCenter
              onToggled: root.toggleAutoStart()
              onHovered: function(h) { if (h) root.hoverCursor("autoStart", 0) }
            }
          }

          Item {
            width: parent.width
            implicitHeight: Math.max(chimeLabel.implicitHeight, chimeSwitch.implicitHeight)

            PlainText {
              id: chimeLabel
              text: strings.t("settings.chime")
              opacity: 0.6
              elide: Text.ElideRight
              anchors.left: parent.left
              anchors.right: chimeSwitch.left
              anchors.rightMargin: Style.space(8)
              anchors.verticalCenter: parent.verticalCenter
            }

            ToggleSwitch {
              id: chimeSwitch
              checked: root.cfg.chime
              foreground: root.foreground
              hasCursor: root.cursorAt("chime", 0)
              anchors.right: parent.right
              anchors.rightMargin: -cursorPad
              anchors.verticalCenter: parent.verticalCenter
              onToggled: root.toggleChime()
              onHovered: function(h) { if (h) root.hoverCursor("chime", 0) }
            }
          }
        }
      }
    }
  }

  // The stepper values share one column, wide enough for the longest.
  TextMetrics {
    id: minutesMetrics
    font.family: root.fontFamily
    font.pixelSize: Style.font.bodySmall
    text: strings.tn("settings.minutes", 888).arg(root.number(888))
  }

  TextMetrics {
    id: sessionsMetrics
    font.family: root.fontFamily
    font.pixelSize: Style.font.bodySmall
    text: strings.tn("stats.sessions", 88).arg(root.number(88))
  }

  // label ............ [-] 25 min [+]
  component Stepper: Item {
    id: stepper
    property string key: ""
    property string label: ""
    property string valueText: ""
    property bool atMin: false
    property bool atMax: false

    width: parent.width
    implicitHeight: Math.max(stepperLabel.implicitHeight, less.implicitHeight)

    PlainText {
      id: stepperLabel
      text: stepper.label
      opacity: 0.6
      elide: Text.ElideRight
      anchors.left: parent.left
      anchors.right: less.left
      anchors.rightMargin: Style.space(8)
      anchors.verticalCenter: parent.verticalCenter
    }

    StepButton {
      id: less
      iconText: String.fromCodePoint(0xF0374)
      enabled: !stepper.atMin
      hasCursor: root.cursorAt(stepper.key, 0)
      anchors.right: stepperValue.left
      anchors.verticalCenter: parent.verticalCenter
      onClicked: root.stepSetting(stepper.key, -1)
      onHovered: function(h) { if (h) root.hoverCursor(stepper.key, 0) }
    }

    PlainText {
      id: stepperValue
      text: stepper.valueText
      width: Math.ceil(Math.max(minutesMetrics.advanceWidth, sessionsMetrics.advanceWidth)) + Style.space(12)
      horizontalAlignment: Text.AlignHCenter
      anchors.right: more.left
      anchors.verticalCenter: parent.verticalCenter
    }

    StepButton {
      id: more
      iconText: String.fromCodePoint(0xF0415)
      enabled: !stepper.atMax
      hasCursor: root.cursorAt(stepper.key, 1)
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      onClicked: root.stepSetting(stepper.key, 1)
      onHovered: function(h) { if (h) root.hoverCursor(stepper.key, 1) }
    }
  }

  component StepButton: Button {
    width: implicitHeight
    iconSize: Style.font.bodySmall
    foreground: root.foreground
    fontFamily: root.fontFamily
    horizontalPadding: Style.space(4)
    verticalPadding: Style.space(3)
    bordered: true
    opacity: enabled ? 1 : 0.35
  }

  component PlainText: Text {
    textFormat: Text.PlainText
    color: root.foreground
    font.family: root.fontFamily
    font.pixelSize: Style.font.bodySmall
  }

  component InfoPair: Item {
    property string label: ""
    property string value: ""

    width: parent.width
    implicitHeight: Math.max(pairLabel.implicitHeight, pairValue.implicitHeight)

    PlainText {
      id: pairLabel
      text: label
      opacity: 0.6
      anchors.left: parent.left
      anchors.right: pairValue.left
      anchors.rightMargin: Style.space(8)
      elide: Text.ElideRight
    }

    PlainText {
      id: pairValue
      text: value
      anchors.right: parent.right
    }
  }
}
