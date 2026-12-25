import QtQuick
import qs.Commons
import "Model.js" as Model

// 8-point fan curve editor: x = temperature (20–100 °C), y = fan speed (0–100 %).
Item {
  id: root

  property var points: Model.DEFAULT_CURVE
  property color foreground: "white"
  property color accent: foreground
  property string fontFamily: ""
  property int dragIndex: -1
  property var draft: null
  readonly property var displayedPoints: draft || points

  signal edited(var points)

  // Leave room for the widest tick labels and the handles at both extremes.
  readonly property real padL: Style.space(32)
  readonly property real padT: Style.space(9)
  readonly property real padB: Style.space(23)
  readonly property real plotW: width - padL - Style.space(14)
  readonly property real plotH: height - padB - padT

  function xFor(t) { return padL + (t - 20) / 80 * plotW }
  function yFor(p) { return padT + (1 - p / 100) * plotH }
  function tFor(x) { return 20 + (x - padL) / plotW * 80 }
  function pFor(y) { return (1 - (y - padT) / plotH) * 100 }

  implicitHeight: Style.space(160)
  opacity: enabled ? 1 : 0.45
  onDisplayedPointsChanged: canvas.requestPaint()
  onWidthChanged: canvas.requestPaint()
  onHeightChanged: canvas.requestPaint()
  onForegroundChanged: canvas.requestPaint()
  onAccentChanged: canvas.requestPaint()

  Canvas {
    id: canvas
    anchors.fill: parent
    onPaint: {
      var ctx = getContext("2d")
      ctx.reset()
      var fg = root.foreground
      // Grid
      ctx.strokeStyle = Qt.rgba(fg.r, fg.g, fg.b, 0.12)
      ctx.lineWidth = 1
      for (var t = 20; t <= 100; t += 20) {
        ctx.beginPath(); ctx.moveTo(root.xFor(t), root.yFor(0)); ctx.lineTo(root.xFor(t), root.yFor(100)); ctx.stroke()
      }
      for (var p = 0; p <= 100; p += 25) {
        ctx.beginPath(); ctx.moveTo(root.xFor(20), root.yFor(p)); ctx.lineTo(root.xFor(100), root.yFor(p)); ctx.stroke()
      }
      var pts = root.displayedPoints
      if (!pts || pts.length !== 8) return
      // Fill under curve
      ctx.fillStyle = Qt.rgba(root.accent.r, root.accent.g, root.accent.b, 0.14)
      ctx.beginPath()
      ctx.moveTo(root.xFor(pts[0][0]), root.yFor(0))
      for (var i = 0; i < pts.length; i++) ctx.lineTo(root.xFor(pts[i][0]), root.yFor(pts[i][1]))
      ctx.lineTo(root.xFor(pts[7][0]), root.yFor(0))
      ctx.closePath(); ctx.fill()
      // Curve
      ctx.strokeStyle = root.accent
      ctx.lineWidth = 2
      ctx.beginPath()
      for (var j = 0; j < pts.length; j++) {
        var x = root.xFor(pts[j][0]), y = root.yFor(pts[j][1])
        if (j === 0) ctx.moveTo(x, y); else ctx.lineTo(x, y)
      }
      ctx.stroke()
    }
  }

  // Axis labels
  Repeater {
    model: [20, 40, 60, 80, 100]
    Text {
      required property var modelData
      textFormat: Text.PlainText
      text: modelData + "°"
      color: root.foreground; opacity: 0.5
      font.family: root.fontFamily; font.pixelSize: Style.font.caption
      x: root.xFor(modelData) - width / 2
      y: root.height - height
    }
  }
  Repeater {
    model: [0, 50, 100]
    Text {
      required property var modelData
      textFormat: Text.PlainText
      text: modelData + "%"
      color: root.foreground; opacity: 0.5
      font.family: root.fontFamily; font.pixelSize: Style.font.caption
      x: 0
      y: root.yFor(modelData) - height / 2
    }
  }

  Repeater {
    model: root.displayedPoints ? root.displayedPoints.length : 0
    Rectangle {
      required property int index
      readonly property var pt: root.displayedPoints[index]
      readonly property bool hot: root.dragIndex === index || handleMouse.containsMouse
      width: Style.space(hot ? 13 : 10); height: width; radius: width / 2
      x: root.xFor(pt[0]) - width / 2
      y: root.yFor(pt[1]) - height / 2
      color: hot ? root.accent : root.foreground
      border.color: root.accent
      border.width: 1

      MouseArea {
        id: handleMouse
        anchors.fill: parent
        anchors.margins: -Style.space(6)
        hoverEnabled: true
        enabled: root.enabled
        cursorShape: Qt.PointingHandCursor
        preventStealing: true
        onPressed: {
          root.dragIndex = index
          root.draft = root.points
        }
        onReleased: {
          root.dragIndex = -1
          root.edited(root.draft)
          root.draft = null
        }
        onCanceled: {
          root.dragIndex = -1
          root.draft = null
        }
        onPositionChanged: function(mouse) {
          if (!pressed) return
          var pos = mapToItem(root, mouse.x, mouse.y)
          root.draft = Model.constrainPoint(root.displayedPoints, index, root.tFor(pos.x), root.pFor(pos.y))
        }
      }
    }
  }
}
