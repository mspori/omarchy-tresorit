import QtQuick
import "../../tools/preview"
import "Assert.js" as Assert

// tools/preview/FakeService.qml: methods are recorded and apply their cheap
// local effects, so previews and tests can show the state that follows.
TestCase {
  id: root

  function make(props) {
    var component = Qt.createComponent("../../tools/preview/FakeService.qml")
    Assert.equal(component.status, Component.Ready, component.errorString())
    return component.createObject(root, props || {})
  }

  function rows() {
    return [
      { id: "Documents", name: "Documents", synced: true, syncPath: "/home/u/Tresorit/Documents", defaultPath: "/home/u/Tresorit/Documents", pending: "" },
      { id: "Archive", name: "Archive", synced: false, syncPath: "", linkedPath: "/home/u/Old/Archive", defaultPath: "/home/u/Tresorit/Archive", pending: "" }
    ]
  }

  function test_records_calls() {
    var s = make()
    s.refresh()
    s.openTresor("Documents")
    Assert.deepEqual(s.calls, [{ name: "refresh", args: [] }, { name: "openTresor", args: ["Documents"] }])
    Assert.ok(s.refreshing)
  }

  function test_enable_and_disable_mark_rows() {
    var s = make({ tresors: rows() })
    s.enableSync("Archive")
    s.disableSync("Documents")
    Assert.equal(s.tresors[1].pending, "enabling")
    Assert.equal(s.tresors[0].pending, "disabling")
  }

  function test_forget_asks_then_marks_row() {
    var s = make({ tresors: rows() })
    s.forgetFolder("Archive")
    Assert.equal(s.pendingConfirmation.kind, "forget-folder")
    Assert.equal(s.pendingConfirmation.tresorName, "Archive")
    Assert.equal(s.pendingConfirmation.path, "/home/u/Old/Archive")
    s.confirmPending()
    Assert.equal(s.pendingConfirmation, null)
    Assert.equal(s.tresors[1].pending, "forgetting")
  }

  function test_cancel_clears_confirmation() {
    var s = make({ tresors: rows() })
    s.moveSync("Documents", "/home/u/Elsewhere")
    Assert.equal(s.pendingConfirmation.kind, "move-folder")
    s.cancelPending()
    Assert.equal(s.pendingConfirmation, null)
    Assert.equal(s.tresors[0].pending, "")
  }

  function test_daemon_and_sign_out() {
    var s = make({ tresors: rows() })
    s.toggleDaemon()
    Assert.equal(s.running, false)
    Assert.equal(s.phase, "stopped")
    s.startDaemon()
    Assert.equal(s.phase, "idle")
    s.signOut()
    Assert.equal(s.pendingConfirmation.kind, "sign-out")
    s.confirmPending()
    Assert.equal(s.authenticated, false)
    Assert.equal(s.phase, "signedOut")
    Assert.equal(s.tresors.length, 0)
  }

  function test_unavailable_and_loading_survive_actions() {
    var s = make({ reachable: false, phase: "unavailable" })
    s.startDaemon()
    Assert.equal(s.phase, "unavailable")
    var loading = make({ hasSnapshot: false, phase: "" })
    loading.stopDaemon()
    Assert.equal(loading.phase, "")
  }

  function test_drive_and_errors() {
    var s = make({ lastError: { messageKey: "error.plugin.timeout", message: "x", detail: "" } })
    s.mountDrive()
    Assert.equal(s.drive.pending, true)
    s.clearError()
    Assert.equal(s.lastError, null)
  }
}
