import QtQuick
import "Assert.js" as Assert

// ui/PanelContent.qml driven through the key API Panel.qml's PanelKeyCatcher
// forwards to: the cursor walks the slots, keeps its tresor when the list
// reorders, Space and Enter do different things, one letter key per plugin
// action (C, F, R), the "where should it sync" and confirmation dialogs take
// the keys while open, and the key hint line (T62).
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

  function canMove(list) {
    return list.map(function(r) { return r.synced ? Object.assign({}, r, { canMove: true }) : r })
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

  function test_space_toggles_enter_opens(done) {
    var c = make()
    c.showCursorAt({ section: "rows", id: "Documents" })
    c.handleReturn(); c.handleActivate(0)  // Enter
    c.handleActivate(0)                    // Space
    c.showCursorAt({ section: "rows", id: "Archive" })
    c.handleReturn(); c.handleActivate(0)  // Enter on a tresor not on this device: nothing to open
    Assert.ok(!c.dialogOpen)
    Assert.deepEqual(names(c), ["openTresor(Documents)", "disableSync(Documents)"])
    c.handleActivate(0)                    // Space: asks where first
    Assert.ok(c.dialogOpen && c.askWhere.opened, "where should it sync")
    Assert.equal(c.askWhere.selectedIndex, 2, "starts on Use default")
    c.handleReturn(); c.handleActivate(0)  // an Enter straight after the Space that opened it
    Assert.ok(c.askWhere.opened, "a key right after opening doesn't choose")
    delay(c.activationGuardMs + 100, done, function() {
      c.handleReturn(); c.handleActivate(0)
      Assert.ok(!c.dialogOpen)
      Assert.deepEqual(names(c), ["openTresor(Documents)", "disableSync(Documents)", "enableSync(Archive)"],
        "Use default: enableSync with no folder")
      done()
    })
  }

  // A remembered folder that is still there: Enter opens it, F forgets it.
  function test_remembered_row() {
    var c = make({ tresors: rows().concat([{ id: "Old", name: "Old", synced: false, pending: "", canEnable: true,
      canForget: true, linkedPath: "/home/u/Work/Old", linkedPathUsable: true }]) })
    c.showCursorAt({ section: "rows", id: "Old" })
    c.handleReturn(); c.handleActivate(0)
    c.handleText("f", 0)
    Assert.deepEqual(names(c), ["openTresor(Old)", "forgetFolder(Old)"])
    Assert.ok(c.dialogOpen && c.dialog.opened, "forgetting asks first")
    c.handleClose()
    // Space syncing back in one click: tst_tresor_list (test_click_switch_and_icon).
  }

  // The where dialog: arrows move, Space never chooses, Esc cancels and the
  // cursor stays on the row; "Choose a folder…" asks for the chooser.
  function test_where_dialog_keys() {
    var c = make()
    var picks = []
    c.pickFolderRequested.connect(function(id) { picks.push(id) })
    c.showCursorAt({ section: "rows", id: "Archive", part: "switch" })
    Assert.ok(c.askWhereToSync("Archive"))
    Assert.equal(c.askWhere.title, "Where should Archive sync?")
    Assert.equal(c.askWhere.detail.replace(/\u200B/g, ""), "Default folder: /home/u/Tresorit/Archive", "the default in full")
    c.handleMove(0, -1)
    Assert.equal(c.askWhere.selectedIndex, 2, "stops at the top")
    c.handleMove(0, 1)
    Assert.equal(c.askWhere.selectedIndex, 1, "down to Choose a folder…")
    c.handleMove(1, 0)
    Assert.equal(c.askWhere.selectedIndex, 0, "Right goes down too")
    c.handleMove(0, 1)
    Assert.equal(c.askWhere.selectedIndex, 0, "stops at the bottom")
    c.handleMove(-1, 0)
    Assert.equal(c.askWhere.selectedIndex, 1)
    c.handleActivate(0)  // Space
    Assert.ok(c.askWhere.opened, "Space doesn't choose")
    c.handleMove(0, 1)
    Assert.equal(at(c), "rows:Archive:switch", "the cursor doesn't move under the dialog")
    c.handleClose()
    Assert.ok(!c.dialogOpen, "Esc cancels")
    Assert.deepEqual(names(c), [])
    Assert.equal(at(c), "rows:Archive:switch")
    Assert.ok(c.askWhereToSync("Archive"))
    c.askWhere.selectedIndex = 1
    c.handleReturn(); c.handleActivate(0)
    Assert.deepEqual(picks, ["Archive"], "Choose a folder… opens the chooser")
    Assert.deepEqual(names(c), [], "nothing synced yet")
    // Refused for rows it doesn't apply to.
    Assert.ok(!c.askWhereToSync("Documents"), "synced")
    Assert.ok(!c.askWhereToSync("Nope"))
    c.service.running = false
    Assert.ok(!c.askWhereToSync("Archive"), "paused")
  }

  // Raw keys (handleKey) while the dialog has the focus: a held Enter can't
  // choose, Space is swallowed, Esc cancels.
  function test_where_dialog_raw_keys() {
    var c = make()
    Assert.ok(c.askWhereToSync("Archive"))
    c._repeatBlocked = true  // as after the key press that opened it
    Assert.ok(c.handleKey({ key: Qt.Key_Return, text: "\r", isAutoRepeat: true, modifiers: 0 }))
    Assert.ok(c.askWhere.opened, "a held Enter doesn't choose")
    Assert.ok(c.handleKey({ key: Qt.Key_Space, text: " ", isAutoRepeat: false, modifiers: 0 }))
    Assert.ok(c.askWhere.opened)
    Assert.ok(c.handleKey({ key: Qt.Key_Down, text: "", isAutoRepeat: false, modifiers: 0 }))
    Assert.equal(c.askWhere.selectedIndex, 1)
    Assert.ok(c.handleKey({ key: Qt.Key_Escape, text: "", isAutoRepeat: false, modifiers: 0 }))
    Assert.ok(!c.askWhere.opened)
    Assert.deepEqual(names(c), [])
  }

  // The three buttons are always stacked, "Use default" on top, inside the
  // card: at the real panel width (370), wide and narrow.
  function test_where_dialog_stacked() {
    var c = make()
    var widths = [370, 700, 260]
    for (var i = 0; i < widths.length; i++) {
      c.width = widths[i]
      Assert.ok(c.askWhereToSync("Archive"))
      find(c.askWhere, "syncChoiceButtons").forceLayout()
      var card = find(c.askWhere, "syncChoiceCard")
      var top = find(c.askWhere, "syncChoiceButton2")
      var mid = find(c.askWhere, "syncChoiceButton1")
      var cancel = find(c.askWhere, "syncChoiceButton0")
      var a = top.mapToItem(card, 0, 0)
      var b = mid.mapToItem(card, 0, 0)
      var d = cancel.mapToItem(card, 0, 0)
      Assert.ok(a.y < b.y && b.y < d.y, widths[i] + ": Use default, Choose a folder…, Cancel, top to bottom")
      Assert.ok(Math.abs(a.x - d.x) < 0.5 && Math.abs(top.width - cancel.width) < 0.5, widths[i] + ": one column")
      Assert.ok(d.y + cancel.height <= card.height, widths[i] + ": inside the card")
      Assert.ok(c.implicitHeight >= card.height, "the panel is tall enough for it")
      c.handleClose()
    }
  }

  // No default folder: only "Choose a folder…" (selected) and "Cancel",
  // with a line that says so.
  function test_where_dialog_without_default() {
    var c = make({ tresors: rows().map(function(r) { return r.id === "Archive" ? Object.assign({}, r, { defaultPath: "" }) : r }) })
    Assert.ok(c.askWhereToSync("Archive"))
    Assert.ok(!c.askWhere.hasDefault)
    Assert.equal(c.askWhere.detail, "There's no default folder. Choose one.")
    Assert.equal(find(c.askWhere, "syncChoiceButton2"), null, "no Use default button")
    Assert.equal(c.askWhere.selectedIndex, 1, "Choose a folder… selected")
    c.handleMove(0, -1)
    Assert.equal(c.askWhere.selectedIndex, 1, "nothing above it")
    c.askWhere.useDefault()  // even if something asked for it
    Assert.deepEqual(names(c), [], "nothing synced to an empty path")
  }

  // Clicks right after opening don't count (the second click of a double
  // click on the switch), and a resting pointer doesn't change the choice.
  function test_where_dialog_pointer(done) {
    var c = make()
    Assert.ok(c.askWhereToSync("Archive"))
    Assert.ok(c.askWhere.clickGuarded)
    var cancel = find(c.askWhere, "syncChoiceButton0")
    var mouse = null
    for (var i = 0; i < cancel.children.length; i++) if (cancel.children[i] instanceof MouseArea) mouse = cancel.children[i]
    mouse.clicked(null)
    Assert.ok(c.askWhere.opened, "a click straight after opening is ignored")
    // A pointer resting where Cancel appeared: one sample, no movement.
    c.askWhere.pointerOver(0, mouse, { x: 10, y: 10 })
    Assert.equal(c.askWhere.selectedIndex, 2, "still Use default")
    c.askWhere.pointerOver(0, mouse, { x: 14, y: 10 })
    Assert.equal(c.askWhere.selectedIndex, 0, "real movement selects")
    delay(c.activationGuardMs + 100, done, function() {
      mouse.clicked(null)
      Assert.ok(!c.askWhere.opened, "a later click counts")
      Assert.deepEqual(names(c), [])
      done()
    })
  }

  // A line break in a name doesn't break the dialog's title.
  function test_where_dialog_one_line_name() {
    var c = make({ tresors: rows().map(function(r) { return r.id === "Archive" ? Object.assign({}, r, { name: "Q1\nReports" }) : r }) })
    Assert.ok(c.askWhereToSync("Archive"))
    Assert.equal(c.askWhere.title, "Where should Q1 Reports sync?")
  }

  // The dialog follows its tresor, and gives way to a confirmation.
  function test_where_dialog_closes_when_row_changes() {
    var c = make()
    Assert.ok(c.askWhereToSync("Archive"))
    c.service.tresors = rows().map(function(r) { return r.id === "Archive" ? Object.assign({}, r, { synced: true }) : r })
    Assert.ok(!c.askWhere.opened, "started syncing elsewhere")
    c.service.tresors = rows()
    Assert.ok(c.askWhereToSync("Archive"))
    c.selectTab("activity")
    Assert.ok(!c.askWhere.opened, "list not shown")
    c.selectTab("tresors")
    Assert.ok(c.askWhereToSync("Archive"))
    c.service.forgetFolder("Photos")
    Assert.ok(!c.askWhere.opened && c.dialog.opened, "one dialog at a time")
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

  // Esc closes; one letter per plugin action: R refreshes, C changes a
  // synced row's folder, F forgets a remembered one; the old . and M do
  // nothing.
  function test_escape_and_letter_keys() {
    var c = make({ tresors: canMove(rows()) })
    var closed = 0
    var picks = []
    c.closeRequested.connect(function() { closed++ })
    c.pickFolderRequested.connect(function(id) { picks.push(id) })
    c.showCursorAt({ section: "rows", id: "Photos" })
    c.handleText(".", 0)
    c.handleText("m", 0)
    c.handleText("M", 0)
    c.handleText("f", 0)  // nothing to forget on a synced row
    Assert.deepEqual(names(c), [])
    Assert.deepEqual(picks, [])
    c.handleText("C", 0)
    Assert.deepEqual(picks, ["Photos"])
    c.showCursorAt({ section: "rows", id: "Archive" })
    c.handleText("c", 0)
    Assert.deepEqual(picks, ["Photos"], "no folder to change on a tresor not on this device")
    c.showCursorAt({ section: "footer", id: "account" })
    c.handleText("c", 0)
    Assert.deepEqual(picks, ["Photos"], "only on rows")
    c.handleText("R", 0)
    Assert.deepEqual(names(c), ["refresh()"])
    // With Ctrl, Alt or Super held the letters are someone else's; Shift is fine.
    c.showCursorAt({ section: "rows", id: "Photos" })
    c.handleText("c", Qt.ControlModifier)
    c.handleText("c", Qt.AltModifier)
    c.handleText("r", Qt.AltModifier)
    c.handleText("r", Qt.MetaModifier)
    c.handleKey({ key: Qt.Key_C, text: "c", isAutoRepeat: false, modifiers: Qt.ControlModifier })
    Assert.deepEqual(picks, ["Photos"], "no chooser from Ctrl/Alt+C")
    Assert.deepEqual(names(c), ["refresh()"], "no refresh from Alt/Super+R")
    c.handleText("C", Qt.ShiftModifier)
    Assert.deepEqual(picks, ["Photos", "Photos"])
    c.handleClose()
    Assert.equal(closed, 1)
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
    c.maxHeight = 400  // room for the footer and a few rows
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
    c.maxHeight = 400  // room for the footer and a few rows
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

  // The hint line: hidden until a key is pressed in the panel, lists what
  // applies to the focused item, hides again on mouse use and under a dialog.
  function test_key_hint_line() {
    var c = make({ tresors: canMove(rows()) })
    var line = find(c, "keyHintLine")
    Assert.ok(line, "hint line")
    Assert.ok(!line.visible && c.shownKeyHints.length === 0, "hidden before any key")
    c.showCursorAt({ section: "rows", id: "Documents" })
    Assert.equal(c.shownKeyHints.length, 0, "a placed cursor alone doesn't show it")
    c.handleMove(0, 0)
    Assert.ok(c.keyboardMode)
    Assert.equal(line.text, "Space stop syncing · Enter open · C change folder · R refresh")
    c.handleMove(1, 0)  // onto the icon: Enter presses it, C already says so
    Assert.equal(line.text, "Space stop syncing · C change folder · R refresh")
    c.showCursorAt({ section: "rows", id: "Archive" })
    Assert.equal(line.text, "Space sync · R refresh")
    c.showCursorAt({ section: "tabs", id: "tabs" })
    Assert.equal(line.text, "Enter select · R refresh")
    c.showCursorAt({ section: "rows", id: "Archive" })
    c.handleActivate(0)  // Space: the dialog covers the panel
    Assert.equal(c.shownKeyHints.length, 0, "hidden under a dialog")
    c.handleClose()
    c.pointAt("rows", "Photos", "main")
    Assert.ok(!c.keyboardMode, "mouse use hides it")
    Assert.equal(c.shownKeyHints.length, 0)
    c.handleMove(0, 0)
    Assert.ok(c.keyboardMode)
    c.pointerPressed()  // what the press watcher calls on a click without movement
    Assert.ok(!c.keyboardMode, "a click hides it too")
    Assert.ok(find(c, "pointerPressWatch"), "the press watcher is there")
    // Never more than one line: narrow panels drop the least important.
    c.handleMove(0, 0)
    c.showCursorAt({ section: "rows", id: "Documents", part: "main" })
    c.width = 150
    Assert.ok(c.shownKeyHints.length < 4, "dropped some: " + line.text)
    Assert.equal(c.shownKeyHints[0].key, "Space", "Space stays first")
    Assert.ok(line.text.indexOf("refresh") < 0, "refresh goes first")
    c.reset()
    Assert.ok(!c.keyboardMode, "reset on open")
  }

  // The lane under the list is reserved: the hint line appearing moves
  // nothing.
  function test_key_hint_line_no_layout_jump() {
    var c = make({ tresors: canMove(rows()) })
    var h = c.implicitHeight
    var flickH = c.panelFlick.height
    c.showCursorAt({ section: "rows", id: "Documents" })
    c.handleMove(0, 0)
    Assert.ok(c.shownKeyHints.length > 0)
    Assert.equal(c.implicitHeight, h)
    Assert.equal(c.panelFlick.height, flickH)
    var line = find(c, "keyHintLine")
    var lineTop = line.mapToItem(c, 0, 0).y
    var flickBottom = c.panelFlick.mapToItem(c, 0, 0).y + c.panelFlick.height
    Assert.ok(lineTop >= flickBottom - 0.5, "under the list, not over it")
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
    c.maxHeight = 400  // room for the footer and a few rows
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
    c.maxHeight = 400  // room for the footer and a few rows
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
    c.maxHeight = 400  // room for the footer and a few rows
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
