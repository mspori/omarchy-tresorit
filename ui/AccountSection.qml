pragma ComponentBehavior: Bound
import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// PLACEHOLDER from T37: the footer slot of ui/PanelContent.qml (section
// "footer"): account, Drive, Open app, Sign out. T45 replaces the body; keep
// the slot interface below, which PanelContent.bindSlot() sets and reads
// (see its header comment).
Item {
  id: root

  // Slot interface (PanelContent)
  property var service: null
  property var strings: null
  property var host: null
  property var cursor: null
  property string phase: ""
  property color foreground: Commons.Color.foreground
  property color urgent: Commons.Color.urgent
  property color dim: Qt.darker(foreground, 1.55)
  property string fontFamily: Style.font.family

  readonly property var cursorItems: [{ id: "account", parts: ["main"] }]

  function activate(target, how) {}

  implicitHeight: card.implicitHeight

  CursorSurface {
    id: card
    width: parent.width
    implicitHeight: label.implicitHeight + Style.spacing.rowPaddingX
    hasCursor: !!root.cursor && root.cursor.section === "footer"
    foreground: root.foreground

    PlainText {
      id: label
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      anchors.leftMargin: Style.space(10)
      anchors.rightMargin: Style.space(10)
      text: root.service ? root.service.account : ""
      color: root.dim
      font.family: root.fontFamily
      font.pixelSize: Style.font.caption
    }

    MouseArea {
      anchors.fill: parent
      hoverEnabled: true
      onPositionChanged: function(mouse) { if (root.host) root.host.hoverAt(card, mouse, "footer", "account", "main") }
    }
  }
}
