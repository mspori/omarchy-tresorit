import QtQuick
import "Assert.js" as Assert

// ui/PanelContent.qml driven through the key API Panel.qml's PanelKeyCatcher
// forwards to: the cursor walks the slots, keeps its tresor when the list
// reorders, Space and Enter do different things, Esc collapses before it
// closes, and the confirmation dialog takes the keys while it's open.
TestCase {
  id: root

  // PanelKeyCatcher mirrors Left/Right itself in a right-to-left layout, so
  // the content must not mirror them again.
  Item {
    id: mirrored
    width: 400
    height: 600
    LayoutMirroring.enabled: true
    LayoutMirroring.childrenInherit: true
  }

  property var made: []

  function rows() {
    return [
      { id: "Documents", name: "Documents", synced: true, syncPath: "/home/u/Tresorit/Documents", pending: "",
        canDisable: true,
        transfer: { status: "idle", filesLeft: 0, errors: 0 } },
      { id: "Photos", name: "Photos", synced: true, syncPath: "/home/u/Tresorit/Photos", pending: "",
        canDisable: true,
        transfer: { status: "idle", filesLeft: 0, errors: 0 } },
      { id: "Archive", name: "Archive", synced: false, pending: "", canEnable: true, defaultPath: "/home/u/Tresorit/Archive" }
    ]
  }

  function make(serviceProps, parentItem) {
    var sc = Qt.createComponent("../../tools/preview/FakeService.qml")
    Assert.equal(sc.status, Component.Ready, sc.errorString())
    var props = { tresors: rows(), totals: { filesLeft: 0, errors: 0, syncedCount: 2, tresorCount: 3 } }
    for (var k in serviceProps || {}) props[k] = serviceProps[k]
    // Assigned after creation, as Service.qml and the preview harness do:
    // createObject() would hand arrays over as list wrappers, not JS arrays.
    var service = sc.createObject(root)
    for (var key in props) service[key] = props[key]
    var cc = Qt.createComponent("../../ui/PanelContent.qml")
    Assert.equal(cc.status, Component.Ready, cc.errorString())
    var content = cc.createObject(parentItem || root, { service: service, width: 380 })
    Assert.ok(content, "PanelContent created")
    made.push(content, service)
    return content
  }

  function cleanup() {
    for (var i = 0; i < made.length; i++) made[i].destroy()
    made = []
  }

  function at(c) {
    return c.cursor ? c.cursor.section + ":" + c.cursor.id + ":" + c.cursor.part : "none"
  }

  function names(c) {
    return c.service.calls.map(function(call) { return call.name + "(" + call.args.join(",") + ")" })
  }

  function test_walks_slots_top_to_bottom() {
    var c = make()
    Assert.equal(at(c), "none")
    c.handleMove(0, 1)  // the first key only shows the cursor
    Assert.equal(at(c), "header:hero:switch")
    c.handleMove(0, 1)
    Assert.equal(at(c), "tabs:tabs:tresors")
    c.handleMove(0, 1)
    Assert.equal(at(c), "rows:Documents:main")
    c.handleMove(0, 3)
    Assert.equal(at(c), "footer:drive:switch")
    c.handleMove(0, 1)
    Assert.equal(at(c), "footer:account:openApp")
    c.handleMove(0, 1)
    Assert.equal(at(c), "footer:account:openApp", "stays at the bottom")
  }

  function test_keeps_identity_when_tresors_reorder() {
    var c = make()
    c.showCursorAt({ section: "rows", id: "Photos" })
    Assert.equal(at(c), "rows:Photos:main")
    Assert.equal(c.cursor.index, 1)
    // A new tresor sorts first and Photos stops syncing (moves to AVAILABLE).
    c.service.tresors = [{ id: "Alpha", name: "Alpha", synced: true, pending: "" }].concat(rows().map(function(r) {
      return r.id === "Photos" ? Object.assign({}, r, { synced: false }) : r
    }))
    Assert.equal(at(c), "rows:Photos:main")
    Assert.equal(c.cursor.index, 3, "Alpha, Documents, Archive, Photos")
    // Photos gone: focus stays on the row that took its place.
    c.service.tresors = rows().filter(function(r) { return r.id !== "Photos" })
    Assert.equal(at(c), "rows:Archive:main")
  }

  function test_space_toggles_enter_opens() {
    var c = make()
    c.showCursorAt({ section: "rows", id: "Documents" })
    c.handleReturn(); c.handleActivate(0)  // Enter
    c.handleActivate(0)                    // Space
    c.showCursorAt({ section: "rows", id: "Archive" })
    c.handleReturn(); c.handleActivate(0)  // Enter on an available row expands it
    Assert.equal(c.expandedTresorId, "Archive")
    Assert.equal(at(c), "rows:Archive:sync", "the cursor moves onto the strip's first action (T41)")
    c.handleActivate(0)                    // Space runs it: syncs
    Assert.deepEqual(names(c), ["openTresor(Documents)", "disableSync(Documents)", "enableSync(Archive)"])
  }

  // Enter on an available tresor expands its actions (like ⋯), also when
  // its old folder is still there: it never opens that folder or syncs by
  // itself. Since T41 the cursor moves onto the strip's first action ("Sync
  // to <old folder>"), so a second Enter syncs; Esc closes the strip and
  // puts the cursor on ⋯.
  function test_enter_on_available_with_old_folder_expands() {
    var c = make({ tresors: rows().concat([{ id: "Old", name: "Old", synced: false, pending: "", canEnable: true,
      linkedPath: "/home/u/Work/Old", linkedPathUsable: true }]) })
    c.showCursorAt({ section: "rows", id: "Old" })
    c.handleReturn(); c.handleActivate(0)
    Assert.equal(c.expandedTresorId, "Old")
    Assert.equal(at(c), "rows:Old:sync")
    Assert.deepEqual(names(c), [], "no openTresor, no enableSync")
    c.handleClose()
    Assert.equal(c.expandedTresorId, "")
    Assert.equal(at(c), "rows:Old:actions")
    c.handleReturn(); c.handleActivate(0)  // Enter on ⋯ opens it again
    Assert.equal(at(c), "rows:Old:sync")
    c.handleReturn(); c.handleActivate(0)
    Assert.deepEqual(names(c), ["enableSync(Old)"])
    Assert.equal(c.expandedTresorId, "")
  }

  function test_tabs_and_right_to_left() {
    var c = make({}, mirrored)
    Assert.ok(c.LayoutMirroring.enabled, "inherits mirroring")
    c.showCursorAt({ section: "tabs", id: "tabs" })
    Assert.equal(at(c), "tabs:tabs:tresors")
    c.handleMove(1, 0)  // what PanelKeyCatcher sends for Left under mirroring
    Assert.equal(at(c), "tabs:tabs:activity", "reading order, not mirrored twice")
    c.handleActivate(0)
    Assert.equal(c.currentTab, "activity")
    Assert.ok(c.service.activityVisible, "service told the activity tab is showing")
    c.handleMove(-1, 0)
    c.handleActivate(0)
    Assert.equal(c.currentTab, "tresors")
  }

  function test_activity_files_section() {
    var c = make({ recentFiles: [{ key: "k1", name: "a.txt", path: "/home/u/Tresorit/Documents/a.txt" },
      { key: "k2", name: "b.txt", path: "/home/u/Tresorit/Documents/b.txt" }] })
    c.initialTab = "activity"
    c.showCursorAt({ section: "tabs", id: "tabs" })
    c.handleMove(0, 2)
    Assert.equal(at(c), "files:recent:k2:main")
    c.handleReturn(); c.handleActivate(0)
    Assert.equal(c.service.calls[0].name, "openFile")
    Assert.equal(c.service.calls[0].args[0].key, "k2")
  }

  function test_escape_collapses_then_closes() {
    var c = make()
    var closed = 0
    c.closeRequested.connect(function() { closed++ })
    c.showCursorAt({ section: "rows", id: "Photos" })
    c.handleText(".", 0)
    Assert.equal(c.expandedTresorId, "Photos")
    c.handleClose()
    Assert.equal(c.expandedTresorId, "")
    Assert.equal(closed, 0)
    c.handleClose()
    Assert.equal(closed, 1)
    c.handleText("R", 0)
    Assert.deepEqual(names(c), ["refresh()"])
  }

  function test_dialog_takes_keys_first() {
    var c = make()
    var closed = 0
    c.closeRequested.connect(function() { closed++ })
    c.showCursorAt({ section: "rows", id: "Photos" })
    c.service.forgetFolder("Photos")
    Assert.ok(c.dialogOpen)
    c.handleMove(0, 1)
    Assert.equal(at(c), "rows:Photos:main", "cursor doesn't move under the dialog")
    c.handleClose()
    Assert.ok(!c.dialogOpen)
    Assert.equal(closed, 0, "Esc only closed the dialog")
    c.service.forgetFolder("Photos")
    c.handleMove(1, 0)     // to Cancel
    c.handleMove(1, 0)     // back to Forget
    c.handleReturn(); c.handleActivate(0)
    Assert.deepEqual(names(c), ["forgetFolder(Photos)", "cancelPending()", "forgetFolder(Photos)", "confirmPending()"])
  }

  function many(count) {
    var list = []
    for (var i = 0; i < count; i++) {
      var id = "T" + (i < 10 ? "0" : "") + i
      list.push({ id: id, name: id, synced: false, pending: "" })
    }
    return list
  }

  // The focused row's item lies inside the list's viewport.
  function cursorInView(c) {
    var flick = c.panelFlick
    var loader = flick.contentItem.children[0]
    var item = loader && loader.item ? loader.item.cursorTarget(c.cursor.id) : null
    if (!item || item.height <= 0 || flick.height <= 0) return false
    var top = item.mapToItem(flick.contentItem, 0, 0).y
    return top >= flick.contentY && top + item.height <= flick.contentY + flick.height
  }

  function test_scrolls_focused_row_into_view(done) {
    var c = make({ tresors: many(30) })
    c.maxHeight = 400  // room for the footer (Drive, account) and a few rows
    // Straight after creation: rows not laid out, Flickable not at its height.
    c.showCursorAt({ section: "rows", id: "T29" })
    waitFor(function() { return c.panelFlick.contentY > 0 && cursorInView(c) }, done, function() {
      var flick = c.panelFlick
      Assert.equal(flick.contentY, flick.contentHeight - flick.height, "scrolled to the last row")
      c.handleMove(0, -40)
      Assert.equal(at(c), "header:hero:switch")
      waitFor(function() { return c.panelFlick.contentY === 0 }, done)
    })
  }

  // The preview hint path: ui.cursor at index 14 of a long list, set right
  // after the content is created (tools/preview-panel.sh does this).
  function test_preview_cursor_scrolls_after_layout(done) {
    var c = make({ tresors: many(30) })
    c.previewCursor = { section: "rows", index: 14 }
    Assert.equal(at(c), "rows:T14:main")
    waitFor(function() { return c.panelFlick.contentY > 0 && cursorInView(c) }, done)
  }

  // A data change moves the focused row off screen: the list follows it.
  function test_follows_row_moved_by_data_change(done) {
    var c = make({ tresors: many(30) })
    c.maxHeight = 400  // room for the footer (Drive, account) and a few rows
    c.showCursorAt({ section: "rows", id: "T01" })
    waitFor(function() { return cursorInView(c) }, done, function() {
      Assert.equal(c.panelFlick.contentY, 0)
      // Renamed so it sorts last: row 29 of 30.
      c.service.tresors = many(30).map(function(r) { return r.id === "T01" ? Object.assign({}, r, { name: "Zulu" }) : r })
      Assert.equal(at(c), "rows:T01:main")
      waitFor(function() { return c.panelFlick.contentY > 0 && cursorInView(c) }, done)
    })
  }

  // With the real Service, pausing flips the phase at once while running
  // stays true until the next snapshot: the view follows the phase.
  function test_sections_follow_phase_not_flags() {
    var c = make()
    Assert.ok(c.showTabs)
    c.service.phase = "stopped"  // running and authenticated still true
    Assert.ok(c.showSetup && !c.showTabs, "paused: setup card, no tabs")
    c.service.phase = "signedOut"
    Assert.ok(c.showSetup && !c.showTabs)
    var phases = ["restricted", "error", "syncing", "idle"]
    for (var i = 0; i < phases.length; i++) {
      c.service.phase = phases[i]
      Assert.ok(c.showTabs && !c.showSetup, phases[i] + " shows the tabs")
    }
    c.service.running = false  // the snapshot catching up doesn't matter
    Assert.ok(c.showTabs)
  }

  function test_empty_phase_with_snapshot_is_unavailable() {
    var c = make({ phase: "" })
    Assert.equal(c.displayPhase, "unavailable")
    Assert.ok(c.showSetup && !c.showTabs)
  }

  function test_hover_ignored_under_dialog() {
    var c = make()
    c.showCursorAt({ section: "rows", id: "Photos" })
    c.service.forgetFolder("Photos")
    c.pointAt("rows", "Archive", "main")
    Assert.equal(at(c), "rows:Photos:main")
    c.service.cancelPending()
    c.pointAt("rows", "Archive", "main")
    Assert.equal(at(c), "rows:Archive:main")
  }

  function test_space_does_not_confirm_dialog() {
    var c = make()
    c.service.forgetFolder("Photos")
    c.handleActivate(0)  // Space
    Assert.ok(c.dialogOpen, "still open")
    c.handleReturn(); c.handleActivate(0)  // Enter
    Assert.ok(!c.dialogOpen)
    Assert.deepEqual(names(c), ["forgetFolder(Photos)", "confirmPending()"])
  }

  function test_expanded_row_cleared_when_not_shown() {
    var c = make()
    c.showCursorAt({ section: "rows", id: "Photos" })
    c.handleText(".", 0)
    Assert.equal(c.expandedTresorId, "Photos")
    c.selectTab("activity")
    Assert.equal(c.expandedTresorId, "", "tab switch collapses")
    c.selectTab("tresors")
    c.setExpanded("Photos")
    c.service.tresors = rows().filter(function(r) { return r.id !== "Photos" })
    Assert.equal(c.expandedTresorId, "", "tresor gone collapses")
    var closed = 0
    c.closeRequested.connect(function() { closed++ })
    c.handleClose()
    Assert.equal(closed, 1, "Esc closes straight away")
  }

  function test_dialog_returns_focus_to_key_target() {
    var c = make()
    var catcher = Qt.createQmlObject("import QtQuick; Item {}", root)
    made.push(catcher)
    c.keyTarget = catcher
    c.service.forgetFolder("Photos")
    Assert.ok(!catcher.focus)
    c.service.cancelPending()
    Assert.ok(catcher.focus, "focus handed back to the catcher")
  }

  function body(c) {
    var loader = c.panelFlick.contentItem.children[0]
    return loader ? loader.item : null
  }

  // Records every contentY the list takes from now on.
  function trackScroll(c) {
    var seen = []
    c.panelFlick.contentYChanged.connect(function() { seen.push(c.panelFlick.contentY) })
    return seen
  }

  function renamed(list, id, name) {
    return list.map(function(r) { return r.id === id ? Object.assign({}, r, { name: name }) : r })
  }

  // Each snapshot rebuilds every row. The focused row must be mapped laid
  // out, not at y=0, or the list jumps to the top and back.
  function test_data_change_keeps_scroll_with_keyboard_cursor(done) {
    var c = make({ tresors: many(30) })
    c.maxHeight = 400  // room for the footer (Drive, account) and a few rows
    c.showCursorAt({ section: "rows", id: "T15" })
    waitFor(function() { return c.panelFlick.contentY > 0 && cursorInView(c) }, done, function() {
      var start = c.panelFlick.contentY
      var seen = trackScroll(c)
      c.service.tresors = renamed(many(30), "T20", "Tx")      // after T15: nothing moves
      c.service.tresors = renamed(many(30), "T03", "Zulu")    // before T15: it moves up one row
      c.service.tresors = renamed(many(30), "T03", "Zulu").reverse()  // same rows, new order and objects
      delay(300, done, function() {
        Assert.equal(at(c), "rows:T15:main")
        Assert.ok(cursorInView(c), "focused row in view")
        Assert.ok(seen.indexOf(0) < 0, "never jumped to the top: " + JSON.stringify(seen))
        Assert.deepEqual(seen, [], "T15 stayed in view, so the list didn't move")
        Assert.equal(c.panelFlick.contentY, start)
        done()
      })
    })
  }

  // A pointer resting over a scrolled list: rebuilt rows land under it, and
  // hover events for them (even the last-created row, before layout) must
  // neither move the cursor nor scroll.
  function test_data_change_under_resting_pointer(done) {
    var c = make({ tresors: many(30) })
    c.maxHeight = 400  // room for the footer (Drive, account) and a few rows
    c.showCursorAt({ section: "rows", id: "T15" })
    waitFor(function() { return c.panelFlick.contentY > 0 && cursorInView(c) }, done, function() {
      // The pointer moves onto T12 and stops there.
      var row = body(c).cursorTarget("T12")
      c.hoverAt(row, { x: 20, y: 10 }, "rows", "T12", "main")  // first sample primes the gate
      c.hoverAt(row, { x: 24, y: 10 }, "rows", "T12", "main")
      Assert.equal(at(c), "rows:T12:main", "real movement moves the cursor")
      var spot = row.mapToItem(c, 24, 10)
      var start = c.panelFlick.contentY
      var seen = trackScroll(c)

      c.service.tresors = renamed(many(30), "T00", "Zulu")  // every row moves up one
      // What Qt sends a still pointer: hover on whatever row is now under
      // it, and on the newest row while it still sits at y=0.
      var list = body(c)
      var ids = ["T13", "T29", "T00"]
      for (var i = 0; i < ids.length; i++) {
        var item = list.cursorTarget(ids[i])
        var local = item.mapFromItem(c, spot.x, spot.y)
        c.hoverAt(item, { x: local.x, y: local.y }, "rows", ids[i], "main")
      }
      delay(300, done, function() {
        Assert.equal(at(c), "rows:T12:main", "a resting pointer doesn't move the cursor")
        Assert.ok(seen.indexOf(0) < 0, "never jumped to the top: " + JSON.stringify(seen))
        Assert.deepEqual(seen, [], "no scroll from hover")
        Assert.equal(c.panelFlick.contentY, start)
        // Moving the pointer again does count.
        var now = list.cursorTarget("T14")
        var p = now.mapFromItem(c, spot.x + 6, spot.y)
        c.hoverAt(now, { x: p.x, y: p.y }, "rows", "T14", "main")
        Assert.equal(at(c), "rows:T14:main")
        Assert.equal(c.panelFlick.contentY, start, "hover never scrolls")
        done()
      })
    })
  }

  // Keys place the cursor, then the user scrolls away by hand: the next
  // snapshot must not pull the list back to the cursor.
  function test_manual_scroll_not_undone_by_data_change(done) {
    var c = make({ tresors: many(30) })
    c.maxHeight = 400  // room for the footer (Drive, account) and a few rows
    c.showCursorAt({ section: "rows", id: "T15" })
    waitFor(function() { return c.panelFlick.contentY > 0 && cursorInView(c) }, done, function() {
      var flick = c.panelFlick
      // What a wheel or flick does: Flickable starts a movement, then moves.
      flick.movementStarted()
      flick.contentY = 0
      flick.movementEnded()
      Assert.ok(!cursorInView(c), "scrolled away from T15")
      var seen = trackScroll(c)
      c.service.tresors = renamed(many(30), "T20", "Tx")  // unrelated rename
      delay(300, done, function() {
        Assert.equal(at(c), "rows:T15:main", "cursor kept")
        Assert.deepEqual(seen, [], "list stays where the user put it")
        Assert.equal(flick.contentY, 0)
        // The next key press follows the cursor again.
        c.handleMove(0, 1)
        Assert.equal(at(c), "rows:T16:main")
        waitFor(function() { return cursorInView(c) }, done)
      })
    })
  }

  // An id given at creation, before the tresor list loads, is kept.
  function test_expanded_id_kept_until_list_loads() {
    var sc = Qt.createComponent("../../tools/preview/FakeService.qml")
    var service = sc.createObject(root)
    service.hasSnapshot = false
    service.phase = ""
    var cc = Qt.createComponent("../../ui/PanelContent.qml")
    var c = cc.createObject(root, { service: service, width: 380, expandedTresorId: "Photos" })
    made.push(c, service)
    Assert.equal(c.expandedTresorId, "Photos", "kept while loading")
    service.tresors = rows()
    service.hasSnapshot = true
    service.phase = "idle"
    Assert.equal(c.expandedTresorId, "Photos", "kept once the list shows it")
    var d = cc.createObject(root, { service: c.service, width: 380, expandedTresorId: "Nope" })
    made.push(d)
    Assert.equal(d.expandedTresorId, "", "an id the shown list doesn't have is dropped")
  }

  function test_slots_per_phase() {
    var loading = make({ hasSnapshot: false, phase: "" })
    Assert.equal(loading.displayPhase, "loading")
    Assert.ok(!loading.showSetup && !loading.showTabs, "quiet loading state")
    var odd = make({ phase: "somethingNew" })
    Assert.equal(odd.displayPhase, "unavailable")
    Assert.ok(odd.showSetup && !odd.showTabs)
    var out = make({ phase: "signedOut", authenticated: false })
    Assert.ok(out.showSetup && !out.showTabs)
    out.handleMove(0, 1)
    out.handleMove(0, 1)
    Assert.equal(at(out), "setup:setup:email")
    var idle = make()
    Assert.ok(idle.showTabs && !idle.showSetup)
  }
}
