pragma ComponentBehavior: Bound
import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// The footer slot of ui/PanelContent.qml (section "footer"), shown while
// Tresorit is installed and an account is known (PanelContent.showFooter):
//
//   ──────────────────────────────────────
//   Tresorit Drive                [Open] (on)
//   ~/TresoritDrive
//   user@example.com
//   [Open Tresorit] [Sign out]  Unlink device…
//
// Cursor items, in reading order:
//   drive    ["open", "switch"] or ["switch"]   ui/DriveRow.qml, not while
//                                               paused
//   account  ["openApp", "signOut", "unlink"]   whichever are shown
//
// What each state can do:
//   running (idle, syncing, error, restricted)  everything
//   stopped (paused)        Open Tresorit. The Drive row stays, disabled,
//                           saying to resume; sign out and unlink are hidden
//                           (the CLI needs the daemon; the hero switch resumes)
//   anything else           Open Tresorit only
// Open Tresorit needs the snapshot's appPath. Sign out and unlink go through
// the helper's confirmation (service.pendingConfirmation, shown by
// PanelContent's dialog), and wait while another account or daemon action
// (service.pendingAction) is under way. The slot interface is PanelContent's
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

  readonly property bool running: ["restricted", "error", "syncing", "idle"].indexOf(phase) >= 0
  readonly property string account: service ? String(service.account || "") : ""
  readonly property bool showDrive: !!service && (running || phase === "stopped")
  readonly property bool driveAvailable: showDrive && running
  readonly property bool showOpenApp: !!service && String(service.appPath || "") !== ""
  readonly property bool showAccountActions: !!service && running
  // Signing out, unlinking, starting or pausing: a second press would only
  // queue another account change behind it.
  readonly property bool accountBusy: !!service && String(service.pendingAction || "") !== ""

  readonly property var accountParts: {
    var parts = []
    if (showOpenApp) parts.push("openApp")
    if (showAccountActions) parts.push("signOut", "unlink")
    return parts
  }

  readonly property var cursorItems: {
    var items = []
    if (driveAvailable) items.push({ id: "drive", parts: driveRow.parts })
    if (accountParts.length > 0) items.push({ id: "account", parts: accountParts })
    return items
  }

  function tr(key) { return strings ? strings.t(key) : "" }

  function press(part) {
    if (!service) return
    if (part === "openApp") {
      if (showOpenApp) service.openApp()
      return
    }
    if (!showAccountActions || accountBusy) return
    if (part === "signOut") service.signOut()
    else if (part === "unlink") service.unlinkDevice()
  }

  // Enter or Space (PanelContent).
  function activate(target, how) {
    if (!target || target.section !== "footer") return
    if (String(target.id) === "drive") {
      if (driveAvailable) driveRow.press(target.part)
    } else if (String(target.id) === "account") {
      press(target.part)
    }
  }

  function hasCursorOn(part) {
    return !!cursor && cursor.section === "footer" && String(cursor.id) === "account" && cursor.part === part
  }

  implicitHeight: column.implicitHeight

  Column {
    id: column
    width: parent.width
    spacing: Style.space(8)

    PanelSeparator {
      foreground: root.foreground
    }

    DriveRow {
      id: driveRow
      width: parent.width
      visible: root.showDrive
      available: root.driveAvailable
      service: root.service
      strings: root.strings
      host: root.host
      cursor: root.cursor
      foreground: root.foreground
      dim: root.dim
      fontFamily: root.fontFamily
    }

    Column {
      width: parent.width
      spacing: Style.space(4)

      PlainText {
        id: accountLabel
        width: parent.width
        visible: text !== ""
        // From the account: shown as it is, never as markup (PlainText).
        text: root.account
        color: root.dim
        font.family: root.fontFamily
        font.pixelSize: Style.font.caption
        elide: Text.ElideMiddle
        Accessible.name: root.strings ? root.strings.t("account.signedInAs").arg(root.account) : root.account
      }

      // Wraps under a narrow width or a long translation.
      Flow {
        width: parent.width
        visible: root.accountParts.length > 0
        spacing: Style.space(6)

        Button {
          id: openAppButton
          visible: root.showOpenApp
          text: root.tr("account.openApp")
          bordered: true
          fontSize: Style.font.bodySmall
          foreground: root.foreground
          fontFamily: root.fontFamily
          hasCursor: root.hasCursorOn("openApp")
          onHovered: function(on) { if (on && root.host) root.host.pointAt("footer", "account", "openApp") }
          onClicked: root.press("openApp")
        }

        Button {
          id: signOutButton
          visible: root.showAccountActions
          text: root.tr("account.signOut")
          bordered: true
          fontSize: Style.font.bodySmall
          foreground: root.foreground
          fontFamily: root.fontFamily
          hasCursor: root.hasCursorOn("signOut")
          enabled: !root.accountBusy
          opacity: enabled ? 1 : 0.5
          onHovered: function(on) { if (on && root.host) root.host.pointAt("footer", "account", "signOut") }
          onClicked: root.press("signOut")
        }

        // Less prominent: no border and dim, as it can't be undone from here.
        Button {
          id: unlinkButton
          visible: root.showAccountActions
          text: root.tr("account.unlink")
          fontSize: Style.font.bodySmall
          foreground: root.dim
          fontFamily: root.fontFamily
          hasCursor: root.hasCursorOn("unlink")
          enabled: !root.accountBusy
          opacity: enabled ? 1 : 0.5
          onHovered: function(on) { if (on && root.host) root.host.pointAt("footer", "account", "unlink") }
          onClicked: root.press("unlink")
        }
      }
    }
  }
}
