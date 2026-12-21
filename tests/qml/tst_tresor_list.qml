import QtQuick
import qs.Commons
import "Assert.js" as Assert

// ui/TresorList.qml and ui/TresorRow.qml against the FakeService: groups and
// headers, what a click, the switch, the row icon (T62), Enter, Space and the
// C/F keys call, asking where to sync, a row keeping its delegate when it
// moves from AVAILABLE to SYNCED, the empty state, and names shown literally.
TestCase {
  id: root

  property var made: []

  // Stands in for PanelContent: records what the list asks of its host.
  QtObject {
    id: host
    property var log: []
    function askWhereToSync(id) { log = log.concat(["askWhereToSync(" + id + ")"]) }
    function pickFolder(id) { log = log.concat(["pickFolder(" + id + ")"]) }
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
      // Not syncing, but its last folder is still there: a click opens it,
      // the switch syncs back to it in one click, its icon forgets it.
      available("Old", { linkedPath: "/home/u/Work/Old", linkedPathUsable: true, usesDefaultPath: false, canForget: true })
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
      ["Documents:main/change/switch", "Photos:main/change/switch", "Archive:main/switch", "Old:main/forget/switch"])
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

  function test_click_switch_and_icon() {
    var list = make()
    rowOf(list, "Documents").mainClicked()
    rowOf(list, "Archive").mainClicked()   // not on this device: nothing to open
    rowOf(list, "Old").mainClicked()       // the remembered folder is still there
    find(rowOf(list, "Photos"), "tresorRowSwitch").toggled()
    find(rowOf(list, "Old"), "tresorRowSwitch").toggled()      // one click back to its folder
    find(rowOf(list, "Archive"), "tresorRowSwitch").toggled()  // asks where first
    Assert.deepEqual(calls(list), ["openTresor(Documents)", "openTresor(Old)", "disableSync(Photos)", "enableSync(Old)"])
    Assert.deepEqual(host.log, ["askWhereToSync(Archive)"])
    // Photos is stopping and Old starting: their icons stay, disabled.
    var stopping = find(rowOf(list, "Photos"), "tresorRowIcon")
    var starting = find(rowOf(list, "Old"), "tresorRowIcon")
    Assert.ok(stopping.visible && stopping.action === "change", "stopping keeps Change folder")
    Assert.ok(starting.visible && starting.action === "forget", "starting keeps Forget folder")
    Assert.equal(stopping.tooltipText, "Change folder: Stopping sync…")
    Assert.equal(starting.tooltipText, "Forget folder: Starting sync…")
    stopping.clicked()
    starting.clicked()
    Assert.deepEqual(host.log, ["askWhereToSync(Archive)"], "nothing more")
    Assert.deepEqual(list.cursorItems.filter(function(i) { return i.id === "Photos" })[0].parts,
      ["main", "change", "switch"], "the cursor keeps its part")
    list.service.tresors = fixture()
    host.log = []
    list.service.calls = []
    find(rowOf(list, "Documents"), "tresorRowIcon").clicked()
    find(rowOf(list, "Old"), "tresorRowIcon").clicked()
    Assert.deepEqual(host.log, ["pickFolder(Documents)"], "change folder: the chooser")
    Assert.deepEqual(calls(list), ["forgetFolder(Old)"], "forget folder: asks through the service")
  }

  // Which icon each kind of row shows, and its tooltip with the key.
  function test_icons_by_state() {
    var list = make()
    var docs = find(rowOf(list, "Documents"), "tresorRowIcon")
    var old = find(rowOf(list, "Old"), "tresorRowIcon")
    Assert.ok(docs.visible && docs.action === "change")
    Assert.equal(docs.tooltipText, "Change folder (C)")
    Assert.ok(old.visible && old.action === "forget")
    Assert.equal(old.tooltipText, "Forget folder (F)")
    Assert.ok(!find(rowOf(list, "Archive"), "tresorRowIcon").visible, "not on this device: only the switch")
    // At least as large a target as the built-in row buttons.
    Assert.ok(docs.width >= Style.space(22) && docs.height >= Style.space(22))
    // A remembered folder that is gone: clicking the name does nothing.
    list.service.tresors = [available("Gone", { linkedPath: "/home/u/Gone", linkedPathUsable: false, canForget: true })]
    list.service.calls = []
    rowOf(list, "Gone").mainClicked()
    Assert.deepEqual(calls(list), [])
    Assert.equal(find(rowOf(list, "Gone"), "tresorRowIcon").action, "forget", "still forgettable")
  }

  // A disabled icon says why, in the switch's words, and does nothing.
  function test_disabled_icon_says_why() {
    var list = make({ running: false })
    var icon = find(rowOf(list, "Documents"), "tresorRowIcon")
    Assert.equal(icon.tooltipText, "Change folder: Tresorit is paused")
    icon.clicked()
    Assert.deepEqual(host.log, [], "no chooser while paused")
    Assert.equal(find(rowOf(list, "Old"), "tresorRowIcon").tooltipText, "Forget folder (F)", "forgetting needs no daemon")
    list.service.running = true
    list.service.tresors = [synced("Documents", { canForget: true })]
    list.service.disableSync("Documents")  // pending: the row moves to AVAILABLE
    list.service.calls = []
    var busy = find(rowOf(list, "Documents"), "tresorRowIcon")
    Assert.equal(busy.action, "change", "the icon it had, until the stop lands")
    Assert.equal(busy.tooltipText, "Change folder: Stopping sync…", "what is under way")
    busy.clicked()
    Assert.deepEqual(calls(list), [], "nothing while pending")
  }

  function test_enter_space_and_keys() {
    var list = make()
    var enter = { toggle: false, modifiers: 0 }
    var space = { toggle: true, modifiers: 0 }
    list.activate({ section: "rows", id: "Documents", part: "main" }, enter)
    list.activate({ section: "rows", id: "Archive", part: "main" }, enter)     // nothing to open
    list.activate({ section: "rows", id: "Photos", part: "main" }, space)      // Space anywhere flips the switch
    list.activate({ section: "rows", id: "Documents", part: "switch" }, enter) // Enter on the switch too
    list.activate({ section: "rows", id: "Old", part: "forget" }, enter)       // Enter on the icon presses it
    list.activate({ section: "rows", id: "Gone", part: "main" }, enter)
    Assert.deepEqual(calls(list), ["openTresor(Documents)", "disableSync(Photos)", "disableSync(Documents)", "forgetFolder(Old)"])
    Assert.deepEqual(host.log, [])
    // Space on a tresor that isn't on this device asks where.
    list.activate({ section: "rows", id: "Archive", part: "main" }, space)
    Assert.deepEqual(host.log, ["askWhereToSync(Archive)"])
    // C and F act on the row's own icon only.
    list.service.tresors = fixture()
    host.log = []
    list.service.calls = []
    Assert.ok(list.keyAction("Documents", "change"))
    Assert.ok(!list.keyAction("Documents", "forget"), "a synced row has nothing to forget")
    Assert.ok(!list.keyAction("Archive", "change"), "nothing on a tresor not on this device")
    Assert.ok(list.keyAction("Old", "forget"))
    Assert.deepEqual(host.log, ["pickFolder(Documents)"])
    Assert.deepEqual(calls(list), ["forgetFolder(Old)"])
  }

  function test_switch_ignored_when_unusable() {
    var list = make({ running: false })
    find(rowOf(list, "Photos"), "tresorRowSwitch").toggled()
    find(rowOf(list, "Archive"), "tresorRowSwitch").toggled()
    list.activate({ section: "rows", id: "Archive", part: "switch" }, { toggle: true })
    Assert.deepEqual(calls(list), [], "nothing while Tresorit is paused")
    Assert.deepEqual(host.log, [], "no question while paused")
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
    Assert.equal(rowOf(list, "Photos").switchTip, "Stop syncing (Space)")
    Assert.equal(rowOf(list, "Archive").switchTip, "Sync to this device (Space)", "the dialog asks where")
    Assert.equal(rowOf(list, "Old").switchTip, "Sync to /home/u/Work/Old (Space)", "the remembered folder")
    list.service.tresors = [synced("Locked", { canDisable: false }), available("NoRights", { canEnable: false, canDisable: false }),
      available("Busy", { pending: "enabling" })]
    Assert.equal(rowOf(list, "Locked").switchTip, "Can't change this tresor right now")
    Assert.ok(find(rowOf(list, "Locked"), "tresorRowSwitch").visible)
    Assert.equal(rowOf(list, "Busy").switchTip, "Starting sync…", "busy: what is under way")
  }

  // The main hit box covers the glyph and text only; name, icon and
  // switch keep their order, mirrored as a whole in a right-to-left layout.
  function test_main_area_and_order() {
    var list = make()
    var row = rowOf(list, "Documents")
    var area = find(row, "tresorRowMainArea")
    var icon = find(row, "tresorRowIcon")
    var sw = find(row, "tresorRowSwitch")
    var a = area.mapToItem(row, 0, 0)
    var b = icon.mapToItem(row, 0, 0)
    var c = sw.mapToItem(row, 0, 0)
    Assert.ok(a.x + area.width <= b.x, "name, then icon (left to right)")
    Assert.ok(b.x + icon.width <= c.x, "icon, then switch")
    Assert.ok(a.x > 0, "starts at the text, not the row edge")
    Assert.ok(a.y <= 0 && a.y + area.height >= row.height, "full row height")
    list.LayoutMirroring.enabled = true
    list.LayoutMirroring.childrenInherit = true
    list.cursorTarget("Documents")
    a = area.mapToItem(row, 0, 0)
    b = icon.mapToItem(row, 0, 0)
    c = sw.mapToItem(row, 0, 0)
    Assert.ok(b.x + icon.width <= a.x, "icon before the name (right to left)")
    Assert.ok(c.x + sw.width <= b.x, "switch at the far (left) edge")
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

  // A folder path with "%1"/"%2" in it is shown as it is in the tooltip,
  // and a line break in a name doesn't break the row.
  function test_placeholders_and_line_breaks() {
    var list = make({ tresors: [available("Old", { linkedPath: "/home/u/%2 and %1", linkedPathUsable: true }),
      available("Two", { name: "Q1\nReports" })] })
    Assert.equal(rowOf(list, "Old").switchTip, "Sync to /home/u/%2 and %1 (Space)")
    Assert.equal(find(rowOf(list, "Two"), "tresorRowName").text, "Q1 Reports")
  }

  function test_markup_names_are_literal() {
    var name = "<b>Bold</b> <img src=\"https://example.com/x.png\">"
    var list = make({ tresors: [available("x", { name: name })] })
    var label = find(rowOf(list, "x"), "tresorRowName")
    Assert.equal(label.text, name)
    Assert.equal(label.textFormat, Text.PlainText)
  }
}
