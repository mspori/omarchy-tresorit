import QtQuick
import Quickshell
import Quickshell.Io
import "../.."
import "Assert.js" as Assert

// Activity-tab polling in Service.qml (`activity` and `recent`, contracts §5)
// against the fake helper, which answers each helper command with its own
// fixture from tests/qml/fixtures/service/ and logs every run.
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

  // A helper command that answers status, activity and recent with the given
  // fixtures, and `sync-disable` with a done envelope: tests run that action
  // to make `busy` true (it is a binding on the action queue).
  // delays: optional {command: seconds}.
  function fake(log, statusFile, activityFile, recentFile, delays) {
    var cmd = ["python3", "-I", repo + "/tests/qml/fake-helper.py", "--log", log,
               "--fixture", fixture(statusFile),
               "--map", "activity=" + fixture(activityFile || "activity-6.json"),
               "--map", "recent=" + fixture(recentFile || "recent.json"),
               "--map", "sync-disable=" + fixture("envelope-done.json")]
    for (var command in (delays || {})) cmd.push("--delay-for", command + "=" + String(delays[command]))
    return cmd
  }

  function newLog() {
    logCounter++
    return tmp + "/helper-" + logCounter + ".log"
  }

  // Fast timers by default; the regular poll and the ramp never interfere.
  function makeService(props) {
    var p = { startupRampIntervalMs: 60000, activityIntervalMs: 100, recentIntervalMs: 60000 }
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

  function runsOf(runs, command) {
    return runs.filter(function (r) { return r.indexOf(command) !== -1 })
  }

  function loaded() {
    return service && service.hasSnapshot && !service.refreshing
  }

  // Counts activity runs over `ms` and hands the count to `then`.
  function activityRunsDuring(log, ms, done, then) {
    readLog(log, done, function (before) {
      delay(ms, done, function () {
        readLog(log, done, function (after) {
          then(runsOf(after, "activity").length - runsOf(before, "activity").length)
        })
      })
    })
  }

  function test_timer_gated_by_four_conditions(done) {
    var log = newLog()
    makeService({ helperCommand: fake(log, "idle.json") })
    waitFor(loaded, done, function () {
      Assert.equal(service.activityActive, false, "closed panel")
      service.panelOpen = true
      Assert.equal(service.activityActive, false, "tab not visible")
      activityRunsDuring(log, 400, done, function (closed) {
        Assert.equal(closed, 0, "no activity while the tab is hidden")
        service.activityVisible = true
        Assert.equal(service.activityActive, true)
        activityRunsDuring(log, 500, done, function (open) {
          Assert.ok(open >= 3, "polled while visible, got " + open)
          var off = [
            function () { service.panelOpen = false },
            function () { service.activityVisible = false },
            function () { service.authenticated = false },
            function () { service.running = false }
          ]
          var i = 0
          var next = function () {
            if (i === off.length) {
              done()
              return
            }
            service.panelOpen = true
            service.activityVisible = true
            service.authenticated = true
            service.running = true
            off[i]()
            i++
            Assert.equal(service.activityActive, false, "condition " + i + " stops it")
            // Let a run that started just before finish, then count.
            delay(250, done, function () {
              activityRunsDuring(log, 400, done, function (n) {
                Assert.equal(n, 0, "no activity runs with condition " + i + " off")
                next()
              })
            })
          }
          next()
        })
      })
    })
  }

  function test_overlapping_ticks_skipped(done) {
    var log = newLog()
    makeService({ helperCommand: fake(log, "idle.json", "activity-6.json", "recent.json",
                                      { activity: 0.6 }) })
    waitFor(loaded, done, function () {
      service.panelOpen = true
      service.activityVisible = true
      // ~13 ticks in 1.3 s, but each run takes 0.6 s.
      activityRunsDuring(log, 1300, done, function (n) {
        Assert.ok(n >= 1 && n <= 3, "one run at a time, got " + n)
        done()
      })
    })
  }

  function test_no_activity_or_recent_while_busy(done) {
    var log = newLog()
    makeService({ helperCommand: fake(log, "idle.json", null, null, { "sync-disable": 0.8 }) })
    waitFor(loaded, done, function () {
      Assert.equal(service.disableSync("Documents"), true)
      Assert.equal(service.busy, true)
      service.panelOpen = true
      service.activityVisible = true
      delay(400, done, function () {
        readLog(log, done, function (runs) {
          Assert.equal(runsOf(runs, "activity").length, 0, "no activity during an action")
          Assert.equal(runsOf(runs, "recent").length, 0, "no recent during an action")
          // The action settles: recent runs right away, activity resumes.
          waitFor(function () { return !service.busy }, done, function () {
            waitFor(function () { return service.recentFiles.length === 3 && service.activeFiles.length === 2 }, done)
          })
        })
      })
    })
  }

  function test_totals_updated_from_activity(done) {
    var log = newLog()
    makeService({ helperCommand: fake(log, "syncing-8.json", "activity-2.json") })
    waitFor(loaded, done, function () {
      var tresors = service.tresors
      var before = service.totals
      Assert.equal(service.progress, 0)
      service.panelOpen = true
      service.activityVisible = true
      waitFor(function () { return service.totals.filesLeft === 2 }, done, function () {
        Assert.deepEqual(service.totals, { filesLeft: 2, errors: 1,
                                           syncedCount: before.syncedCount, tresorCount: before.tresorCount })
        Assert.equal(service.activeFiles.length, 1)
        Assert.equal(service.activeFiles[0].fileName, "file-0.txt")
        Assert.equal(service.progress, 0.75, "hero progress stays live")
        Assert.equal(service.phase, "syncing", "phase stays from status")
        Assert.ok(service.tresors === tresors, "tresors untouched")
        Assert.equal(service.account, "user@example.com")
        done()
      })
    })
  }

  function test_sync_end_seen_by_activity_refreshes_status(done) {
    var log = newLog()
    makeService({ helperCommand: fake(log, "syncing-8.json", "activity-6.json") })
    waitFor(loaded, done, function () {
      service.panelOpen = true
      service.activityVisible = true
      waitFor(function () { return service.totals.filesLeft === 6 && !service.refreshing }, done, function () {
        readLog(log, done, function (atSix) {
          var statusRuns = runsOf(atSix, "status").length
          // Syncing ends: activity sees 0 files left while the phase is still syncing.
          service.helperCommand = fake(log, "idle.json", "activity-0.json")
          waitFor(function () { return service.phase === "idle" && !service.refreshing }, done, function () {
            Assert.equal(service.totals.filesLeft, 0)
            Assert.equal(service.activeFiles.length, 0)
            Assert.equal(service.progress, -1)
            readLog(log, done, function (later) {
              Assert.equal(runsOf(later, "status").length, statusRuns + 1, "exactly one status refresh")
              done()
            })
          })
        })
      })
    })
  }

  // T58: a file leaving SYNCING NOW was recorded by the helper, so RECENT
  // is fetched once soon, not only after recentIntervalMs.
  function test_file_leaving_syncing_now_fetches_recent_soon(done) {
    var log = newLog()
    makeService({ helperCommand: fake(log, "syncing-8.json", "activity-6.json"), recentSoonMs: 200 })
    waitFor(loaded, done, function () {
      service.panelOpen = true
      service.activityVisible = true
      waitFor(function () { return service.activeFiles.length === 2 && service.recentFiles.length === 3 }, done, function () {
        readLog(log, done, function (atOpen) {
          Assert.equal(runsOf(atOpen, "recent").length, 1, "fetched once on open")
          service.helperCommand = fake(log, "syncing-8.json", "activity-2.json")
          waitFor(function () { return service.activeFiles.length === 1 }, done, function () {
            delay(600, done, function () {
              readLog(log, done, function (later) {
                Assert.equal(runsOf(later, "recent").length, 2, "one more recent run after the file left")
                done()
              })
            })
          })
        })
      })
    })
  }

  // T58: the status poll sees a tresor stop syncing while the tab is closed:
  // nothing runs then, but opening the tab fetches RECENT right away.
  function test_sync_end_in_status_marks_recent_old_while_closed(done) {
    var log = newLog()
    makeService({ helperCommand: fake(log, "syncing-8.json", "activity-0.json") })
    waitFor(loaded, done, function () {
      service.panelOpen = true
      service.activityVisible = true
      waitFor(function () { return service.recentFiles.length === 3 }, done, function () {
        service.activityVisible = false
        Assert.ok(service._recentLastEnd > 0)
        service.helperCommand = fake(log, "idle.json", "activity-0.json")
        service.refresh()
        waitFor(function () { return service.phase === "idle" && !service.refreshing }, done, function () {
          Assert.equal(service._recentLastEnd, 0, "marked old")
          readLog(log, done, function (closed) {
            Assert.equal(runsOf(closed, "recent").length, 1, "no recent run while closed")
            service.activityVisible = true
            delay(300, done, function () {
              readLog(log, done, function (open) {
                Assert.equal(runsOf(open, "recent").length, 2, "fetched on opening despite recentIntervalMs")
                done()
              })
            })
          })
        })
      })
    })
  }

  // T58: only a tresor that was syncing and stopped counts as a sync end
  // (seen here through the closed-tab path, which marks recent as old).
  function test_sync_end_detection() {
    makeService({})
    var snap = function (status, left) {
      return JSON.stringify({ schema: 3, snapshotValid: true, tresors: [
        { id: "Documents", transfer: { status: status, filesLeft: left, errors: 0 } },
        { id: "Photos", transfer: { status: "idle", filesLeft: 0, errors: 0 } }] })
    }
    service.applySnapshot(snap("syncing", 3), "")
    service._recentLastEnd = 5
    service.applySnapshot(snap("syncing", 2), "")
    Assert.equal(service._recentLastEnd, 5, "still syncing")
    service.applySnapshot(snap("idle", 0), "")
    Assert.equal(service._recentLastEnd, 0, "sync end noticed")
    service._recentLastEnd = 5
    service.applySnapshot(snap("idle", 0), "")
    Assert.equal(service._recentLastEnd, 5, "idle to idle is nothing")
  }

  // T58 review: a file is never in SYNCING NOW and RECENT at once.
  function test_recent_never_lists_an_active_file() {
    makeService({})
    var recentRow = function (key) {
      return { key: key, tresorId: "Documents", tresorName: "Documents", name: key + ".txt", folder: "",
               path: "/home/u/" + key + ".txt", modifiedTs: 1, sizeBytes: 1 }
    }
    var activity = function (keys) {
      return JSON.stringify({ schema: 3, ok: true, error: null, totals: { filesLeft: keys.length, errors: 0 },
        activeFiles: keys.map(function (k) {
          return { key: k, tresorId: "Documents", tresorName: "Documents", fileName: k + ".txt",
                   status: "uploading", progress: 0.5, localPath: "", canOpen: false }
        }) })
    }
    service.applyActivity(activity(["a"]), "")
    service.applyRecent(JSON.stringify({ schema: 3, ok: true, truncated: false, error: null,
      recentFiles: [recentRow("a"), recentRow("b")] }), "")
    Assert.deepEqual(service.recentFiles.map(function (r) { return r.key }), ["b"], "a is syncing")
    service.applyActivity(activity(["b"]), "")
    Assert.deepEqual(service.recentFiles.map(function (r) { return r.key }), ["a"], "follows SYNCING NOW")
    service.applyActivity(activity([]), "")
    Assert.deepEqual(service.recentFiles.map(function (r) { return r.key }), ["a", "b"])
  }

  function test_recent_rows_keep_synced_fields() {
    makeService({})
    service.applyRecent(JSON.stringify({ schema: 3, ok: true, truncated: false, error: null, recentFiles: [
      { key: "a", tresorId: "Documents", tresorName: "Documents", name: "a.txt", folder: "", path: "/home/u/a.txt",
        modifiedTs: 1, sizeBytes: 1, syncedTs: 1766150000, direction: "download" }] }), "")
    Assert.equal(service.recentFiles[0].syncedTs, 1766150000)
    var before = service.recentFiles
    service.applyRecent(JSON.stringify({ schema: 3, ok: true, truncated: false, error: null, recentFiles: [
      { key: "a", tresorId: "Documents", tresorName: "Documents", name: "a.txt", folder: "", path: "/home/u/a.txt",
        modifiedTs: 1, sizeBytes: 1, syncedTs: 1766150060, direction: "download" }] }), "")
    Assert.ok(service.recentFiles !== before, "a new sync time updates the row")
    Assert.equal(service.recentFiles[0].syncedTs, 1766150060)
  }

  function test_recent_on_open_and_throttled(done) {
    var log = newLog()
    makeService({ helperCommand: fake(log, "idle.json"), recentIntervalMs: 900 })
    waitFor(loaded, done, function () {
      service.panelOpen = true
      service.activityVisible = true
      waitFor(function () { return service.recentFiles.length === 3 }, done, function () {
        Assert.equal(service.recentFiles[0].name, "report-0.pdf")
        Assert.equal(service.recentTruncated, false)
        readLog(log, done, function (runs) {
          var recent = runsOf(runs, "recent")
          Assert.equal(recent.length, 1, "fetched once on open")
          Assert.deepEqual(recent[0], ["recent", "--limit", "25"])
          // Reopening the tab right away doesn't fetch again.
          service.activityVisible = false
          service.activityVisible = true
          delay(400, done, function () {
            readLog(log, done, function (soon) {
              Assert.equal(runsOf(soon, "recent").length, 1, "throttled")
              // After the interval, the next tick fetches again.
              delay(800, done, function () {
                readLog(log, done, function (later) {
                  Assert.equal(runsOf(later, "recent").length, 2, "refetched after the interval")
                  done()
                })
              })
            })
          })
        })
      })
    })
  }

  function test_recent_after_action_and_truncated(done) {
    var log = newLog()
    makeService({ helperCommand: fake(log, "idle.json"), settings: { recentFilesLimit: 40 } })
    waitFor(loaded, done, function () {
      service.panelOpen = true
      service.activityVisible = true
      waitFor(function () { return service.recentFiles.length === 3 }, done, function () {
        var rows = service.recentFiles
        service.helperCommand = fake(log, "idle.json", "activity-6.json", "recent-truncated.json")
        // An action runs and settles: recent is fetched again despite the throttle.
        Assert.equal(service.disableSync("Documents"), true)
        waitFor(function () { return service.recentTruncated }, done, function () {
          Assert.ok(service.recentFiles === rows, "same rows keep the list")
          readLog(log, done, function (runs) {
            var recent = runsOf(runs, "recent")
            Assert.equal(recent.length, 2)
            Assert.deepEqual(recent[1], ["recent", "--limit", "40"])
            done()
          })
        })
      })
    })
  }

  // Regression: an action queued behind a running status poll must hand over
  // to the action without `busy` dipping to false, or onBusyChanged starts an
  // extra forced recent run (the 1-in-3 flake of the test above).
  function test_recent_once_after_queued_action(done) {
    var log = newLog()
    makeService({ helperCommand: fake(log, "idle.json"), settings: { recentFilesLimit: 40 },
                  activityIntervalMs: 60000, settleFirstMs: 60000 })
    waitFor(loaded, done, function () {
      service.panelOpen = true
      service.activityVisible = true
      waitFor(function () { return service.recentFiles.length === 3 && !service.refreshing }, done, function () {
        service.helperCommand = fake(log, "idle.json", "activity-6.json", "recent-truncated.json",
                                     { status: 0.3 })
        service.refresh()
        Assert.ok(service.refreshing, "a status run is going")
        Assert.equal(service.disableSync("Documents"), true)
        Assert.equal(service.busy, true, "queued behind the status run")
        var dips = 0
        var watch = function () { if (!service.busy) dips++ }
        service.busyChanged.connect(watch)
        waitFor(function () { return service.recentTruncated && !service.busy }, done, function () {
          service.busyChanged.disconnect(watch)
          Assert.equal(dips, 1, "busy went false once, when the action ended")
          delay(200, done, function () {
            readLog(log, done, function (runs) {
              Assert.equal(runsOf(runs, "recent").length, 2, "one recent after the action")
              done()
            })
          })
        })
      })
    })
  }

  function test_error_debounce() {
    makeService({ helperCommand: fake(newLog(), "idle.json") })
    Assert.ok(service.applyActivity(JSON.stringify({ schema: 3, ok: true, totals: { filesLeft: 1, errors: 0 },
      activeFiles: [{ key: "k", fileName: "a.txt" }], error: null }), ""))
    var files = service.activeFiles
    Assert.equal(service.applyActivity("not json", "boom"), false)
    Assert.equal(service.applyActivity("", ""), false)
    Assert.equal(service.lastError, null, "two bad ticks: no error yet")
    Assert.ok(service.activeFiles === files, "previous list kept")
    Assert.equal(service.applyActivity(JSON.stringify({ schema: 2, ok: true, activeFiles: [] }), ""), false)
    Assert.ok(service.lastError !== null, "third bad tick sets lastError")
    Assert.equal(service.lastError.messageKey, "error.plugin.parseFailed")
    Assert.ok(service.activeFiles === files, "still kept")
    Assert.equal(service.totals.filesLeft, 1)
    // A good tick clears it.
    Assert.ok(service.applyActivity(JSON.stringify({ schema: 3, ok: true, totals: { filesLeft: 0, errors: 0 },
      activeFiles: [], error: null }), ""))
    Assert.equal(service.lastError, null)
    Assert.equal(service.activeFiles.length, 0)

    // A good result in between resets the count.
    service.applyActivity("x", "")
    service.applyActivity("x", "")
    service.applyActivity(JSON.stringify({ schema: 3, ok: true, totals: {}, activeFiles: [] }), "")
    service.applyActivity("x", "")
    service.applyActivity("x", "")
    Assert.equal(service.lastError, null, "not three in a row")

    // The helper's own error is used once it persists.
    var failed = JSON.stringify({ schema: 3, ok: false, totals: { filesLeft: 0, errors: 0 }, activeFiles: [],
      error: { code: "plugin.timeout", messageKey: "error.plugin.timeout", message: "Tresorit didn't answer in time", detail: "" } })
    service.applyActivity(failed, "")
    Assert.equal(service.lastError.messageKey, "error.plugin.timeout")
  }

  function test_activity_success_keeps_other_errors() {
    makeService({ helperCommand: fake(newLog(), "idle.json") })
    service.setStatusError(service.parseFailedError("status broke"))
    Assert.ok(service.applyActivity(JSON.stringify({ schema: 3, ok: true, totals: {}, activeFiles: [] }), ""))
    Assert.ok(service.lastError !== null, "a status error isn't cleared by activity")
    Assert.ok(service.applyRecent(JSON.stringify({ schema: 3, ok: true, recentFiles: [], truncated: false }), ""))
    Assert.ok(service.lastError !== null, "nor by recent")
  }

  function test_recent_error_debounce() {
    makeService({ helperCommand: fake(newLog(), "idle.json") })
    Assert.ok(service.applyRecent(JSON.stringify({ schema: 3, ok: true, truncated: true,
      recentFiles: [{ key: "k", name: "a.pdf", modifiedTs: 1 }], error: null }), ""))
    Assert.equal(service.recentTruncated, true)
    var rows = service.recentFiles
    service.applyRecent("x", "")
    service.applyRecent(JSON.stringify({ schema: 3, ok: true }), "")
    Assert.equal(service.lastError, null)
    Assert.ok(service.recentFiles === rows, "previous list kept")
    Assert.equal(service.recentTruncated, true, "flag kept with the list")
    service.applyRecent("x", "")
    Assert.equal(service.lastError.messageKey, "error.plugin.parseFailed")
    Assert.ok(service.applyRecent(JSON.stringify({ schema: 3, ok: true, recentFiles: [] }), ""))
    Assert.equal(service.lastError, null)
    Assert.equal(service.recentTruncated, false, "missing flag means not truncated")
  }

  function test_bad_activity_output_surfaces_after_three_ticks(done) {
    var log = newLog()
    makeService({ helperCommand: fake(log, "idle.json", "activity-6.json") })
    waitFor(loaded, done, function () {
      service.panelOpen = true
      service.activityVisible = true
      waitFor(function () { return service.activeFiles.length === 2 }, done, function () {
        var files = service.activeFiles
        service.helperCommand = fake(log, "idle.json", "garbage.txt")
        waitFor(function () { return service.lastError !== null }, done, function () {
          Assert.equal(service.lastError.messageKey, "error.plugin.parseFailed")
          Assert.ok(service.activeFiles === files, "list kept")
          readLog(log, done, function (runs) {
            var bad = runsOf(runs, "activity").length
            Assert.ok(bad >= 4, "at least one good and three bad runs, got " + bad)
            service.helperCommand = fake(log, "idle.json", "activity-6.json")
            waitFor(function () { return service.lastError === null }, done)
          })
        })
      })
    })
  }

  // Records every list assignment that shows a row of `tresorName`.
  function watchRows(tresorName) {
    var seen = { count: 0, armed: true }
    var check = function (list, field) {
      if (!seen.armed) return
      for (var i = 0; i < list.length; i++)
        if (list[i].tresorName === tresorName) seen.count++
    }
    service.recentFilesChanged.connect(function () { check(service.recentFiles) })
    service.activeFilesChanged.connect(function () { check(service.activeFiles) })
    return seen
  }

  function test_account_change_never_shows_old_rows(done) {
    var log = newLog()
    // The sign-out below comes from a snapshot, not from signOut(), so the
    // Service sends a "signed out" notification: record it, never launch it.
    var launches = []
    makeService({ helperCommand: fake(log, "idle.json", "activity-6.json", "recent-truncated.json"),
                  launcher: function (argv) { launches.push(argv) } })
    waitFor(loaded, done, function () {
      service.panelOpen = true
      service.activityVisible = true
      waitFor(function () { return service.recentFiles.length === 3 && service.activeFiles.length === 2 }, done, function () {
        Assert.equal(service.recentTruncated, true)
        var seen = watchRows("Documents")
        // Sign out.
        service.helperCommand = fake(log, "signed-out.json", "activity-6.json", "recent.json")
        service.refresh()
        waitFor(function () { return !service.authenticated && !service.refreshing }, done, function () {
          Assert.equal(service.activityActive, false)
          Assert.deepEqual(service.recentFiles, [], "recent cleared on sign-out")
          Assert.deepEqual(service.activeFiles, [], "active cleared on sign-out")
          Assert.equal(service.recentTruncated, false)
          // Sign in as another account.
          service.helperCommand = fake(log, "idle-other.json", "activity-other.json", "recent-other.json")
          service.refresh()
          waitFor(function () { return service.recentFiles.length === 3 && service.activeFiles.length === 1 }, done, function () {
            Assert.equal(service.account, "other@example.com")
            Assert.equal(service.recentFiles[0].tresorName, "Archive")
            Assert.equal(service.activeFiles[0].tresorName, "Archive")
            Assert.equal(seen.count, 0, "no row of the old account showed after sign-out")
            Assert.equal(launches.length, 1, "only the signed-out notification")
            Assert.equal(launches[0][0], "omarchy-notification-send")
            done()
          })
        })
      })
    })
  }

  function test_account_switch_drops_reply_in_flight(done) {
    var log = newLog()
    makeService({ helperCommand: fake(log, "idle.json", "activity-6.json", "recent.json",
                                      { recent: 0.8, activity: 0.8 }) })
    waitFor(loaded, done, function () {
      service.panelOpen = true
      service.activityVisible = true
      // Both runs for the old account are now in flight for 0.8 s.
      delay(250, done, function () {
        readLog(log, done, function (runs) {
          Assert.equal(runsOf(runs, "recent").length, 1, "old account's recent started")
          var seen = watchRows("Documents")
          // The account changes in one snapshot, without a sign-out between.
          service.helperCommand = fake(log, "idle-other.json", "activity-other.json", "recent-other.json")
          service.refresh()
          waitFor(function () { return service.recentFiles.length === 3 && service.activeFiles.length === 1 }, done, function () {
            Assert.equal(service.recentFiles[0].tresorName, "Archive")
            delay(600, done, function () {
              Assert.equal(seen.count, 0, "the old account's late replies were dropped")
              Assert.equal(service.recentFiles[0].tresorName, "Archive")
              done()
            })
          })
        })
      })
    })
  }

  function test_activity_error_from_helper_cleared_when_tab_closes(done) {
    var log = newLog()
    makeService({ helperCommand: fake(log, "idle.json", "activity-failed.json") })
    waitFor(loaded, done, function () {
      service.panelOpen = true
      service.activityVisible = true
      waitFor(function () { return service.lastError !== null }, done, function () {
        Assert.equal(service.lastError.messageKey, "error.plugin.timeout", "the helper's error is used")
        Assert.equal(service.lastError.message, "Tresorit didn't answer in time")
        service.activityVisible = false
        Assert.equal(service.lastError, null, "the banner goes with the tab")
        // Reopened: the count starts over, so no error right away.
        service.activityVisible = true
        delay(150, done, function () {
          Assert.equal(service.lastError, null, "fewer than three new bad ticks")
          waitFor(function () { return service.lastError !== null }, done)
        })
      })
    })
  }

  function test_closing_tab_keeps_status_error() {
    makeService({ helperCommand: fake(newLog(), "idle.json") })
    service.setStatusError(service.parseFailedError("status broke"))
    service.panelOpen = true
    service.activityVisible = true
    service.activityVisible = false
    Assert.ok(service.lastError !== null, "a status error isn't cleared by closing the tab")
  }

  function test_reply_after_tab_closed_dropped(done) {
    var log = newLog()
    makeService({ helperCommand: fake(log, "idle.json", "activity-6.json", "recent.json",
                                      { recent: 0.6, activity: 0.6 }) })
    waitFor(loaded, done, function () {
      service.panelOpen = true
      service.activityVisible = true
      delay(250, done, function () {
        readLog(log, done, function (runs) {
          Assert.equal(runsOf(runs, "activity").length, 1, "activity in flight")
          Assert.equal(runsOf(runs, "recent").length, 1, "recent in flight")
          service.activityVisible = false
          delay(900, done, function () {
            Assert.equal(service.activeFiles.length, 0, "late activity reply dropped")
            Assert.equal(service.totals.filesLeft, 0, "totals untouched")
            Assert.equal(service.recentFiles.length, 0, "late recent reply dropped")
            // Reopening fetches recent again (the dropped run doesn't count).
            service.activityVisible = true
            waitFor(function () { return service.recentFiles.length === 3 }, done)
          })
        })
      })
    })
  }

  function test_slow_recent_never_back_to_back(done) {
    var log = newLog()
    makeService({ helperCommand: fake(log, "idle.json", "activity-6.json", "recent.json", { recent: 0.5 }),
                  recentIntervalMs: 400 })
    waitFor(loaded, done, function () {
      service.panelOpen = true
      service.activityVisible = true
      // Runs take 0.5 s and must be 0.4 s apart (end to start): at most
      // 0, ~0.9, ~1.8 s in 2.2 s. Back to back would be five.
      delay(2200, done, function () {
        readLog(log, done, function (runs) {
          var n = runsOf(runs, "recent").length
          Assert.ok(n >= 2 && n <= 3, "spaced recent runs, got " + n)
          done()
        })
      })
    })
  }

  function test_pending_recent_cleared_when_hidden(done) {
    var log = newLog()
    makeService({ helperCommand: fake(log, "idle.json", "activity-6.json", "recent.json", { recent: 1.2 }) })
    waitFor(loaded, done, function () {
      service.panelOpen = true
      service.activityVisible = true
      delay(150, done, function () {
        // An action settles while recent is running: a rerun is queued...
        Assert.equal(service.disableSync("Documents"), true)
        waitFor(function () { return !service.busy }, done, function () {
          Assert.equal(service._recentPending, true)
          // ...and dropped when the tab is hidden.
          service.activityVisible = false
          Assert.equal(service._recentPending, false)
          delay(1400, done, function () {
            readLog(log, done, function (runs) {
              Assert.equal(runsOf(runs, "recent").length, 1, "no rerun after hiding")
              done()
            })
          })
        })
      })
    })
  }

  function test_lists_capped() {
    makeService({ helperCommand: fake(newLog(), "idle.json") })
    var many = function (n, field) {
      var rows = []
      for (var i = 0; i < n; i++) {
        var row = { key: "k" + i }
        row[field] = "f" + i
        rows.push(row)
      }
      return rows
    }
    Assert.ok(service.applyRecent(JSON.stringify({ schema: 3, ok: true, recentFiles: many(60, "name") }), ""))
    Assert.equal(service.recentFiles.length, 25, "recentFilesLimit")
    service.settings = { recentFilesLimit: 10 }
    Assert.ok(service.applyRecent(JSON.stringify({ schema: 3, ok: true, recentFiles: many(60, "name") }), ""))
    Assert.equal(service.recentFiles.length, 10)
    Assert.equal(service.recentFiles[0].name, "f0", "newest first kept")
    Assert.ok(service.applyActivity(JSON.stringify({ schema: 3, ok: true, totals: {},
      activeFiles: many(500, "fileName") }), ""))
    Assert.equal(service.activeFiles.length, 200, "activeFilesCap")
    service.activeFilesCap = 5
    Assert.ok(service.applyActivity(JSON.stringify({ schema: 3, ok: true, totals: {},
      activeFiles: many(500, "fileName") }), ""))
    Assert.equal(service.activeFiles.length, 5)
  }

  function test_errors_seen_by_activity_refresh_status(done) {
    var log = newLog()
    makeService({ helperCommand: fake(log, "idle.json", "activity-errors.json") })
    waitFor(loaded, done, function () {
      readLog(log, done, function (before) {
        var statusRuns = runsOf(before, "status").length
        service.panelOpen = true   // refreshes once by itself
        service.activityVisible = true
        waitFor(function () { return service.totals.errors === 1 }, done, function () {
          Assert.equal(service.totals.filesLeft, 0)
          delay(600, done, function () {
            readLog(log, done, function (after) {
              // Panel open + one refresh because errors crossed zero; the
              // fixture's status stays idle, so no further refreshes.
              Assert.equal(runsOf(after, "status").length, statusRuns + 2)
              done()
            })
          })
        })
      })
    })
  }

  // Activity ticks are slowed to 5 s here, so only the reset or the
  // activation itself can bring the new rows in time.
  function test_sign_in_with_tab_open_fetches_recent_promptly(done) {
    var log = newLog()
    makeService({ helperCommand: fake(log, "signed-out.json", "activity-other.json", "recent-other.json",
                                      { recent: 0.3 }),
                  activityIntervalMs: 5000 })
    waitFor(loaded, done, function () {
      service.panelOpen = true
      service.activityVisible = true
      Assert.equal(service.activityActive, false, "signed out")
      var started = Date.now()
      service.helperCommand = fake(log, "idle-other.json", "activity-other.json", "recent-other.json",
                                   { recent: 0.3 })
      service.refresh()
      waitFor(function () { return service.recentFiles.length === 3 }, done, function () {
        Assert.ok(Date.now() - started < 2000, "rows in " + (Date.now() - started) + " ms")
        Assert.equal(service.recentFiles[0].tresorName, "Archive")
        readLog(log, done, function (runs) {
          Assert.equal(runsOf(runs, "recent").length, 1, "the first recent run is already the new account's")
          done()
        })
      })
    })
  }

  function test_account_switch_reruns_after_dropped_run(done) {
    var log = newLog()
    makeService({ helperCommand: fake(log, "idle.json", "activity-6.json", "recent.json", { recent: 0.8 }),
                  activityIntervalMs: 5000 })
    waitFor(loaded, done, function () {
      service.panelOpen = true
      service.activityVisible = true
      delay(250, done, function () {
        var seen = watchRows("Documents")
        var started = Date.now()
        service.helperCommand = fake(log, "idle-other.json", "activity-other.json", "recent-other.json")
        service.refresh()
        waitFor(function () { return service.recentFiles.length === 3 }, done, function () {
          // The dropped run ends at ~0.8 s; the queued rerun follows at once.
          Assert.ok(Date.now() - started < 2500, "rows in " + (Date.now() - started) + " ms, not at the next tick")
          Assert.equal(service.recentFiles[0].tresorName, "Archive")
          Assert.equal(seen.count, 0, "the old account's reply was dropped")
          readLog(log, done, function (runs) {
            Assert.equal(runsOf(runs, "recent").length, 2, "dropped run plus one rerun")
            done()
          })
        })
      })
    })
  }

  function test_activity_success_keeps_action_error() {
    makeService({ helperCommand: fake(newLog(), "idle.json") })
    service.applyActivity("x", "")
    service.applyActivity("x", "")
    service.applyActivity("x", "")
    Assert.equal(service.lastError.messageKey, "error.plugin.parseFailed", "debounce error set")
    // An action (T31) fails afterwards and sets its own error directly.
    var actionError = service.makeError("error.plugin.unknown", "Something went wrong", "action")
    service.lastError = actionError
    Assert.ok(service.applyActivity(JSON.stringify({ schema: 3, ok: true, totals: {}, activeFiles: [] }), ""))
    Assert.ok(service.lastError === actionError, "the action's error stays")
    // Closing the tab doesn't clear it either.
    service.panelOpen = true
    service.activityVisible = true
    service.activityVisible = false
    Assert.ok(service.lastError === actionError, "still there after closing the tab")
    // A later debounce error is still the debounce's to clear.
    service.applyActivity("x", "")
    service.applyActivity("x", "")
    service.applyActivity("x", "")
    Assert.equal(service.lastError.messageKey, "error.plugin.parseFailed")
    Assert.ok(service.applyActivity(JSON.stringify({ schema: 3, ok: true, totals: {}, activeFiles: [] }), ""))
    Assert.equal(service.lastError, null)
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
