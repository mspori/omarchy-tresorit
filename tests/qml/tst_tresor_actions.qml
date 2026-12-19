import QtQuick
import qs.Commons
import "Assert.js" as Assert

// ui/TresorActions.qml inside ui/PanelContent.qml, against the FakeService:
// which actions an expanded row offers, the keys (`.`/M, Down into the strip,
// Left/Right, Enter and Space, Esc back to ⋯), clicks and hover, and the
// service calls each action makes.
TestCase {
  id: root

  property var made: []

  function synced(name, extra) {
    return Object.assign({
      id: name, name: name, synced: true,
      syncPath: "/home/u/Tresorit/" + name, linkedPath: "/home/u/Tresorit/" + name, linkedPathUsable: true,
      defaultPath: "/home/u/Tresorit/" + name, usesDefaultPath: true,
      transfer: { status: "idle", filesLeft: 0, errors: 0 },
      canEnable: false, canDisable: true, canMove: true, canForget: false, pending: ""
    }, extra || {})
  }

  function available(name, extra) {
    return Object.assign({
      id: name, name: name, synced: false, syncPath: "", linkedPath: "", linkedPathUsable: false,
      defaultPath: "/home/u/Tresorit/" + name, usesDefaultPath: true,
      transfer: { status: "", filesLeft: 0, errors: 0 },
      canEnable: true, canDisable: false, canMove: false, canForget: false, pending: ""
    }, extra || {})
  }

  // Drawn order: Documents, Work (synced), Archive, Old (available).
  function rows() {
    return [
      synced("Documents"),
      synced("Work", { syncPath: "/home/u/Work/Docs", linkedPath: "/home/u/Work/Docs", usesDefaultPath: false }),
      available("Archive"),
      available("Old", { linkedPath: "/home/u/Backups/Old", linkedPathUsable: true, usesDefaultPath: false, canForget: true })
    ]
  }

  function make(serviceProps) {
    var sc = Qt.createComponent("../../tools/preview/FakeService.qml")
    Assert.equal(sc.status, Component.Ready, sc.errorString())
    var service = sc.createObject(root)
    var props = { tresors: rows(), totals: { filesLeft: 0, errors: 0, syncedCount: 2, tresorCount: 4 } }
    for (var k in serviceProps || {}) props[k] = serviceProps[k]
    // Assigned after creation: createObject() hands arrays over as list wrappers.
    for (var key in props) service[key] = props[key]
    var cc = Qt.createComponent("../../ui/PanelContent.qml")
    Assert.equal(cc.status, Component.Ready, cc.errorString())
    var content = cc.createObject(root, { service: service, width: 380 })
    Assert.ok(content, "PanelContent created")
    made.push(content, service)
    return content
  }

  function cleanup() {
    for (var i = 0; i < made.length; i++) made[i].destroy()
    made = []
  }

  function find(item, name) {
    if (!item) return null
    if (item.objectName === name) return item
    var kids = item.children || []
    for (var i = 0; i < kids.length; i++) {
      var hit = find(kids[i], name)
      if (hit) return hit
    }
    return null
  }

  function list(c) { return c.panelFlick.contentItem.children[0].item }
  function strip(c, id) { return find(list(c).cursorTarget(id), "tresorActions") }
  function labels(c, id) {
    var s = strip(c, id)
    return s.actions.map(function(a) { return s.buttonFor(a).text })
  }
  function at(c) { return c.cursor ? c.cursor.section + ":" + c.cursor.id + ":" + c.cursor.part : "none" }
  function names(c) {
    return c.service.calls.map(function(call) { return call.name + "(" + call.args.join(",") + ")" })
  }
  function enter(c) { c.handleReturn(); c.handleActivate(0) }

  // The runner's HOME isn't /home/u, so paths stay long.
  function test_actions_per_row() {
    var c = make()
    c.setExpanded("Documents")
    Assert.deepEqual(labels(c, "Documents"), ["Open folder", "Show in Files", "Change location…"], "synced at the default")
    c.setExpanded("Work")
    Assert.deepEqual(labels(c, "Work"), ["Open folder", "Show in Files", "Change location…", "Use default location"],
      "synced to a custom folder")
    c.setExpanded("Archive")
    Assert.deepEqual(labels(c, "Archive"), ["Sync to /home/u/Tresorit/Archive", "Sync to a custom folder…"],
      "available: syncing first")
    c.setExpanded("Old")
    Assert.deepEqual(labels(c, "Old"),
      ["Sync to /home/u/Backups/Old", "Sync to the default location", "Sync to a custom folder…", "Open folder",
        "Show in Files", "Forget folder"],
      "remembered folder elsewhere: synced back there or to the default, or forgotten")
    Assert.ok(!find(strip(c, "Old"), "tresorActionsNone").visible)
    // Only one strip open at a time.
    Assert.ok(!list(c).cursorTarget("Archive").rowItem.expanded)
    Assert.ok(list(c).cursorTarget("Old").rowItem.expanded)
    // Nothing applies: a quiet line, and no strip line for the cursor.
    c.service.tresors = [available("Locked", { canEnable: false })]
    c.setExpanded("Locked")
    Assert.deepEqual(strip(c, "Locked").actions, [])
    Assert.ok(find(strip(c, "Locked"), "tresorActionsNone").visible === strip(c, "Locked").visible)
    Assert.equal(find(strip(c, "Locked"), "tresorActionsNone").text, "Nothing to do here right now")
    Assert.equal(list(c).cursorItems[0].actions, undefined)
  }

  function test_keys_expand_navigate_activate() {
    var c = make()
    c.showCursorAt({ section: "rows", id: "Work", part: "actions" })
    c.handleText("m", 0)
    Assert.equal(c.expandedTresorId, "Work", "M opens the strip")
    Assert.equal(at(c), "rows:Work:open", "the cursor moves onto the first action")
    c.handleMove(1, 0)
    Assert.equal(at(c), "rows:Work:reveal")
    Assert.ok(strip(c, "Work").buttonFor("reveal").hasCursor, "the button shows the cursor")
    Assert.ok(!strip(c, "Work").buttonFor("open").hasCursor)
    var picked = []
    c.pickFolderRequested.connect(function(id) { picked.push(id) })
    enter(c)             // Show in Files
    c.handleMove(1, 0)
    c.handleActivate(0)  // Space on an action runs it too: Change location…
    Assert.deepEqual(picked, ["Work"], "Change location… asks PanelContent's host for a folder")
    c.handleMove(1, 0)
    c.handleMove(1, 0)
    Assert.equal(at(c), "rows:Work:default", "stops at the last action")
    c.handleMove(-1, 0)
    c.handleMove(-1, 0)
    c.handleMove(-1, 0)
    c.handleMove(-1, 0)
    Assert.equal(at(c), "rows:Work:open", "stops at the first action")
    enter(c)
    c.handleMove(1, 0)
    c.handleMove(1, 0)
    c.handleMove(1, 0)
    enter(c)             // Use default location: asks first
    Assert.deepEqual(names(c), ["showTresorInFiles(Work)", "openTresor(Work)", "useDefaultLocation(Work)"])
    Assert.ok(c.dialogOpen)
    c.handleClose()      // cancel
    Assert.ok(!c.dialogOpen)
    Assert.equal(c.expandedTresorId, "Work", "still open after the confirmation was cancelled")
    Assert.equal(at(c), "rows:Work:default", "on the button that asked")
    // Down past the strip reaches the next row; Up comes back into it.
    c.handleMove(0, 1)
    Assert.equal(at(c), "rows:Archive:main")
    c.handleMove(0, -1)
    Assert.equal(at(c), "rows:Work:open")
    // `.` from inside the strip closes it; the cursor goes back to ⋯.
    c.handleMove(1, 0)
    c.handleText(".", 0)
    Assert.equal(c.expandedTresorId, "")
    Assert.equal(at(c), "rows:Work:actions")
  }

  function test_escape_returns_to_actions_button() {
    var c = make()
    var closed = 0
    c.closeRequested.connect(function() { closed++ })
    c.showCursorAt({ section: "rows", id: "Documents", part: "actions" })
    enter(c)  // Enter on ⋯
    Assert.equal(c.expandedTresorId, "Documents")
    Assert.equal(at(c), "rows:Documents:open")
    c.handleMove(1, 0)
    c.handleMove(1, 0)
    Assert.equal(at(c), "rows:Documents:change")
    c.handleClose()
    Assert.equal(c.expandedTresorId, "", "Esc collapses")
    Assert.equal(at(c), "rows:Documents:actions", "focus back on ⋯, not the row's first part")
    Assert.equal(closed, 0)
    c.handleClose()
    Assert.equal(closed, 1, "then Esc closes")
    // Space on ⋯ opens it too, onto the first action; Esc back to ⋯.
    c.showCursorAt({ section: "rows", id: "Documents", part: "actions" })
    c.handleActivate(0)
    Assert.equal(at(c), "rows:Documents:open")
    c.handleClose()
    Assert.equal(at(c), "rows:Documents:actions")
    Assert.deepEqual(names(c), [], "Space on ⋯ doesn't flip the switch")
    // Opened from the switch with `.`: the same.
    c.showCursorAt({ section: "rows", id: "Documents", part: "switch" })
    c.handleText(".", 0)
    Assert.equal(at(c), "rows:Documents:open")
    c.handleClose()
    Assert.equal(at(c), "rows:Documents:actions")
  }

  // Enter on an available row opens the strip onto its first action; a
  // second Enter syncs it to the folder named there.
  function test_available_row_sync_in_two_steps() {
    var c = make()
    c.showCursorAt({ section: "rows", id: "Archive" })
    enter(c)
    Assert.equal(c.expandedTresorId, "Archive")
    Assert.equal(at(c), "rows:Archive:sync")
    enter(c)
    Assert.deepEqual(names(c), ["enableSync(Archive)"], "the remembered or default folder: no path")
    Assert.equal(c.expandedTresorId, "", "the strip closes as the row moves to SYNCED")
    Assert.equal(at(c), "rows:Archive:actions", "the cursor follows the row, on ⋯")
    // A custom folder goes through the picker.
    var picked = []
    c.pickFolderRequested.connect(function(id) { picked.push(id) })
    c.showCursorAt({ section: "rows", id: "Old" })
    c.handleText(".", 0)
    Assert.equal(at(c), "rows:Old:sync")
    c.handleMove(1, 0)
    c.handleMove(1, 0)
    Assert.equal(at(c), "rows:Old:custom")
    enter(c)
    Assert.deepEqual(picked, ["Old"])
    // Forget, on the last button.
    c.handleMove(1, 0)
    c.handleMove(1, 0)
    c.handleMove(1, 0)
    Assert.equal(at(c), "rows:Old:forget")
    enter(c)
    Assert.equal(names(c)[names(c).length - 1], "forgetFolder(Old)")
    Assert.ok(c.dialogOpen, "forgetting asks first")
  }

  // A remembered folder outside the default location: the second action
  // syncs to the default instead.
  function test_sync_to_default_location() {
    var c = make()
    c.showCursorAt({ section: "rows", id: "Old" })
    enter(c)
    c.handleMove(1, 0)
    Assert.equal(at(c), "rows:Old:syncDefault")
    enter(c)
    Assert.deepEqual(names(c), ["enableSync(Old,/home/u/Tresorit/Old)"])
    Assert.equal(c.expandedTresorId, "", "closes as the row moves to SYNCED")
  }

  // A row that changes group (available <-> synced) closes its strip: it
  // was for the other group. The cursor stays on the row.
  function test_strip_closes_when_row_changes_group() {
    var c = make()
    c.showCursorAt({ section: "rows", id: "Archive" })
    var row = list(c).cursorTarget("Archive").rowItem
    find(row, "tresorRowActions").clicked()  // the mouse: the cursor stays on main
    Assert.equal(c.expandedTresorId, "Archive")
    find(row, "tresorRowSwitch").toggled()
    Assert.deepEqual(names(c), ["enableSync(Archive)"])
    // The snapshot lands: Archive syncs.
    c.service.tresors = rows().map(function(r) { return r.id === "Archive" ? synced("Archive") : r })
    Assert.equal(c.expandedTresorId, "", "strip closed")
    Assert.equal(at(c), "rows:Archive:main", "cursor stays on the row")
    // The other way, by a snapshot alone, with the cursor in the strip.
    c.showCursorAt({ section: "rows", id: "Archive", part: "actions" })
    enter(c)
    Assert.equal(at(c), "rows:Archive:open")
    c.service.tresors = rows()
    Assert.equal(c.expandedTresorId, "", "closed when it stops syncing")
    Assert.equal(at(c), "rows:Archive:actions", "the cursor goes back to ⋯")
    // Changes within the group keep it open.
    c.setExpanded("Documents")
    c.service.tresors = rows().map(function(r) {
      return r.id === "Documents" ? Object.assign({}, r, { transfer: { status: "syncing", filesLeft: 2, errors: 0 } }) : r
    })
    Assert.equal(c.expandedTresorId, "Documents")
  }

  // A narrow strip elides a label that won't fit, at full size.
  function test_labels_elide_when_narrow() {
    var c = make()
    c.width = 200
    c.setExpanded("Old")
    var s = strip(c, "Old")
    var flow = find(s, "tresorActionsFlow")
    var b = s.buttonFor("syncDefault")
    Assert.equal(b.fullText, "Sync to the default location")
    Assert.ok(b.width <= flow.width + 0.5, "button within the strip")
    var label = null
    for (var i = 0; i < s.actions.length; i++) {
      var btn = s.buttonFor(s.actions[i])
      var x = btn.mapToItem(flow, 0, 0).x
      Assert.ok(x + btn.width <= flow.width + 0.5, s.actions[i] + " within the strip")
    }
    Assert.ok(b.text !== b.fullText && b.text.indexOf("…") >= 0, "elided: " + b.text)
  }

  // Opening with the mouse leaves the cursor where it is.
  function test_mouse_click_and_hover() {
    var c = make()
    var row = list(c).cursorTarget("Old").rowItem
    find(row, "tresorRowActions").clicked()
    Assert.equal(c.expandedTresorId, "Old", "⋯ opens the strip")
    Assert.equal(at(c), "none", "a click doesn't move the cursor into the strip")
    var s = strip(c, "Old")
    s.buttonFor("reveal").hovered(true)
    Assert.equal(at(c), "rows:Old:reveal", "hover moves the cursor onto the button")
    s.buttonFor("reveal").clicked()
    s.buttonFor("open").clicked()
    Assert.deepEqual(names(c), ["showTresorInFiles(Old)", "openTresor(Old)"])
    find(row, "tresorRowActions").clicked()
    Assert.equal(c.expandedTresorId, "", "⋯ again closes it")
    Assert.equal(at(c), "rows:Old:actions")
  }

  // An action that no longer applies doesn't run, and changes aren't offered
  // while the row is busy or Tresorit is paused.
  function test_stale_and_busy() {
    var c = make()
    c.setExpanded("Work")
    var s = strip(c, "Work")
    c.service.tresors = rows().map(function(r) { return r.id === "Work" ? Object.assign({}, r, { pending: "moving" }) : r })
    Assert.deepEqual(s.actions, ["open", "reveal"], "no changes while moving")
    list(c).runAction(list(c).rowById("Work"), "default")
    Assert.deepEqual(names(c), [], "a stale action is ignored")
    c.service.tresors = rows()
    c.service.running = false
    Assert.deepEqual(s.actions, ["open", "reveal"], "paused: open and show only")
  }

  // Opening the last row's strip in a short panel scrolls it into view,
  // without pushing the row's top out.
  function test_opening_strip_scrolls_into_view(done) {
    var c = make({ tresors: rows().concat(["A1", "A2", "A3", "A4"].map(function(n) { return available(n) })) })
    // Tall enough that the list (under the footer) holds a row and its
    // strip, short enough that it scrolls.
    c.maxHeight = 420
    var flick = c.panelFlick
    waitFor(function() { return flick.height > 0 && flick.contentHeight > flick.height }, done, function() {
      // "Old" just in view at the bottom edge, rows below it.
      var entry = list(c).cursorTarget("Old")
      flick.contentY = Math.max(0, entry.mapToItem(flick.contentItem, 0, 0).y + entry.height - flick.height)
      var y0 = flick.contentY
      find(entry.rowItem, "tresorRowActions").clicked()
      var area = strip(c, "Old").parent
      waitFor(function() { return area.height === strip(c, "Old").implicitHeight }, done, function() {
        var top = entry.mapToItem(flick.contentItem, 0, 0).y
        var bottom = top + entry.height
        Assert.ok(flick.contentY > y0, "scrolled down")
        Assert.ok(bottom <= flick.contentY + flick.height + 0.5, "the whole strip shows")
        Assert.ok(top >= flick.contentY - 0.5, "the row's top too")
        done()
      })
    })
  }

  // The strip opens with Style.duration(180) and closes with 120, ease-out,
  // and isn't drawn once closed.
  function test_strip_animates(done) {
    var c = make()
    var area = strip(c, "Documents").parent
    Assert.ok(!area.visible && area.height === 0, "closed: nothing drawn")
    c.setExpanded("Documents")
    waitFor(function() { return area.height === strip(c, "Documents").implicitHeight }, done, function() {
      Assert.ok(area.visible && area.height > 0)
      c.setExpanded("")
      waitFor(function() { return area.height === 0 }, done, function() {
        Assert.ok(!area.visible)
        done()
      })
    })
  }
}
