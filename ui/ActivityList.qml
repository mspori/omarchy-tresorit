pragma ComponentBehavior: Bound
import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "../Model.js" as Model

// The Activity tab body of ui/PanelContent.qml (section "files"):
//
//   SYNCING NOW      service.activeFiles, or "Nothing is syncing"
//   RECENT           service.recentFiles, or "No recent changes in synced tresors",
//                    and a quiet hint when the recent scan stopped at a limit
//
// Both lists are one "files" cursor section (ui/Cursor.js), with ids
// prefixed "active:<key>" and "recent:<key>" so a file in both stays two
// distinct items. Rows are kept by id across data changes (ListModels synced
// by id, not a Repeater over the arrays), so a poll moves rows instead of
// rebuilding them, and a progress bar animates instead of starting over.
//
// PanelContent binds service.activityVisible to the tab, so the service
// polls activity only while this is on screen; nothing here sets it.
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

  readonly property var activeRows: service && service.activeFiles ? service.activeFiles : []
  readonly property var recentRows: service && service.recentFiles ? service.recentFiles : []
  readonly property bool recentTruncated: !!service && service.recentTruncated === true
  // Ids and the id -> {row, active} map come from one binding, so nothing
  // ever reads new ids against the previous map (separate bindings would
  // update in either order when a poll brings new keys).
  readonly property var files: {
    var active = Model.activityIds(activeRows, "active")
    var recent = Model.activityIds(recentRows, "recent")
    var map = {}
    for (var i = 0; i < active.length; i++) map[active[i]] = { row: activeRows[i], active: true }
    for (var j = 0; j < recent.length; j++) map[recent[j]] = { row: recentRows[j], active: false }
    return { activeIds: active, recentIds: recent, entries: map }
  }
  readonly property var activeIds: files.activeIds
  readonly property var recentIds: files.recentIds
  readonly property var entries: files.entries

  readonly property var cursorItems: {
    var f = files
    return f.activeIds.concat(f.recentIds).map(function(id) {
      var entry = f.entries[id]
      return { id: id, kind: "file", parts: entry && Model.activityCanShow(entry.row, entry.active) ? ["main", "show"] : ["main"] }
    })
  }

  // Enter on a row opens the file; on its button, shows it. Space does
  // nothing here: it flips switches, and file rows have none (§12).
  function activate(target, how) {
    if (how && how.toggle) return
    var entry = target ? entries[String(target.id)] : null
    if (!entry || !service) return
    if (target.part === "show") {
      if (Model.activityCanShow(entry.row, entry.active)) service.showFileInFiles(entry.row)
    } else if (Model.activityCanOpen(entry.row, entry.active)) {
      service.openFile(entry.row)
    }
  }

  // Must return a laid-out item (PanelContent's slot contract). Innermost
  // first: a positioner lays out from its children's current sizes, so the
  // row lists settle before the sections holding them, and those before the
  // outer column (rows inserted above shift the RECENT section down).
  function cursorTarget(id) {
    activeColumn.forceLayout()
    recentColumn.forceLayout()
    activeSection.forceLayout()
    recentSection.forceLayout()
    column.forceLayout()
    var repeaters = [activeRepeater, recentRepeater]
    for (var r = 0; r < repeaters.length; r++) {
      for (var i = 0; i < repeaters[r].count; i++) {
        var item = repeaters[r].itemAt(i)
        if (item && item.cursorId === String(id)) return item
      }
    }
    return null
  }

  // Brings `model` (one "uid" role) in line with `ids`, keeping the entries
  // that stay: removes the ones that went, then moves or inserts in order.
  function syncModel(model, ids) {
    for (var i = model.count - 1; i >= 0; i--) {
      if (ids.indexOf(model.get(i).uid) < 0) model.remove(i)
    }
    for (var t = 0; t < ids.length; t++) {
      var found = -1
      for (var j = t; j < model.count; j++) {
        if (model.get(j).uid === ids[t]) {
          found = j
          break
        }
      }
      if (found < 0) model.insert(t, { uid: ids[t] })
      else if (found !== t) model.move(found, t, 1)
    }
  }

  onActiveIdsChanged: syncModel(activeModel, activeIds)
  onRecentIdsChanged: syncModel(recentModel, recentIds)
  Component.onCompleted: {
    syncModel(activeModel, activeIds)
    syncModel(recentModel, recentIds)
  }

  ListModel { id: activeModel }
  ListModel { id: recentModel }

  // Relative times ("5 min ago") move on once a minute while the tab is on
  // screen: one timer for every row.
  property real now: Date.now()

  Timer {
    id: minuteTimer
    interval: 60000
    repeat: true
    running: root.visible && !!root.service && root.service.panelOpen !== false
    onRunningChanged: if (running) root.now = Date.now()
    onTriggered: root.now = Date.now()
  }

  implicitHeight: column.implicitHeight

  component Hint: PlainText {
    width: parent ? parent.width : 0
    color: root.dim
    font.family: root.fontFamily
    font.pixelSize: Style.font.caption
    horizontalAlignment: Text.AlignHCenter
    wrapMode: Text.Wrap
    elide: Text.ElideNone
  }

  component FileRow: ActivityRow {
    required property string uid
    readonly property var entry: root.entries[uid] || null
    row: entry ? entry.row : null
    active: entry ? entry.active : false
    cursorId: uid
    service: root.service
    strings: root.strings
    host: root.host
    cursor: root.cursor
    now: root.now
    foreground: root.foreground
    dim: root.dim
    fontFamily: root.fontFamily
  }

  Column {
    id: column
    width: parent.width
    spacing: Style.space(16)

    Column {
      id: activeSection
      width: parent.width
      spacing: Style.space(8)

      PanelSectionHeader {
        text: root.strings ? root.strings.t("activity.syncingNow") : ""
        foreground: root.foreground
        fontFamily: root.fontFamily
      }

      Hint {
        visible: root.activeRows.length === 0
        text: root.strings ? root.strings.t("activity.nothingSyncing") : ""
      }

      Column {
        id: activeColumn
        visible: root.activeRows.length > 0
        width: parent.width
        spacing: Style.space(6)

        Repeater {
          id: activeRepeater
          model: activeModel
          FileRow { width: activeColumn.width }
        }
      }
    }

    Column {
      id: recentSection
      width: parent.width
      spacing: Style.space(8)

      PanelSectionHeader {
        text: root.strings ? root.strings.t("activity.recent") : ""
        foreground: root.foreground
        fontFamily: root.fontFamily
      }

      Hint {
        visible: root.recentRows.length === 0
        text: root.strings ? root.strings.t("activity.noRecent") : ""
      }

      Column {
        id: recentColumn
        visible: root.recentRows.length > 0
        width: parent.width
        spacing: Style.space(6)

        Repeater {
          id: recentRepeater
          model: recentModel
          FileRow { width: recentColumn.width }
        }
      }

      // The scan stopped at its limit: newer files may sit in folders it
      // didn't reach (contracts §5 truncated).
      Hint {
        visible: root.recentTruncated
        text: root.strings ? root.strings.t("activity.truncated") : ""
      }
    }
  }
}
