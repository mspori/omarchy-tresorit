import QtQuick
import Quickshell
import Quickshell.Io
import "../.."
import "Assert.js" as Assert

// Service.qml against a fake helper (tests/qml/fake-helper.py) that prints a
// fixture from tests/qml/fixtures/service/ and logs the arguments it got.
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

  // Helper command for the fake: fixture, optional delay, a fresh log file.
  function fake(name, delaySec, log) {
    var cmd = ["python3", "-I", repo + "/tests/qml/fake-helper.py", "--fixture", fixture(name), "--log", log]
    if (delaySec) cmd.push("--delay", String(delaySec))
    return cmd
  }

  function newLog() {
    logCounter++
    return tmp + "/helper-" + logCounter + ".log"
  }

  // Creates a Service; extra properties override the defaults. The ramp is
  // slowed down unless a test sets it, so it never adds runs by surprise.
  function makeService(props) {
    var p = { startupRampIntervalMs: 60000 }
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

  function loaded() {
    return service && service.hasSnapshot && !service.refreshing
  }

  function test_snapshot_applied(done) {
    makeService({ helperCommand: fake("idle.json", 0, newLog()) })
    waitFor(loaded, done, function () {
      Assert.equal(service.phase, "idle")
      Assert.equal(service.installed, true)
      Assert.equal(service.running, true)
      Assert.equal(service.authenticated, true)
      Assert.equal(service.account, "user@example.com")
      Assert.equal(service.syncRoot, "/home/u/Tresorit")
      Assert.equal(service.appPath, "/home/u/.local/share/tresorit/tresorit")
      Assert.equal(service.tresors.length, 2)
      Assert.equal(service.tresors[0].name, "Documents")
      Assert.deepEqual(service.totals, { filesLeft: 0, errors: 0, syncedCount: 1, tresorCount: 2 })
      Assert.deepEqual(service.drive, { mounted: false, path: "", pending: false })
      Assert.equal(service.progress, -1)
      Assert.equal(service.lastError, null)
      done()
    })
  }

  function test_unchanged_rows_keep_identity(done) {
    var log = newLog()
    makeService({ helperCommand: fake("idle.json", 0, log) })
    waitFor(loaded, done, function () {
      var changes = 0
      var count = function () { changes++ }
      service.tresorsChanged.connect(count)
      service.totalsChanged.connect(count)
      service.driveChanged.connect(count)
      service.activeFilesChanged.connect(count)
      service.refresh()
      waitFor(function () { return !service.refreshing }, done, function () {
        readLog(log, done, function (runs) {
          Assert.equal(runs.length, 2, "second run happened")
          Assert.equal(changes, 0, "no list or object reassigned for the same snapshot")
          // A changed snapshot does reassign.
          service.helperCommand = fake("syncing-8.json", 0, log)
          service.refresh()
          waitFor(function () { return service.phase === "syncing" && !service.refreshing }, done, function () {
            Assert.ok(changes >= 2, "tresors and totals reassigned")
            done()
          })
        })
      })
    })
  }

  function test_invalid_json_keeps_state(done) {
    var log = newLog()
    makeService({ helperCommand: fake("idle.json", 0, log) })
    waitFor(loaded, done, function () {
      var before = service.tresors
      service.helperCommand = fake("garbage.txt", 0, log)
      service.refresh()
      waitFor(function () { return service.lastError !== null && !service.refreshing }, done, function () {
        Assert.equal(service.lastError.messageKey, "error.plugin.parseFailed")
        Assert.ok(service.lastError.message.length > 0, "English fallback")
        Assert.ok(service.lastError.detail.indexOf("not json") !== -1, "detail has the output")
        Assert.equal(service.phase, "idle")
        Assert.ok(service.tresors === before, "tresors kept")
        // A good snapshot clears an error that came from polling.
        service.helperCommand = fake("idle.json", 0, log)
        service.refresh()
        waitFor(function () { return service.lastError === null && !service.refreshing }, done)
      })
    })
  }

  function test_snapshot_invalid_keeps_state(done) {
    var log = newLog()
    makeService({ helperCommand: fake("idle.json", 0, log) })
    waitFor(loaded, done, function () {
      service.helperCommand = fake("invalid-snapshot.json", 0, log)
      service.refresh()
      waitFor(function () { return service.lastError !== null && !service.refreshing }, done, function () {
        Assert.equal(service.lastError.messageKey, "error.plugin.timeout")
        Assert.equal(service.lastError.message, "Tresorit didn't answer in time")
        Assert.equal(service.phase, "idle")
        Assert.equal(service.running, true)
        Assert.equal(service.tresors.length, 2)
        done()
      })
    })
  }

  function test_schema_mismatch(done) {
    makeService({ helperCommand: fake("schema-2.json", 0, newLog()) })
    waitFor(function () { return service.lastError !== null && !service.refreshing }, done, function () {
      Assert.equal(service.lastError.messageKey, "error.plugin.parseFailed")
      Assert.equal(service.hasSnapshot, false)
      Assert.equal(service.phase, "", "schema 2 snapshot not applied")
      done()
    })
  }

  function test_coalesced_refresh(done) {
    var log = newLog()
    makeService({ helperCommand: fake("idle.json", 0.6, log) })
    waitFor(function () { return service.refreshing }, done, function () {
      service.refresh()
      service.refresh()
      service.refresh()
      waitFor(function () { return service.hasSnapshot && !service.refreshing }, done, function () {
        // Give a stray extra run time to show up.
        delay(1000, done, function () {
          readLog(log, done, function (runs) {
            Assert.equal(runs.length, 2, "first run plus exactly one rerun")
            Assert.equal(service.refreshing, false)
            done()
          })
        })
      })
    })
  }

  function test_panel_open_refreshes(done) {
    var log = newLog()
    makeService({ helperCommand: fake("idle.json", 0, log) })
    waitFor(loaded, done, function () {
      service.panelOpen = true
      waitFor(function () { return !service.refreshing }, done, function () {
        readLog(log, done, function (runs) {
          Assert.equal(runs.length, 2, "opening the panel refreshed")
          done()
        })
      })
    })
  }

  function test_startup_ramp_stops_when_running(done) {
    var log = newLog()
    makeService({ helperCommand: fake("stopped.json", 0, log), startupRampIntervalMs: 250 })
    Assert.ok(service.startupRampActive, "ramp starts")
    // While stopped, the ramp keeps polling.
    delay(900, done, function () {
      readLog(log, done, function (runs) {
        Assert.ok(runs.length >= 3, "ramp polled while stopped, got " + runs.length)
        Assert.ok(service.startupRampActive, "still ramping")
        service.helperCommand = fake("idle.json", 0, log)
        waitFor(function () { return service.running && !service.startupRampActive }, done, function () {
          readLog(log, done, function (atStop) {
            delay(800, done, function () {
              readLog(log, done, function (later) {
                Assert.equal(later.length, atStop.length, "no ramp polls after running")
                done()
              })
            })
          })
        })
      })
    })
  }

  // T56: the real CLI prints `-` for the account while paused; the footer
  // keeps the account last seen.
  function test_paused_keeps_the_known_account(done) {
    var log = newLog()
    makeService({ helperCommand: fake("idle.json", 0, log) })
    waitFor(loaded, done, function () {
      Assert.equal(service.account, "user@example.com")
      service.helperCommand = fake("stopped-real.json", 0, log)
      service.refresh()
      waitFor(function () { return loaded() && service.phase === "stopped" }, done, function () {
        Assert.equal(service.account, "user@example.com", "account kept while paused")
        Assert.notEqual(service.accountKey, "", "account key kept while paused")
        Assert.equal(service.running, false)
        Assert.ok(service.daemonProcess === false, "daemonProcess false")
        done()
      })
    })
  }

  function test_paused_from_the_start_knows_no_account(done) {
    makeService({ helperCommand: fake("stopped-real.json", 0, newLog()) })
    waitFor(loaded, done, function () {
      Assert.equal(service.phase, "stopped")
      Assert.equal(service.account, "")
      done()
    })
  }

  function test_daemon_process_from_a_kept_back_snapshot(done) {
    makeService({ helperCommand: fake("unavailable-no-daemon.json", 0, newLog()) })
    waitFor(function () { return !service.refreshing && service.lastError !== null }, done, function () {
      Assert.equal(service.hasSnapshot, false, "snapshot kept back")
      Assert.ok(service.daemonProcess === false, "but the process fact is taken")
      done()
    })
  }

  function test_loading_poll_until_the_list_is_complete(done) {
    var log = newLog()
    makeService({ helperCommand: fake("idle-loading.json", 0, log), loadingPollIntervalMs: 150 })
    waitFor(function () { return loaded() && service.tresorsLoading }, done, function () {
      Assert.ok(service.loadingPollActive, "loading poll runs")
      Assert.equal(service.tresors.length, 1)
      delay(700, done, function () {
        readLog(log, done, function (runs) {
          Assert.ok(runs.length >= 3, "polled while loading, got " + runs.length)
          service.helperCommand = fake("idle.json", 0, log)
          waitFor(function () { return !service.tresorsLoading && !service.loadingPollActive }, done, function () {
            Assert.equal(service.tresors.length, 2, "the full list replaced the short one")
            done()
          })
        })
      })
    })
  }

  function test_loading_poll_gives_up(done) {
    makeService({ helperCommand: fake("idle-loading.json", 0, newLog()),
                  loadingPollIntervalMs: 50, loadingPollTicks: 3 })
    waitFor(function () { return loaded() && service.tresorsLoading }, done, function () {
      waitFor(function () { return !service.loadingPollActive }, done, function () {
        Assert.ok(service.tresorsLoading, "still loading, but no more fast polls")
        done()
      })
    })
  }

  function test_startup_ramp_gives_up(done) {
    makeService({ helperCommand: fake("stopped.json", 0, newLog()),
                  startupRampIntervalMs: 50, startupRampTicks: 4 })
    waitFor(function () { return !service.startupRampActive }, done, function () {
      Assert.equal(service.running, false)
      done()
    })
  }

  function test_settings_clamped() {
    makeService({ helperCommand: fake("idle.json", 0, newLog()) })
    Assert.equal(service.refreshIntervalSec, 30, "default interval")
    Assert.equal(service.recentFilesLimit, 25, "default limit")
    Assert.equal(service.notifications, true, "default notifications")
    Assert.equal(service.syncRootSetting, "", "default sync root")
    service.settings = { refreshIntervalSec: 1, recentFilesLimit: 5, notifications: false }
    Assert.equal(service.refreshIntervalSec, 10)
    Assert.equal(service.recentFilesLimit, 10)
    Assert.equal(service.notifications, false)
    service.settings = { refreshIntervalSec: 99999, recentFilesLimit: "500", notifications: "false" }
    Assert.equal(service.refreshIntervalSec, 3600)
    Assert.equal(service.recentFilesLimit, 100)
    Assert.equal(service.notifications, false)
    service.settings = { refreshIntervalSec: "abc", recentFilesLimit: null, notifications: "maybe",
                         syncRoot: "  /home/u/Sync  ", fileHistoryLimit: 7 }
    Assert.equal(service.refreshIntervalSec, 30)
    Assert.equal(service.recentFilesLimit, 25)
    Assert.equal(service.notifications, true)
    Assert.equal(service.syncRootSetting, "/home/u/Sync")
    service.settings = null
    Assert.equal(service.refreshIntervalSec, 30)
  }

  function test_sync_root_passed(done) {
    var log = newLog()
    makeService({ helperCommand: fake("idle.json", 0, log), settings: { syncRoot: "/home/u/Sync" } })
    waitFor(loaded, done, function () {
      service.settings = {}
      service.refresh()
      waitFor(function () { return !service.refreshing }, done, function () {
        readLog(log, done, function (runs) {
          Assert.deepEqual(runs[0], ["--sync-root", "/home/u/Sync", "status"])
          Assert.deepEqual(runs[1], ["status"], "no --sync-root when the setting is empty")
          done()
        })
      })
    })
  }

  function test_progress_tracks_run(done) {
    var log = newLog()
    makeService({ helperCommand: fake("syncing-8.json", 0, log) })
    waitFor(loaded, done, function () {
      Assert.equal(service.phase, "syncing")
      Assert.equal(service.progress, 0, "start of the run")
      service.helperCommand = fake("syncing-2.json", 0, log)
      service.refresh()
      waitFor(function () { return service.totals.filesLeft === 2 && !service.refreshing }, done, function () {
        Assert.equal(service.progress, 0.75, "6 of 8 done")
        service.helperCommand = fake("idle.json", 0, log)
        service.refresh()
        waitFor(function () { return service.phase === "idle" && !service.refreshing }, done, function () {
          Assert.equal(service.progress, -1)
          done()
        })
      })
    })
  }

  function test_helper_that_cannot_start(done) {
    makeService({ helperCommand: [tmp + "/no-such-helper"] })
    waitFor(function () { return service.lastError !== null }, done, function () {
      Assert.equal(service.lastError.messageKey, "error.plugin.parseFailed")
      Assert.equal(service.refreshing, false, "not stuck refreshing")
      Assert.equal(service.hasSnapshot, false)
      // A later refresh works once the helper is there.
      service.helperCommand = fake("idle.json", 0, newLog())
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
