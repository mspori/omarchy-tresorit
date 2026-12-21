import QtQuick
import Quickshell
import Quickshell.Io
import "../.."
import "Assert.js" as Assert

// Service.qml confirmations (contracts §3, §10) against the fake helper:
// needs-confirmation → confirmPending() re-runs with --confirmed, cancel,
// auto-cancel on account change / tresor gone, one pending at a time.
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

  readonly property var moveArgv: ["sync-move", "--account-key", key, "--path", "/home/u/Docs", "--", "Documents"]
  readonly property var confirmedMoveArgv: ["sync-move", "--account-key", key, "--path", "/home/u/Docs",
                                            "--confirmed", "--confirmed-path", "/home/u/Docs",
                                            "--", "Documents"]

  function pending() {
    return service && service.pendingConfirmation !== null
  }

  // A loaded service whose moveSync("Documents", "/home/u/Docs") is waiting
  // for confirmation; `then(log)` runs once it is.
  function withPendingMove(done, then, props) {
    var log = newLog()
    var p = { helperCommand: fake(log, { status: "idle.json", "sync-move": "envelope-confirm.json" }) }
    for (var k in (props || {})) p[k] = props[k]
    makeService(p)
    waitFor(loaded, done, function () {
      Assert.equal(service.moveSync("Documents", "/home/u/Docs"), true)
      Assert.equal(row("Documents").pending, "moving", "optimistic while the first run asks")
      waitFor(function () { return pending() && idle() }, done, function () {
        Assert.equal(row("Documents").pending, "", "dropped while waiting for the user")
        then(log)
      })
    })
  }

  function test_confirm_reruns_with_confirmed(done) {
    withPendingMove(done, function (log) {
      Assert.equal(row("Documents").pending, "", "nothing happened yet")
      service.helperCommand = fake(log, { status: "idle.json" })
      Assert.equal(service.confirmPending(), true)
      Assert.equal(service.pendingConfirmation, null, "cleared")
      Assert.equal(row("Documents").pending, "moving", "optimistic state re-applied")
      waitFor(function () { return service.notice !== null && idle() }, done, function () {
        Assert.equal(service.notice.messageKey, "action.syncMoved")
        Assert.equal(service.lastError, null)
        readLog(log, done, function (runs) {
          Assert.deepEqual(actionRuns(runs),
                           [moveArgv, confirmedMoveArgv], "same args plus --confirmed and the confirmed folder")
          done()
        })
      })
    })
  }

  function test_confirm_without_pending(done) {
    makeService({ helperCommand: fake(newLog(), { status: "idle.json" }) })
    waitFor(loaded, done, function () {
      Assert.equal(service.confirmPending(), false)
      Assert.equal(service.busy, false)
      done()
    })
  }

  function test_confirmed_asked_again_fails(done) {
    withPendingMove(done, function (log) {
      // The helper keeps asking even with --confirmed: no second dialog.
      Assert.equal(service.confirmPending(), true)
      waitFor(function () { return service.lastError !== null && idle() }, done, function () {
        Assert.equal(service.lastError.messageKey, "error.plugin.unknown")
        Assert.equal(service.pendingConfirmation, null, "no dialog loop")
        Assert.equal(row("Documents").pending, "", "optimistic state dropped")
        done()
      })
    })
  }

  function test_cancel_clears(done) {
    withPendingMove(done, function (log) {
      service.cancelPending()
      Assert.equal(service.pendingConfirmation, null)
      Assert.equal(row("Documents").pending, "", "no optimistic state left")
      Assert.equal(service.busy, false)
      Assert.equal(service.lastError, null, "cancelling is no error")
      Assert.equal(service.notice, null, "and needs no notice")
      Assert.equal(service.confirmPending(), false, "nothing left to confirm")
      // A poll doesn't bring anything back.
      service.refresh()
      waitFor(idle, done, function () {
        Assert.equal(service.pendingConfirmation, null)
        Assert.equal(row("Documents").pending, "")
        // Asking again starts over without --confirmed: nothing carries over.
        service.helperCommand = fake(log, { status: "idle.json" })
        Assert.equal(service.moveSync("Documents", "/home/u/Docs"), true)
        waitFor(idle, done, function () {
          readLog(log, done, function (runs) {
            Assert.deepEqual(actionRuns(runs), [moveArgv, moveArgv], "never re-run with --confirmed")
            done()
          })
        })
      })
    })
  }

  function test_cancel_twice_is_harmless(done) {
    withPendingMove(done, function (log) {
      service.cancelPending()
      service.cancelPending()
      Assert.equal(service.pendingConfirmation, null)
      Assert.equal(service.busy, false)
      done()
    })
  }

  function test_cancel_while_confirmed_run_waits(done) {
    // cancelPending after confirmPending is a no-op: the confirmed run owns
    // its optimistic state now.
    withPendingMove(done, function (log) {
      service.helperCommand = fake(log, { status: "idle.json" }, { delays: { "sync-move": 0.3 } })
      Assert.equal(service.confirmPending(), true)
      service.cancelPending()
      Assert.equal(row("Documents").pending, "moving", "confirmed run keeps its state")
      waitFor(idle, done)
    })
  }

  function test_expires_on_account_change(done) {
    withPendingMove(done, function (log) {
      service.helperCommand = fake(log, { status: "idle-other.json" })
      service.refresh()
      waitFor(function () { return !pending() && idle() }, done, function () {
        Assert.deepEqual(service.notice, { messageKey: "action.confirmationExpired",
                                           message: "That change is no longer possible. Try again" })
        Assert.equal(service.confirmPending(), false)
        delay(100, done, function () {
          readLog(log, done, function (runs) {
            Assert.deepEqual(actionRuns(runs), [moveArgv], "old account's action never re-run")
            done()
          })
        })
      })
    })
  }

  function test_expires_when_tresor_disappears(done) {
    withPendingMove(done, function (log) {
      service.helperCommand = fake(log, { status: "documents-gone.json" })
      service.refresh()
      waitFor(function () { return !pending() && idle() }, done, function () {
        Assert.equal(service.notice.messageKey, "action.confirmationExpired")
        done()
      })
    })
  }

  function test_survives_unrelated_snapshot(done) {
    withPendingMove(done, function (log) {
      service.helperCommand = fake(log, { status: "photos-synced.json" })
      service.refresh()
      waitFor(function () { return loaded() && row("Photos").synced === true }, done, function () {
        Assert.notEqual(service.pendingConfirmation, null, "same account, tresor still there")
        Assert.equal(service.notice, null)
        done()
      })
    })
  }

  function test_new_action_cancels_pending(done) {
    withPendingMove(done, function (log) {
      Assert.equal(service.startDaemon(), true)
      Assert.equal(service.pendingConfirmation, null, "cancelled first")
      waitFor(idle, done, function () {
        Assert.equal(service.pendingConfirmation, null)
        readLog(log, done, function (runs) {
          Assert.deepEqual(commands(actionRuns(runs)), ["sync-move", "start"])
          done()
        })
      })
    })
  }

  function test_new_confirmation_replaces_pending(done) {
    withPendingMove(done, function (log) {
      Assert.equal(service.moveSync("Documents", "/home/u/Other"), true)
      Assert.equal(service.pendingConfirmation, null, "old one cancelled at once")
      waitFor(function () { return pending() && idle() }, done, function () {
        Assert.deepEqual(service.pendingConfirmation.argv,
                         ["sync-move", "--account-key", key, "--path", "/home/u/Other", "--", "Documents"])
        service.helperCommand = fake(log, { status: "idle.json" })
        Assert.equal(service.confirmPending(), true)
        waitFor(idle, done, function () {
          readLog(log, done, function (runs) {
            var runsA = actionRuns(runs)
            Assert.deepEqual(runsA[runsA.length - 1],
                             ["sync-move", "--account-key", key, "--path", "/home/u/Other",
                              "--confirmed", "--confirmed-path", "/home/u/Docs", "--", "Documents"],
                             "only the newer one is confirmed, pinned to the folder its envelope named")
            done()
          })
        })
      })
    })
  }

  function test_tresor_name_from_snapshot(done) {
    var log = newLog()
    var env = tmp + "/confirm-no-name.json"
    var proc = readerComponent.createObject(root, { command: ["sh", "-c",
      "printf '%s' '{\"schema\":3,\"ok\":false,\"result\":\"needs-confirmation\",\"error\":null,"
      + "\"confirmation\":{\"kind\":\"forget-folder\",\"tresorId\":\"\",\"tresorName\":\"\","
      + "\"path\":\"\",\"entryCount\":0},\"data\":{}}' > " + env] })
    proc.exited.connect(guard(done, function () {
      proc.destroy()
      var cmd = fake(log, { status: "idle.json" })
      cmd.push("--map", "forget=" + env)
      makeService({ helperCommand: cmd })
      waitFor(loaded, done, function () {
        service.forgetFolder("Photos")
        waitFor(pending, done, function () {
          Assert.equal(service.pendingConfirmation.tresorId, "Photos")
          Assert.equal(service.pendingConfirmation.tresorName, row("Photos").name)
          Assert.equal(service.pendingConfirmation.action, "forget")
          Assert.deepEqual(service.pendingConfirmation.confirmedArgv,
                           ["forget", "--account-key", key, "--confirmed", "--", "Photos"],
                           "no --confirmed-path when the confirmation names no folder")
          done()
        })
      })
    }))
    proc.running = true
  }

  // ---- --confirmed-path (contracts §3) -------------------------------------

  // Writes a needs-confirmation envelope to tmp and returns its path.
  function writeEnvelope(name, confirmation, done, then) {
    var file = tmp + "/" + name
    var text = JSON.stringify({ schema: 3, ok: false, result: "needs-confirmation", error: null,
                                confirmation: confirmation, data: {} })
    var proc = readerComponent.createObject(root, { command: ["python3", "-I", "-c",
      "import sys; open(sys.argv[1], 'w').write(sys.argv[2])", file, text] })
    proc.exited.connect(guard(done, function () {
      proc.destroy()
      then(file)
    }))
    proc.running = true
  }

  function test_confirmed_path_without_requested_path(done) {
    // enableSync without a folder: the helper picked one, and the rerun pins
    // that one although the first run had no --path.
    var log = newLog()
    makeService({ helperCommand: fake(log, { status: "idle.json", "sync-enable": "envelope-confirm.json" }) })
    waitFor(loaded, done, function () {
      service.enableSync("Photos")
      waitFor(function () { return pending() && idle() }, done, function () {
        service.helperCommand = fake(log, { status: "idle.json" })
        Assert.equal(service.confirmPending(), true)
        Assert.equal(row("Photos").pending, "enabling")
        waitFor(idle, done, function () {
          readLog(log, done, function (runs) {
            Assert.deepEqual(actionRuns(runs), [
              ["sync-enable", "--account-key", key, "--", "Photos"],
              ["sync-enable", "--account-key", key, "--confirmed", "--confirmed-path", "/home/u/Docs",
               "--", "Photos"]
            ])
            done()
          })
        })
      })
    })
  }

  // ---- --confirmed-id: the confirmed folder is one directory ---------------

  // The helper names the directory it described (folderId); the rerun hands
  // it back, so a folder replaced under the same name is not accepted.
  function test_confirmed_id_is_sent_back(done) {
    writeEnvelope("confirm-id.json", { kind: "merge-folder", tresorId: "Photos", tresorName: "Photos",
                                       path: "/home/u/Full", entryCount: 2, folderId: "59:101:7" },
                  done, function (env) {
      var log = newLog()
      var cmd = fake(log, { status: "idle.json" })
      cmd.push("--map", "sync-enable=" + env)
      makeService({ helperCommand: cmd })
      waitFor(loaded, done, function () {
        service.enableSync("Photos")
        waitFor(function () { return pending() && idle() }, done, function () {
          Assert.deepEqual(service.pendingConfirmation.confirmedArgv,
                           ["sync-enable", "--account-key", key, "--confirmed",
                            "--confirmed-path", "/home/u/Full", "--confirmed-id", "59:101:7", "--", "Photos"])
          done()
        })
      })
    })
  }

  // The folder changed while the dialog was open: the confirmed rerun is
  // answered with a confirmation for another directory. The user is asked
  // again, and the next rerun pins the new one.
  function test_changed_folder_asks_again(done) {
    writeEnvelope("confirm-first.json", { kind: "merge-folder", tresorId: "Photos", tresorName: "Photos",
                                          path: "/home/u/Full", entryCount: 2, folderId: "59:101:7" },
                  done, function (first) {
      writeEnvelope("confirm-second.json", { kind: "merge-folder", tresorId: "Photos", tresorName: "Photos",
                                             path: "/home/u/Full", entryCount: 8, folderId: "59:202:9" },
                    done, function (second) {
        var log = newLog()
        var cmd = fake(log, { status: "idle.json" })
        cmd.push("--map", "sync-enable=" + first)
        makeService({ helperCommand: cmd })
        waitFor(loaded, done, function () {
          service.enableSync("Photos")
          waitFor(function () { return pending() && idle() }, done, function () {
            var again = fake(log, { status: "idle.json" })
            again.push("--map", "sync-enable=" + second)
            service.helperCommand = again
            Assert.equal(service.confirmPending(), true)
            waitFor(function () { return pending() && idle() }, done, function () {
              Assert.equal(service.lastError, null, "asked again, not failed")
              Assert.equal(service.pendingConfirmation.entryCount, 8)
              Assert.equal(service.pendingConfirmation.folderId, "59:202:9")
              Assert.deepEqual(service.pendingConfirmation.confirmedArgv,
                               ["sync-enable", "--account-key", key, "--confirmed",
                                "--confirmed-path", "/home/u/Full", "--confirmed-id", "59:202:9", "--", "Photos"])
              done()
            })
          })
        })
      })
    })
  }

  // The same directory asked about twice would loop on dialogs: it fails.
  function test_same_folder_asked_again_fails(done) {
    writeEnvelope("confirm-same.json", { kind: "merge-folder", tresorId: "Photos", tresorName: "Photos",
                                         path: "/home/u/Full", entryCount: 2, folderId: "59:101:7" },
                  done, function (env) {
      var log = newLog()
      var cmd = fake(log, { status: "idle.json" })
      cmd.push("--map", "sync-enable=" + env)
      makeService({ helperCommand: cmd })
      waitFor(loaded, done, function () {
        service.enableSync("Photos")
        waitFor(function () { return pending() && idle() }, done, function () {
          Assert.equal(service.confirmPending(), true)
          waitFor(function () { return idle() && service.lastError !== null }, done, function () {
            Assert.equal(service.pendingConfirmation, null)
            done()
          })
        })
      })
    })
  }

  function test_confirmed_path_kept_verbatim(done) {
    // Odd folder names (spaces, a leading "-", "--") stay one argument
    // before the "--"; the id stays last.
    var odd = "-- /home/u/My Docs"
    writeEnvelope("confirm-odd.json", { kind: "move-folder", tresorId: "-rf", tresorName: "-rf",
                                        path: odd, entryCount: 1 }, done, function (env) {
      var log = newLog()
      var cmd = fake(log, { status: "idle.json" })
      cmd.push("--map", "sync-move=" + env)
      makeService({ helperCommand: cmd })
      waitFor(loaded, done, function () {
        service.moveSync("-rf", odd)
        waitFor(function () { return pending() && idle() }, done, function () {
          Assert.deepEqual(service.pendingConfirmation.confirmedArgv,
                           ["sync-move", "--account-key", key, "--path", odd, "--confirmed",
                            "--confirmed-path", odd, "--", "-rf"])
          done()
        })
      })
    })
  }

  function test_no_target_no_path(done) {
    // sign-out: no id, no folder, so the rerun is just `logout --confirmed`.
    writeEnvelope("confirm-logout.json", { kind: "sign-out", tresorId: "", tresorName: "",
                                           path: "", entryCount: 0 }, done, function (env) {
      var log = newLog()
      var cmd = fake(log, { status: "idle.json" })
      cmd.push("--map", "logout=" + env)
      makeService({ helperCommand: cmd })
      waitFor(loaded, done, function () {
        service.signOut()
        waitFor(function () { return pending() && idle() }, done, function () {
          Assert.equal(service.pendingConfirmation.tresorId, "")
          service.helperCommand = fake(log, { status: "idle.json" })
          Assert.equal(service.confirmPending(), true)
          waitFor(idle, done, function () {
            readLog(log, done, function (runs) {
              Assert.deepEqual(actionRuns(runs), [["logout"], ["logout", "--confirmed"]])
              done()
            })
          })
        })
      })
    })
  }

  function test_folder_changed_error(done) {
    // The helper refuses the rerun because the folder changed since the
    // dialog: its error is shown as is, the optimistic state goes and
    // nothing is pending any more.
    withPendingMove(done, function (log) {
      var file = tmp + "/folder-changed.json"
      var text = JSON.stringify({ schema: 3, ok: false, result: "failed", confirmation: null, data: {},
        error: { code: "plugin.folderChanged", messageKey: "error.plugin.folderChanged",
                 message: "The folder changed since you confirmed. Try again.", detail: "" } })
      var proc = readerComponent.createObject(root, { command: ["python3", "-I", "-c",
        "import sys; open(sys.argv[1], 'w').write(sys.argv[2])", file, text] })
      proc.exited.connect(guard(done, function () {
        proc.destroy()
        service.helperCommand = fake(log, { status: "idle.json" }).concat(["--map", "sync-move=" + file])
        Assert.equal(service.confirmPending(), true)
        Assert.equal(row("Documents").pending, "moving")
        waitFor(function () { return service.lastError !== null && idle() }, done, function () {
          Assert.equal(service.lastError.messageKey, "error.plugin.folderChanged")
          Assert.equal(service.pendingConfirmation, null)
          Assert.equal(row("Documents").pending, "")
          done()
        })
      }))
      proc.running = true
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
