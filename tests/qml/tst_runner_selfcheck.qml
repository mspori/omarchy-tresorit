import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import "../.."
import "../../Model.js" as PluginModel
import "Assert.js" as Assert

// Checks the QML test harness itself: sync and async tests, the assertion
// messages, and that plugin files and shell modules resolve from here.
TestCase {
  id: root

  property int ticks: 0

  function test_sync_pass() {
    Assert.equal(1 + 1, 2)
    Assert.ok("non-empty")
    Assert.deepEqual({ a: [1, { b: "x" }] }, { a: [1, { b: "x" }] })
  }

  function test_assert_messages() {
    Assert.throws(function () { Assert.equal(1, 2, "count") }, "count: expected 2, got 1")
    Assert.throws(function () { Assert.ok(0) }, "expected a truthy value, got 0")
    Assert.throws(function () { Assert.deepEqual({ a: [1, 2] }, { a: [1, 3] }) },
      "value.a[1]: expected 3, got 2")
    Assert.throws(function () { Assert.deepEqual({ a: 1 }, { a: 1, b: 2 }) },
      "value.b: missing, expected 2")
  }

  function test_async_pass(done) {
    delay(30, done, function () {
      Assert.ok(true)
      done()
    })
  }

  function test_wait_for(done) {
    tick.start()
    waitFor(function () { return root.ticks >= 3 }, done, function () {
      Assert.equal(root.ticks, 3)
      done()
    })
  }

  function test_imports_resolve() {
    // `import "../.."` reaches the plugin root; Model.js is a plain library.
    Assert.equal(typeof PluginModel, "object", "plugin Model.js")
    // qs.Commons comes from the Omarchy shell linked into the temp config.
    Assert.equal(typeof Style.duration, "function", "Style.duration from qs.Commons")
  }

  function test_isolated_environment() {
    // The runner gives every file a temp HOME, so tests never touch real state.
    var home = Quickshell.env("HOME")
    Assert.equal(home, Quickshell.env("QMLTEST_HOME"), "HOME is the temp home")
    Assert.equal(Quickshell.env("XDG_STATE_HOME"), home + "/.local/state", "XDG_STATE_HOME")
    Assert.equal(Quickshell.env("XDG_CONFIG_HOME"), home + "/.config", "XDG_CONFIG_HOME")
    Assert.equal(Quickshell.env("DBUS_SESSION_BUS_ADDRESS"), "disabled:", "no D-Bus session")
    Assert.equal(Quickshell.env("WAYLAND_DISPLAY"), null, "no Wayland display")
    Assert.ok(String(Quickshell.env("QMLTEST_TMP")).length > 0, "QMLTEST_TMP is set")
    // Fixed language and palette, whatever the machine uses.
    Assert.equal(I18n.language, "en", "shell language")
    Assert.equal(String(Commons.Color.foreground), "#cacccc", "default palette foreground")
  }

  // The real Tresorit CLI must be unreachable from tests. Only asks the shell
  // whether the name resolves; nothing named tresorit-cli is ever run.
  function test_real_cli_not_on_path(done) {
    var parts = String(Quickshell.env("PATH")).split(":")
    for (var i = 0; i < parts.length; i++)
      Assert.ok(("/" + parts[i].toLowerCase() + "/").indexOf("/tresorit/") === -1,
        "PATH entry with a tresorit component: " + parts[i])
    lookup.exited.connect(guard(done, function (exitCode) {
      Assert.notEqual(exitCode, 0, "command -v tresorit-cli found " + lookup.found)
      done()
    }))
    lookup.running = true
  }

  Process {
    id: lookup
    property string found: ""
    command: ["sh", "-c", "command -v tresorit-cli"]
    stdout: StdioCollector { onStreamFinished: lookup.found = text.trim() }
  }

  Timer {
    id: tick
    interval: 10
    repeat: true
    onTriggered: {
      root.ticks++
      if (root.ticks >= 3)
        stop()
    }
  }
}
