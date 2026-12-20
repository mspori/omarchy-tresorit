pragma ComponentBehavior: Bound
import QtQuick
import Quickshell
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "../Model.js" as Model

// Tresorit Drive, one line of the footer (ui/AccountSection.qml):
//
//   Tresorit Drive                      [Open] (on)
//   ~/TresoritDrive
//
// The switch mounts and unmounts it (service.mountDrive/unmountDrive) and
// spins while drive.pending; once mounted, an Open button (service.openDrive)
// and the mount point, shortened to ~, appear. Its cursor item is "drive"
// with the parts ["open", "switch"] (only "switch" while unmounted), in
// reading order. AccountSection owns the cursor and forwards Enter/Space to
// press(). With `available` false (Tresorit paused: Drive needs the daemon)
// the row stays as a reminder, dimmed, says why, and does nothing.
Item {
  id: root

  property var service: null
  property var strings: null
  property var host: null
  property var cursor: null
  property color foreground: Commons.Color.foreground
  property color dim: Qt.darker(foreground, 1.55)
  property string fontFamily: Style.font.family
  // False while Tresorit is paused: mounting needs the daemon.
  property bool available: true
  // For tests: the home folder the mount point is shortened against.
  property string home: Quickshell.env("HOME") || ""

  readonly property var drive: service && service.drive ? service.drive : ({})
  readonly property bool mounted: drive.mounted === true
  readonly property bool pending: drive.pending === true
  readonly property string path: String(drive.path || "")
  readonly property bool canOpen: available && mounted && path !== ""

  readonly property var parts: canOpen ? ["open", "switch"] : ["switch"]

  function tr(key) { return strings ? strings.t(key) : "" }

  readonly property string metaText: {
    if (!available) return tr("drive.needsResume")
    if (pending) return mounted ? tr("drive.unmounting") : tr("drive.mounting")
    if (canOpen) return Model.shortPath(path, home)
    if (mounted) return tr("drive.on")
    return tr("drive.offHint")
  }

  function toggle() {
    if (!service || pending || !available) return
    if (mounted) service.unmountDrive()
    else service.mountDrive()
  }

  function press(part) {
    if (!service || !available) return
    if (part === "switch") toggle()
    else if (part === "open" && canOpen) service.openDrive()
  }

  function hasCursorOn(part) {
    return !!cursor && cursor.section === "footer" && String(cursor.id) === "drive" && cursor.part === part
  }

  implicitHeight: Math.max(labels.implicitHeight, controls.implicitHeight)

  Column {
    id: labels
    anchors.left: parent.left
    anchors.right: controls.left
    anchors.rightMargin: Style.space(8)
    anchors.verticalCenter: parent.verticalCenter
    spacing: Style.space(1)

    PlainText {
      width: parent.width
      text: root.tr("drive.title")
      color: root.foreground
      font.family: root.fontFamily
      font.pixelSize: Style.font.bodySmall
    }

    PlainText {
      width: parent.width
      visible: text !== ""
      text: root.metaText
      color: root.dim
      font.family: root.fontFamily
      font.pixelSize: Style.font.caption
      // A long mount point keeps its start and its last folder.
      elide: root.canOpen && !root.pending ? Text.ElideMiddle : Text.ElideRight
    }
  }

  Row {
    id: controls
    anchors.right: parent.right
    anchors.verticalCenter: parent.verticalCenter
    spacing: Style.space(4)

    Button {
      id: openButton
      anchors.verticalCenter: parent.verticalCenter
      visible: root.canOpen
      text: root.tr("drive.open")
      bordered: true
      fontSize: Style.font.bodySmall
      foreground: root.foreground
      fontFamily: root.fontFamily
      hasCursor: root.hasCursorOn("open")
      onHovered: function(on) { if (on && root.host) root.host.pointAt("footer", "drive", "open") }
      onClicked: root.press("open")
    }

    ToggleSwitch {
      id: driveSwitch
      anchors.verticalCenter: parent.verticalCenter
      checked: root.mounted
      busy: root.pending
      interactive: root.available
      opacity: root.available ? 1 : 0.5
      hasCursor: root.hasCursorOn("switch")
      foreground: root.foreground
      onHovered: function(on) { if (on && root.host) root.host.pointAt("footer", "drive", "switch") }
      onToggled: root.toggle()

      readonly property string hint: root.mounted ? root.tr("drive.unmount") : root.tr("drive.mount")

      Accessible.role: Accessible.CheckBox
      Accessible.name: hint
      Accessible.checkable: true
      Accessible.checked: root.mounted
      Accessible.onPressAction: root.toggle()
      Accessible.onToggleAction: root.toggle()

      PanelToolTip {
        visible: driveSwitch.containsMouse
        text: driveSwitch.hint
        fontFamily: root.fontFamily
      }
    }
  }
}
