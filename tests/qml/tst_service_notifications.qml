import QtQuick
import Quickshell
import Quickshell.Io
import "../.."
import "Assert.js" as Assert

// Service.qml desktop notifications (T35) with an intercepted launcher: the
// argv produced for each rule, and when nothing is sent.
TestCase {
  id: root

  timeout: 15000

  readonly property string repo: String(Quickshell.env("QMLTEST_REPO"))
  readonly property var openExec: ["--exec", "omarchy-shell", "mspori.tresorit", "open"]
  property var service: null
  property var launches: []

  function fixture(name) {
    return repo + "/tests/qml/fixtures/service/" + name
  }

  function fake(name) {
    return ["python3", "-I", repo + "/tests/qml/fake-helper.py", "--fixture", fixture(name)]
  }

  // Status answers idle.json, logout answers envelope-done.json; `delays`
  // maps a helper command to seconds.
  function fakeLogout(delays, envelope) {
    var cmd = ["python3", "-I", repo + "/tests/qml/fake-helper.py", "--fixture", fixture("idle.json"),
               "--map", "logout=" + fixture(envelope || "envelope-done.json")]
    for (var d in delays) cmd.push("--delay-for", d + "=" + String(delays[d]))
    return cmd
  }

  function makeService(props) {
    launches = []
    var p = {
      startupRampIntervalMs: 60000,
      settings: { refreshIntervalSec: 3600 },
      helperCommand: fake("idle.json"),
      launcher: function (argv) { root.launches.push(argv) }
    }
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

  function loaded() {
    return service && service.hasSnapshot && !service.refreshing
  }

  function snap(fields) {
    var s = { schema: 3, ok: true, snapshotValid: true, installed: true, running: true,
              authenticated: true, phase: "idle", account: "user@example.com", accountKey: "0000000000000000000000000000000000000000000000000000000000000000",
              restrictionState: "", appPath: "", syncRoot: "/home/u/Tresorit",
              drive: { mounted: false, path: "" },
              tresors: [{ id: "Documents", name: "Documents", synced: true,
                          transfer: { status: "idle", filesLeft: 0, errors: 0 } }],
              totals: { filesLeft: 0, errors: 0, syncedCount: 0, tresorCount: 0 },
              activeFiles: [], error: null }
    for (var k in fields) s[k] = fields[k]
    return JSON.stringify(s)
  }

  function errors(n) {
    return snap({ phase: "error", totals: { filesLeft: 0, errors: n, syncedCount: 1, tresorCount: 1 } })
  }

  // The guard: a test-made Service (TestService.qml) without a launcher of
  // its own never starts a real command; launching throws instead, and the
  // runner fails the file on that uncaught error.
  function test_test_service_never_launches_for_real() {
    var bare = serviceComponent.createObject(root, { startupRampIntervalMs: 60000,
                                                     helperCommand: fake("idle.json") })
    Assert.ok(bare, "Service created: " + serviceComponent.errorString())
    try {
      Assert.throws(function () { bare._launch(["omarchy-notification-send", "x"]) },
                    'unexpected launch in a test (pass a launcher): ["omarchy-notification-send","x"]')
    } finally {
      bare.destroy()
    }
  }

  function test_first_snapshot_is_silent(done) {
    makeService({ helperCommand: fake("signed-out.json") })
    waitFor(loaded, done, function () {
      Assert.deepEqual(launches, [], "nothing for the state at start")
      done()
    })
  }

  function test_sync_errors(done) {
    makeService()
    waitFor(loaded, done, function () {
      service.applySnapshot(errors(3), "")
      service.applySnapshot(errors(4), "")
      Assert.deepEqual(launches, [
        ["omarchy-notification-send", "-g", "\u{F0026}", "Tresorit can't sync 3 files",
         "Open the Tresorit panel to see what went wrong."].concat(openExec)
      ], "one notification while errors stay")
      service.applySnapshot(snap(), "")
      service.applySnapshot(errors(1), "")
      Assert.equal(launches.length, 2, "again after the errors cleared")
      Assert.equal(launches[1][3], "Tresorit can't sync 1 file")
      done()
    })
  }

  // The daemon renders the body as markup and decodes entities first: tags,
  // & and "://" arrive as lookalikes / with a word joiner, and "$`" is
  // inserted literally, not expanded.
  function test_restriction_is_critical_escaped_and_one_argument(done) {
    makeService()
    waitFor(loaded, done, function () {
      service.applySnapshot(snap({ phase: "restricted",
                                   restrictionState: "-u low\n<b>x</b> &amp; $` <a href=\"https://e.x\">y</a>" }), "")
      Assert.deepEqual(launches, [
        ["omarchy-notification-send", "-g", "\u{F0026}", "-u", "critical",
         "Your Tresorit account is restricted",
         "Tresorit says: -u low \u2039b\u203Ax\u2039/b\u203A \uFF06amp; $` "
         + "\u2039a href=\"https:\u2060//e.x\"\u203Ay\u2039/a\u203A"]
          .concat(openExec)
      ])
      done()
    })
  }

  // Errors still there after a pause, while the snapshot can't see them
  // (transfers failed, no rows yet, an unmatched synced tresor), don't
  // notify again.
  function test_hidden_errors_do_not_renotify(done) {
    makeService()
    waitFor(loaded, done, function () {
      service.applySnapshot(errors(2), "")
      service.applySnapshot(snap({ phase: "stopped", running: false, authenticated: true }), "")
      service.applySnapshot(snap({ ok: false }), "")
      service.applySnapshot(snap({ tresors: [] }), "")
      service.applySnapshot(snap({ tresors: [{ id: "Documents", synced: true,
                                               transfer: { status: "unknown", filesLeft: 0, errors: 0 } }] }), "")
      service.applySnapshot(errors(2), "")
      Assert.equal(launches.length, 1, "one notification for errors that never cleared")
      done()
    })
  }

  // A logout that finishes after the request's window (e.g. after a slow
  // confirmation) still counts as the user's own: the window restarts when
  // the run ends.
  function test_slow_sign_out_by_user_is_silent(done) {
    makeService({ helperCommand: fakeLogout({ logout: 0.8 }), userSignOutWindowMs: 400 })
    waitFor(loaded, done, function () {
      Assert.equal(service.signOut(), true, "signOut queued")
      waitFor(function () { return !service.busy }, done, function () {
        service.applySnapshot(snap({ phase: "signedOut", authenticated: false, account: "", accountKey: "" }), "")
        Assert.deepEqual(launches, [], "no notification for the user's own sign-out")
        done()
      })
    })
  }

  // A cancelled sign-out confirmation didn't sign anyone out: a sign-out
  // right after it is unexpected again and notifies.
  function test_cancelled_sign_out_notifies_again(done) {
    makeService({ helperCommand: fakeLogout({}, "envelope-confirm.json") })
    waitFor(loaded, done, function () {
      Assert.equal(service.signOut(), true, "signOut queued")
      waitFor(function () { return service.pendingConfirmation !== null && !service.busy }, done, function () {
        Assert.ok(service._userSignOutAt > 0, "marked while asking")
        service.cancelPending()
        Assert.equal(service._userSignOutAt, 0, "cleared on cancel")
        service.applySnapshot(snap({ phase: "signedOut", authenticated: false, account: "", accountKey: "" }), "")
        Assert.equal(launches.length, 1, "signed-out notification")
        Assert.equal(launches[0][3], "You were signed out of Tresorit")
        done()
      })
    })
  }

  // The previous account's "already notified" doesn't hide another
  // account's errors: they notify at the switch.
  function test_account_change_resets_errors(done) {
    makeService()
    waitFor(loaded, done, function () {
      service.applySnapshot(errors(2), "")
      service.applySnapshot(snap({ phase: "signedOut", authenticated: false, account: "", accountKey: "" }), "")
      var other = function (n) {
        return snap({ accountKey: "other", account: "other@example.com", phase: n > 0 ? "error" : "idle",
                      totals: { filesLeft: 0, errors: n, syncedCount: 1, tresorCount: 1 } })
      }
      Assert.equal(launches.length, 2, "errors, then signed out")
      service.applySnapshot(other(3), "")
      Assert.equal(launches.length, 3, "the new account's errors notify")
      Assert.equal(launches[2][3], "Tresorit can't sync 3 files")
      service.applySnapshot(other(4), "")
      Assert.equal(launches.length, 3, "once")
      done()
    })
  }

  // A restriction on another account is news: it notifies at the switch,
  // even though the previous account's restriction was already notified.
  function test_account_change_resets_restriction(done) {
    makeService()
    waitFor(loaded, done, function () {
      service.applySnapshot(snap({ phase: "restricted", restrictionState: "Locked" }), "")
      service.applySnapshot(snap({ phase: "signedOut", authenticated: false, account: "", accountKey: "" }), "")
      Assert.equal(launches.length, 2, "restricted, then signed out")
      var other = snap({ accountKey: "other", account: "other@example.com", phase: "restricted",
                         restrictionState: "Expired" })
      service.applySnapshot(other, "")
      Assert.equal(launches.length, 3, "the new account's restriction notifies")
      Assert.deepEqual(launches[2].slice(3, 7), ["-u", "critical", "Your Tresorit account is restricted",
                                                 "Tresorit says: Expired"])
      service.applySnapshot(other, "")
      Assert.equal(launches.length, 3, "once")
      done()
    })
  }

  // A logout queued behind a status run marks the time when it starts.
  function test_sign_out_marked_when_action_starts(done) {
    makeService({ helperCommand: fakeLogout({ status: 0.6, logout: 0.6 }) })
    waitFor(loaded, done, function () {
      service.refresh()
      Assert.equal(service.signOut(), true, "signOut queued")
      Assert.equal(service._actionActive, false, "waits behind the status run")
      service._userSignOutAt = 0
      waitFor(function () { return service._actionActive }, done, function () {
        Assert.ok(service._userSignOutAt > 0, "time recorded at start")
        done()
      })
    })
  }

  function test_signed_out_unexpectedly(done) {
    makeService()
    waitFor(loaded, done, function () {
      service.applySnapshot(snap({ phase: "signedOut", authenticated: false, account: "", accountKey: "" }), "")
      Assert.deepEqual(launches, [
        ["omarchy-notification-send", "-g", "\u{F0343}", "You were signed out of Tresorit",
         "Sign in again to keep your files in sync."].concat(openExec)
      ])
      done()
    })
  }

  function test_stopping_is_not_signing_out(done) {
    makeService()
    waitFor(loaded, done, function () {
      service.applySnapshot(snap({ phase: "stopped", running: false, authenticated: false }), "")
      service.applySnapshot(snap(), "")
      Assert.deepEqual(launches, [])
      done()
    })
  }

  function test_sign_out_by_user_is_silent(done) {
    makeService()
    waitFor(loaded, done, function () {
      service._userSignOutAt = Date.now()
      service.applySnapshot(snap({ phase: "signedOut", authenticated: false, account: "", accountKey: "" }), "")
      Assert.deepEqual(launches, [], "signOut() was asked for just now")
      done()
    })
  }

  function test_setting_off(done) {
    makeService({ settings: { refreshIntervalSec: 3600, notifications: false } })
    waitFor(loaded, done, function () {
      service.applySnapshot(errors(2), "")
      service.applySnapshot(snap({ authenticated: false }), "")
      Assert.deepEqual(launches, [])
      done()
    })
  }

  Component {
    id: serviceComponent
    TestService {}
  }
}
