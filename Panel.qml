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
  property int cursorIndex: 0
  property bool cursorActive: false

  readonly property var cfg: Model.config(settings)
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
  // one of them, and that one sends the notification.
  readonly property string notifyScript:
    'mkdir -p "$1" || exit 0; '
    + 'for d in "$1"/claim-*; do [ "$d" = "$1/claim-$2" ] || rmdir "$d" 2>/dev/null; done; '
    + 'mkdir "$1/claim-$2" 2>/dev/null && exec omarchy-notification-send -u normal -g "$3" "$4" "$5"'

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
    Util.execArgv(["sh", "-c", notifyScript, "sh", stateDir, String(ended.endsAt), Model.icon(next), title, body])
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

  function moveCursor(delta) {
    if (!cursorActive) { cursorActive = true; return }
    cursorIndex = (cursorIndex + delta + actions.length) % actions.length
  }

  onOpenedChanged: {
    if (!opened) return
    cursorIndex = 0
    cursorActive = false
    now = Date.now()
    stateFile.reload()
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
      onMoveRequested: function(dx, dy) { root.moveCursor(dx !== 0 ? dx : dy) }
      // Space or Enter drives the timer straight away; once the cursor has
      // been moved it presses whichever button the cursor is on.
      onActivateRequested: root.runAction(root.cursorActive ? root.actions[root.cursorIndex].id : "toggle")
      onCloseRequested: root.close()
      onTabRequested: function(direction) { root.switchPanel(direction) }
      onTextKey: function(key, modifiers) {
        if (modifiers & (Qt.ControlModifier | Qt.AltModifier | Qt.MetaModifier)) return
        if (key === "r" || key === "R") root.reset()
        else if (key === "s" || key === "S") root.skip()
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
              hasCursor: root.cursorActive && root.cursorIndex === index
              onClicked: root.runAction(modelData.id)
              onHovered: function(h) {
                if (h) {
                  root.cursorActive = true
                  root.cursorIndex = index
                }
              }
            }
          }
        }
      }
    }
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
