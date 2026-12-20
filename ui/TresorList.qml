pragma ComponentBehavior: Bound
import QtQuick
import Quickshell
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "../Model.js" as Model

// The Tresors tab (contracts §12): SYNCED, then AVAILABLE, one row per
// tresor with a switch that syncs it to the default folder in one click.
//
// Row identity: the Repeater runs over a ListModel holding only tresor ids,
// reconciled by id on every snapshot (as v1's reconcileTresorRows did). A
// row that changes, or moves from AVAILABLE to SYNCED, keeps its delegate,
// so its hover, tooltip and spinner don't restart, and a new snapshot
// doesn't rebuild the list under the pointer. Each delegate reads its data
// from `rows` by id, and draws the group header when it is the first row
// of its group.
//
// Slot interface: see the header of ui/PanelContent.qml.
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

  readonly property string home: Quickshell.env("HOME") || ""
  readonly property bool running: !!service && service.running === true
  readonly property var groups: Model.tresorGroups(service ? service.tresors : [])
  // Drawn order: synced, then available. One "rows" section for both groups,
  // so focus follows a tresor that moves between them (ui/Cursor.js).
  readonly property var rows: groups.synced.concat(groups.available)
  readonly property int syncedCount: groups.synced.length
  // "id:<id>" -> position in rows (prefixed, so "__proto__" is an ordinary key).
  readonly property var positions: {
    var map = {}
    for (var i = 0; i < rows.length; i++) map["id:" + String(rows[i].id)] = i
    return map
  }
  // A row's parts don't depend on `pending`, so a row keeps them while an
  // action runs and the cursor stays on its switch (handoff T36 review).
  // The expanded row's action strip is a second line (Cursor.js `actions`).
  readonly property var cursorItems: rows.map(function(row) {
    var item = { id: String(row.id), kind: "tresor", parts: root.partsFor(row) }
    if (expandedTresorId !== "" && String(row.id) === expandedTresorId) {
      var actions = Model.tresorActions(row, root.running)
      if (actions.length > 0) item.actions = actions
    }
    return item
  })

  function partsFor(row) {
    var parts = ["main", "actions"]
    if (Model.rowSwitch(row, root.running).visible) parts.push("switch")
    return parts
  }

  function positionOf(id) {
    var p = positions["id:" + String(id)]
    return p === undefined ? -1 : p
  }

  function rowById(id) {
    var p = positionOf(id)
    return p >= 0 ? rows[p] : null
  }

  // ---------------------------------------------------------------------
  // What the row does

  // Click or Enter on the row's main part (contracts §12): a synced tresor
  // opens its folder; an available one opens or closes its action strip,
  // as the ⋯ button does. It never starts syncing (Space and the switch do
  // that) and never opens a folder that isn't syncing. Nothing while an
  // action on the row is under way.
  function activateMain(row) {
    if (!row || !service || Model.rowPending(row) !== "") return
    if (row.synced === true) service.openTresor(row.id)
    else toggleActions(row.id)
  }

  // The switch: on = enableSync (remembered or default folder), off =
  // disableSync. Ignored while it can't be used (daemon stopped, pending,
  // not allowed for this tresor).
  function toggleSync(row) {
    if (!row || !service || !Model.rowSwitch(row, running).enabled) return
    if (row.synced === true) service.disableSync(row.id)
    else service.enableSync(row.id)
  }

  // The ⋯ button: opens or closes the row's action strip (T41).
  function toggleActions(id) {
    if (!host) return
    host.setExpanded(expandedTresorId === String(id) ? "" : id)
  }

  // An action from the row's strip (ui/TresorActions.qml). Only one that
  // still applies runs: the row may have changed since the strip was drawn.
  // Syncing closes the strip, since the row moves to SYNCED; the others
  // leave it open, so a cancelled confirmation or folder picker returns to
  // it, and it shows what applies afterwards.
  function runAction(row, action) {
    if (!row || !service) return
    if (Model.tresorActions(row, running).indexOf(action) < 0) return
    var id = row.id
    switch (action) {
    case "open": service.openTresor(id); return
    case "reveal": service.showTresorInFiles(id); return
    case "custom":
    case "change":
      if (host) host.pickFolder(id)
      return
    }
    if (action === "sync" || action === "syncDefault") {
      if (host && expandedTresorId === String(id)) host.setExpanded("")
      if (action === "sync") service.enableSync(id)
      else service.enableSync(id, String(row.defaultPath))
    } else if (action === "default") service.useDefaultLocation(id)
    else if (action === "forget") service.forgetFolder(id)
  }

  // Enter/Space from the panel cursor. On the ⋯ button both open or close
  // the strip; elsewhere on the row's own line Space (how.toggle) flips the
  // switch and Enter does what the part does. In the action strip both run
  // the focused action, as on a button.
  function activate(target, how) {
    var row = rowById(target.id)
    if (!row) return
    if (target.inActions) runAction(row, target.part)
    else if (target.part === "actions") toggleActions(row.id)
    else if ((how && how.toggle) || target.part === "switch") toggleSync(row)
    else activateMain(row)
  }

  // Must return a laid-out item (PanelContent's slot contract): rows are
  // positioned at the Column's next polish, and scrolling to one that hasn't
  // been placed yet would jump the list. It is the row's whole entry, group
  // header included: that is the item the Column moves (PanelContent
  // follows its y), and it keeps SYNCED/AVAILABLE in view above a first row.
  function cursorTarget(id) {
    reconcile()
    for (var i = 0; i < repeater.count; i++) {
      var item = repeater.itemAt(i)
      if (item) item.forceLayout()
    }
    column.forceLayout()
    for (var j = 0; j < repeater.count; j++) {
      var entry = repeater.itemAt(j)
      if (entry && entry.stableId === String(id)) return entry
    }
    return null
  }

  // ---------------------------------------------------------------------
  // Stable rows

  ListModel { id: rowModel }

  // Brings rowModel to the order of `rows` with the fewest changes: rows
  // that stay are moved, not removed and inserted again.
  function reconcile() {
    var desired = rows
    for (var target = 0; target < desired.length; target++) {
      var id = String(desired[target].id)
      var found = -1
      for (var i = target; i < rowModel.count; i++) {
        if (rowModel.get(i).stableId === id) {
          found = i
          break
        }
      }
      if (found < 0) rowModel.insert(target, { stableId: id })
      else if (found !== target) rowModel.move(found, target, 1)
    }
    if (rowModel.count > desired.length) rowModel.remove(desired.length, rowModel.count - desired.length)
  }

  onRowsChanged: reconcile()
  Component.onCompleted: reconcile()

  implicitHeight: rows.length > 0 ? column.implicitHeight : empty.implicitHeight

  PlainText {
    id: empty
    objectName: "tresorListEmpty"
    visible: root.rows.length === 0
    width: parent.width
    topPadding: Style.space(12)
    bottomPadding: Style.space(12)
    horizontalAlignment: Text.AlignHCenter
    text: root.strings ? root.strings.t("tresor.empty") : ""
    color: root.dim
    font.family: root.fontFamily
    font.pixelSize: Style.font.bodySmall
  }

  Column {
    id: column
    visible: root.rows.length > 0
    width: parent.width
    spacing: Style.space(2)

    Repeater {
      id: repeater
      model: rowModel

      Column {
        id: entry
        required property string stableId
        readonly property int position: root.positionOf(stableId)
        readonly property var row: position >= 0 ? root.rows[position] : null
        readonly property bool firstSynced: position === 0 && root.syncedCount > 0
        readonly property bool firstAvailable: position >= 0 && position === root.syncedCount
        readonly property alias rowItem: rowItem
        readonly property string cursorPart: !!root.cursor && root.cursor.section === "rows"
          && String(root.cursor.id) === stableId ? String(root.cursor.part || "main") : ""

        width: column.width
        spacing: Style.space(4)
        visible: row !== null

        PanelSectionHeader {
          objectName: "tresorSectionHeader"
          visible: entry.firstSynced || entry.firstAvailable
          // Space above AVAILABLE, between the groups.
          // Flush with the panel edge, like the Activity tab's headers and
          // Omarchy's own panels (Dropbox, Bluetooth); the rows inset.
          topPadding: Math.ceil(fontSize * 0.15) + (entry.firstAvailable && root.syncedCount > 0 ? Style.space(10) : 0)
          text: !root.strings ? "" : (entry.firstSynced
            ? root.strings.t("tresor.section.synced")
            : root.strings.t("tresor.section.available"))
          foreground: root.foreground
          fontFamily: root.fontFamily
        }

        TresorRow {
          id: rowItem
          width: entry.width
          row: entry.row
          strings: root.strings
          running: root.running
          home: root.home
          cursorPart: entry.cursorPart
          expanded: root.expandedTresorId !== "" && root.expandedTresorId === entry.stableId
          foreground: root.foreground
          urgent: root.urgent
          dim: root.dim
          fontFamily: root.fontFamily

          onMainClicked: root.activateMain(entry.row)
          onMainHovered: function(item, mouse) {
            if (root.host) root.host.hoverAt(item, mouse, "rows", entry.stableId, "main")
          }
          onPartHovered: function(part) {
            if (root.host) root.host.pointAt("rows", entry.stableId, part)
          }
          onSwitchToggled: root.toggleSync(entry.row)
          onActionsRequested: function(id) { root.toggleActions(id) }
        }

        // The action strip: open while the row is expanded. Its height
        // animates (ease-out, 180 ms open, 120 ms close); it is clipped
        // meanwhile and gone once closed.
        Item {
          id: stripArea
          readonly property bool open: rowItem.expanded && entry.row !== null
          width: entry.width
          height: open ? strip.implicitHeight : 0
          visible: height > 0
          clip: true
          // Keeps the opening strip in view as it grows (host.reveal()).
          onHeightChanged: if (open && height > 0 && root.host && typeof root.host.reveal === "function") root.host.reveal(entry)

          Behavior on height {
            NumberAnimation {
              duration: stripArea.open ? Style.duration(180) : Style.duration(120)
              easing.type: Easing.OutCubic
            }
          }

          TresorActions {
            id: strip
            objectName: "tresorActions"
            width: parent.width
            // Kept while it closes, so it doesn't empty mid-animation.
            row: entry.row
            strings: root.strings
            running: root.running
            home: root.home
            indent: rowItem.textInset
            cursorPart: stripArea.open && entry.cursorPart !== ""
              && ["main", "actions", "switch"].indexOf(entry.cursorPart) < 0 ? entry.cursorPart : ""
            foreground: root.foreground
            dim: root.dim
            fontFamily: root.fontFamily
            onTriggered: function(action) { root.runAction(entry.row, action) }
            onHovered: function(action) {
              if (root.host) root.host.pointAt("rows", entry.stableId, action)
            }
          }
        }
      }
    }
  }
}
