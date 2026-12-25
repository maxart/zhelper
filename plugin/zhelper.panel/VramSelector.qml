pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Layouts
import qs.Commons
import qs.Commons as Commons
import qs.Ui

Column {
  id: selector
  required property var panel
  required property var info
  required property bool busy
  signal requested(string index, int mib)

  property string draft: ""
  readonly property string selected: info.pending || draft || info.current
  readonly property int position: info.options.findIndex(o => o.index === selected)
  readonly property var choice: info.options[position]
  readonly property bool changed: !!choice && selected !== info.current && !info.pending
  readonly property var mem: panel.status && panel.status.memory
  readonly property real usableMiB: mem && mem.systemTotal && mem.vramTotal ? (mem.systemTotal + mem.vramTotal) / 1048576 : 0
  readonly property bool knownTotal: !!info.installedMiB && info.installedMiB >= usableMiB
  readonly property real ramMiB: choice ? (knownTotal ? info.installedMiB : usableMiB) - choice.mib : 0
  readonly property bool editable: !!choice && !busy && !info.pending

  readonly property var presets: info.presets || ({})
  property bool customRequested: false
  readonly property bool custom: customRequested || !presets[selected]
  readonly property string menuValue: custom ? "custom" : selected
  readonly property bool popupOpen: menu.popupOpen

  function openMenu() {
    if (editable) menu.open()
  }

  function navigate(dx, dy) {
    if (!editable || popupOpen) return
    if (custom && dx) choose(position + dx)
    else if (dy) openMenu()
  }

  function selectPreset(value) {
    if (!editable) return
    customRequested = value === "custom"
    if (!customRequested && presets[value]) draft = value
  }

  function reset() {
    draft = ""
    customRequested = false
  }

  function sizeLabel(mib) {
    if (mib < 1024) return panel.t("memory.mb").arg(panel.n(mib))
    return panel.t("memory.gb").arg(panel.n(mib / 1024, mib % 1024 ? 1 : 0))
  }

  // Step through firmware options, not raw GiB or firmware IDs.
  function choose(step) {
    if (!editable || !custom || !info.options[step]) return
    customRequested = true
    draft = info.options[step].index
  }

  spacing: Style.space(8)
  component Label: Text {
    textFormat: Text.PlainText
    font.family: selector.panel.fontFamily
    font.pixelSize: Style.font.bodySmall
    color: selector.panel.fg
  }

  RowLayout {
    width: parent.width
    PanelSectionHeader {
      Layout.fillWidth: true
      text: selector.panel.t("memory.title")
      foreground: selector.panel.fg
      fontFamily: selector.panel.fontFamily
    }
    Label {
      visible: selector.knownTotal
      opacity: 0.75
      text: selector.knownTotal ? selector.panel.t("memory.installed").arg(selector.sizeLabel(selector.info.installedMiB)) : ""
    }
  }

  Dropdown {
    id: menu
    objectName: "vgmPresets"
    width: parent.width
    visible: !!selector.choice
    enabled: selector.editable
    foreground: selector.panel.fg
    fontFamily: selector.panel.fontFamily
    label: selector.panel.t("memory.title")
    showLabel: false
    options: selector.info.options.filter(o => selector.presets[o.index]).map(o => ({
      value: o.index,
      label: selector.panel.t("memory." + selector.presets[o.index]).arg(selector.sizeLabel(o.mib))
    })).concat([{value: "custom", label: selector.panel.t("memory.custom")}])
    // Dropdown assigns value when picking an item. Keep Cancel and external
    // changes in sync even after that assignment.
    Binding on value { value: selector.menuValue }
    onChanged: function(value) { selector.selectPreset(value) }
  }

  Label {
    width: parent.width
    wrapMode: Text.WordWrap
    opacity: 0.85
    text: {
      if (!selector.choice) return selector.panel.t("memory.unsupported")
      if (selector.info.pending) return selector.panel.t("memory.pending").arg(selector.sizeLabel(selector.choice.mib))
      if (selector.custom) return selector.panel.t("memory.customHint")
      if (selector.presets[selector.selected] === "auto") return selector.panel.t("memory.autoHint")
      return selector.panel.t("memory.hint")
    }
  }

  PanelSeparator { foreground: selector.panel.fg; visible: !!selector.choice }
  PanelSectionHeader {
    visible: !!selector.choice
    text: !selector.knownTotal ? selector.panel.t("memory.estimated")
          : selector.info.pending || selector.changed ? selector.panel.t("memory.next")
          : selector.panel.t("memory.current")
    foreground: selector.panel.fg
    fontFamily: selector.panel.fontFamily
  }

  RowLayout {
    width: parent.width
    visible: !!selector.choice
    Label {
      Layout.fillWidth: true
      font.pixelSize: Style.font.title
      font.bold: true
      text: selector.ramMiB > 0 ? selector.panel.t("memory.ramSide").arg(selector.sizeLabel(selector.ramMiB)) : "—"
    }
    Label {
      font.pixelSize: Style.font.title
      font.bold: true
      text: selector.choice ? selector.panel.t("memory.vramSide").arg(selector.sizeLabel(selector.choice.mib)) : ""
    }
  }

  Rectangle {
    visible: !!selector.choice && !selector.custom && selector.ramMiB > 0
    width: parent.width
    height: Style.space(7)
    radius: height / 2
    color: Qt.alpha(selector.panel.fg, 0.25)
    Rectangle {
      anchors.right: parent.right
      height: parent.height
      radius: parent.radius
      width: selector.choice ? Math.max(Style.space(2), parent.width * selector.choice.mib / (selector.ramMiB + selector.choice.mib)) : 0
      color: Commons.Color.accent
    }
  }

  // Tick spacing represents choices. A proportional track would make the
  // 512 MiB and 1 GiB positions almost indistinguishable on a 128 GiB APU.
  Column {
    visible: !!selector.choice && selector.custom
    width: parent.width
    PanelSlider {
      id: slider
      objectName: "memorySplit"
      width: parent.width
      enabled: selector.editable
      opacity: enabled ? 1 : 0.55
      minimum: 0
      maximum: Math.max(0, selector.info.options.length - 1)
      step: 1
      integer: true
      tickCount: selector.info.options.length
      value: Math.max(0, selector.position)
      trackHeight: Style.space(6)
      knobSize: Style.space(18)
      trackColor: Qt.alpha(selector.panel.fg, 0.32)
      fillColor: trackColor
      tickColor: Qt.alpha(selector.panel.fg, 0.85)
      knobColor: Commons.Color.accent
      Accessible.role: Accessible.Slider
      Accessible.name: selector.panel.t("memory.split")
      Accessible.description: selector.choice ? selector.panel.t("memory.vramSide").arg(selector.sizeLabel(selector.choice.mib)) : ""
      Accessible.onIncreaseAction: selector.choose(selector.position + 1)
      Accessible.onDecreaseAction: selector.choose(selector.position - 1)
      onMoved: function(step) { selector.choose(step) }
    }
    RowLayout {
      width: parent.width
      Label { Layout.fillWidth: true; opacity: 0.75; text: selector.panel.t("memory.moreRam") }
      Label { opacity: 0.75; text: selector.panel.t("memory.moreVram") }
    }
  }

  Label {
    visible: selector.changed
    width: parent.width
    wrapMode: Text.WordWrap
    font.pixelSize: Style.font.caption
    opacity: 0.8
    text: selector.panel.t("memory.preview")
  }
  RowLayout {
    width: parent.width
    visible: selector.changed
    spacing: Style.space(8)
    Button {
      objectName: "resetSplit"
      enabled: selector.editable
      bordered: true
      foreground: selector.panel.fg
      fontFamily: selector.panel.fontFamily
      fontSize: Style.font.bodySmall
      text: selector.panel.t("memory.reset")
      onClicked: selector.reset()
    }
    Button {
      objectName: "applySplit"
      Layout.fillWidth: true
      enabled: selector.editable
      bordered: true
      foreground: selector.panel.fg
      fontFamily: selector.panel.fontFamily
      fontSize: Style.font.bodySmall
      text: selector.busy ? selector.panel.t("memory.saving")
            : selector.choice ? selector.panel.t("memory.apply").arg(selector.sizeLabel(selector.choice.mib)) : ""
      onClicked: {
        if (selector.changed && selector.editable)
          selector.requested(selector.choice.index, selector.choice.mib)
      }
    }
  }
}
