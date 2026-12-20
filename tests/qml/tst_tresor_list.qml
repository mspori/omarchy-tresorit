import QtQuick
import qs.Commons
import "Assert.js" as Assert

// ui/TresorList.qml and ui/TresorRow.qml against the FakeService: groups and
// headers, what a click, the switch, the ⋯ button, Enter and Space call, a
// row keeping its delegate when it moves from AVAILABLE to SYNCED, the empty
// state, and names shown literally.
TestCase {
  id: root

  property var made: []

  // Stands in for PanelContent: records what the list asks of its host.
  QtObject {
    id: host
    property var log: []
    function setExpanded(id) { log = log.concat(["setExpanded(" + id + ")"]) }
    function pointAt(section, id, part) { log = log.concat(["pointAt(" + section + "," + id + "," + part + ")"]) }
    function hoverAt(item, mouse, section, id, part) { log = log.concat(["hoverAt(" + section + "," + id + "," + part + ")"]) }
  }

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

  function fixture() {
    return [
      synced("Photos"),
      available("Archive"),
      synced("Documents"),
      // Not syncing, but its last folder is still there. Like every
      // available row, a click or Enter opens its action strip, as ⋯ does,
      // and never the old folder.
      available("Old", { linkedPath: "/home/u/Work/Old", linkedPathUsable: true, usesDefaultPath: false })
    ]
  }

  // tresors are passed to createObject() on purpose: QML hands them over as
  // a list wrapper (Array.isArray false), which the list must read too.
  function make(serviceProps) {
    var sc = Qt.createComponent("../../tools/preview/FakeService.qml")
    Assert.equal(sc.status, Component.Ready, sc.errorString())
    var props = { tresors: fixture() }
    for (var k in serviceProps || {}) props[k] = serviceProps[k]
    var service = sc.createObject(root, props)
    var lc = Qt.createComponent("../../ui/TresorList.qml")
    Assert.equal(lc.status, Component.Ready, lc.errorString())
    var strings = Qt.createQmlObject('import qs.Commons as Commons; Commons.Translations { directory: "'
      + Qt.resolvedUrl("../..") + 'i18n" }', root)
    var list = lc.createObject(root, { service: service, host: host, strings: strings, width: 380 })
    Assert.ok(list, "TresorList created")
    made.push(list, service, strings)
    host.log = []
    return list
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

  function entry(list, id) { return list.cursorTarget(id) }
  function rowOf(list, id) { return entry(list, id).rowItem }

  function calls(list) {
    return list.service.calls.map(function(c) { return c.name + "(" + c.args.join(",") + ")" })
  }

  function test_reads_list_wrappers_and_groups() {
    var list = make()
    Assert.ok(!Array.isArray(list.service.tresors), "createObject handed over a list wrapper")
    Assert.deepEqual(list.rows.map(function(r) { return r.id }), ["Documents", "Photos", "Archive", "Old"])
    Assert.equal(list.syncedCount, 2)
    Assert.deepEqual(list.cursorItems.map(function(i) { return i.id + ":" + i.parts.join("/") }),
      ["Documents:main/actions/switch", "Photos:main/actions/switch", "Archive:main/actions/switch", "Old:main/actions/switch"])
    var docsHeader = find(entry(list, "Documents"), "tresorSectionHeader")
    var archiveHeader = find(entry(list, "Archive"), "tresorSectionHeader")
    Assert.ok(docsHeader.visible && docsHeader.text === "SYNCED", "SYNCED above the first synced row")
    Assert.ok(!find(entry(list, "Photos"), "tresorSectionHeader").visible, "one header per group")
    Assert.ok(archiveHeader.visible && archiveHeader.text === "AVAILABLE", "AVAILABLE above the first available row")
    Assert.ok(!find(list, "tresorListEmpty").visible)
    // Laid out in drawn order.
    Assert.ok(entry(list, "Photos").y > entry(list, "Documents").y)
    Assert.ok(entry(list, "Archive").y > entry(list, "Photos").y)
  }

  function test_meta_and_tooltip_text() {
    var list = make({ tresors: [synced("Documents", { transfer: { status: "syncing", filesLeft: 3, errors: 0 } }), available("Archive")] })
    var row = rowOf(list, "Documents")
    // The runner's HOME isn't /home/u, so the path stays long.
    Assert.equal(find(row, "tresorRowMeta").text, "/home/u/Tresorit/Documents · 3 files left")
    Assert.equal(find(rowOf(list, "Archive"), "tresorRowMeta").text, "Not on this device")
    Assert.equal(rowOf(list, "Archive").targetFolder, "/home/u/Tresorit/Archive")
  }

  // A sync that needs no confirmation has no dialog, so the row itself names
  // where the files go while it starts or moves (T59), and keeps the path
  // as its own part (elided alone, the label kept whole).
  function test_pending_row_names_target_folder() {
    var list = make({ tresors: [
      available("Archive", { pending: "enabling", pendingPath: "/home/u/Tresorit/Archive" }),
      synced("Documents", { pending: "moving", pendingPath: "/mnt/disk/Documents" }),
      synced("Photos", { pending: "disabling", pendingPath: "" })
    ] })
    Assert.equal(find(rowOf(list, "Archive"), "tresorRowMeta").text, "/home/u/Tresorit/Archive · Starting sync…")
    Assert.equal(find(rowOf(list, "Archive"), "tresorRowLocation").text, "/home/u/Tresorit/Archive")
    Assert.equal(find(rowOf(list, "Documents"), "tresorRowMeta").text, "/mnt/disk/Documents · Moving…")
    Assert.equal(find(rowOf(list, "Photos"), "tresorRowMeta").text, "Stopping sync…")
  }

  function test_click_switch_and_actions() {
    var list = make()
    rowOf(list, "Documents").mainClicked()
    rowOf(list, "Archive").mainClicked()
    rowOf(list, "Old").mainClicked()
    find(rowOf(list, "Photos"), "tresorRowSwitch").toggled()
    find(rowOf(list, "Old"), "tresorRowSwitch").toggled()
    // Available rows: a click expands (with or without an old folder), it
    // never syncs or opens; only the switch syncs.
    Assert.deepEqual(calls(list), ["openTresor(Documents)", "disableSync(Photos)", "enableSync(Old)"])
    Assert.deepEqual(host.log, ["setExpanded(Archive)", "setExpanded(Old)"], "available rows expand on click")
    host.log = []
    find(rowOf(list, "Documents"), "tresorRowActions").clicked()
    Assert.deepEqual(host.log, ["setExpanded(Documents)"])
    list.expandedTresorId = "Documents"
    Assert.ok(rowOf(list, "Documents").current, "the expanded row is marked")
    find(rowOf(list, "Documents"), "tresorRowActions").clicked()
    Assert.deepEqual(host.log, ["setExpanded(Documents)", "setExpanded()"], "a second click closes it")
  }

  function test_enter_and_space() {
    var list = make()
    var enter = { toggle: false, modifiers: 0 }
    var space = { toggle: true, modifiers: 0 }
    list.activate({ section: "rows", id: "Documents", part: "main" }, enter)
    list.activate({ section: "rows", id: "Archive", part: "main" }, enter)
    list.activate({ section: "rows", id: "Photos", part: "main" }, space)       // Space anywhere flips the switch
    list.activate({ section: "rows", id: "Documents", part: "switch" }, enter)  // Enter on the switch too
    list.activate({ section: "rows", id: "Gone", part: "main" }, enter)
    Assert.deepEqual(calls(list), ["openTresor(Documents)", "disableSync(Photos)", "disableSync(Documents)"])
    Assert.deepEqual(host.log, ["setExpanded(Archive)"], "Enter on an available row expands it")
    host.log = []
    list.activate({ section: "rows", id: "Old", part: "actions" }, enter)
    Assert.deepEqual(host.log, ["setExpanded(Old)"])
    // Enter on the main part of available rows, with or without an old
    // folder (usable or not): the same host call as ⋯ (open, then close),
    // never openTresor or enableSync.
    host.log = []
    list.service.tresors = fixture().concat([available("Missing", { linkedPath: "/home/u/Missing", linkedPathUsable: false })])
    list.service.calls = []
    list.activate({ section: "rows", id: "Old", part: "main" }, enter)
    list.expandedTresorId = "Old"
    list.activate({ section: "rows", id: "Old", part: "main" }, enter)
    list.expandedTresorId = ""
    list.activate({ section: "rows", id: "Missing", part: "main" }, enter)
    list.activate({ section: "rows", id: "Archive", part: "main" }, enter)
    Assert.deepEqual(host.log, ["setExpanded(Old)", "setExpanded()", "setExpanded(Missing)", "setExpanded(Archive)"])
    Assert.deepEqual(calls(list), [], "no openTresor, no enableSync")
    // Space on an available row is the one-action way to sync it.
    list.activate({ section: "rows", id: "Archive", part: "main" }, space)
    Assert.deepEqual(calls(list), ["enableSync(Archive)"])
  }

  function test_switch_ignored_when_unusable() {
    var list = make({ running: false })
    find(rowOf(list, "Photos"), "tresorRowSwitch").toggled()
    rowOf(list, "Archive").mainClicked()
    list.activate({ section: "rows", id: "Archive", part: "switch" }, { toggle: true })
    Assert.deepEqual(calls(list), [], "nothing while Tresorit is paused")
    Assert.equal(find(rowOf(list, "Photos"), "tresorRowSwitch").opacity, 0.5, "drawn as unusable")

    list.service.running = true
    list.service.enableSync("Archive")  // now pending
    list.service.calls = []
    find(rowOf(list, "Archive"), "tresorRowSwitch").toggled()
    rowOf(list, "Archive").mainClicked()
    Assert.deepEqual(calls(list), [], "nothing while an action on the row runs")
    Assert.ok(find(rowOf(list, "Archive"), "tresorRowSpinner").visible, "spinner while pending")
    Assert.ok(find(rowOf(list, "Archive"), "tresorRowSwitch").busy)
  }

  // A switch that can't be used says why, not what it would do.
  function test_switch_tooltip_explains_disabled() {
    var list = make({ running: false })
    Assert.equal(rowOf(list, "Photos").switchTip, "Tresorit is paused")
    Assert.equal(rowOf(list, "Archive").switchTip, "Tresorit is paused")
    list.service.running = true
    Assert.equal(rowOf(list, "Photos").switchTip, "Stop syncing")
    Assert.equal(rowOf(list, "Archive").switchTip, "Sync to /home/u/Tresorit/Archive")
    Assert.equal(rowOf(list, "Old").switchTip, "Sync to /home/u/Work/Old", "the remembered folder")
    list.service.tresors = [synced("Locked", { canDisable: false }), available("NoRights", { canEnable: false, canDisable: false }),
      available("Busy", { pending: "enabling" })]
    Assert.equal(rowOf(list, "Locked").switchTip, "Can't change this tresor right now")
    Assert.ok(find(rowOf(list, "Locked"), "tresorRowSwitch").visible)
    Assert.equal(rowOf(list, "Busy").switchTip, "Starting sync…", "busy: what is under way")
  }

  // The main hit box covers the glyph and text only, also mirrored.
  function test_main_area_only_covers_text() {
    var list = make()
    var row = rowOf(list, "Documents")
    var area = find(row, "tresorRowMainArea")
    var actions = find(row, "tresorRowActions")
    var a = area.mapToItem(row, 0, 0)
    var b = actions.mapToItem(row, 0, 0)
    Assert.ok(a.x + area.width <= b.x, "ends before ⋯ (left to right)")
    Assert.ok(a.x > 0, "starts at the text, not the row edge")
    Assert.ok(a.y <= 0 && a.y + area.height >= row.height, "full row height")
    list.LayoutMirroring.enabled = true
    list.LayoutMirroring.childrenInherit = true
    list.cursorTarget("Documents")
    a = area.mapToItem(row, 0, 0)
    b = actions.mapToItem(row, 0, 0)
    Assert.ok(b.x + actions.width <= a.x, "starts after ⋯ (right to left)")
    Assert.ok(a.x + area.width < row.width, "stops before the row edge")
  }

  // Narrow rows elide the location and keep the status whole.
  function test_status_kept_whole_when_narrow() {
    var list = make({ tresors: [synced("Documents", { syncPath: "/home/u/Some/Very/Deep/Folder/Structure/Documents",
      transfer: { status: "error", filesLeft: 0, errors: 2 } }), available("Archive")] })
    list.width = 330
    list.cursorTarget("Documents")
    var row = rowOf(list, "Documents")
    var loc = find(row, "tresorRowLocation")
    var status = find(row, "tresorRowStatus")
    Assert.equal(status.text, " · 2 files can't sync")
    Assert.ok(!status.truncated, "status whole")
    Assert.ok(loc.visible && loc.truncated, "location elided")
    Assert.equal(loc.text, "/home/u/Some/Very/Deep/Folder/Structure/Documents")
    // The status starts where the elided path's text ends: no gap before " · ".
    var locEnd = loc.mapToItem(row, 0, 0).x + loc.contentWidth
    Assert.ok(Math.abs(status.mapToItem(row, 0, 0).x - locEnd) < 1, "status right after the drawn path")
    Assert.ok(loc.contentWidth <= loc.width + 0.5)
    // Too narrow for any of the path: the status alone, no separator.
    list.width = 200
    list.cursorTarget("Documents")
    Assert.ok(!loc.visible, "location hidden")
    Assert.equal(status.text, "2 files can't sync")
    Assert.ok(status.mapToItem(row, 0, 0).x - find(row, "tresorRowName").mapToItem(row, 0, 0).x < 1, "status at the start")
    list.width = 380
    list.cursorTarget("Documents")
    Assert.ok(loc.visible, "the path is back once there's room")
    Assert.equal(status.text, " · 2 files can't sync")
    // A line without a separate status ("Not on this device") is one label.
    Assert.ok(!find(rowOf(list, "Archive"), "tresorRowLocation").visible)
    Assert.equal(find(rowOf(list, "Archive"), "tresorRowStatus").text, "Not on this device")
  }

  // Vertical padding is the vertical control token, not rowPaddingX.
  function test_vertical_padding_token() {
    var list = make()
    var row = rowOf(list, "Documents")
    Assert.equal(row.verticalPadding, Style.spacing.controlPaddingY)
    Assert.ok(Math.abs(row.height - (row.implicitHeight)) < 0.5)
    Assert.ok(row.implicitHeight >= find(row, "tresorRowMainArea").height, "hit box within the row")
  }

  function test_row_keeps_identity_when_it_moves_groups() {
    var list = make()
    var before = entry(list, "Archive")
    var row = before.rowItem
    var y0 = before.y
    var partsBefore = list.cursorItems.filter(function(i) { return i.id === "Archive" })[0].parts
    list.service.enableSync("Archive")  // FakeService marks it pending "enabling": it joins SYNCED
    Assert.deepEqual(list.rows.map(function(r) { return r.id }), ["Archive", "Documents", "Photos", "Old"])
    var after = entry(list, "Archive")
    Assert.ok(after === before, "same delegate")
    Assert.ok(after.rowItem === row, "same row item")
    Assert.ok(after.y < y0, "moved up")
    Assert.equal(find(after, "tresorSectionHeader").text, "SYNCED")
    Assert.ok(!find(entry(list, "Documents"), "tresorSectionHeader").visible, "Documents isn't first any more")
    Assert.equal(find(entry(list, "Old"), "tresorSectionHeader").text, "AVAILABLE")
    var partsAfter = list.cursorItems.filter(function(i) { return i.id === "Archive" })[0].parts
    Assert.deepEqual(partsAfter, partsBefore, "parts kept while pending")
    // The snapshot lands: same delegate again, new data.
    list.service.tresors = fixture().map(function(r) {
      return r.id === "Archive" ? synced("Archive") : r
    })
    Assert.ok(entry(list, "Archive") === before, "kept across snapshots")
    Assert.ok(!find(entry(list, "Archive"), "tresorRowSpinner").visible)
    // Removed and back: a new delegate.
    list.service.tresors = fixture().filter(function(r) { return r.id !== "Archive" })
    Assert.equal(list.cursorTarget("Archive"), null)
  }

  function test_empty_state() {
    var list = make({ tresors: [] })
    var empty = find(list, "tresorListEmpty")
    Assert.ok(empty.visible)
    Assert.equal(empty.text, "No tresors yet")
    Assert.deepEqual(list.cursorItems, [])
    Assert.ok(list.implicitHeight > 0)
    list.service.tresors = [available("Archive")]
    Assert.ok(!empty.visible)
    Assert.ok(find(entry(list, "Archive"), "tresorSectionHeader").text === "AVAILABLE", "only AVAILABLE when nothing syncs")
  }

  function test_markup_names_are_literal() {
    var name = "<b>Bold</b> <img src=\"https://example.com/x.png\">"
    var list = make({ tresors: [available("x", { name: name })] })
    var label = find(rowOf(list, "x"), "tresorRowName")
    Assert.equal(label.text, name)
    Assert.equal(label.textFormat, Text.PlainText)
  }
}
