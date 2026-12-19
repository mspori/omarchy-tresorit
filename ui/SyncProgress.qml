import QtQuick
import qs.Commons
import qs.Commons as Commons

// The thin sync progress bar under the hero (contracts §12), like the Dropbox
// panel's syncProgress: shown only in the syncing phase with a known
// service.progress (0..1; -1 is unknown). The fill eases to each new value.
// A caption "N files left" sits after the bar only when the host asks for it
// (showCaption: StatusHero sets it when its meta doesn't already give the
// count) and the bar keeps at least half the width.
Item {
  id: root

  property var service: null
  property var strings: null
  property string phase: ""
  property color foreground: Commons.Color.foreground
  property color dim: Qt.darker(foreground, 1.55)
  property string fontFamily: Style.font.family
  // Off by default: the count usually repeats the hero's meta.
  property bool showCaption: false

  readonly property real rawProgress: service && typeof service.progress === "number" && isFinite(service.progress) ? service.progress : -1
  readonly property bool shown: phase === "syncing" && rawProgress >= 0
  readonly property real value: Math.max(0, Math.min(1, rawProgress))

  readonly property int filesLeft: {
    var t = service ? service.totals : null
    var n = t ? Number(t.filesLeft) : NaN
    return isFinite(n) && n > 0 ? Math.floor(n) : 0
  }
  readonly property string captionText: showCaption && strings && filesLeft > 0
    ? strings.tn("hero.filesLeft", filesLeft).arg(Commons.I18n.formatNumber(filesLeft))
    : ""
  readonly property real gap: Style.space(10)
  readonly property bool captionFits: captionText !== "" && caption.implicitWidth + gap <= width / 2

  visible: shown
  implicitHeight: shown ? Math.max(track.height, captionFits ? caption.implicitHeight : 0) : 0

  Rectangle {
    id: track
    anchors.left: parent.left
    anchors.verticalCenter: parent.verticalCenter
    width: root.captionFits ? parent.width - caption.implicitWidth - root.gap : parent.width
    height: Math.max(Style.space(4), Math.round(Style.spacing.controlHeight * 0.14))
    radius: height / 2
    color: Qt.alpha(root.foreground, 0.15)

    Rectangle {
      // At 0 % a dot marks where the fill starts.
      width: Math.max(parent.height, parent.width * root.value)
      height: parent.height
      radius: height / 2
      color: root.foreground

      Behavior on width {
        NumberAnimation { duration: Style.duration(180); easing.type: Easing.Bezier; easing.bezierCurve: Style.easeOut }
      }
    }
  }

  PlainText {
    id: caption
    anchors.right: parent.right
    anchors.verticalCenter: parent.verticalCenter
    visible: root.captionFits
    text: root.captionText
    color: root.dim
    font.family: root.fontFamily
    font.pixelSize: Style.font.bodySmall
  }
}
