import QtQuick
import Quickshell
import Quickshell.Io
import "../.."
import "Assert.js" as Assert

// Service.qml actions against a fake helper (tests/qml/fake-helper.py) that
// maps each helper command to a fixture from tests/qml/fixtures/service/ and
// logs the arguments of every run.
TestCase {
  id: root

  timeout: 15000

  readonly property string repo: String(Quickshell.env("QMLTEST_REPO"))
  readonly property string tmp: String(Quickshell.env("QMLTEST_TMP"))
  property var service: null
  property int logCounter: 0

  function fixture(name) {
    return repo + "/tests/qml/fixtures/service/" + name
  }

  function newLog() {
    logCounter++
    return tmp + "/actions-" + logCounter + ".log"
  }

  // Helper command for the fake. `map`: helper command → fixture name; every
  // command not in it prints envelope-done.json. `opts.delays`: command →
  // seconds; `opts.stderr`: command → text.
  function fake(log, map, opts) {
    var cmd = ["python3", "-I", repo + "/tests/qml/fake-helper.py", "--log", log,
               "--fixture", fixture("envelope-done.json")]
    for (var name in map) cmd.push("--map", name + "=" + fixture(map[name]))
    var o = opts || {}
    for (var d in (o.delays || {})) cmd.push("--delay-for", d + "=" + String(o.delays[d]))
    for (var e in (o.stderr || {})) cmd.push("--stderr-for", e + "=" + o.stderr[e])
    return cmd
  }

  // Creates a Service; extra properties override the defaults. The ramp and
  // the settle sequence are off unless a test sets them.
  function makeService(props) {
    var p = { startupRampIntervalMs: 60000, settleFirstMs: 60000, settleIntervalMs: 60000 }
    for (var k in props) p[k] = props[k]
    service = serviceComponent.createObject(root, p)
    Assert.ok(service, "Service created: " + serviceComponent.errorString())
    return service
  }

  function cleanup() {
    if (service) {
      service.destroy()
      service = null
    }
  }

  // Reads the fake's log: an array of argument arrays, one per run.
  function readLog(log, done, then) {
    var proc = readerComponent.createObject(root, { command: ["cat", log] })
    proc.exited.connect(guard(done, function () {
      var lines = String(proc.out).split("\n").filter(function (l) { return l !== "" })
      proc.destroy()
      then(lines.map(function (l) { return JSON.parse(l) }))
    }))
    proc.running = true
  }

  function commands(runs) {
    return runs.map(function (r) { return r[0] })
  }

  function actionRuns(runs) {
    return runs.filter(function (r) { return r[0] !== "status" })
  }

  function loaded() {
    return service && service.hasSnapshot && !service.refreshing
  }

  function idle() {
    return service && !service.busy && !service.refreshing
  }

  function row(id) {
    for (var i = 0; i < service.tresors.length; i++)
      if (service.tresors[i].id === id) return service.tresors[i]
    return null
  }

  readonly property string key: "0000000000000000000000000000000000000000000000000000000000000000"

  // ---- argv ----------------------------------------------------------------

  function test_argv_per_method(done) {
    var log = newLog()
    makeService({ helperCommand: fake(log, { status: "idle.json" }),
                  settings: { syncRoot: "/home/u/Sync" } })
    var calls = [
      function () { return service.startDaemon() },
      function () { return service.stopDaemon() },
      function () { return service.enableSync("Photos") },
      function () { return service.enableSync("Photos", "/home/u/Pictures") },
      function () { return service.disableSync("Documents") },
      function () { return service.moveSync("Documents", "/home/u/Docs") },
      function () { return service.useDefaultLocation("Documents") },
      function () { return service.forgetFolder("Photos") },
      function () { return service.signOut() },
      function () { return service.unlinkDevice() },
      // Ids that look like options stay after the "--".
      function () { return service.disableSync("--confirmed") },
      function () { return service.enableSync("-rf", "-x") }
    ]
    var next = function (i) {
      if (i >= calls.length) {
        readLog(log, done, function (runs) {
          var g = ["--sync-root", "/home/u/Sync"]
          Assert.deepEqual(actionRuns(runs.map(function (r) { return r.slice(2) })), [
            ["start"],
            ["stop"],
            ["sync-enable", "--account-key", key, "--", "Photos"],
            ["sync-enable", "--account-key", key, "--path", "/home/u/Pictures", "--", "Photos"],
            ["sync-disable", "--", "Documents"],
            ["sync-move", "--account-key", key, "--path", "/home/u/Docs", "--", "Documents"],
            ["sync-move", "--account-key", key, "--default", "--", "Documents"],
            ["forget", "--account-key", key, "--", "Photos"],
            ["logout"],
            ["unlink", "--account-key", key],
            ["sync-disable", "--", "--confirmed"],
            ["sync-enable", "--account-key", key, "--path", "-x", "--", "-rf"]
          ])
          for (var r = 0; r < runs.length; r++)
            Assert.deepEqual(runs[r].slice(0, 2), g, "global options first in run " + r)
          done()
        })
        return
      }
      Assert.equal(calls[i](), true, "call " + i + " accepted")
      waitFor(idle, done, function () { next(i + 1) })
    }
    waitFor(loaded, done, function () { next(0) })
  }

  function test_refused_before_snapshot(done) {
    var log = newLog()
    // The status run hangs a while, so there is no snapshot yet.
    makeService({ helperCommand: fake(log, { status: "idle.json" }, { delays: { status: 0.4 } }) })
    Assert.equal(service.startDaemon(), false)
    Assert.deepEqual(service.notice, { messageKey: "action.notReady",
                                       message: "Tresorit is still loading. Try again in a moment" })
    Assert.equal(service.lastError, null)
    waitFor(loaded, done, function () {
      Assert.equal(service.moveSync("Documents", ""), false, "moveSync needs a path")
      Assert.equal(service.enableSync(""), false, "needs an id")
      waitFor(idle, done, function () {
        readLog(log, done, function (runs) {
          Assert.deepEqual(commands(runs), ["status"])
          done()
        })
      })
    })
  }

  function test_refused_without_account_key(done) {
    var log = newLog()
    makeService({ helperCommand: fake(log, { status: "actions-signed-out.json" }) })
    waitFor(loaded, done, function () {
      var needKey = [
        function () { return service.enableSync("Photos") },
        function () { return service.moveSync("Photos", "/home/u/Pictures") },
        function () { return service.useDefaultLocation("Photos") },
        function () { return service.forgetFolder("Photos") },
        function () { return service.unlinkDevice() }
      ]
      for (var i = 0; i < needKey.length; i++) {
        service.notice = null
        Assert.equal(needKey[i](), false, "call " + i + " refused")
        Assert.deepEqual(service.notice, { messageKey: "action.signInFirst", message: "Sign in to Tresorit first" },
                         "call " + i + " says why")
      }
      Assert.equal(service.busy, false)
      Assert.equal(service.startDaemon(), true, "no key needed")
      waitFor(idle, done, function () {
        readLog(log, done, function (runs) {
          Assert.deepEqual(commands(actionRuns(runs)), ["start"])
          done()
        })
      })
    })
  }

  function test_refused_when_not_installed(done) {
    var log = newLog()
    makeService({ helperCommand: fake(log, { status: "actions-not-installed.json" }) })
    waitFor(loaded, done, function () {
      Assert.equal(service.startDaemon(), false)
      Assert.deepEqual(service.lastError, { messageKey: "error.plugin.notInstalled",
                                            message: "Tresorit isn't installed", detail: "" })
      Assert.equal(service.busy, false)
      done()
    })
  }

  // ---- queueing --------------------------------------------------------------

  function test_action_waits_for_poll(done) {
    var log = newLog()
    makeService({ helperCommand: fake(log, { status: "idle.json" }, { delays: { status: 0.5 } }) })
    waitFor(loaded, done, function () {
      service.refresh()
      Assert.ok(service.refreshing, "poll running")
      Assert.equal(service.startDaemon(), true)
      Assert.equal(service.busy, true, "busy while waiting")
      delay(250, done, function () { readLog(log, done, function (early) {
        Assert.equal(service.refreshing, true, "poll still running")
        Assert.ok(commands(early).indexOf("start") === -1, "action not started during the poll")
        waitFor(idle, done, function () {
          readLog(log, done, function (runs) {
            Assert.deepEqual(commands(runs), ["status", "status", "start"])
            done()
          })
        })
      }) })
    })
  }

  function test_poll_waits_for_action(done) {
    var log = newLog()
    makeService({ helperCommand: fake(log, { status: "idle.json" }, { delays: { start: 0.5 } }) })
    waitFor(loaded, done, function () {
      Assert.equal(service.startDaemon(), true)
      service.refresh()
      Assert.equal(service.refreshing, false, "no poll while the action runs")
      waitFor(function () { return !service.busy }, done, function () {
        waitFor(idle, done, function () {
          readLog(log, done, function (runs) {
            Assert.deepEqual(commands(runs), ["status", "start", "status"], "the poll ran afterwards")
            done()
          })
        })
      })
    })
  }

  function test_duplicates_dropped(done) {
    var log = newLog()
    makeService({ helperCommand: fake(log, { status: "idle.json" }, { delays: { "sync-disable": 0.4 } }) })
    waitFor(loaded, done, function () {
      var wait = { messageKey: "action.waitForChange", message: "Wait for the current change to finish" }
      Assert.equal(service.disableSync("Documents"), true, "runs")
      Assert.equal(service.notice, null)
      Assert.equal(service.disableSync("Documents"), false, "same as the running one")
      Assert.deepEqual(service.notice, wait)
      Assert.equal(service.enableSync("Photos"), true, "waits")
      service.notice = null
      Assert.equal(service.enableSync("Photos", "/home/u/Pictures"), false, "same action and target waits")
      Assert.deepEqual(service.notice, wait)
      service.notice = null
      Assert.equal(service.forgetFolder("Photos"), false, "the queue holds one action")
      Assert.deepEqual(service.notice, wait)
      Assert.equal(service.busy, true)
      waitFor(idle, done, function () {
        readLog(log, done, function (runs) {
          Assert.deepEqual(commands(actionRuns(runs)), ["sync-disable", "sync-enable"])
          Assert.deepEqual(actionRuns(runs)[1], ["sync-enable", "--account-key", key, "--", "Photos"])
          done()
        })
      })
    })
  }

  function test_move_and_default_are_one_action(done) {
    var log = newLog()
    makeService({ helperCommand: fake(log, { status: "idle.json" }, { delays: { "sync-move": 0.3 } }) })
    waitFor(loaded, done, function () {
      Assert.equal(service.moveSync("Documents", "/home/u/Docs"), true)
      Assert.equal(service.useDefaultLocation("Documents"), false, "same command and tresor")
      Assert.equal(service.notice.messageKey, "action.waitForChange")
      waitFor(idle, done, function () {
        readLog(log, done, function (runs) {
          Assert.deepEqual(commands(actionRuns(runs)), ["sync-move"])
          done()
        })
      })
    })
  }

  function test_triple_toggle(done) {
    var log = newLog()
    makeService({ helperCommand: fake(log, { status: "idle.json" }, { delays: { stop: 0.3, start: 0.3 } }) })
    waitFor(loaded, done, function () {
      Assert.equal(service.toggleDaemon(), true, "stop runs")
      Assert.equal(service.toggleDaemon(), true, "start waits")
      Assert.equal(service.notice, null)
      Assert.equal(service.toggleDaemon(), false, "third click: stop again, the queue is full")
      Assert.equal(service.notice.messageKey, "action.waitForChange")
      waitFor(idle, done, function () {
        readLog(log, done, function (runs) {
          Assert.deepEqual(commands(actionRuns(runs)), ["stop", "start"])
          done()
        })
      })
    })
  }

  // ---- optimistic daemon state -------------------------------------------

  function test_stop_reached_by_snapshot(done) {
    var log = newLog()
    makeService({ helperCommand: fake(log, { status: "idle.json" }), settleFirstMs: 50 })
    waitFor(loaded, done, function () {
      service.helperCommand = fake(log, { status: "stopped.json" }, { delays: { stop: 0.2 } })
      Assert.equal(service.stopDaemon(), true)
      Assert.equal(service.phase, "stopped", "paused at once")
      Assert.equal(service.running, true, "running stays the snapshot's")
      waitFor(function () { return idle() && !service.running }, done, function () {
        Assert.equal(service.phase, "stopped")
        // The override is gone: a running snapshot shows idle again.
        service.helperCommand = fake(log, { status: "idle.json" })
        service.refresh()
        waitFor(function () { return idle() && service.running }, done, function () {
          Assert.equal(service.phase, "idle")
          done()
        })
      })
    })
  }

  function test_start_override_and_toggle(done) {
    var log = newLog()
    makeService({ helperCommand: fake(log, { status: "stopped.json" }, { delays: { start: 0.3, stop: 0.3 } }) })
    waitFor(loaded, done, function () {
      Assert.equal(service.phase, "stopped")
      Assert.equal(service.toggleDaemon(), true)
      Assert.equal(service.phase, "stopped", "no made-up phase before a snapshot")
      Assert.equal(service.pendingAction, "starting", "the hero says Starting sync…")
      // A second toggle follows the optimistic state: it stops again.
      Assert.equal(service.toggleDaemon(), true)
      Assert.equal(service.phase, "stopped")
      Assert.equal(service.pendingAction, "stopping")
      waitFor(idle, done, function () {
        readLog(log, done, function (runs) {
          Assert.deepEqual(commands(actionRuns(runs)), ["start", "stop"])
          done()
        })
      })
    })
  }

  function test_settle_window_clears_override(done) {
    var log = newLog()
    // The snapshot never shows the daemon stopped.
    makeService({ helperCommand: fake(log, { status: "idle.json" }),
                  settleFirstMs: 50, settleIntervalMs: 80, settleTicks: 3 })
    waitFor(loaded, done, function () {
      service.stopDaemon()
      Assert.equal(service.phase, "stopped")
      delay(150, done, function () {
        Assert.equal(service.phase, "stopped", "kept during the settle window")
        waitFor(function () { return service.phase === "idle" }, done, function () {
          waitFor(idle, done, function () {
            readLog(log, done, function (runs) {
              // 1 initial + 1 first settle refresh + 3 settle ticks (some may coalesce).
              var polls = commands(runs).filter(function (c) { return c === "status" }).length
              Assert.ok(polls >= 3, "settle polls ran, got " + polls)
              done()
            })
          })
        })
      })
    })
  }

  function test_failure_clears_override(done) {
    var log = newLog()
    makeService({ helperCommand: fake(log, { status: "idle.json", stop: "envelope-failed.json" },
                                      { delays: { stop: 0.2 } }) })
    waitFor(loaded, done, function () {
      service.stopDaemon()
      Assert.equal(service.phase, "stopped")
      waitFor(idle, done, function () {
        Assert.equal(service.phase, "idle", "back to the snapshot's phase")
        Assert.deepEqual(service.lastError, {
          messageKey: "error.cli.invalidTresorId",
          message: "The tresor doesn't exist",
          detail: "The specified Tresor doesn't exist"
        })
        Assert.equal(service.notice, null)
        done()
      })
    })
  }

  // ---- optimistic tresor state -------------------------------------------

  function test_enable_pending_until_synced(done) {
    var log = newLog()
    makeService({ helperCommand: fake(log, { status: "idle.json" }, { delays: { "sync-enable": 0.2 } }),
                  settleFirstMs: 50 })
    waitFor(loaded, done, function () {
      Assert.equal(row("Photos").pending, "", "rows carry pending")
      service.enableSync("Photos")
      Assert.equal(row("Photos").pending, "enabling", "pending at once")
      // No folder given: the default one, named while it runs (T59).
      Assert.equal(row("Photos").pendingPath, "/home/u/Tresorit/Photos", "the target folder")
      Assert.equal(row("Documents").pending, "")
      Assert.equal(row("Documents").pendingPath, "")
      // A chosen folder wins; else a remembered one still there, else the default.
      var photos = { defaultPath: "/home/u/Tresorit/Photos", linkedPath: "/home/u/Old", linkedPathUsable: true }
      Assert.equal(service._pendingFolder({ pending: "enabling", path: "/home/u/Pictures" }, photos), "/home/u/Pictures")
      Assert.equal(service._pendingFolder({ pending: "enabling", path: "" }, photos), "/home/u/Old")
      photos.linkedPathUsable = false
      Assert.equal(service._pendingFolder({ pending: "enabling", path: "" }, photos), "/home/u/Tresorit/Photos")
      Assert.equal(service._pendingFolder({ pending: "disabling" }, photos), "")
      Assert.equal(service._pendingFolder({ pending: "forgetting" }, photos), "")
      waitFor(idle, done, function () {
        // The first settle refresh still shows Photos unsynced.
        delay(150, done, function () {
          waitFor(idle, done, function () {
            Assert.equal(row("Photos").pending, "enabling", "kept until synced")
            service.helperCommand = fake(log, { status: "photos-synced.json" })
            service.refresh()
            waitFor(function () { return idle() && row("Photos").synced === true }, done, function () {
              Assert.equal(row("Photos").pending, "")
              done()
            })
          })
        })
      })
    })
  }

  // T63: Tresorit refused the tresor on this device. The helper now hides
  // it, so the Service fetches a snapshot at once; the honest message stays.
  function test_hidden_tresor_refusal_refreshes_and_keeps_message(done) {
    var log = newLog()
    makeService({ helperCommand: fake(log, { status: "idle.json", "sync-enable": "envelope-hidden.json" }) })
    waitFor(loaded, done, function () {
      service.enableSync("Photos")
      waitFor(function () { return idle() && service.lastError !== null }, done, function () {
        Assert.equal(service.lastError.messageKey, "error.plugin.tresorHidden")
        Assert.equal(service.lastError.message,
                     "Tresorit can't sync this tresor on this device. It is hidden from the list.")
        Assert.equal(row("Photos").pending, "")
        waitFor(function () { return idle() }, done, function () {
          readLog(log, done, function (runs) {
            var cmds = commands(runs)
            var at = cmds.indexOf("sync-enable")
            Assert.ok(at >= 0, "sync-enable ran")
            Assert.equal(cmds[at + 1], "status", "a snapshot right after the refusal: " + JSON.stringify(cmds))
            Assert.equal(service.lastError.messageKey, "error.plugin.tresorHidden", "the snapshot keeps the message")
            done()
          })
        })
      })
    })
  }

  function test_hidden_ids_from_snapshot(done) {
    var log = newLog()
    makeService({ helperCommand: fake(log, { status: "idle-hidden.json" }) })
    waitFor(loaded, done, function () {
      Assert.deepEqual(service.hiddenTresorIds, ["Root Tresor"])
      Assert.equal(row("Root Tresor"), null, "never a row")
      Assert.equal(service.totals.tresorCount, 2)
      done()
    })
  }

  function test_disable_failure_clears_pending(done) {
    var log = newLog()
    makeService({ helperCommand: fake(log, { status: "idle.json", "sync-disable": "envelope-failed.json" },
                                      { delays: { "sync-disable": 0.2 } }) })
    waitFor(loaded, done, function () {
      service.disableSync("Documents")
      Assert.equal(row("Documents").pending, "disabling")
      waitFor(idle, done, function () {
        Assert.equal(row("Documents").pending, "")
        Assert.equal(service.lastError.messageKey, "error.cli.invalidTresorId")
        done()
      })
    })
  }

  function test_forget_pending_cleared_by_settle_window(done) {
    var log = newLog()
    makeService({ helperCommand: fake(log, { status: "idle.json" }),
                  settleFirstMs: 50, settleIntervalMs: 60, settleTicks: 2 })
    waitFor(loaded, done, function () {
      service.forgetFolder("Documents")
      Assert.equal(row("Documents").pending, "forgetting")
      waitFor(function () { return row("Documents").pending === "" }, done, function () {
        Assert.equal(service.lastError, null)
        done()
      })
    })
  }

  function test_move_pending_until_path(done) {
    var log = newLog()
    makeService({ helperCommand: fake(log, { status: "idle.json" }), settleFirstMs: 50 })
    waitFor(loaded, done, function () {
      // Documents already uses the default location: useDefaultLocation is
      // reached at the first snapshot after it finished.
      service.useDefaultLocation("Documents")
      Assert.equal(row("Documents").pending, "moving")
      Assert.equal(row("Documents").pendingPath, "/home/u/Tresorit/Documents", "use default: the default folder")
      waitFor(function () { return idle() && row("Documents").pending === "" }, done, function () {
        Assert.equal(row("Documents").pendingPath, "", "cleared with pending")
        service.moveSync("Documents", "/home/u/Docs")
        Assert.equal(row("Documents").pending, "moving")
        Assert.equal(row("Documents").pendingPath, "/home/u/Docs", "the chosen folder")
        delay(300, done, function () {
          Assert.equal(row("Documents").pending, "moving", "other path not reached")
          done()
        })
      })
    })
  }

  // ---- pendingAction -------------------------------------------------------

  function test_pending_action(done) {
    var log = newLog()
    makeService({ helperCommand: fake(log, { status: "idle.json", unlink: "envelope-failed.json" },
                                      { delays: { status: 0.3, stop: 0.3, logout: 0.3, unlink: 0.3 } }),
                  settleFirstMs: 50 })
    Assert.equal(service.pendingAction, "")
    waitFor(loaded, done, function () {
      service.helperCommand = fake(log, { status: "stopped.json" }, { delays: { stop: 0.3 } })
      service.refresh()
      service.stopDaemon()
      Assert.equal(service.pendingAction, "stopping", "from the click on, also while it waits")
      // Cleared once a snapshot shows the daemon stopped.
      waitFor(function () { return idle() && !service.running }, done, function () {
        Assert.equal(service.pendingAction, "", "target reached")
        service.helperCommand = fake(log, { status: "idle.json", unlink: "envelope-failed.json" },
                                     { delays: { logout: 0.3, unlink: 0.3 } })
        service.disableSync("Documents")
        Assert.equal(service.pendingAction, "", "tresor actions have none")
        waitFor(idle, done, function () {
          service.signOut()
          Assert.equal(service.pendingAction, "signingOut")
          waitFor(idle, done, function () {
            Assert.equal(service.pendingAction, "", "cleared when it ends")
            service.unlinkDevice()
            Assert.equal(service.pendingAction, "unlinking")
            waitFor(function () { return idle() && service.lastError !== null }, done, function () {
              Assert.equal(service.pendingAction, "", "cleared on failure")
              service.helperCommand = [tmp + "/no-such-helper"]
              service.startDaemon()
              waitFor(function () { return !service.busy }, done, function () {
                Assert.equal(service.pendingAction, "", "cleared when the helper can't start")
                done()
              })
            })
          })
        })
      })
    })
  }

  function test_pending_action_signing_in(done) {
    var log = newLog()
    var launched = []
    makeService({ helperCommand: fake(log, { status: "actions-signed-out.json" }, { delays: { "sync-disable": 0.3 } }),
                  launcher: function (argv) { launched.push(argv) }, signInPollIntervalMs: 60000 })
    waitFor(loaded, done, function () {
      Assert.equal(service.signIn("email"), true)
      Assert.equal(launched.length, 1, "terminal opened (recorded, not run)")
      Assert.equal(service.pendingAction, "signingIn")
      service.disableSync("Documents")
      Assert.equal(service.pendingAction, "", "an action runs: its label wins")
      waitFor(idle, done, function () {
        Assert.equal(service.pendingAction, "signingIn", "back while the poll runs")
        service.helperCommand = fake(log, { status: "idle.json" })
        service.refresh()
        waitFor(function () { return service.authenticated }, done, function () {
          Assert.equal(service.signInPollActive, false)
          Assert.equal(service.pendingAction, "")
          done()
        })
      })
    })
  }

  // ---- envelopes -----------------------------------------------------------

  function test_done_notice_clears(done) {
    var log = newLog()
    makeService({ helperCommand: fake(log, { status: "idle.json" }), noticeMs: 200 })
    waitFor(loaded, done, function () {
      service.enableSync("Photos")
      waitFor(function () { return service.notice !== null }, done, function () {
        Assert.deepEqual(service.notice, { messageKey: "action.syncStarted", message: "Syncing started" })
        Assert.equal(service.lastError, null)
        waitFor(function () { return service.notice === null }, done)
      })
    })
  }

  function test_needs_confirmation(done) {
    var log = newLog()
    makeService({ helperCommand: fake(log, { status: "idle.json", "sync-move": "envelope-confirm.json" }) })
    waitFor(loaded, done, function () {
      service.moveSync("Documents", "/home/u/Docs")
      waitFor(function () { return service.pendingConfirmation !== null }, done, function () {
        Assert.deepEqual(service.pendingConfirmation, {
          kind: "move-folder",
          tresorId: "Documents",
          tresorName: "Documents",
          path: "/home/u/Docs",
          entryCount: 3,
          action: "sync-move",
          args: { tresorId: "Documents", path: "/home/u/Docs" },
          argv: ["sync-move", "--account-key", key, "--path", "/home/u/Docs", "--", "Documents"],
          confirmedArgv: ["sync-move", "--account-key", key, "--path", "/home/u/Docs", "--confirmed",
                          "--confirmed-path", "/home/u/Docs", "--", "Documents"]
        })
        Assert.equal(service.lastError, null, "no error")
        Assert.equal(service.notice, null, "no notice")
        Assert.equal(row("Documents").pending, "", "nothing happened yet")
        Assert.equal(service.busy, false)
        done()
      })
    })
  }

  function test_indeterminate_keeps_polling(done) {
    var log = newLog()
    makeService({ helperCommand: fake(log, { status: "idle.json", "sync-disable": "envelope-indeterminate.json" }),
                  settleFirstMs: 50, settleIntervalMs: 60000 })
    waitFor(loaded, done, function () {
      service.disableSync("Documents")
      waitFor(function () { return service.lastError !== null }, done, function () {
        Assert.equal(service.lastError.messageKey, "error.plugin.indeterminate")
        Assert.equal(row("Documents").pending, "disabling", "may still happen")
        waitFor(idle, done, function () {
          delay(150, done, function () {
            readLog(log, done, function (runs) {
              Assert.deepEqual(commands(runs), ["status", "sync-disable", "status"], "settle poll ran")
              Assert.equal(service.lastError.messageKey, "error.plugin.indeterminate",
                           "a good poll doesn't clear an action error")
              done()
            })
          })
        })
      })
    })
  }

  function test_indeterminate_cleared_when_reached(done) {
    var log = newLog()
    makeService({ helperCommand: fake(log, { status: "idle.json", "sync-disable": "envelope-indeterminate.json" }),
                  settleFirstMs: 50 })
    waitFor(loaded, done, function () {
      service.disableSync("Documents")
      service.helperCommand = fake(log, { status: "documents-off.json" })
      waitFor(function () { return service.lastError !== null }, done, function () {
        Assert.equal(service.lastError.messageKey, "error.plugin.indeterminate")
        // The settle snapshot shows Documents stopped: it did happen.
        waitFor(function () { return idle() && row("Documents").synced === false }, done, function () {
          Assert.equal(row("Documents").pending, "")
          Assert.equal(service.lastError, null, "indeterminate error cleared")
          done()
        })
      })
    })
  }

  function test_failed_without_error(done) {
    var log = newLog()
    makeService({ helperCommand: fake(log, { status: "idle.json", logout: "envelope-no-error.json" },
                                      { stderr: { logout: "  something broke \n" } }) })
    waitFor(loaded, done, function () {
      service.signOut()
      waitFor(function () { return service.lastError !== null }, done, function () {
        Assert.deepEqual(service.lastError, { messageKey: "error.plugin.unknown",
                                              message: "Something went wrong", detail: "something broke" })
        done()
      })
    })
  }

  function test_malformed_output(done) {
    var log = newLog()
    makeService({ helperCommand: fake(log, { status: "idle.json", stop: "garbage.txt" },
                                      { stderr: { stop: "\n  Traceback: helper crashed  \n" } }) })
    waitFor(loaded, done, function () {
      service.stopDaemon()
      Assert.equal(service.phase, "stopped")
      waitFor(function () { return service.lastError !== null && idle() }, done, function () {
        Assert.equal(service.lastError.messageKey, "error.plugin.unknown")
        Assert.ok(service.lastError.message.length > 0, "English fallback")
        Assert.equal(service.lastError.detail, "Traceback: helper crashed")
        Assert.equal(service.phase, "idle", "override cleared")
        // The next action clears the action error.
        service.helperCommand = fake(log, { status: "idle.json" })
        service.startDaemon()
        Assert.equal(service.lastError, null)
        waitFor(idle, done)
      })
    })
  }

  function test_action_helper_cannot_start(done) {
    var log = newLog()
    makeService({ helperCommand: fake(log, { status: "idle.json" }) })
    waitFor(loaded, done, function () {
      service.helperCommand = [tmp + "/no-such-helper"]
      service.disableSync("Documents")
      waitFor(function () { return service.lastError !== null }, done, function () {
        Assert.equal(service.lastError.messageKey, "error.plugin.unknown")
        Assert.equal(service.busy, false, "not stuck busy")
        Assert.equal(row("Documents").pending, "")
        done()
      })
    })
  }

  // ---- watchdog ----------------------------------------------------------

  function test_seconds_text() {
    makeService({ helperCommand: fake(newLog(), { status: "idle.json" }) })
    Assert.equal(service.secondsText(90000), "90")
    Assert.equal(service.secondsText(60000), "60")
    Assert.equal(service.secondsText(400), "0.4")
    Assert.equal(service.secondsText(1250), "1.3")
    Assert.equal(service.secondsText(40), "0.1", "never 0 s")
    Assert.equal(service.secondsText(0), "0.1")
  }

  // A queued action starting after a watchdog kill keeps the kill's error.
  function test_queued_after_watchdog_keeps_error(done) {
    var log = newLog()
    makeService({ helperCommand: fake(log, { status: "idle.json" }, { delays: { stop: 5 } }),
                  actionTimeoutMs: 400 })
    waitFor(loaded, done, function () {
      service.stopDaemon()
      Assert.equal(service.disableSync("Documents"), true, "queued behind the hung stop")
      waitFor(function () { return idle() && service.notice !== null }, done, function () {
        Assert.equal(service.notice.messageKey, "action.syncStopped", "queued action ran")
        Assert.ok(service.lastError !== null, "error kept")
        Assert.equal(service.lastError.messageKey, "error.plugin.indeterminate")
        done()
      })
    })
  }

  // A queued action starting after a failed one keeps the failure's error.
  function test_queued_after_failure_keeps_error(done) {
    var log = newLog()
    makeService({ helperCommand: fake(log, { status: "idle.json", "sync-disable": "envelope-failed.json" },
                                      { delays: { "sync-disable": 0.3 } }) })
    waitFor(loaded, done, function () {
      service.disableSync("Documents")
      Assert.equal(service.enableSync("Photos"), true, "queued")
      waitFor(function () { return idle() && service.notice !== null }, done, function () {
        Assert.equal(service.notice.messageKey, "action.syncStarted", "queued action ran")
        Assert.ok(service.lastError !== null, "error kept")
        Assert.equal(service.lastError.messageKey, "error.cli.invalidTresorId")
        readLog(log, done, function (runs) {
          Assert.deepEqual(commands(actionRuns(runs)), ["sync-disable", "sync-enable"])
          done()
        })
      })
    })
  }

  // The watchdog's indeterminate error goes once a snapshot shows the target.
  function test_watchdog_error_cleared_when_reached(done) {
    var log = newLog()
    makeService({ helperCommand: fake(log, { status: "idle.json" }, { delays: { stop: 5 } }),
                  actionTimeoutMs: 400 })
    waitFor(loaded, done, function () {
      service.stopDaemon()
      waitFor(function () { return service.lastError !== null }, done, function () {
        Assert.equal(service.lastError.messageKey, "error.plugin.indeterminate")
        // The refresh after the kill may still show it running: keep the error.
        waitFor(function () { return !service.refreshing }, done, function () {
          Assert.equal(service.lastError.messageKey, "error.plugin.indeterminate", "not reached yet")
          service.helperCommand = fake(log, { status: "stopped.json" })
          service.refresh()
          waitFor(function () { return !service.refreshing && !service.running }, done, function () {
            Assert.equal(service.lastError, null, "cleared: the daemon did stop")
            done()
          })
        })
      })
    })
  }

  function test_action_watchdog(done) {
    var log = newLog()
    makeService({ helperCommand: fake(log, { status: "idle.json" }, { delays: { stop: 5 } }),
                  actionTimeoutMs: 400 })
    waitFor(loaded, done, function () {
      Assert.equal(service.stopDaemon(), true)
      Assert.equal(service.phase, "stopped")
      Assert.equal(service.pendingAction, "stopping")
      waitFor(function () { return service.lastError !== null }, done, function () {
        Assert.equal(service.lastError.messageKey, "error.plugin.indeterminate")
        Assert.equal(service.lastError.detail, "stop took longer than 0.4 s")
        Assert.equal(service.busy, false, "busy cleared")
        Assert.equal(service.pendingAction, "", "pendingAction cleared")
        Assert.equal(service.phase, "idle", "optimistic state dropped")
        // A new request waits until the killed run is gone, then runs. It
        // clears the old error, as any new user request does.
        service.helperCommand = fake(log, { status: "idle.json" })
        Assert.equal(service.disableSync("Documents"), true)
        Assert.equal(service.lastError, null)
        waitFor(function () { return idle() && service.notice !== null }, done, function () {
          Assert.equal(service.notice.messageKey, "action.syncStopped", "no late result of the killed run")
          readLog(log, done, function (runs) {
            var cmds = commands(runs)
            Assert.equal(cmds[0], "status")
            Assert.equal(cmds[1], "stop")
            Assert.ok(cmds.slice(2).indexOf("status") !== -1, "refreshed after the kill")
            Assert.equal(cmds[cmds.length - 1], "sync-disable")
            done()
          })
        })
      })
    })
  }

  function test_status_watchdog(done) {
    var log = newLog()
    makeService({ helperCommand: fake(log, { status: "idle.json" }, { delays: { status: 5 } }),
                  statusTimeoutMs: 300 })
    waitFor(function () { return service.lastError !== null && !service.refreshing }, done, function () {
      Assert.equal(service.lastError.messageKey, "error.plugin.timeout")
      Assert.equal(service.hasSnapshot, false)
      // The next poll runs and clears the error.
      service.helperCommand = fake(log, { status: "idle.json" })
      service.refresh()
      waitFor(function () { return loaded() && service.lastError === null }, done)
    })
  }

  Component {
    id: serviceComponent
    TestService {}
  }

  Component {
    id: readerComponent
    Process {
      readonly property string out: collector.text
      stdout: StdioCollector { id: collector; waitForEnd: true }
    }
  }
}
