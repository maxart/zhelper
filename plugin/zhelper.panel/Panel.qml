import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import Quickshell.Services.UPower
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Model.js" as Model

// ZHelper runs in the user's Omarchy session. The hardware helper handles
// privileged settings. GPU memory reservations use a separate polkit request.
Panel {
  id: root
  moduleName: "zhelper.panel"
  ipcTarget: "zhelper.panel"
  // Own the IPC handler so it can carry mode/tab commands too.
  manageIpc: false

  ShellIpc {
    target: "zhelper.panel"
    function open(): void { root.open() }
    function close(): void { root.close() }
    function show(): void { root.open() }
    function hide(): void { root.close() }
    function toggle(): void { root.toggle() }
    function showTab(name: string): void {
      if (root.tabIds.indexOf(name) < 0) return
      root.tab = name
      root.open()
    }
    function setMode(name: string): void { root.setMode(name, true) }
    function audioPreset(name: string): void { root.setAudioPreset(name) }
    // Cycle through the three base profiles for an optional keyboard shortcut.
    function cycleMode(): void {
      var cycle = ["silent", "balanced", "turbo"]
      var i = cycle.indexOf(root.mode)
      root.setMode(cycle[(i + 1) % cycle.length], true)
    }
  }

  readonly property string helper: "/usr/local/bin/zhelper"
  readonly property string profileHelper: decodeURIComponent(Qt.resolvedUrl("power-profile").toString().replace(/^file:\/\//, ""))
  readonly property string displayHelper: "/usr/local/bin/zhelper-display"
  readonly property string audioHelper: "/usr/local/bin/zhelper-audio"
  readonly property var audioPresets: ["dynamic", "movie", "music", "game", "voice"]
  // {installed, active, preset, presets} from `zhelper-audio status`.
  property var audio: null

  property var status: null
  readonly property var tabIds: ["performance", "display", "memory", "battery", "audio"]
  property string tab: "performance"
  property int modeCursor: -1
  property bool cursorActive: false
  property string errorText: ""
  property bool rotateActive: false
  property bool umaBusy: false
  property var memoryInfo: null
  readonly property string memoryHelper: decodeURIComponent(Qt.resolvedUrl("gpu-memory").toString().replace(/^file:\/\//, ""))

  function readMemory() {
    if (opened && tab === "memory" && !memoryProc.running && !umaBusy)
      memoryProc.running = true
  }
  onTabChanged: readMemory()
  Process {
    id: memoryProc
    command: [root.memoryHelper, "status"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        try { root.memoryInfo = JSON.parse(text) }
        catch (e) {
          root.memoryInfo = null
          root.errorText = root.t("memory.readError")
        }
      }
    }
  }

  // Pending custom values while sliders move (so the UI doesn't snap back
  // between release and the next status read).
  property var customDraft: null
  property var curveDraft: null

  readonly property string refreshRate: setting("refreshRate", "60") === "180" ? "180" : "60"
  readonly property string mode: status ? status.mode : ""
  readonly property bool available: status !== null
  readonly property color fg: root.bar ? root.bar.foreground : Commons.Color.foreground
  readonly property string fontFamily: root.bar ? root.bar.fontFamily : Style.font.family

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  function t(key) { return strings.t(key) }
  function n(v, d) { return Commons.I18n.formatNumber(v, d === undefined ? 0 : d) }

  function refresh() {
    if (!statusProc.running) statusProc.running = true
    if (!rotateProc.running) rotateProc.running = true
    if (!audioProc.running) audioProc.running = true
  }

  // Serial command queue: hardware writes must not interleave.
  property var queue: []
  function run(cmd, announceMode) {
    queue = queue.concat([{ command: cmd, announceMode: announceMode || "" }])
    pump()
  }
  function pump() {
    if (actionProc.running || restoreProc.running || queue.length === 0) return
    actionProc.command = queue[0].command
    actionProc.announceMode = queue[0].announceMode
    queue = queue.slice(1)
    actionProc.running = true
  }

  function setMode(m, osd) {
    if (Model.MODES.indexOf(m) < 0) return
    errorText = ""
    root.restorePending = false
    run([profileHelper, "mode", m], osd ? m : "")
  }

  function setCustom(base, pl1, pl2, pl3) {
    if (Model.BASES.indexOf(base) < 0) return
    customDraft = { base: base, pl1: Math.round(pl1), pl2: Math.round(pl2), pl3: Math.round(pl3) }
    root.restorePending = false
    run([profileHelper, "custom", base, String(customDraft.pl1), String(customDraft.pl2), String(customDraft.pl3)])
  }

  function applyCurve(points) {
    if (points !== null && !Model.validCurve(points)) return
    curveDraft = points
    run(["pkexec", helper, "fan-curve", points === null ? "auto" : Model.curveSpec(points)])
  }

  function setChargeLimit(v) { run(["pkexec", helper, "charge-limit", String(v)]) }
  function setAttr(cmd, on) { run(["pkexec", helper, cmd, on ? "1" : "0"]) }

  function setRefreshRate(rate) {
    var nextRate = rate === "180" ? "180" : "60"
    var changed = nextRate !== root.refreshRate
    var next = Object.assign({}, root.settings, { refreshRate: nextRate })
    delete next.lowRefreshOnBattery
    root.settings = next
    if (root.bar && root.bar.shell) root.bar.shell.updateEntryInline(root.moduleName, root.settings)
    if (!changed) applyRefresh(true)
  }

  // Panel refresh rate: Eco+ always runs at 60 Hz; otherwise stay at the
  // selected rate (60 Hz by default, 180 Hz only when manually selected) on
  // both battery and AC.
  property string appliedRefresh: ""
  property string desiredRefresh: ""
  function applyRefresh(force) {
    if (mode === "") return
    var want = (mode === "ecoplus" || refreshRate !== "180") ? "low" : "high"
    if (want === desiredRefresh && !force) return
    refreshRetry.stop()
    desiredRefresh = want
    run([displayHelper, "refresh", want])
  }
  onModeChanged: applyRefresh(false)
  onRefreshRateChanged: applyRefresh(false)

  Timer {
    id: refreshRetry
    interval: 3000
    onTriggered: if (root.desiredRefresh && root.desiredRefresh !== root.appliedRefresh)
      root.run([root.displayHelper, "refresh", root.desiredRefresh])
  }

  function setRotate(on) {
    rotateActive = on
    run(["systemctl", "--user", on ? "enable" : "disable", "--now", "zhelper-rotate.service"])
    if (!on) run([displayHelper, "rotate", "normal"])
  }

  function custom() {
    if (customDraft) return customDraft
    return status && status.custom ? status.custom : { base: "performance", pl1: 60, pl2: 75, pl3: 86 }
  }

  function curvePoints() {
    if (curveDraft) return curveDraft
    var c = custom().fanCurve
    if (Model.validCurve(c)) return c
    if (status && status.fanCurve && Model.validCurve(status.fanCurve.points)) return status.fanCurve.points
    return Model.DEFAULT_CURVE
  }

  readonly property bool customCurveOn: {
    if (curveDraft !== null) return true
    return !!(status && status.custom && status.custom.fanCurve)
  }

  function modeTip(m) { return t("mode." + m + ".tip") }

  function heroStatus() {
    if (!status) return ""
    var spl = Model.attr(status, "ppt_pl1_spl")
    return t("status.limits").arg(t("mode." + status.mode)).arg(spl ? n(spl.value) : "—")
  }

  function heroValue() {
    if (!status) return "—"
    if (status.onAc) return t("value.ac")
    var w = Model.num(status.batteryPower)
    return w === null ? "—" : t("value.watts").arg(n(w, 1))
  }

  // Omarchy remembers the base profile per supply. At login it may only read
  // the active profile, so restore the saved choice once the daemon is ready.
  property bool restorePending: true
  Process {
    id: restoreProc
    command: [root.profileHelper, "restore"]
    onExited: function(code) {
      if (code === 0) root.restorePending = false
      Qt.callLater(root.pump)
      Qt.callLater(root.refresh)
    }
  }

  Timer {
    interval: 3000
    repeat: true
    triggeredOnStart: true
    running: root.restorePending
    onTriggered: if (!restoreProc.running && !actionProc.running) restoreProc.running = true
  }

  Process {
    id: statusProc
    command: [root.helper, "status"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var s = Model.parseStatus(text)
        if (!s || !s.profile) return
        root.status = s
        if (root.queue.length === 0 && !actionProc.running) {
          root.customDraft = null
          root.curveDraft = null
        }
      }
    }
  }

  Process {
    id: audioProc
    command: [root.audioHelper, "status"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        try {
          var a = JSON.parse(text)
          if (a && typeof a.preset === "string" && root.audioPresets.indexOf(a.preset) >= 0) root.audio = a
        } catch (e) {}
      }
    }
  }

  function setAudioOn(on) {
    if (root.audio) root.audio = Object.assign({}, root.audio, { installed: on, active: on })
    run([audioHelper, on ? "on" : "off"])
  }

  function setAudioBoost(db) {
    if ([0, 3, 6, 9].indexOf(db) < 0) return
    if (root.audio) root.audio = Object.assign({}, root.audio, { boost: db })
    run([audioHelper, "boost", String(db)])
  }

  function setAudioPreset(name) {
    if (audioPresets.indexOf(name) < 0) return
    if (root.audio) root.audio = Object.assign({}, root.audio, { preset: name })
    run([audioHelper, "preset", name])
  }

  Process {
    id: rotateProc
    command: ["systemctl", "--user", "is-active", "zhelper-rotate.service"]
    stdout: StdioCollector { waitForEnd: true; onStreamFinished: root.rotateActive = text.trim() === "active" }
  }

  Process {
    id: actionProc
    property string announceMode: ""
    stderr: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var msg = text.trim().split("\n").filter(function(l) { return l.indexOf("zhelper: applied") < 0 }).join(" ")
        if (msg.length > 0) root.errorText = root.t("error.generic").arg(msg.slice(0, 160))
      }
    }
    onExited: function(code) {
      if (command[0] === root.displayHelper && command[1] === "refresh") {
        root.appliedRefresh = code === 0 ? command[2] : ""
        if (command[2] === root.desiredRefresh) {
          if (code === 0) refreshRetry.stop()
          else refreshRetry.restart()
        }
      }
      if (code === 0 && announceMode && !root.opened) {
        Quickshell.execDetached(["omarchy-shell", "osd", "show",
          JSON.stringify({ icon: Model.modeIcon(announceMode), message: root.t("mode." + announceMode) })])
      }
      if (command[0] === root.memoryHelper) {
        root.umaBusy = false
        if (code === 0) root.memoryInfo = null
        root.readMemory()
      }
      if (root.queue.length > 0) Qt.callLater(root.pump)
      else Qt.callLater(root.refresh)
    }
  }

  Timer { interval: 2000; running: root.opened || !root.status; repeat: true; triggeredOnStart: true; onTriggered: root.refresh() }

  // Bar icon follows profile changes made anywhere (Omarchy power panel,
  // menu, AC/battery switch) without polling.
  Connections {
    target: PowerProfiles
    function onProfileChanged() { refreshDelay.restart() }
  }
  Timer { id: refreshDelay; interval: 900; onTriggered: root.refresh() }

  Connections {
    target: UPower
    function onOnBatteryChanged() {
      refreshDelay.restart()
    }
  }

  Component.onCompleted: refresh()

  onOpenedChanged: {
    if (opened) {
      readMemory()
      errorText = ""
      cursorActive = false
      modeCursor = Model.MODES.indexOf(mode)
      refresh()
    }
  }

  visible: available
  implicitWidth: available ? button.implicitWidth : 0
  implicitHeight: available ? button.implicitHeight : 0

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: Model.modeIcon(root.mode)
    tooltipText: root.status ? root.t("mode." + root.mode) : ""
    onPressed: function(b) { root.toggle() }
  }

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened && root.available
    focusTarget: panel.loadedContent
    contentWidth: panel.fittedContentWidth(Style.space(470))
    contentHeight: panel.fittedContentHeight(panel.loadedContentHeight)

    content: PanelKeyCatcher {
      anchors.fill: parent
      implicitHeight: column.implicitHeight
      blocked: !!(splitLoader.item && splitLoader.item.popupOpen)
      onMoveRequested: function(dx, dy) {
        if (root.tab === "memory" && splitLoader.item) {
          splitLoader.item.navigate(dx, dy)
          return
        }
        if (root.tab !== "performance") return
        if (!root.cursorActive) { root.cursorActive = true; return }
        var d = dx !== 0 ? dx : dy
        root.modeCursor = Math.max(0, Math.min(Model.MODES.length - 1, root.modeCursor + d))
      }
      onActivateRequested: {
        if (root.tab === "memory" && splitLoader.item) splitLoader.item.openMenu()
        else if (root.tab === "performance" && root.cursorActive && root.modeCursor >= 0) root.setMode(Model.MODES[root.modeCursor])
      }
      onCloseRequested: root.close()
      onTabRequested: function(direction) { root.switchPanel(direction) }

      Column {
        id: column
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        spacing: Style.space(14)

        // ---------- Hero ----------
        Item {
          width: parent.width
          implicitHeight: Math.max(heroIcon.implicitHeight, heroLabels.implicitHeight, heroValue.implicitHeight)

          PlainText {
            id: heroIcon
            text: Model.modeIcon(root.mode)
            font.pixelSize: Style.font.display
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
          }

          Column {
            id: heroLabels
            anchors.left: heroIcon.right
            anchors.leftMargin: Style.space(14)
            anchors.right: heroValue.left
            anchors.rightMargin: Style.space(10)
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(2)

            PlainText {
              text: root.t("title")
              font.pixelSize: Style.font.title
              font.bold: true
              elide: Text.ElideRight
              width: parent.width
            }
            PlainText {
              text: root.heroStatus().toUpperCase()
              color: Qt.darker(root.fg, 1.4)
              font.pixelSize: Style.font.caption
              font.bold: true
              font.letterSpacing: 1.2
              elide: Text.ElideRight
              width: parent.width
            }
          }

          PlainText {
            id: heroValue
            text: root.heroValue()
            font.pixelSize: Style.font.title
            font.bold: true
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
          }
        }

        TabSection {
          width: parent.width
          foreground: root.fg
          accent: Commons.Color.accent
          fontFamily: root.fontFamily
          fontSize: Style.font.bodySmall
          value: root.tab
          options: root.tabIds.map(function(id) {
            return { value: id, label: root.t("tab." + id) }
          })
          onChanged: function(v) { root.tab = v }

          // ================= Performance tab =================
          Column {
            visible: root.tab === "performance"
            width: parent.width
            spacing: Style.space(14)

          RowLayout {
            width: parent.width
            spacing: Style.space(5)

            Repeater {
              model: Model.MODES
              ModeTile {
                required property var modelData
                required property int index
                Layout.fillWidth: true
                Layout.preferredWidth: 1
                Layout.minimumWidth: 0
                mode: modelData
                hasCursor: root.cursorActive && root.modeCursor === index
                onClicked: root.setMode(modelData)
                onHovered: function(h) { if (h) { root.cursorActive = true; root.modeCursor = index } }
              }
            }
          }

          Row {
            width: parent.width
            spacing: Style.space(20)
            Column {
              width: (parent.width - parent.spacing) / 2
              spacing: Style.spacing.labelGap
              InfoPair { label: root.t("stat.cpu"); value: root.status && Model.num(root.status.cpuTemp) !== null ? root.t("value.temp").arg(root.n(root.status.cpuTemp)) : "—" }
              InfoPair { label: root.t("stat.cpuFan"); value: root.status && Model.num(root.status.fans.cpu) !== null ? root.t("value.rpm").arg(root.n(root.status.fans.cpu)) : "—" }
              InfoPair { label: root.t("stat.boost"); value: root.status ? (root.status.cpuBoost ? root.t("value.on") : root.t("value.off")) : "—" }
            }
            Column {
              width: (parent.width - parent.spacing) / 2
              spacing: Style.spacing.labelGap
              InfoPair { label: root.t("stat.gpu"); value: root.status && Model.num(root.status.gpuTemp) !== null ? root.t("value.temp").arg(root.n(root.status.gpuTemp)) : "—" }
              InfoPair { label: root.t("stat.gpuFan"); value: root.status && Model.num(root.status.fans.gpu) !== null ? root.t("value.rpm").arg(root.n(root.status.fans.gpu)) : "—" }
              InfoPair { label: root.t("stat.gpuPower"); value: root.status && Model.num(root.status.gpuPower) !== null ? root.t("value.watts").arg(root.n(root.status.gpuPower, 1)) : "—" }
            }
          }

          // ---------- Custom mode ----------
          Column {
            visible: root.mode === "custom"
            width: parent.width
            spacing: Style.space(10)

            PanelSeparator { foreground: root.fg }
            PanelSectionHeader { text: root.t("section.base"); foreground: root.fg; fontFamily: root.fontFamily }
            ButtonGroup {
              width: parent.width
              foreground: root.fg
              fontFamily: root.fontFamily
              fontSize: Style.font.bodySmall
              focusable: false
              value: root.custom().base
              options: Model.BASES.map(function(b) { return { value: b, label: root.t("base." + b) } })
              onChanged: function(v) { var c = root.custom(); root.setCustom(v, c.pl1, c.pl2, c.pl3) }
            }

            PanelSectionHeader { text: root.t("section.limits"); foreground: root.fg; fontFamily: root.fontFamily }
            LimitSlider { label: root.t("limit.spl"); attrName: "ppt_pl1_spl"; key: "pl1" }
            LimitSlider { label: root.t("limit.sppt"); attrName: "ppt_pl2_sppt"; key: "pl2" }
            LimitSlider { label: root.t("limit.fppt"); attrName: "ppt_pl3_fppt"; key: "pl3" }

            Item {
              width: parent.width
              implicitHeight: fanHeader.implicitHeight
              PanelSectionHeader { id: fanHeader; text: root.t("section.fans"); foreground: root.fg; fontFamily: root.fontFamily }
              ButtonGroup {
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                foreground: root.fg
                fontFamily: root.fontFamily
                fontSize: Style.font.caption
                focusable: false
                value: root.customCurveOn ? "custom" : "auto"
                options: [{ value: "auto", label: root.t("fan.auto") }, { value: "custom", label: root.t("fan.customCurve") }]
                onChanged: function(v) { root.applyCurve(v === "auto" ? null : root.curvePoints()) }
              }
            }
            FanCurve {
              width: parent.width
              foreground: root.fg
              accent: Commons.Color.accent
              fontFamily: root.fontFamily
              enabled: root.customCurveOn
              points: root.curvePoints()
              onEdited: function(pts) { root.applyCurve(pts) }
            }
            PlainText {
              text: root.t("fan.hint")
              opacity: 0.6
              font.pixelSize: Style.font.caption
            }
          }
        }

        // ================= Display tab =================
        Column {
          visible: root.tab === "display"
          width: parent.width
          spacing: Style.space(10)

          Item {
            width: parent.width
            implicitHeight: Math.max(refreshLabels.implicitHeight, refreshGroup.implicitHeight)
            Column {
              id: refreshLabels
              anchors.left: parent.left
              anchors.right: refreshGroup.left
              anchors.rightMargin: Style.space(10)
              anchors.verticalCenter: parent.verticalCenter
              spacing: Style.space(2)
              PlainText {
                text: root.t("display.refresh")
                font.pixelSize: Style.font.subtitle
                font.bold: true
                width: parent.width
                elide: Text.ElideRight
              }
              PlainText {
                readonly property bool ecoplusLocked: root.mode === "ecoplus" && root.refreshRate === "180"
                text: ecoplusLocked ? root.t("display.refresh.ecoplusDesc") : root.t("display.refresh.desc")
                font.bold: ecoplusLocked
                opacity: ecoplusLocked ? 0.9 : 0.6
                font.pixelSize: Style.font.caption
                wrapMode: Text.WordWrap
                width: parent.width
              }
            }
            ButtonGroup {
              id: refreshGroup
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
              foreground: root.fg
              fontFamily: root.fontFamily
              fontSize: Style.font.bodySmall
              focusable: false
              value: root.refreshRate
              options: [
                { value: "60", label: root.t("display.refresh.hz").arg(root.n(60)) },
                { value: "180", label: root.t("display.refresh.hz").arg(root.n(180)) }
              ]
              onChanged: function(v) { root.setRefreshRate(v) }
            }
          }
          Toggle {
            width: parent.width
            label: root.t("display.rotate"); description: root.t("display.rotate.desc")
            checked: root.rotateActive
            foreground: root.fg; fontFamily: root.fontFamily
            onClicked: root.setRotate(!root.rotateActive)
          }
          Toggle {
            width: parent.width
            visible: Model.attr(root.status, "panel_overdrive") !== null
            label: root.t("display.overdrive"); description: root.t("display.overdrive.desc")
            checked: (Model.attr(root.status, "panel_overdrive") || {}).value === 1
            foreground: root.fg; fontFamily: root.fontFamily
            onClicked: root.setAttr("panel-overdrive", !checked)
          }
        }

        // ================= Memory tab =================
        Loader {
          id: splitLoader
          width: parent.width
          visible: root.tab === "memory"
          active: root.opened && root.tab === "memory" && !!root.memoryInfo
          sourceComponent: VramSelector {
            panel: root
            info: root.memoryInfo || ({ options: [], current: "", pending: "" })
            busy: root.umaBusy
            onRequested: function(index, mib) {
              root.errorText = ""
              root.umaBusy = true
              root.run([root.memoryHelper, "apply", index, String(mib)])
            }
          }
        }

        // ================= Battery tab =================
        Column {
          visible: root.tab === "battery"
          width: parent.width
          spacing: Style.space(10)

          PanelSectionHeader { text: root.t("section.battery"); foreground: root.fg; fontFamily: root.fontFamily }
          ButtonGroup {
            width: parent.width
            foreground: root.fg
            fontFamily: root.fontFamily
            fontSize: Style.font.bodySmall
            focusable: false
            value: root.status && root.status.chargeLimit !== null ? String(root.status.chargeLimit) : ""
            options: ["60", "70", "80", "90", "100"].map(function(v) { return { value: v, label: root.n(Number(v)) + "%" } })
            onChanged: function(v) { root.setChargeLimit(Number(v)) }
          }
          PlainText {
            // Above the limit on AC the battery just sits idle: the firmware
            // stops charging but cannot drain it while plugged in.
            readonly property bool holding: root.status && root.status.onAc
              && Model.num(root.status.chargeLimit) !== null && Model.num(root.status.batteryCapacity) !== null
              && root.status.batteryCapacity > root.status.chargeLimit
            text: holding
              ? root.t("battery.holding").arg(root.n(root.status.batteryCapacity)).arg(root.n(root.status.chargeLimit))
              : root.t("battery.hint")
            font.bold: holding
            opacity: holding ? 0.9 : 0.6
            font.pixelSize: Style.font.caption
            wrapMode: Text.WordWrap
            width: parent.width
          }
        }

        // ================= Audio tab =================
        Column {
          visible: root.tab === "audio"
          width: parent.width
          spacing: Style.space(10)
          readonly property bool on: !!(root.audio && root.audio.installed)

          PanelSectionHeader { text: root.t("section.speakers"); foreground: root.fg; fontFamily: root.fontFamily }
          Toggle {
            width: parent.width
            label: root.t("audio.tuning"); description: root.t("audio.tuning.desc")
            checked: parent.on
            foreground: root.fg; fontFamily: root.fontFamily
            onClicked: root.setAudioOn(!checked)
          }

          PanelSectionHeader { text: root.t("section.preset"); foreground: root.fg; fontFamily: root.fontFamily }
          ButtonGroup {
            width: parent.width
            enabled: parent.on
            opacity: parent.on ? 1 : 0.45
            foreground: root.fg
            fontFamily: root.fontFamily
            fontSize: Style.font.bodySmall
            focusable: false
            value: root.audio ? root.audio.preset : "dynamic"
            options: root.audioPresets.map(function(p) {
              return { value: p, label: root.t("audio.preset." + p), tooltip: root.t("audio.preset." + p + ".tip") }
            })
            onChanged: function(v) { root.setAudioPreset(v) }
          }
          PlainText {
            text: root.t("audio.preset." + (root.audio ? root.audio.preset : "dynamic") + ".tip")
            opacity: 0.7
            font.pixelSize: Style.font.caption
            wrapMode: Text.WordWrap
            width: parent.width
          }
          PanelSectionHeader { text: root.t("section.volumeMax"); foreground: root.fg; fontFamily: root.fontFamily }
          ButtonGroup {
            width: parent.width
            enabled: parent.on
            opacity: parent.on ? 1 : 0.45
            foreground: root.fg
            fontFamily: root.fontFamily
            fontSize: Style.font.bodySmall
            focusable: false
            value: root.audio && root.audio.boost !== undefined ? String(root.audio.boost) : "0"
            options: [
              { value: "0", label: root.t("audio.boost.off") },
              { value: "3", label: root.t("audio.boost.db").arg(root.n(3)) },
              { value: "6", label: root.t("audio.boost.db").arg(root.n(6)) },
              { value: "9", label: root.t("audio.boost.db").arg(root.n(9)) }
            ]
            onChanged: function(v) { root.setAudioBoost(Number(v)) }
          }
          PlainText {
            text: root.t("audio.boost.hint")
            opacity: 0.7
            font.pixelSize: Style.font.caption
            wrapMode: Text.WordWrap
            width: parent.width
          }
          PlainText {
            text: root.t("audio.hint")
            opacity: 0.55
            font.pixelSize: Style.font.caption
            wrapMode: Text.WordWrap
            width: parent.width
          }

          PanelSeparator {
            visible: Model.attr(root.status, "boot_sound") !== null
            foreground: root.fg
          }
          PanelSectionHeader {
            visible: Model.attr(root.status, "boot_sound") !== null
            text: root.t("section.system")
            foreground: root.fg
            fontFamily: root.fontFamily
          }
          Toggle {
            width: parent.width
            visible: Model.attr(root.status, "boot_sound") !== null
            label: root.t("system.bootSound"); description: root.t("system.bootSound.desc")
            checked: (Model.attr(root.status, "boot_sound") || {}).value === 1
            foreground: root.fg; fontFamily: root.fontFamily
            onClicked: root.setAttr("boot-sound", !checked)
          }
        }
        }

        PlainText {
          visible: root.errorText.length > 0
          text: root.errorText
          color: Commons.Color.accent
          font.pixelSize: Style.font.caption
          wrapMode: Text.WordWrap
          width: parent.width
        }
      }
    }
  }

  component PlainText: Text {
    textFormat: Text.PlainText
    color: root.fg
    font.family: root.fontFamily
  }

  component ModeTile: Button {
    id: tile
    required property string mode
    implicitHeight: contents.implicitHeight + Style.space(14)
    foreground: root.fg
    background: Style.normalFillFor(foreground, accent)
    bordered: true
    active: root.mode === mode
    tooltipText: root.modeTip(mode)
    Accessible.role: Accessible.RadioButton
    Accessible.name: label.text
    Accessible.checkable: true
    Accessible.checked: active
    Accessible.onPressAction: clicked()

    // Keep the active mode distinct from the hover and keyboard cursor.
    Rectangle {
      anchors.fill: parent
      visible: tile.active
      radius: tile.radius
      border.width: Style.space(2)
      border.color: tile.accent
      gradient: Gradient {
        GradientStop { position: 0; color: Qt.alpha(tile.accent, 0.16) }
        GradientStop { position: 0.4; color: Qt.alpha(tile.accent, 0) }
      }
    }

    Column {
      id: contents
      anchors.centerIn: parent
      width: Math.max(0, parent.width - Style.space(8))
      spacing: Style.space(4)

      OpticalGlyph {
        width: parent.width
        height: Style.font.title
        paintedSize: height
        fontSize: Style.font.iconLarge
        fontFamily: root.fontFamily
        color: root.fg
        text: Model.modeIcon(tile.mode)
      }
      PlainText {
        id: label
        width: parent.width
        horizontalAlignment: Text.AlignHCenter
        font.pixelSize: Style.font.caption
        fontSizeMode: Text.HorizontalFit
        minimumPixelSize: Math.round(font.pixelSize * 0.8)
        elide: Text.ElideRight
        text: root.t("mode." + tile.mode)
      }
    }
  }

  component TabSection: Column {
    id: tabs
    property var options: []
    property string value: ""
    property color foreground: root.fg
    property color accent: Commons.Color.accent
    property string fontFamily: root.fontFamily
    property real fontSize: Style.font.bodySmall
    property real contentPadding: Style.space(10)
    default property alias body: tabBody.children
    signal changed(string value)

    readonly property color surfaceColor: Qt.alpha(foreground, 0.045)
    readonly property color borderColor: Qt.alpha(foreground, 0.16)

    width: parent ? parent.width : 0
    spacing: 0

    RowLayout {
      width: parent.width
      spacing: 0
      Repeater {
        model: tabs.options
        delegate: Item {
          id: tabItem
          required property var modelData
          required property int index
          readonly property bool active: String(modelData.value) === tabs.value
          Layout.fillWidth: true
          implicitWidth: tabLabel.implicitWidth + Style.space(14)
          implicitHeight: Style.space(32)
          Accessible.role: Accessible.PageTab
          Accessible.name: String(modelData.label)
          Accessible.onPressAction: tabs.changed(String(modelData.value))

          Rectangle {
            anchors.fill: parent
            color: tabItem.active
              ? tabs.surfaceColor
              : (tabMouse.containsMouse ? Style.hoverFillFor(tabs.foreground, tabs.accent) : "transparent")
            Behavior on color { ColorAnimation { duration: Style.duration(80) } }
          }
          Rectangle {
            visible: tabItem.active
            anchors.top: parent.top; anchors.left: parent.left; anchors.right: parent.right
            height: 2; color: tabs.accent
          }
          Rectangle {
            visible: tabItem.active
            anchors.top: parent.top; anchors.bottom: parent.bottom; anchors.left: parent.left
            width: 1; color: tabs.borderColor
          }
          Rectangle {
            visible: tabItem.active
            anchors.top: parent.top; anchors.bottom: parent.bottom; anchors.right: parent.right
            width: 1; color: tabs.borderColor
          }
          Rectangle {
            visible: !tabItem.active
            anchors.left: parent.left; anchors.right: parent.right; anchors.bottom: parent.bottom
            height: 1; color: tabs.borderColor
          }
          Text {
            id: tabLabel
            anchors.centerIn: parent
            width: Math.min(implicitWidth, parent.width - Style.space(8))
            horizontalAlignment: Text.AlignHCenter
            elide: Text.ElideRight
            textFormat: Text.PlainText
            text: String(tabItem.modelData.label)
            font.family: tabs.fontFamily
            font.pixelSize: tabs.fontSize
            font.bold: tabItem.active
            color: tabs.foreground
            opacity: tabItem.active ? 1.0 : (tabMouse.containsMouse ? 0.9 : 0.62)
          }
          MouseArea {
            id: tabMouse
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: tabs.changed(String(tabItem.modelData.value))
          }
        }
      }
    }

    Item {
      width: parent.width
      implicitHeight: tabBody.implicitHeight + tabs.contentPadding * 2
      Rectangle { anchors.fill: parent; color: tabs.surfaceColor }
      Rectangle { anchors.top: parent.top; anchors.bottom: parent.bottom; anchors.left: parent.left; width: 1; color: tabs.borderColor }
      Rectangle { anchors.top: parent.top; anchors.bottom: parent.bottom; anchors.right: parent.right; width: 1; color: tabs.borderColor }
      Rectangle { anchors.left: parent.left; anchors.right: parent.right; anchors.bottom: parent.bottom; height: 1; color: tabs.borderColor }
      Column {
        id: tabBody
        anchors.left: parent.left; anchors.right: parent.right; anchors.top: parent.top
        anchors.margins: tabs.contentPadding
        spacing: Style.space(10)
      }
    }
  }

  component InfoPair: Item {
    property string label: ""
    property string value: ""
    width: parent ? parent.width : 0
    implicitHeight: Math.max(l.implicitHeight, v.implicitHeight)
    PlainText { id: l; text: label; opacity: 0.6; font.pixelSize: Style.font.bodySmall; anchors.left: parent.left }
    PlainText { id: v; text: value; font.pixelSize: Style.font.bodySmall; anchors.right: parent.right }
  }

  component LimitSlider: Column {
    id: ls
    property string label: ""
    property string attrName: ""
    property string key: ""
    readonly property var range: Model.attr(root.status, attrName) || { min: 0, max: 100 }
    readonly property real current: root.custom()[key]
    property real live: current
    width: parent ? parent.width : 0
    spacing: Style.space(4)

    Item {
      width: parent.width
      implicitHeight: lsLabel.implicitHeight
      PlainText { id: lsLabel; text: ls.label; opacity: 0.7; font.pixelSize: Style.font.bodySmall }
      PlainText {
        anchors.right: parent.right
        text: root.t("value.watts").arg(root.n(slider.dragging ? slider.liveValue : ls.current))
        font.pixelSize: Style.font.bodySmall
        font.bold: true
      }
    }
    PanelSlider {
      id: slider
      bar: root.bar
      width: parent.width
      minimum: ls.range.min || 0
      maximum: ls.range.max || 100
      step: 1
      integer: true
      value: ls.current
      onReleased: function(v) {
        var c = Object.assign({}, root.custom())
        c[ls.key] = Math.round(v)
        // Keep SPL <= SPPT <= FPPT while dragging any one of them.
        if (ls.key === "pl1") { c.pl2 = Math.max(c.pl2, c.pl1); c.pl3 = Math.max(c.pl3, c.pl2) }
        if (ls.key === "pl2") { c.pl1 = Math.min(c.pl1, c.pl2); c.pl3 = Math.max(c.pl3, c.pl2) }
        if (ls.key === "pl3") { c.pl2 = Math.min(c.pl2, c.pl3); c.pl1 = Math.min(c.pl1, c.pl2) }
        root.setCustom(c.base, c.pl1, c.pl2, c.pl3)
      }
    }
  }
}
