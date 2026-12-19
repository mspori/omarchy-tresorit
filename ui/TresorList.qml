pragma ComponentBehavior: Bound
import QtQuick
import Quickshell
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "../Model.js" as Model

// PLACEHOLDER from T37: the Tresors tab body of ui/PanelContent.qml (section
// "rows"). T40 replaces the body; keep the slot interface below, which
// PanelContent.bindSlot() sets and reads (see its header comment).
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
  // The row whose action strip is open; set it through host.setExpanded().
  property string expandedTresorId: ""

  readonly property var groups: Model.tresorGroups(service ? service.tresors : [])
  // Drawn order: synced, then available. One "rows" section for both groups,
  // so focus follows a tresor that moves between them (ui/Cursor.js).
  readonly property var rows: groups.synced.concat(groups.available)
  readonly property var cursorItems: rows.map(function(row) {
    return { id: String(row.id), kind: "tresor", parts: ["main", "switch"] }
  })

  function rowById(id) {
    for (var i = 0; i < rows.length; i++) {
      if (String(rows[i].id) === String(id)) return rows[i]
    }
    return null
  }

  // Enter: open a synced tresor, else start syncing it. Space: flip the
  // switch (contracts §12).
  function activate(target, how) {
    var row = rowById(target.id)
    if (!row || !root.service) return
    if (how.toggle || target.part === "switch") {
      if (row.synced) root.service.disableSync(row.id)
      else root.service.enableSync(row.id)
    } else if (row.synced) {
      root.service.openTresor(row.id)
    } else {
      root.service.enableSync(row.id)
    }
  }

  // Must return a laid-out item (PanelContent's slot contract): a rebuilt
  // Repeater's rows all sit at y=0 until the Column's next polish, and
  // scrolling to one of them then would jump the list.
  function cursorTarget(id) {
    column.forceLayout()
    for (var i = 0; i < repeater.count; i++) {
      var item = repeater.itemAt(i)
      if (item && String(item.row.id) === String(id)) return item
    }
    return null
  }

  implicitHeight: column.implicitHeight

  Column {
    id: column
    width: parent.width
    spacing: Style.space(6)

    Repeater {
      id: repeater
      model: root.rows

      CursorSurface {
        id: rowItem
        required property var modelData
        readonly property var row: modelData
        width: column.width
        implicitHeight: lines.implicitHeight + Style.spacing.rowPaddingX
        hasCursor: !!root.cursor && root.cursor.section === "rows" && String(root.cursor.id) === String(row.id)
        foreground: root.foreground

        Column {
          id: lines
          anchors.left: parent.left
          anchors.right: parent.right
          anchors.verticalCenter: parent.verticalCenter
          anchors.leftMargin: Style.space(10)
          anchors.rightMargin: Style.space(10)
          spacing: Style.space(1)

          PlainText {
            width: parent.width
            text: rowItem.row.name
            color: root.foreground
            font.family: root.fontFamily
          }

          PlainText {
            width: parent.width
            text: root.strings ? Model.tresorMeta(rowItem.row, Quickshell.env("HOME"), root.strings.t, root.strings.tn, Commons.I18n.formatNumber).text : ""
            color: root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
          }
        }

        MouseArea {
          anchors.fill: parent
          hoverEnabled: true
          cursorShape: Qt.PointingHandCursor
          onPositionChanged: function(mouse) { if (root.host) root.host.hoverAt(rowItem, mouse, "rows", rowItem.row.id, "main") }
          onClicked: root.activate({ section: "rows", id: rowItem.row.id, part: "main" }, { toggle: false, modifiers: 0 })
        }
      }
    }
  }
}
