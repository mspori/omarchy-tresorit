import QtQuick
import Quickshell
import Quickshell.Io
import "Assert.js" as Assert

// Panel.qml, the entry point, against the fake helper: the Service follows
// the panel's open state (the hero's logo only shows while it's open), the
// content is wired to the key catcher, IPC answers in English without the
// account, and the folder chooser closes the panel and reopens it on the
// same tresor once it has finished.
//
// The shell's KeyboardPanel is a layer-shell window, which can't be created
// offscreen. So the test loads Panel.qml's own text with KeyboardPanel
// swapped for tests/qml/StubKeyboardPanel.qml (same API, plain Item), saved
// in the scratch dir with its relative imports and URLs made absolute.
TestCase {
  id: root

  timeout: 15000

  readonly property string repo: String(Quickshell.env("QMLTEST_REPO"))
  readonly property string tmp: String(Quickshell.env("QMLTEST_TMP"))
  property var panel: null
  property var launches: []

  function fixture(name) {
    return repo + "/tests/qml/fixtures/service/" + name
  }

  // Syncing two files in Documents; Photos available. Actions succeed.
  function helper(log, status) {
    return ["python3", "-I", repo + "/tests/qml/fake-helper.py",
      "--fixture", fixture("envelope-done.json"),
      "--map", "status=" + fixture(status || "syncing-2.json"),
      "--map", "activity=" + fixture("activity-2.json"),
      "--map", "recent=" + fixture("recent.json"),
      "--log", log || tmp + "/panel-helper.log"]
  }

  FileView { id: panelSource; blockLoading: true }
  FileView { id: panelCopy; blockWrites: true; atomicWrites: false }

  // Panel.qml as a component, with the stub panel window.
  function panelComponent() {
    panelSource.path = repo + "/Panel.qml"
    var text = String(panelSource.text())
    Assert.ok(text.indexOf("KeyboardPanel {") >= 0, "Panel.qml has a KeyboardPanel")
    var base = "file://" + repo
    text = text
      .replace(/^import "([^"]+)"/gm, 'import "' + base + '/$1"')
      .replace(/Qt\.resolvedUrl\("/g, 'Qt.resolvedUrl("' + base + '/')
      .replace(/\bKeyboardPanel \{/, "StubKeyboardPanel {")
      .replace(/^import QtQuick$/m, 'import QtQuick\nimport "' + base + '"\nimport "' + base + '/tests/qml"')
    var copy = tmp + "/Panel.qml"
    panelCopy.path = copy
    panelCopy.setText(text)
    return Qt.createComponent("file://" + copy)
  }

  function make(log, status) {
    var pc = panelComponent()
    Assert.equal(pc.status, Component.Ready, pc.errorString())
    panel = pc.createObject(root, {
      helperCommand: helper(log, status),
      launcher: function(argv) { root.launches = root.launches.concat([argv]) }
    })
    Assert.ok(panel, "Panel created")
    return panel
  }

  function cleanup() {
    if (panel) {
      panel.close()
      panel.destroy()
      panel = null
    }
    launches = []
  }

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

  function at(c) { return c.cursor ? c.cursor.section + ":" + c.cursor.id + ":" + c.cursor.part : "none" }

  function test_open_state_reaches_the_service(done) {
    var p = make()
    Assert.equal(p.service.panelOpen, false)
    Assert.equal(p.body, null, "content is built on first open")
    p.open()
    Assert.ok(p.opened)
    Assert.equal(p.service.panelOpen, true)
    Assert.ok(p.body, "content built")
    Assert.equal(p.body.service, p.service)
    Assert.equal(p.body.keyTarget, p.keyCatcher, "the dialog hands the keys back to the catcher")
    waitFor(function() { return p.service.hasSnapshot }, done, function() {
      var hero = findWith(p.body, "metaText")
      Assert.ok(hero, "hero")
      var icon = findWith(hero, "statusLabel")
      Assert.ok(icon, "hero icon")
      Assert.equal(icon.visible, true, "hero icon shows while open")
      p.close()
      Assert.equal(p.service.panelOpen, false)
      Assert.equal(icon.visible, false, "hidden while closed")
      Assert.ok(p.body, "content stays loaded after closing")
      done()
    })
  }

  function test_activity_tab_reaches_the_service(done) {
    var p = make()
    p.open()
    waitFor(function() { return p.service.hasSnapshot }, done, function() {
      Assert.equal(p.service.activityVisible, false)
      p.body.selectTab("activity")
      Assert.equal(p.service.activityVisible, true)
      p.body.selectTab("tresors")
      Assert.equal(p.service.activityVisible, false)
      done()
    })
  }

  function test_open_resets_the_cursor(done) {
    var p = make()
    p.open()
    waitFor(function() { return p.service.hasSnapshot }, done, function() {
      p.body.handleMove(0, 1)
      p.body.handleMove(0, 1)
      Assert.notEqual(at(p.body), "none")
      Assert.ok(p.body.keyboardMode)
      p.close()
      p.open()
      Assert.equal(at(p.body), "none")
      Assert.ok(!p.body.keyboardMode, "no key hints until a key is pressed again")
      done()
    })
  }

  function test_ipc_status_is_english_and_accountless(done) {
    var p = make()
    Assert.equal(p.statusText(), "Checking status…")
    waitFor(function() { return p.service.hasSnapshot }, done, function() {
      Assert.equal(p.statusText(), "Syncing 2 files")
      var raw = p.statusJson()
      Assert.equal(raw.indexOf("@"), -1, "no account or owner in " + raw)
      var json = JSON.parse(raw)
      Assert.equal(json.phase, "syncing")
      Assert.equal(json.status, "Syncing 2 files")
      Assert.equal(json.totals.filesLeft, 2)
      Assert.deepEqual(json.tresors.map(function(t) { return t.id + ":" + t.synced }), ["Documents:true", "Photos:false"])
      Assert.equal(json.tresors[0].path, "/home/u/Tresorit/Documents")
      Assert.equal(json.tresors[1].path, "")
      done()
    })
  }

  function test_ipc_sync(done) {
    var p = make()
    waitFor(function() { return p.service.hasSnapshot }, done, function() {
      Assert.equal(p.ipcSync("Nope", true), "invalid-target")
      Assert.equal(p.ipcSync("", true), "invalid-target")
      Assert.equal(p.ipcSync("Documents", true), "unchanged")
      Assert.equal(p.ipcSync("Photos", false), "unchanged")
      Assert.equal(p.ipcSync("Photos", true), "queued")
      var row = p.service.tresors.filter(function(t) { return t.id === "Photos" })[0]
      Assert.equal(row.pending, "enabling")
      done()
    })
  }

  // T63: a tresor Tresorit refused on this device is in no list, and IPC
  // says why instead of "invalid-target".
  function test_ipc_hidden_tresor(done) {
    var p = make(undefined, "idle-hidden.json")
    waitFor(function() { return p.service.hasSnapshot }, done, function() {
      Assert.equal(p.ipcSync("Root Tresor", true), "cant-sync")
      Assert.equal(p.ipcHandler.startSync("Root Tresor"), "cant-sync")
      Assert.equal(p.ipcSync("Root Tresor", false), "invalid-target")
      Assert.equal(p.ipcSync("Nope", true), "invalid-target")
      var json = JSON.parse(p.statusJson())
      Assert.deepEqual(json.tresors.map(function(t) { return t.id }), ["Documents", "Photos"])
      Assert.equal(json.totals.tresorCount, 2)
      Assert.equal(p.statusJson().indexOf("Root Tresor"), -1, "not in statusJson")
      done()
    })
  }

  // T63: the way back. Runs `unhide` for the account, refreshes, and
  // answers how many tresors come back to the list.
  function test_ipc_show_hidden_tresors(done) {
    var log = tmp + "/panel-unhide-" + Date.now() + ".log"
    var p = make(log, "idle-hidden.json")
    function idle() { return p.service.hasSnapshot && !p.service.refreshing && !p.service.busy }
    waitFor(idle, done, function() {
      Assert.equal(p.ipcHandler.showHiddenTresors(), "1")
      waitFor(function() { return idle() }, done, function() {
        readLog(log, done, function(runs) {
          var at = -1
          for (var i = 0; i < runs.length; i++) if (runs[i].indexOf("unhide") >= 0) at = i
          Assert.ok(at >= 0, "unhide ran: " + JSON.stringify(runs))
          var run = runs[at]
          var key = "0000000000000000000000000000000000000000000000000000000000000000"
          Assert.equal(run[run.indexOf("unhide") + 1], "--account-key")
          Assert.equal(run[run.indexOf("unhide") + 2], key)
          Assert.equal(run.indexOf("--"), -1, "no id: every mark")
          Assert.ok(at + 1 < runs.length && runs[at + 1].indexOf("status") >= 0,
                    "a snapshot right after: " + JSON.stringify(runs))
          done()
        })
      })
    })
  }

  // The fake helper's log: one argument array per run.
  function readLog(log, done, then) {
    var proc = readerComponent.createObject(root, { command: ["cat", log] })
    proc.exited.connect(guard(done, function() {
      var lines = String(proc.out).split("\n").filter(function(l) { return l !== "" })
      proc.destroy()
      then(lines.map(function(l) { return JSON.parse(l) }))
    }))
    proc.running = true
  }

  // Every function of the IPC handler itself, so a swapped or miswired body
  // (pause starting the daemon, stopSync enabling) fails here.
  function test_ipc_handler_functions(done) {
    var log = tmp + "/panel-ipc-" + Date.now() + ".log"
    var p = make(log)
    var h = p.ipcHandler
    Assert.ok(h, "IPC handler")
    Assert.equal(h.target, "mspori.tresorit")
    function idle() { return p.service.hasSnapshot && !p.service.refreshing && !p.service.busy }
    waitFor(idle, done, function() {
      h.open()
      Assert.equal(p.opened, true, "open")
      h.close()
      Assert.equal(p.opened, false, "close")
      h.show()
      Assert.equal(p.opened, true, "show")
      h.hide()
      Assert.equal(p.opened, false, "hide")
      h.toggle()
      Assert.equal(p.opened, true, "toggle opens")
      h.toggle()
      Assert.equal(p.opened, false, "toggle closes")

      Assert.equal(h.status(), "Syncing 2 files")
      Assert.equal(h.statusJson(), p.statusJson())
      Assert.equal(JSON.parse(h.statusJson()).phase, "syncing")

      Assert.equal(h.startSync("Nope"), "invalid-target")
      Assert.equal(h.stopSync("Photos"), "unchanged", "stopSync on an unsynced tresor")
      Assert.equal(h.startSync("Documents"), "unchanged", "startSync on a synced tresor")
      Assert.equal(h.stopSync("Documents"), "queued")
      var row = p.service.tresors.filter(function(t) { return t.id === "Documents" })[0]
      Assert.equal(row.pending, "disabling", "stopSync disables")
      waitFor(idle, done, function() {
        Assert.equal(h.startSync("Photos"), "queued")
        row = p.service.tresors.filter(function(t) { return t.id === "Photos" })[0]
        Assert.equal(row.pending, "enabling", "startSync enables")
        waitFor(idle, done, function() {
          Assert.equal(h.pause(), "ok")
          waitFor(idle, done, function() {
            Assert.equal(h.resume(), "ok")
            waitFor(idle, done, function() {
              readLog(log, done, function(before) {
                var cmds = before.map(function(r) { return r[0] })
                var actions = cmds.filter(function(c) { return ["sync-enable", "sync-disable", "start", "stop"].indexOf(c) >= 0 })
                Assert.deepEqual(actions, ["sync-disable", "sync-enable", "stop", "start"], "pause stops, resume starts")
                Assert.equal(h.refresh(), "ok")
                waitFor(idle, done, function() {
                  readLog(log, done, function(after) {
                    Assert.equal(after.length, before.length + 1, "refresh ran the helper once")
                    Assert.equal(after[after.length - 1][0], "status")
                    done()
                  })
                })
              })
            })
          })
        })
      })
    })
  }

  Component {
    id: readerComponent
    Process {
      readonly property string out: collector.text
      stdout: StdioCollector { id: collector; waitForEnd: true }
    }
  }

  function test_picker_closes_and_reopens_on_the_tresor(done) {
    var p = make()
    p.open()
    waitFor(function() { return p.service.hasSnapshot }, done, function() {
      var b = p.body
      // A fake chooser that answers after a moment, so the panel is seen closed.
      b.pickerProgram = ["sh", "-c", "sleep 0.3; printf '%s\\n' /home/u/Elsewhere", "zenity"]
      b.pickFolder("Photos")
      Assert.equal(p.opened, false, "closed while the chooser is open")
      Assert.ok(b.folderPicker.running, "closing didn't cancel the pick")
      waitFor(function() { return p.opened }, done, function() {
        Assert.equal(b.folderPicker.running, false)
        Assert.equal(b.cursor ? b.cursor.section + ":" + b.cursor.id : "none", "rows:Photos", "cursor back on the tresor")
        var row = p.service.tresors.filter(function(t) { return t.id === "Photos" })[0]
        Assert.equal(row.pending, "enabling", "the picked folder went to enableSync")
        done()
      })
    })
  }

  function test_picker_cancel_reopens(done) {
    var p = make()
    p.open()
    waitFor(function() { return p.service.hasSnapshot }, done, function() {
      var b = p.body
      b.pickerProgram = ["sh", "-c", "sleep 0.2; exit 1", "zenity"]
      b.pickFolder("Documents")
      Assert.equal(p.opened, false)
      waitFor(function() { return p.opened }, done, function() {
        Assert.equal(b.cursor ? b.cursor.section + ":" + b.cursor.id : "none", "rows:Documents")
        done()
      })
    })
  }

  function test_picker_finishing_while_reopened_by_hand(done) {
    var p = make()
    p.open()
    waitFor(function() { return p.service.hasSnapshot }, done, function() {
      var b = p.body
      b.pickerProgram = ["sh", "-c", "sleep 0.3; exit 1", "zenity"]
      b.pickFolder("Documents")
      Assert.equal(p.opened, false)
      p.open()
      Assert.equal(at(b), "none", "a hand-opened panel starts fresh")
      // A second request while the first chooser is open does nothing.
      b.pickFolder("Photos")
      Assert.equal(p.opened, true)
      waitFor(function() { return !b.folderPicker.running }, done, function() {
        Assert.equal(p.opened, true)
        Assert.equal(b.cursor ? b.cursor.section + ":" + b.cursor.id : "none", "rows:Documents")
        done()
      })
    })
  }
}
