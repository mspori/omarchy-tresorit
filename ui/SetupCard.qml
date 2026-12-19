pragma ComponentBehavior: Bound
import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// PLACEHOLDER from T37: the setup slot of ui/PanelContent.qml (section
// "setup"), shown while Tresorit isn't installed, can't be reached, is paused
// or is signed out. T39 replaces the body; keep the slot interface below,
// which PanelContent.bindSlot() sets and reads (see its header comment).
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

  readonly property var cursorItems: [{ id: "setup", parts: ["main"] }]

  // What the card does: sign in, resume, or check again.
  function activate(target, how) {
    if (!root.service) return
    if (root.phase === "signedOut") root.service.signIn("email")
    else if (root.phase === "stopped") root.service.startDaemon()
    else root.service.refresh()
  }

  implicitHeight: card.implicitHeight

  CursorSurface {
    id: card
    width: parent.width
    implicitHeight: label.implicitHeight + Style.spacing.rowPaddingX
    hasCursor: !!root.cursor && root.cursor.section === "setup"
    foreground: root.foreground

    PlainText {
      id: label
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      anchors.leftMargin: Style.space(10)
      anchors.rightMargin: Style.space(10)
      color: root.foreground
      font.family: root.fontFamily
      text: !root.strings ? ""
        : root.phase === "notInstalled" ? root.strings.t("phase.notInstalled")
        : root.phase === "stopped" ? root.strings.t("phase.stopped")
        : root.phase === "signedOut" ? root.strings.t("phase.signedOut")
        : root.strings.t("phase.unavailable")
    }

    MouseArea {
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onPositionChanged: function(mouse) { if (root.host) root.host.hoverAt(card, mouse, "setup", "setup", "main") }
      onClicked: root.activate({ section: "setup", id: "setup", part: "main" }, { toggle: false, modifiers: 0 })
    }
  }
}
