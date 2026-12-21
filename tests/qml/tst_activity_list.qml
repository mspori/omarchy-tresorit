import QtQuick
import "Assert.js" as Assert

// The Activity tab (ui/ActivityList.qml, ui/ActivityRow.qml) inside
// ui/PanelContent.qml: the service's activityVisible follows the tab, Enter
// opens a file and the "show" part reveals it, Space does nothing, a file
// that can't be opened does nothing, ids stay unique when an active and a
// recent file share a key, rows survive a poll, cursorTarget() returns
// settled positions, and the truncated hint follows recentTruncated.
TestCase {
  id: root

  property var made: []
  readonly property real nowSec: Math.floor(Date.now() / 1000)

  function active() {
    return [
      { key: "k1", tresorId: "Documents", tresorName: "Documents", fileName: "Reports/report.pdf",
        status: "uploading", progress: 0.42, localPath: "/home/u/Tresorit/Documents/Reports/report.pdf", canOpen: true },
      { key: "k2", tresorId: "Photos", tresorName: "Photos", fileName: "IMG_1.jpg",
        status: "downloading", progress: null, localPath: "/home/u/Tresorit/Photos/IMG_1.jpg", canOpen: false }
    ]
  }

  function recent() {
    return [
      // Same key as an active file: the ids must still differ.
      { key: "k1", tresorId: "Documents", tresorName: "Documents", name: "report.pdf", folder: "Reports",
        path: "/home/u/Tresorit/Documents/Reports/report.pdf", modifiedTs: nowSec - 300, sizeBytes: 10 }
    ]
  }

  function make(serviceProps) {
    var sc = Qt.createComponent("../../tools/preview/FakeService.qml")
    Assert.equal(sc.status, Component.Ready, sc.errorString())
    var props = {
      tresors: [{ id: "Documents", name: "Documents", synced: true, syncPath: "/home/u/Tresorit/Documents", pending: "",
        transfer: { status: "syncing", filesLeft: 2, errors: 0 } }],
      totals: { filesLeft: 2, errors: 0, syncedCount: 1, tresorCount: 1 },
      phase: "syncing",
      activeFiles: active(),
      recentFiles: recent()
    }
    for (var k in serviceProps || {}) props[k] = serviceProps[k]
    // Assigned after creation, as the preview harness does.
    var service = sc.createObject(root)
    for (var key in props) service[key] = props[key]
    var cc = Qt.createComponent("../../ui/PanelContent.qml")
    Assert.equal(cc.status, Component.Ready, cc.errorString())
    var content = cc.createObject(root, { service: service, width: 380, height: 700 })
    Assert.ok(content, "PanelContent created")
    made.push(content, service)
    return content
  }

  function cleanup() {
    for (var i = 0; i < made.length; i++) made[i].destroy()
    made = []
  }

  function list(c) {
    var body = c.panelFlick.contentItem.children[0]
    Assert.ok(body && body.item, "body slot loaded")
    return body.item
  }

  function filesItems(c) {
    return c.layout.sections[4].items
  }

  function names(c) {
    return c.service.calls.filter(function(call) { return call.name !== "refresh" }).map(function(call) {
      return call.name + "(" + (call.args[0] && call.args[0].key !== undefined ? call.args[0].key : call.args.join(",")) + ")"
    })
  }

  function test_visibility_follows_tab() {
    var c = make()
    Assert.equal(c.service.activityVisible, false, "tresors tab first")
    c.selectTab("activity")
    Assert.equal(c.service.activityVisible, true, "activity tab shown")
    c.selectTab("tresors")
    Assert.equal(c.service.activityVisible, false, "back to tresors")
    c.selectTab("activity")
    c.service.phase = "stopped"
    Assert.equal(c.service.activityVisible, false, "tabs hidden while paused")
  }

  function test_ids_are_prefixed_and_unique() {
    var c = make()
    c.selectTab("activity")
    var items = filesItems(c)
    Assert.deepEqual(items.map(function(item) { return item.id }), ["active:k1", "active:k2", "recent:k1"])
    Assert.deepEqual(items[0].parts, ["main", "show"])
    Assert.deepEqual(items[1].parts, ["main"], "a file not on this device yet has no show button")
  }

  function test_enter_opens_and_show_reveals() {
    var c = make()
    c.selectTab("activity")
    c.showCursorAt({ section: "files", id: "active:k1", part: "main" })
    c.handleReturn()
    c.handleActivate(0)
    c.showCursorAt({ section: "files", id: "recent:k1", part: "show" })
    c.handleReturn()
    c.handleActivate(0)
    Assert.equal(c.service.calls[c.service.calls.length - 1].args[0].name, "report.pdf", "the recent row, not the active one")
    c.showCursorAt({ section: "files", id: "recent:k1", part: "main" })
    c.handleReturn()
    c.handleActivate(0)
    Assert.deepEqual(names(c), ["openFile(k1)", "showFileInFiles(k1)", "openFile(k1)"])
  }

  // Space flips switches (§12); file rows have none, so it does nothing,
  // on the row or on its button.
  function test_space_does_nothing() {
    var c = make()
    c.selectTab("activity")
    c.showCursorAt({ section: "files", id: "active:k1", part: "main" })
    c.handleActivate(0)
    c.showCursorAt({ section: "files", id: "recent:k1", part: "show" })
    c.handleActivate(0)
    Assert.deepEqual(names(c), [])
  }

  function test_unopenable_file_does_nothing_on_enter() {
    var c = make()
    c.selectTab("activity")
    c.showCursorAt({ section: "files", id: "active:k2", part: "main" })
    c.handleReturn()
    c.handleActivate(0)
    Assert.deepEqual(names(c), [])
    var row = list(c).cursorTarget("active:k2")
    Assert.ok(row, "row found")
    Assert.equal(row.canOpen, false)
    Assert.equal(row.canShow, false, "nothing to show either (Service._filePath)")
    row.open()
    row.show()
    Assert.deepEqual(names(c), [], "a click does nothing either")
  }

  function test_row_text() {
    var c = make()
    c.selectTab("activity")
    var l = list(c)
    var up = l.cursorTarget("active:k1")
    Assert.equal(up.fileName, "report.pdf")
    Assert.equal(up.meta, "Documents · uploading · 42 %")
    Assert.equal(up.progress, 0.42)
    var down = l.cursorTarget("active:k2")
    Assert.equal(down.meta, "Photos · downloading")
    Assert.equal(down.progress, -1, "no bar without progress")
    Assert.equal(l.cursorTarget("recent:k1").meta, "Documents · Reports · 5 min ago")
  }

  // Mid-line, "Just now" is lowercase.
  function test_just_now_inline() {
    var rows = recent()
    rows[0].modifiedTs = nowSec - 5
    var c = make({ recentFiles: rows })
    c.selectTab("activity")
    Assert.equal(list(c).cursorTarget("recent:k1").meta, "Documents · Reports · just now")
  }

  // T58: a file seen finishing a transfer reads by its sync time, a
  // modified one by its modified time, in the order the service gives.
  function test_synced_time_label() {
    var rows = [
      { key: "s1", tresorId: "Documents", tresorName: "Documents", name: "old.pdf", folder: "",
        path: "/home/u/Tresorit/Documents/old.pdf", modifiedTs: nowSec - 30 * 86400, sizeBytes: 1,
        syncedTs: nowSec - 120, direction: "download" },
      { key: "s2", tresorId: "Documents", tresorName: "Documents", name: "new.pdf", folder: "Reports",
        path: "/home/u/Tresorit/Documents/Reports/new.pdf", modifiedTs: nowSec - 300, sizeBytes: 1,
        syncedTs: nowSec - 5, direction: "upload" },
      recent()[0]
    ]
    var c = make({ recentFiles: rows })
    c.selectTab("activity")
    var l = list(c)
    Assert.deepEqual(l.recentIds, ["recent:s1", "recent:s2", "recent:k1"], "service order kept")
    Assert.equal(l.cursorTarget("recent:s1").meta, "Documents · synced 2 min ago")
    Assert.equal(l.cursorTarget("recent:s2").meta, "Documents · Reports · synced just now")
    Assert.equal(l.cursorTarget("recent:k1").meta, "Documents · Reports · 5 min ago")
  }

  function activeFile(n) {
    return { key: "n" + n, tresorId: "Documents", tresorName: "Documents", fileName: "f" + n + ".txt",
      status: "uploading", progress: 0.1, localPath: "/home/u/Tresorit/Documents/f" + n + ".txt", canOpen: true }
  }

  // A recent row's y in the list once everything is laid out: mapped through
  // the section columns, which cursorTarget() must have settled too.
  function settledY(l, item) {
    return item.mapToItem(l, 0, 0).y
  }

  // cursorTarget() returns a laid-out item right after the active list
  // grows or shrinks, without waiting for the next polish.
  function test_cursor_target_settles_after_active_rows_change(done) {
    var c = make()
    c.selectTab("activity")
    var l = list(c)
    var lists = [[], active().concat([1, 2, 3, 4, 5, 6].map(activeFile)), active().slice(0, 1)]
    var step = 0
    function next() {
      if (step === lists.length) {
        done()
        return
      }
      c.service.activeFiles = lists[step]
      var item = l.cursorTarget("recent:k1")
      Assert.ok(item, "recent row found")
      var y = settledY(l, item)
      // Let every pending polish run, then compare.
      delay(50, done, function() {
        Assert.equal(y, settledY(l, item), "step " + step + ": y at once equals settled y")
        step++
        next()
      })
    }
    delay(50, done, next)
  }

  function test_rows_survive_a_poll() {
    var c = make()
    c.selectTab("activity")
    var l = list(c)
    var before = l.cursorTarget("active:k2")
    var rows = active()
    rows[1].progress = 0.5
    // k1 finished; a new file came in front.
    c.service.activeFiles = [{ key: "k3", tresorId: "Documents", tresorName: "Documents", fileName: "new.txt",
      status: "uploading", progress: 0, localPath: "/home/u/Tresorit/Documents/new.txt", canOpen: true }, rows[1]]
    var after = l.cursorTarget("active:k2")
    Assert.ok(after === before, "same delegate for the same file")
    Assert.equal(after.progress, 0.5, "with the new data")
    Assert.equal(l.cursorTarget("active:k1"), null, "finished file gone")
    Assert.deepEqual(filesItems(c).map(function(item) { return item.id }), ["active:k3", "active:k2", "recent:k1"])
  }

  function recentFile(key) {
    return { key: key, tresorId: "Documents", tresorName: "Documents", name: key + ".txt", folder: "",
      path: "/home/u/Tresorit/Documents/" + key + ".txt", modifiedTs: nowSec - 60, sizeBytes: 1 }
  }

  // New recent keys while active files exist: cursorItems must never see
  // the new ids with the old id -> row map. A TypeError logged from
  // ui/ActivityList.qml on the way fails this file: tools/run-qml-test.sh
  // fails a run whose log has an uncaught JS error from a repository file.
  function test_new_recent_keys_with_active_files() {
    var c = make({ activeFiles: active().concat([1, 2, 3, 4, 5, 6].map(activeFile)),
      recentFiles: ["k1", "k2", "k3", "k4", "k5", "k6"].map(recentFile) })
    c.selectTab("activity")
    c.service.recentFiles = ["x0", "x1", "k1", "k2", "k3", "k4", "k5", "k6"].map(recentFile)
    var items = filesItems(c)
    Assert.equal(items.length, 16)
    Assert.deepEqual(items.slice(8, 11).map(function(item) { return item.id }), ["recent:x0", "recent:x1", "recent:k1"])
    // Every row resolved to its file: only active:k2 (not on this device) lacks "show".
    Assert.deepEqual(items.filter(function(item) { return item.parts.length !== 2 }).map(function(item) { return item.id }), ["active:k2"])
    c.service.activeFiles = []
    c.service.recentFiles = ["k6", "y0"].map(recentFile)
    Assert.deepEqual(filesItems(c).map(function(item) { return item.id }), ["recent:k6", "recent:y0"])
  }

  function test_truncated_hint() {
    var c = make()
    c.selectTab("activity")
    var l = list(c)
    Assert.equal(l.recentTruncated, false)
    c.service.recentTruncated = true
    Assert.equal(l.recentTruncated, true)
  }

  function test_empty_states() {
    var c = make({ activeFiles: [], recentFiles: [] })
    c.selectTab("activity")
    Assert.deepEqual(filesItems(c), [])
    Assert.ok(list(c).implicitHeight > 0, "empty states take room")
  }
}
