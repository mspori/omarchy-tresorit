pragma ComponentBehavior: Bound
import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// The footer slot of ui/PanelContent.qml (section "footer"), shown while
// Tresorit is installed and an account is known (PanelContent.showFooter):
//
//   ──────────────────────────────────────
//   Account: user@example.com
//   [Open Tresorit] [  Sign out  ] [Unlink device…]
//
// The buttons share the full width equally. When a label doesn't fit its
// share (a narrow panel, a long translation), Open Tresorit takes a line of
// its own above the other two, and if those still don't fit side by side,
// every button gets its own line: a label is never clipped.
//
// Cursor item "account", parts in reading order: whichever of
// ["openApp", "signOut", "unlink"] can be pressed. Entering the footer lands
// on the first one, so never on unlink while Open Tresorit is shown.
//
// What each state can do:
//   running (idle, syncing, error, restricted)  everything
//   stopped (paused)   Open Tresorit. Sign out and unlink need the daemon:
//                      they stay in place, disabled, and say on hover to
//                      resume (the hero switch does); the cursor skips them
//   anything else      Open Tresorit only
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
  readonly property bool paused: phase === "stopped"
  readonly property string account: service ? String(service.account || "") : ""
  readonly property bool showOpenApp: !!service && String(service.appPath || "") !== ""
  // Shown while running, and while paused as a reminder (disabled).
  readonly property bool showAccountActions: !!service && (running || paused)
  readonly property bool canUseAccountActions: !!service && running
  // Signing out, unlinking, starting or pausing: a second press would only
  // queue another account change behind it.
  readonly property bool accountBusy: !!service && String(service.pendingAction || "") !== ""

  // Every button shown, in reading order. `reason` is why it can't be used
  // now ("" = it can).
  readonly property var buttons: {
    var list = []
    if (showOpenApp) list.push({ part: "openApp", label: tr("account.openApp"), reason: "" })
    if (showAccountActions) {
      list.push({ part: "signOut", label: tr("account.signOut"),
                  reason: canUseAccountActions ? "" : tr("account.signOutNeedsResume") })
      list.push({ part: "unlink", label: tr("account.unlink"),
                  reason: canUseAccountActions ? "" : tr("account.unlinkNeedsResume") })
    }
    return list
  }

  readonly property var accountParts: buttons.filter(function(b) { return b.reason === "" })
    .map(function(b) { return b.part })

  readonly property var cursorItems: accountParts.length > 0 ? [{ id: "account", parts: accountParts }] : []

  function tr(key) { return strings ? strings.t(key) : "" }

  function press(part) {
    if (!service) return
    if (part === "openApp") {
      if (showOpenApp) service.openApp()
      return
    }
    if (!canUseAccountActions || accountBusy) return
    if (part === "signOut") service.signOut()
    else if (part === "unlink") service.unlinkDevice()
  }

  // Enter or Space (PanelContent).
  function activate(target, how) {
    if (target && target.section === "footer" && String(target.id) === "account") press(target.part)
  }

  function hasCursorOn(part) {
    return !!cursor && cursor.section === "footer" && String(cursor.id) === "account" && cursor.part === part
  }

  // ---- button layout ----------------------------------------------------
  readonly property real buttonSpacing: Style.space(6)
  readonly property real buttonHeight: openAppProbe.implicitHeight
  // "row": all on one line; "split": the first alone, the rest side by side
  // below it; "stack": one per line.
  readonly property string buttonLayout: {
    var n = buttons.length
    var w = column.width
    if (n <= 1) return "row"
    if (_widest(buttons) <= (w - (n - 1) * buttonSpacing) / n) return "row"
    if (n === 3 && _widest(buttons.slice(0, 1)) <= w
        && _widest(buttons.slice(1)) <= (w - buttonSpacing) / 2) return "split"
    return "stack"
  }

  readonly property int buttonLines: buttons.length === 0 ? 0
    : buttonLayout === "stack" ? buttons.length
    : buttonLayout === "split" ? 2
    : 1

  // Where button `index` goes: {x, y, width}, in reading order; a mirrored
  // (right-to-left) layout flips x, so Open Tresorit stays first.
  function cellOf(index) {
    var cell = _cellLtr(index)
    if (root.LayoutMirroring.enabled) cell.x = column.width - cell.x - cell.width
    return cell
  }

  function _cellLtr(index) {
    var n = buttons.length
    var w = column.width
    var step = buttonHeight + buttonSpacing
    var half = (w - buttonSpacing) / 2
    var share = (w - (n - 1) * buttonSpacing) / n
    if (buttonLayout === "stack") return { x: 0, y: index * step, width: w }
    if (buttonLayout === "split") {
      if (index === 0) return { x: 0, y: 0, width: w }
      return { x: (index - 1) * (half + buttonSpacing), y: step, width: half }
    }
    return { x: index * (share + buttonSpacing), y: 0, width: share }
  }

  implicitHeight: column.implicitHeight

  // The labels' natural widths, measured on buttons of the same style that
  // are never seen or pressed. Keyed by part.
  readonly property var naturalWidths: ({
    openApp: openAppProbe.implicitWidth,
    signOut: signOutProbe.implicitWidth,
    unlink: unlinkProbe.implicitWidth
  })

  function _widest(list) {
    return list.reduce(function(widest, b) { return Math.max(widest, naturalWidths[b.part] || 0) }, 0)
  }

  Item {
    id: probes
    objectName: "probes"
    opacity: 0
    enabled: false
    width: 0
    height: 0
    Accessible.ignored: true

    Button {
      id: openAppProbe
      text: root.tr("account.openApp")
      bordered: true
      fontSize: Style.font.bodySmall
      fontFamily: root.fontFamily
    }
    Button {
      id: signOutProbe
      text: root.tr("account.signOut")
      bordered: true
      fontSize: Style.font.bodySmall
      fontFamily: root.fontFamily
    }
    Button {
      id: unlinkProbe
      text: root.tr("account.unlink")
      bordered: true
      fontSize: Style.font.bodySmall
      fontFamily: root.fontFamily
    }
  }

  Column {
    id: column
    width: parent.width
    spacing: Style.space(8)

    PanelSeparator {
      foreground: root.foreground
    }

    PlainText {
      id: accountLabel
      width: parent.width
      visible: root.account !== ""
      // The address comes from the account: shown as it is, never as markup
      // (PlainText). A long one elides in the middle.
      text: root.strings ? root.strings.t("account.label").arg(root.account) : root.account
      color: root.dim
      font.family: root.fontFamily
      font.pixelSize: Style.font.caption
      elide: Text.ElideMiddle
    }

    Item {
      id: buttonArea
      objectName: "buttonArea"
      width: parent.width
      height: root.buttonLines * root.buttonHeight + Math.max(0, root.buttonLines - 1) * root.buttonSpacing
      visible: root.buttons.length > 0

      Repeater {
        model: root.buttons

        Item {
          id: cell
          required property var modelData
          required property int index
          readonly property var place: root.cellOf(index)
          readonly property bool available: modelData.reason === ""
          x: place.x
          y: place.y
          width: place.width
          height: root.buttonHeight

          Button {
            id: button
            anchors.fill: parent
            text: cell.modelData.label
            bordered: true
            fontSize: Style.font.bodySmall
            foreground: root.foreground
            fontFamily: root.fontFamily
            hasCursor: cell.available && root.hasCursorOn(cell.modelData.part)
            enabled: cell.available && (cell.modelData.part === "openApp" || !root.accountBusy)
            opacity: enabled ? 1 : 0.5
            Accessible.description: cell.modelData.reason
            onHovered: function(on) { if (on && root.host) root.host.pointAt("footer", "account", cell.modelData.part) }
            onClicked: root.press(cell.modelData.part)
          }

          // A disabled button takes no hover, so the reason it can't be
          // used is shown from here.
          MouseArea {
            id: reasonHover
            anchors.fill: parent
            visible: !cell.available
            hoverEnabled: true
            acceptedButtons: Qt.NoButton

            PanelToolTip {
              visible: reasonHover.containsMouse
              text: cell.modelData.reason
              fontFamily: root.fontFamily
            }
          }
        }
      }
    }
  }
}
