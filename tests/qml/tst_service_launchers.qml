import QtQuick
import Quickshell
import Quickshell.Io
import "../.."
import "Assert.js" as Assert

// Service.qml launchers (contracts §10, §14) with an intercepted launcher:
// every launch is recorded as an argv instead of being started.
TestCase {
  id: root

  timeout: 15000

  readonly property string repo: String(Quickshell.env("QMLTEST_REPO"))
  property var service: null
  property var launches: []

  function fake(name) {
    return ["python3", "-I", repo + "/tests/qml/fake-helper.py",
            "--fixture", repo + "/tests/qml/fixtures/service/" + name]
  }

  function makeService(fixtureName, props) {
    launches = []
    var p = {
      startupRampIntervalMs: 60000,
      helperCommand: fake(fixtureName),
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

  function tresor(id, fields) {
    var row = { id: id, name: id, synced: false, syncPath: "", linkedPath: "", linkedPathUsable: false }
    for (var k in fields) row[k] = fields[k]
    return row
  }

  function expectNoLaunchAfter(count, result, what) {
    Assert.equal(result, false, what + " returns false")
    Assert.equal(launches.length, count, what + " launches nothing")
  }

  function expectNoLaunch(result, what) {
    Assert.equal(result, false, what + " returns false")
    Assert.deepEqual(launches, [], what + " launches nothing")
  }

  function test_open_and_show_tresor(done) {
    makeService("idle.json")
    waitFor(loaded, done, function () {
      Assert.equal(service.openTresor("Documents"), true)
      Assert.equal(service.showTresorInFiles("Documents"), true)
      Assert.deepEqual(launches, [
        ["uwsm-app", "--", "xdg-open", "/home/u/Tresorit/Documents"],
        ["uwsm-app", "--", "folio", "/home/u/Tresorit/Documents"]
      ])
      done()
    })
  }

  function test_tresor_linked_path_fallback(done) {
    makeService("idle.json")
    waitFor(loaded, done, function () {
      service.tresors = [
        tresor("Linked", { linkedPath: "/home/u/Elsewhere/Linked", linkedPathUsable: true }),
        tresor("Unusable", { linkedPath: "/home/u/Gone", linkedPathUsable: false }),
        tresor("Relative", { synced: true, syncPath: "Tresorit/Relative" }),
        tresor("Option", { synced: true, syncPath: "--help", linkedPath: "-x", linkedPathUsable: true }),
        tresor("Root", { synced: true, syncPath: "/", linkedPath: "//", linkedPathUsable: true }),
        tresor("SyncedWins", { synced: true, syncPath: "/home/u/Tresorit/A",
                               linkedPath: "/home/u/Tresorit/B", linkedPathUsable: true })
      ]
      Assert.equal(service.openTresor("Linked"), true)
      Assert.equal(service.openTresor("SyncedWins"), true)
      Assert.deepEqual(launches, [
        ["uwsm-app", "--", "xdg-open", "/home/u/Elsewhere/Linked"],
        ["uwsm-app", "--", "xdg-open", "/home/u/Tresorit/A"]
      ])
      launches = []
      expectNoLaunch(service.openTresor("Unusable"), "unusable linked path")
      expectNoLaunch(service.openTresor("Relative"), "relative sync path")
      expectNoLaunch(service.showTresorInFiles("Option"), "option-like paths")
      expectNoLaunch(service.openTresor("Root"), "root as tresor path")
      expectNoLaunch(service.showTresorInFiles("Root"), "root as tresor path in files")
      expectNoLaunch(service.openTresor("Photos"), "unknown tresor")
      expectNoLaunch(service.showTresorInFiles(""), "empty id")
      done()
    })
  }

  function test_files(done) {
    makeService("idle.json")
    waitFor(loaded, done, function () {
      var active = { key: "a", fileName: "a.txt", localPath: "/home/u/Tresorit/Documents/a.txt", canOpen: true }
      var recent = { key: "r", name: "report.pdf", path: "/home/u/Tresorit/Documents/report.pdf" }
      Assert.equal(service.openFile(active), true)
      Assert.equal(service.showFileInFiles(active), true)
      Assert.equal(service.openFile(recent), true)
      Assert.equal(service.showFileInFiles(recent), true)
      Assert.deepEqual(launches, [
        ["uwsm-app", "--", "xdg-open", "/home/u/Tresorit/Documents/a.txt"],
        ["uwsm-app", "--", "folio", "/home/u/Tresorit/Documents/a.txt"],
        ["uwsm-app", "--", "xdg-open", "/home/u/Tresorit/Documents/report.pdf"],
        ["uwsm-app", "--", "folio", "/home/u/Tresorit/Documents/report.pdf"]
      ])
      launches = []
      expectNoLaunch(service.openFile({ localPath: "/home/u/x", canOpen: false }), "active file with canOpen false")
      expectNoLaunch(service.openFile({ localPath: "/home/u/x", canOpen: "true", path: "/home/u/x" }),
                     "active file with non-boolean canOpen")
      expectNoLaunch(service.showFileInFiles({ localPath: "", canOpen: true }), "active file without path")
      expectNoLaunch(service.openFile({ path: "report.pdf" }), "relative recent path")
      expectNoLaunch(service.openFile({ path: "-n" }), "option-like recent path")
      expectNoLaunch(service.openFile({ path: "/" }), "root as recent path")
      expectNoLaunch(service.showFileInFiles({ localPath: "///", canOpen: true }), "root as active path")
      expectNoLaunch(service.openFile({ path: 42 }), "non-string path")
      expectNoLaunch(service.openFile(null), "null row")
      expectNoLaunch(service.showFileInFiles(undefined), "undefined row")
      done()
    })
  }

  function test_drive(done) {
    makeService("idle.json")
    waitFor(loaded, done, function () {
      expectNoLaunch(service.openDrive(), "unmounted drive")
      service.drive = { mounted: true, path: "", pending: false }
      expectNoLaunch(service.openDrive(), "mounted drive without path")
      service.drive = { mounted: true, path: "TresoritDrive", pending: false }
      expectNoLaunch(service.openDrive(), "relative drive path")
      service.drive = { mounted: true, path: "/", pending: false }
      expectNoLaunch(service.openDrive(), "root as drive path")
      service.drive = { mounted: false, path: "/home/u/TresoritDrive", pending: false }
      expectNoLaunch(service.openDrive(), "path but not mounted")
      service.drive = { mounted: true, path: "/home/u/TresoritDrive", pending: false }
      Assert.equal(service.openDrive(), true)
      Assert.deepEqual(launches, [["uwsm-app", "--", "xdg-open", "/home/u/TresoritDrive"]])
      done()
    })
  }

  function test_open_app(done) {
    makeService("idle.json")
    waitFor(loaded, done, function () {
      Assert.equal(service.openApp(), true)
      Assert.deepEqual(launches, [["uwsm-app", "--", "/home/u/.local/share/tresorit/tresorit"]])
      launches = []
      service.appPath = ""
      expectNoLaunch(service.openApp(), "empty appPath")
      service.appPath = "tresorit"
      expectNoLaunch(service.openApp(), "relative appPath")
      service.appPath = "/"
      expectNoLaunch(service.openApp(), "root as appPath")
      done()
    })
  }

  function test_sign_in_argv(done) {
    makeService("signed-out.json", { signInPollIntervalMs: 50, signInPollTicks: 1 })
    var prefix = ["uwsm-app", "--", "xdg-terminal-exec", "--app-id=org.omarchy.terminal",
                  "--title=Tresorit Login", "--hold", "--"]
    waitFor(loaded, done, function () {
      Assert.equal(service.signIn("email"), true)
      Assert.deepEqual(launches, [prefix.concat(fake("signed-out.json"), ["login", "--method", "email"])])
      // The next sign-in is accepted once the first fast poll has ended.
      waitFor(function () { return !service.signInPollActive }, done, function () {
        launches = []
        Assert.equal(service.signIn("sso"), true)
        Assert.deepEqual(launches, [prefix.concat(fake("signed-out.json"), ["login", "--method", "sso"])])
        done()
      })
    })
  }

  function test_sign_in_ignored_while_polling(done) {
    makeService("signed-out.json", { signInPollIntervalMs: 50, signInPollTicks: 3 })
    waitFor(loaded, done, function () {
      Assert.equal(service.signIn("email"), true)
      Assert.equal(launches.length, 1)
      // A double click: no second login terminal, the poll keeps running.
      expectNoLaunchAfter(1, service.signIn("email"), "second signIn while polling")
      expectNoLaunchAfter(1, service.signIn("sso"), "other method while polling")
      Assert.equal(service.signInPollActive, true)
      waitFor(function () { return !service.signInPollActive }, done, function () {
        Assert.equal(service.signIn("sso"), true, "accepted again after the poll ended")
        Assert.equal(launches.length, 2)
        done()
      })
    })
  }

  function test_sign_in_rejects_unknown_method(done) {
    makeService("signed-out.json")
    waitFor(loaded, done, function () {
      expectNoLaunch(service.signIn("password"), "unknown method")
      expectNoLaunch(service.signIn(""), "empty method")
      expectNoLaunch(service.signIn(undefined), "no method")
      Assert.equal(service.signInPollActive, false, "no fast poll without a launch")
      done()
    })
  }

  function test_default_launcher_is_a_function() {
    // Created without an override; nothing is launched here.
    service = serviceComponent.createObject(root, { startupRampIntervalMs: 60000, helperCommand: fake("idle.json") })
    Assert.equal(typeof service.launcher, "function")
  }

  function test_sign_in_runs_helper_command() {
    // The login argv embeds helperCommand as is: interpreter, -I, the
    // absolute helper path, then the login command (no --sync-root).
    makeService("idle.json", { settings: { syncRoot: "/home/u/Elsewhere" } })
    service.signIn("email")
    var argv = launches[0]
    var i = argv.indexOf("--hold") + 2
    Assert.equal(argv[i - 1], "--")
    var helper = fake("idle.json")
    Assert.deepEqual(argv.slice(i, i + helper.length), helper)
    Assert.ok(argv[i + 2].charAt(0) === "/", "absolute helper path: " + argv[i + 2])
    Assert.deepEqual(argv.slice(i + helper.length), ["login", "--method", "email"])
  }

  function test_sign_in_fast_poll_stops_on_authentication(done) {
    makeService("signed-out.json", { signInPollIntervalMs: 100, signInPollTicks: 1000 })
    waitFor(loaded, done, function () {
      Assert.equal(service.authenticated, false)
      Assert.equal(service.signInPollActive, false, "no fast poll before signIn()")
      service.signIn("email")
      Assert.equal(service.signInPollActive, true, "fast poll started")
      var refreshes = 0
      service.refreshingChanged.connect(guard(done, function () { if (service && service.refreshing) refreshes++ }))
      waitFor(function () { return refreshes >= 2 }, done, function () {
        Assert.equal(service.signInPollActive, true, "still polling while signed out")
        // Sign-in finished: the next poll sees an authenticated snapshot.
        service.helperCommand = fake("idle.json")
        waitFor(function () { return service.authenticated }, done, function () {
          Assert.equal(service.signInPollActive, false, "fast poll stopped once authenticated")
          done()
        })
      })
    })
  }

  function test_sign_in_fast_poll_gives_up(done) {
    makeService("signed-out.json", { signInPollIntervalMs: 50, signInPollTicks: 3 })
    waitFor(loaded, done, function () {
      var refreshes = 0
      service.refreshingChanged.connect(guard(done, function () { if (service && service.refreshing) refreshes++ }))
      service.signIn("sso")
      Assert.equal(service.signInPollActive, true)
      waitFor(function () { return !service.signInPollActive }, done, function () {
        delay(300, done, function () {
          Assert.equal(service.authenticated, false)
          Assert.ok(refreshes >= 1 && refreshes <= 3, "at most signInPollTicks polls, got " + refreshes)
          Assert.equal(service.signInPollActive, false, "stays stopped")
          done()
        })
      })
    })
  }

  Component {
    id: serviceComponent
    TestService {}
  }
}
