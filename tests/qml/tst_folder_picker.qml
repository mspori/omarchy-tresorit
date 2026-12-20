import QtQuick
import Quickshell
import qs.Commons
import "Assert.js" as Assert

// ui/FolderPicker.qml through ui/PanelContent.qml's requestPicker() /
// restoreFocus(), against the FakeService. The chooser is a fake: `sh -c
// <script> zenity <zenity arguments>` printing a path, exiting 1 (cancel) or 5
// (an error), so nothing opens a window. QMLTEST_REAL_ZENITY=1 turns
// test_real_zenity into a manual check with the real chooser.
TestCase {
  id: root

  property var made: []
  // pickerFinished ids, in order.
  property var fin: []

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

  function rows() {
    return [
      synced("Documents"),
      synced("Work", { syncPath: "/home/u/Work/Docs", linkedPath: "/home/u/Work/Docs", usesDefaultPath: false }),
      available("Archive"),
      available("Old", { linkedPath: "/home/u/Backups/Old", linkedPathUsable: true, usesDefaultPath: false, canForget: true })
    ]
  }

  // A fake chooser: the script sees the Zenity arguments as "$@".
  function fake(script) { return ["sh", "-c", script, "zenity"] }

  function make(script, serviceProps) {
    var sc = Qt.createComponent("../../tools/preview/FakeService.qml")
    Assert.equal(sc.status, Component.Ready, sc.errorString())
    var service = sc.createObject(root)
    var props = { tresors: rows(), totals: { filesLeft: 0, errors: 0, syncedCount: 2, tresorCount: 4 } }
    for (var k in serviceProps || {}) props[k] = serviceProps[k]
    for (var key in props) service[key] = props[key]
    var cc = Qt.createComponent("../../ui/PanelContent.qml")
    Assert.equal(cc.status, Component.Ready, cc.errorString())
    var content = cc.createObject(root, { service: service, width: 380, pickerProgram: fake(script || "exit 1") })
    Assert.ok(content, "PanelContent created")
    content.pickerFinished.connect(function(id) { root.fin = root.fin.concat([id]) })
    made.push(content, service)
    return content
  }

  function cleanup() {
    for (var i = 0; i < made.length; i++) made[i].destroy()
    made = []
    fin = []
  }

  function names(c) {
    return c.service.calls.map(function(call) { return call.name + "(" + call.args.join(",") + ")" })
  }
  function at(c) { return c.cursor ? c.cursor.section + ":" + c.cursor.id + ":" + c.cursor.part : "none" }
  function findWith(item, prop) {
    if (!item) return null
    if (prop in item) return item
    var kids = item.children || []
    for (var i = 0; i < kids.length; i++) {
      var hit = findWith(kids[i], prop)
      if (hit) return hit
    }
    return null
  }
  function hero(c) { return findWith(c, "metaText") }
  function args(c) { return c.folderPicker.lastCommand.slice(4) }

  // --- the command -------------------------------------------------------

  function test_command_starts_in_the_tresor_folder(done) {
    var c = make("exit 1")
    Assert.ok(c.requestPicker("Work"))
    Assert.ok(c.folderPicker.running)
    Assert.deepEqual(c.folderPicker.lastCommand.slice(0, 4), ["sh", "-c", "exit 1", "zenity"])
    Assert.deepEqual(args(c), ["--file-selection", "--directory",
      "--title=Choose the folder for Work's files", "--filename=/home/u/Work/Docs/"])
    waitFor(function() { return fin.length === 1 }, done, function() {
      // A remembered folder that is still there.
      Assert.ok(c.requestPicker("Old"))
      Assert.equal(args(c)[3], "--filename=/home/u/Backups/Old/")
      waitFor(function() { return fin.length === 2 }, done, function() {
        // Nothing remembered: the sync root.
        Assert.ok(c.requestPicker("Archive"))
        Assert.equal(args(c)[3], "--filename=/home/u/Tresorit/")
        waitFor(function() { return fin.length === 3 }, done, function() {
          // No sync root either: home.
          c.service.syncRoot = ""
          Assert.ok(c.requestPicker("Archive"))
          Assert.equal(args(c)[3], "--filename=" + Quickshell.env("HOME") + "/")
          waitFor(function() { return fin.length === 4 }, done)
        })
      })
    })
  }

  function test_title_keeps_the_name_literally(done) {
    var c = make("exit 1")
    var list = rows()
    list[2] = available("Archive", { name: "<b>Q1</b> %1 & \"x\"" })
    c.service.tresors = list
    Assert.ok(c.requestPicker("Archive"))
    Assert.equal(args(c)[2], "--title=Choose the folder for <b>Q1</b> %1 & \"x\"'s files")
    waitFor(function() { return fin.length === 1 }, done)
  }

  // --- results -----------------------------------------------------------

  function test_picked_for_available_enables(done) {
    var c = make("printf '%s\\n' '/home/u/My Folder/'")
    Assert.ok(c.requestPicker("Archive"))
    waitFor(function() { return fin.length === 1 }, done, function() {
      Assert.deepEqual(fin, ["Archive"])
      Assert.deepEqual(names(c), ["enableSync(Archive,/home/u/My Folder)"])
      Assert.equal(c.localNotice, null)
      done()
    })
  }

  function test_picked_for_synced_moves_and_asks(done) {
    var c = make("printf '%s\\n' /home/u/Elsewhere")
    Assert.ok(c.requestPicker("Documents"))
    waitFor(function() { return fin.length === 1 }, done, function() {
      Assert.deepEqual(names(c), ["moveSync(Documents,/home/u/Elsewhere)"])
      c.restoreFocus("Documents")
      waitFor(function() { return c.dialogOpen }, done, function() {
        Assert.equal(c.service.pendingConfirmation.kind, "move-folder")
        Assert.equal(at(c), "rows:Documents:main", "the cursor marks the row behind the dialog")
        done()
      })
    })
  }

  // The row is read again when the chooser returns, not when it opened.
  function test_row_state_at_return_decides(done) {
    var c = make("sleep 0.3; printf '%s\\n' /home/u/Picked")
    Assert.ok(c.requestPicker("Archive"))
    var list = rows()
    list[2] = synced("Archive")
    c.service.tresors = list
    waitFor(function() { return fin.length === 1 }, done, function() {
      Assert.deepEqual(names(c), ["moveSync(Archive,/home/u/Picked)"])
      done()
    })
  }

  function test_row_gone_at_return_does_nothing(done) {
    var c = make("sleep 0.3; printf '%s\\n' /home/u/Picked")
    Assert.ok(c.requestPicker("Archive"))
    c.service.tresors = rows().filter(function(r) { return r.id !== "Archive" })
    waitFor(function() { return fin.length === 1 }, done, function() {
      Assert.deepEqual(names(c), [])
      done()
    })
  }

  function test_cancel_is_silent(done) {
    var c = make("exit 1")
    Assert.ok(c.requestPicker("Archive"))
    waitFor(function() { return fin.length === 1 }, done, function() {
      Assert.deepEqual(names(c), [])
      Assert.equal(c.localNotice, null)
      Assert.ok(!c.folderPicker.running)
      done()
    })
  }

  function test_error_shows_notice(done) {
    var c = make("echo 'cannot open display' >&2; exit 5")
    var failed = []
    c.folderPicker.failed.connect(function(id, detail) { failed.push(id + ": " + detail) })
    Assert.ok(c.requestPicker("Archive"))
    waitFor(function() { return fin.length === 1 }, done, function() {
      Assert.deepEqual(failed, ["Archive: cannot open display"])
      Assert.deepEqual(names(c), [])
      Assert.equal(c.localNotice.messageKey, "tresor.pickerFailed")
      Assert.equal(hero(c).metaText, "Couldn't open the folder chooser")
      Assert.ok(hero(c).metaUrgent, "the notice reads as an error")
      done()
    })
  }

  function test_unusable_output_is_an_error(done) {
    var c = make("printf 'relative/path\\n'")
    var failed = []
    c.folderPicker.failed.connect(function(id, detail) { failed.push(detail) })
    Assert.ok(c.requestPicker("Archive"))
    waitFor(function() { return fin.length === 1 }, done, function() {
      Assert.deepEqual(names(c), [])
      Assert.equal(failed.length, 1)
      Assert.ok(c.localNotice !== null)
      done()
    })
  }

  function test_empty_or_broken_path_is_an_error(done) {
    // "//" must not turn into an empty path (the service would then use the
    // default folder), and a name that isn't UTF-8 must not be passed on.
    var c = make("printf '//\\n'")
    var failed = []
    c.folderPicker.failed.connect(function(id, detail) { failed.push(detail) })
    Assert.ok(c.requestPicker("Archive"))
    waitFor(function() { return fin.length === 1 }, done, function() {
      Assert.deepEqual(names(c), [])
      Assert.equal(failed.length, 1)
      var c2 = make("printf '/h/\\377\\n'")
      var failed2 = []
      c2.folderPicker.failed.connect(function(id, detail) { failed2.push(detail) })
      Assert.ok(c2.requestPicker("Archive"))
      waitFor(function() { return fin.length === 2 }, done, function() {
        Assert.deepEqual(names(c2), [])
        Assert.equal(failed2.length, 1)
        done()
      })
    })
  }

  function test_missing_program_is_an_error(done) {
    var c = make("exit 0")
    c.pickerProgram = [Quickshell.env("QMLTEST_TMP") + "/no-such-zenity"]
    Assert.ok(c.requestPicker("Archive"))
    waitFor(function() { return fin.length === 1 }, done, function() {
      Assert.deepEqual(names(c), [])
      Assert.ok(c.localNotice !== null)
      Assert.ok(!c.folderPicker.running)
      done()
    })
  }

  function test_one_picker_at_a_time(done) {
    var c = make("sleep 0.3; exit 1")
    Assert.ok(c.requestPicker("Archive"))
    Assert.ok(!c.requestPicker("Documents"), "a second request while open is refused")
    Assert.equal(args(c)[2], "--title=Choose the folder for Archive's files", "the open one is untouched")
    waitFor(function() { return fin.length === 1 }, done, function() {
      // The refused request reports nothing: the open chooser's own
      // pickerFinished brings the panel back.
      delay(300, done, function() {
        Assert.deepEqual(fin, ["Archive"])
        done()
      })
    })
  }

  function test_unknown_tresor_still_finishes(done) {
    var c = make("exit 0")
    Assert.ok(!c.requestPicker("Nope"))
    waitFor(function() { return fin.length === 1 }, done, function() {
      Assert.deepEqual(fin, ["Nope"])
      Assert.ok(!c.folderPicker.running)
      done()
    })
  }

  // --- focus -------------------------------------------------------------

  function test_restore_focus_after_cancel(done) {
    var c = make("exit 1")
    c.showCursorAt({ section: "rows", id: "Work", part: "change" })
    Assert.equal(at(c), "rows:Work:change")
    Assert.ok(c.requestPicker("Work"))
    // A host that resets on every open.
    c.reset()
    waitFor(function() { return fin.length === 1 }, done, function() {
      c.restoreFocus("Work")
      Assert.equal(at(c), "rows:Work:change", "back on the icon that asked")
      done()
    })
  }

  function test_restore_focus_after_enable(done) {
    var c = make("printf '%s\\n' /home/u/Archive")
    c.showCursorAt({ section: "rows", id: "Archive", part: "switch" })
    Assert.ok(c.requestPicker("Archive"))
    waitFor(function() { return fin.length === 1 }, done, function() {
      c.reset()
      c.restoreFocus("Archive")
      // Enabling moved the row to SYNCED; the cursor follows it.
      Assert.deepEqual(names(c), ["enableSync(Archive,/home/u/Archive)"])
      Assert.equal(at(c), "rows:Archive:switch")
      done()
    })
  }

  // The whole T62 flow from the keyboard: Space on a tresor that isn't on
  // this device asks where; "Choose a folder…" opens the chooser, and the
  // picked folder goes to enableSync.
  function test_where_dialog_then_chooser(done) {
    var c = make("printf '%s\\n' '/home/u/Picked'")
    c.pickFolderRequested.connect(function(id) { c.requestPicker(id) })
    c.showCursorAt({ section: "rows", id: "Archive", part: "main" })
    c.handleActivate(0)  // Space
    Assert.ok(c.askWhere.opened)
    c.askWhere.chooseFolder()
    Assert.ok(!c.askWhere.opened, "closed before the chooser opens")
    Assert.ok(c.folderPicker.running)
    waitFor(function() { return fin.length === 1 }, done, function() {
      Assert.deepEqual(names(c), ["enableSync(Archive,/home/u/Picked)"])
      done()
    })
  }

  // "Change folder" (C) on a synced row: the chooser, then the move.
  function test_change_key_runs_chooser(done) {
    var c = make("printf '%s\\n' /home/u/Moved")
    c.pickFolderRequested.connect(function(id) { c.requestPicker(id) })
    c.showCursorAt({ section: "rows", id: "Documents" })
    c.handleText("c", 0)
    waitFor(function() { return fin.length === 1 }, done, function() {
      Assert.deepEqual(names(c), ["moveSync(Documents,/home/u/Moved)"])
      done()
    })
  }

  function test_restore_focus_without_cursor_and_other_tab(done) {
    var c = make("exit 1")
    Assert.ok(c.requestPicker("Old"))
    c.selectTab("activity")
    waitFor(function() { return fin.length === 1 }, done, function() {
      c.restoreFocus("Old")
      Assert.equal(c.currentTab, "tresors")
      Assert.equal(at(c), "rows:Old:main")
      done()
    })
  }

  // Manual: QMLTEST_REAL_ZENITY=1 tools/run-qml-test.sh -v tests/qml/tst_folder_picker.qml
  // opens the real chooser in a temp folder; pick it (or cancel). Needs the
  // caller's display, which the runner strips, so it is skipped otherwise.
  function test_real_zenity(done) {
    if (Quickshell.env("QMLTEST_REAL_ZENITY") !== "1") { done(); return }
    var c = make("exit 1")
    c.pickerProgram = ["zenity"]
    c.service.syncRoot = Quickshell.env("QMLTEST_TMP")
    c.folderPicker.picked.connect(function(id, path) { console.log("REAL_ZENITY picked " + path) })
    c.folderPicker.cancelled.connect(function(id) { console.log("REAL_ZENITY cancelled") })
    c.folderPicker.failed.connect(function(id, d) { console.log("REAL_ZENITY failed " + d) })
    Assert.ok(c.requestPicker("Archive"))
    console.log("REAL_ZENITY command " + JSON.stringify(c.folderPicker.lastCommand))
    waitFor(function() { return fin.length === 1 }, done, function() {
      console.log("REAL_ZENITY calls " + JSON.stringify(names(c)))
      done()
    })
  }
}
