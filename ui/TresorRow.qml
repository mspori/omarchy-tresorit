pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Layouts
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "../Model.js" as Model

// One tresor in the Tresors tab (contracts §12):
//
//   [glyph] Name                      [⋯] (switch)
//           ~/Tresorit/Name · Up to date
//
// The main area (glyph and text) is the clickable part; the actions button
// and the switch take their own clicks, so nothing here depends on how wide
// the controls are, and a right-to-left layout mirrors it with the rest. The row only reports what happened: ui/TresorList.qml
// decides what a click or a toggle does.
CursorSurface {
  id: root

  // A snapshot row (contracts §4) plus `pending` (§10).
  property var row: null
  property var strings: null
  property bool running: false
  property string home: ""
  // Which of this row's cursor parts has the panel cursor: "main",
  // "actions", "switch", or "" when the cursor is elsewhere.
  property string cursorPart: ""
  // The row's action strip (T41) is open.
  property bool expanded: false
  property color urgent: Commons.Color.urgent
  property color dim: Qt.darker(foreground, 1.55)
  property string fontFamily: Style.font.family

  // The main area was clicked.
  signal mainClicked()
  // The pointer moved over the main area (for host.hoverAt()).
  signal mainHovered(var item, var mouse)
  // The pointer entered the actions button or the switch (for host.pointAt()).
  signal partHovered(string part)
  signal switchToggled()
  signal actionsRequested(string id)

  readonly property string tresorId: row ? String(row.id) : ""
  readonly property bool pending: Model.rowPending(row) !== ""
  readonly property var syncSwitch: Model.rowSwitch(row, running)
  readonly property var meta: root.strings
    ? Model.tresorMeta(row, home, root.strings.t, root.strings.tn, Commons.I18n.formatNumber)
    : { text: "", urgent: false }
  readonly property bool hasErrors: !!row && !!row.transfer && Number(row.transfer.errors) > 0
  readonly property bool showsSynced: !!row && (pending ? syncSwitch.checked : row.synced === true)
  // The folder turning the switch on syncs to: a remembered folder that is
  // still there, else the default location (contracts §9, enableSync()).
  readonly property string targetFolder: {
    if (!row) return ""
    if (row.linkedPath && row.linkedPathUsable === true) return String(row.linkedPath)
    return String(row.defaultPath || "")
  }
  // The switch's tooltip: what it will do, or why it can't (not while an
  // action runs: then what is under way, as the meta line says).
  readonly property string switchTip: {
    if (!root.strings || !row) return ""
    if (syncSwitch.busy) return meta.status || ""
    if (!syncSwitch.enabled) {
      return running ? root.strings.t("tresor.cantChange") : root.strings.t("tresor.paused")
    }
    if (syncSwitch.checked) return root.strings.t("tresor.stopSyncing")
    return targetFolder !== "" ? root.strings.t("tresor.syncTo").arg(Model.shortPath(targetFolder, home)) : ""
  }
  // The meta line's status after the location, in tresor.meta's own words
  // and order ("%1 · %2" with an empty location: " · Up to date"), so the
  // location can elide alone and the status stays whole.
  readonly property string metaStatusPart: !root.strings || meta.location === "" || meta.status === "" ? ""
    : root.strings.t("tresor.meta").arg("").arg(meta.status)

  // Where the name starts, from the row's leading edge: the action strip
  // lines its labels up with it.
  readonly property real textInset: content.anchors.leftMargin + glyph.implicitWidth + mainRow.spacing

  hasCursor: cursorPart === "main"
  current: expanded
  readonly property int verticalPadding: Style.spacing.controlPaddingY
  implicitHeight: content.implicitHeight + verticalPadding * 2

  RowLayout {
    id: content
    anchors.left: parent.left
    anchors.right: parent.right
    anchors.verticalCenter: parent.verticalCenter
    anchors.leftMargin: Style.space(10)
    anchors.rightMargin: Style.space(4)
    spacing: Style.space(8)

    // The glyph and text, and the main part's hit box over them (stretched
    // to the row's full height). Laid out with the controls, so it mirrors
    // and follows their real widths.
    Item {
      id: mainArea
      Layout.fillWidth: true
      // As tall as the tallest control, so the hit box spans the row.
      Layout.fillHeight: true
      implicitHeight: mainRow.implicitHeight

      MouseArea {
        id: mainMouse
        objectName: "tresorRowMainArea"
        anchors.fill: parent
        anchors.topMargin: -root.verticalPadding
        anchors.bottomMargin: -root.verticalPadding
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        onPositionChanged: function(mouse) { root.mainHovered(mainMouse, mouse) }
        onClicked: root.mainClicked()
      }

      RowLayout {
        id: mainRow
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        spacing: Style.space(10)

        Item {
          Layout.alignment: Qt.AlignVCenter
          implicitWidth: glyph.implicitWidth
          implicitHeight: glyph.implicitHeight

          // Folder: filled when synced, outline when available; urgent when
          // some of its files can't sync. A turning arrow while an action on
          // the row is under way.
          PlainText {
            id: glyph
            anchors.centerIn: parent
            visible: !root.pending
            text: root.showsSynced ? "󰉋" : "󰝰"
            color: root.hasErrors ? root.urgent : (root.showsSynced ? root.foreground : root.dim)
            font.family: root.fontFamily
            font.pixelSize: Style.font.icon
            elide: Text.ElideNone
          }

          PlainText {
            id: spinner
            objectName: "tresorRowSpinner"
            anchors.centerIn: parent
            visible: root.pending
            text: "󰑓"
            color: root.foreground
            font.family: root.fontFamily
            font.pixelSize: Style.font.icon
            elide: Text.ElideNone
            transformOrigin: Item.Center

            // As Omarchy's Button spins its icon while busy.
            RotationAnimation on rotation {
              from: 0
              to: 360
              duration: Style.duration(900)
              loops: Animation.Infinite
              running: spinner.visible && !Style.reduceMotion
            }
          }
        }

        ColumnLayout {
          Layout.fillWidth: true
          Layout.alignment: Qt.AlignVCenter
          spacing: Style.space(1)

          PlainText {
            objectName: "tresorRowName"
            Layout.fillWidth: true
            text: root.row ? String(root.row.name || "") : ""
            color: root.foreground
            font.family: root.fontFamily
            font.pixelSize: Style.font.body
            elide: Text.ElideRight
          }

          // Location (elided in the middle when short of room), then the
          // status, kept whole. The status sits right after the location's
          // drawn text, so an elided path leaves no gap before " · ". When
          // the row is too narrow for a few characters of path next to the
          // status, the location and its separator go and the status
          // shows alone.
          Item {
            id: metaRow
            objectName: "tresorRowMeta"
            readonly property string text: root.meta.text
            readonly property bool split: root.metaStatusPart !== ""
            // The fewest pixels of path worth showing (a stub like "/h…s"
            // says nothing).
            readonly property real minLocationWidth: location.font.pixelSize * 6
            readonly property bool showLocation: split && width - Math.ceil(statusMetrics.advanceWidth) >= minLocationWidth
            Layout.fillWidth: true
            implicitHeight: statusLabel.implicitHeight

            // Measures the status with its separator, independent of what
            // is shown (no layout widths feed back into it).
            TextMetrics {
              id: statusMetrics
              font: statusLabel.font
              text: root.metaStatusPart
            }

            PlainText {
              id: location
              objectName: "tresorRowLocation"
              visible: metaRow.showLocation
              anchors.left: parent.left
              anchors.verticalCenter: parent.verticalCenter
              width: Math.max(0, Math.min(Math.ceil(implicitWidth), metaRow.width - Math.ceil(statusMetrics.advanceWidth)))
              text: root.meta.location
              color: root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              elide: Text.ElideMiddle
            }

            PlainText {
              id: statusLabel
              objectName: "tresorRowStatus"
              anchors.left: parent.left
              anchors.leftMargin: location.visible ? Math.ceil(location.contentWidth) : 0
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
              text: !metaRow.split ? root.meta.text : (metaRow.showLocation ? root.metaStatusPart : root.meta.status)
              color: root.meta.urgent ? root.urgent : root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              // A whole line ("Not syncing · ~/path") elides in the middle.
              elide: metaRow.split ? Text.ElideRight : Text.ElideMiddle
            }
          }
        }
      }
    }

    PanelActionButton {
      id: actionsButton
      objectName: "tresorRowActions"
      Layout.alignment: Qt.AlignVCenter
      iconText: "⋯"
      tooltipText: root.strings ? root.strings.t("tresor.moreActions") : ""
      hasCursor: root.cursorPart === "actions"
      foreground: root.foreground
      fontFamily: root.fontFamily
      onHovered: function(on) { if (on) root.partHovered("actions") }
      onClicked: root.actionsRequested(root.tresorId)
    }

    ToggleSwitch {
      id: toggle
      objectName: "tresorRowSwitch"
      Layout.alignment: Qt.AlignVCenter
      visible: root.syncSwitch.visible
      checked: root.syncSwitch.checked
      busy: root.syncSwitch.busy
      hasCursor: root.cursorPart === "switch"
      foreground: root.foreground
      // Stays hoverable while it can't be used, so its tooltip still shows;
      // the list ignores the toggle then.
      opacity: root.syncSwitch.enabled || root.syncSwitch.busy ? 1 : 0.5
      onHovered: function(on) { if (on) root.partHovered("switch") }
      onToggled: root.switchToggled()
      Accessible.role: Accessible.CheckBox
      Accessible.name: root.row ? String(root.row.name || "") : ""

      PanelToolTip {
        visible: toggle.containsMouse && text !== ""
        text: root.switchTip
        fontFamily: root.fontFamily
      }
    }
  }
}
