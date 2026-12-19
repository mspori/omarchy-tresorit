import QtQuick
import "Assert.js" as Assert

// ui/AccountSection.qml and ui/DriveRow.qml inside ui/PanelContent.qml: the
// footer shows whenever an account is known (paused too), offers what works
// in the phase, the cursor reaches every control in reading order, and each
// control (keys and clicks) calls the right FakeService method.
TestCase {
  id: root

  property var made: []

  function make(serviceProps) {
    var sc = Qt.createComponent("../../tools/preview/FakeService.qml")
    Assert.equal(sc.status, Component.Ready, sc.errorString())
    // Assigned after creation, as tst_panel_content_keys does.
    var service = sc.createObject(root)
    for (var key in serviceProps || {}) service[key] = serviceProps[key]
    var cc = Qt.createComponent("../../ui/PanelContent.qml")
    Assert.equal(cc.status, Component.Ready, cc.errorString())
    var content = cc.createObject(root, { service: service, width: 380 })
    Assert.ok(content, "PanelContent created")
    made.push(content, service)
    return content
  }

  function cleanup() {
    for (var i = 0; i < made.length; i++) made[i].destroy()
    made = []
  }

  function footer(c) {
    var slot = c.slotFor("footer")
    return slot && slot.visible && slot.item ? slot.item : null
  }

  function at(c) {
    return c.cursor ? c.cursor.section + ":" + c.cursor.id + ":" + c.cursor.part : "none"
  }

  function names(c) {
    return c.service.calls.map(function(call) { return call.name + "(" + call.args.join(",") + ")" })
  }

  function enter(c) {
    c.handleReturn()
    c.handleActivate(0)
  }

  function items(c) {
    return footer(c).cursorItems.map(function(item) { return item.id + ":" + item.parts.join(",") })
  }

  // A child of `item` (depth-first) for which test(child) is true.
  function find(item, test) {
    var kids = item.children || []
    for (var i = 0; i < kids.length; i++) {
      if (test(kids[i])) return kids[i]
      var found = find(kids[i], test)
      if (found) return found
    }
    return null
  }

  function buttonLabelled(c, label) {
    var b = find(footer(c), function(k) { return k.text === label && typeof k.clicked === "function" })
    Assert.ok(b, "button " + label)
    return b
  }

  function test_running_offers_everything() {
    var c = make({ drive: { mounted: true, path: "/home/u/TresoritDrive", pending: false } })
    Assert.ok(footer(c), "footer shown")
    Assert.deepEqual(items(c), ["drive:open,switch", "account:openApp,signOut,unlink"])
  }

  function test_keys_reach_each_control_in_order() {
    var c = make({ drive: { mounted: true, path: "/home/u/TresoritDrive", pending: false } })
    c.showCursorAt({ section: "footer", id: "drive" })
    Assert.equal(at(c), "footer:drive:open")
    enter(c)
    c.handleMove(1, 0)
    Assert.equal(at(c), "footer:drive:switch")
    enter(c)
    c.handleMove(0, 1)
    Assert.equal(at(c), "footer:account:openApp")
    enter(c)
    c.handleMove(1, 0)
    Assert.equal(at(c), "footer:account:signOut")
    enter(c)
    c.service.cancelPending()
    c.handleMove(1, 0)
    Assert.equal(at(c), "footer:account:unlink")
    c.handleMove(1, 0)
    Assert.equal(at(c), "footer:account:unlink", "stops at the last")
  }

  function test_enter_calls_the_right_method(done) {
    var c = make({ drive: { mounted: true, path: "/home/u/TresoritDrive", pending: false } })
    var steps = [
      [{ section: "footer", id: "drive", part: "open" }, "openDrive()"],
      [{ section: "footer", id: "drive", part: "switch" }, "unmountDrive()"],
      [{ section: "footer", id: "account", part: "openApp" }, "openApp()"],
      [{ section: "footer", id: "account", part: "signOut" }, "signOut()"],
      [{ section: "footer", id: "account", part: "unlink" }, "unlinkDevice()"]
    ]
    var expected = []
    function next(i) {
      if (i >= steps.length) {
        Assert.deepEqual(names(c), expected)
        done()
        return
      }
      // The fake's drive goes pending on unmount; settle it for the next.
      c.service.drive = { mounted: true, path: "/home/u/TresoritDrive", pending: false }
      c.showCursorAt(steps[i][0])
      enter(c)
      expected.push(steps[i][1])
      if (c.service.pendingConfirmation) {
        Assert.ok(c.dialogOpen, "the helper's confirmation shows")
        c.handleClose()
        expected.push("cancelPending()")
        // Enter is ignored for a moment after the dialog closes.
        delay(c.activationGuardMs + 50, done, function() { next(i + 1) })
      } else {
        next(i + 1)
      }
    }
    next(0)
  }

  function test_space_toggles_drive() {
    var c = make({ drive: { mounted: false, path: "", pending: false } })
    Assert.deepEqual(items(c)[0], "drive:switch", "no Open while unmounted")
    c.showCursorAt({ section: "footer", id: "drive" })
    c.handleActivate(0)  // Space
    Assert.deepEqual(names(c), ["mountDrive()"])
    Assert.ok(c.service.drive.pending)
    c.handleActivate(0)
    Assert.deepEqual(names(c), ["mountDrive()"], "busy while pending")
    c.service.drive = { mounted: true, path: "/home/u/TresoritDrive", pending: false }
    Assert.equal(at(c), "footer:drive:switch", "cursor stays on the switch as Open appears")
    c.handleActivate(0)
    Assert.deepEqual(names(c), ["mountDrive()", "unmountDrive()"])
  }

  function test_clicks_call_the_right_method() {
    var c = make({ drive: { mounted: true, path: "/home/u/TresoritDrive", pending: false } })
    buttonLabelled(c, "Open").clicked()
    buttonLabelled(c, "Open Tresorit").clicked()
    buttonLabelled(c, "Sign out").clicked()
    c.service.cancelPending()
    buttonLabelled(c, "Unlink device…").clicked()
    c.service.cancelPending()
    var sw = find(footer(c), function(k) { return typeof k.toggled === "function" && "busy" in k })
    Assert.ok(sw, "drive switch")
    sw.toggled()
    Assert.deepEqual(names(c), ["openDrive()", "openApp()", "signOut()", "cancelPending()",
      "unlinkDevice()", "cancelPending()", "unmountDrive()"])
  }

  function test_drive_meta() {
    var c = make({ drive: { mounted: false, path: "", pending: false } })
    var row = find(footer(c), function(k) { return "metaText" in k && "canOpen" in k })
    Assert.ok(row, "drive row")
    Assert.equal(row.metaText, "Browse every tresor without syncing it")
    row.home = "/home/u"
    c.service.drive = { mounted: false, path: "", pending: true }
    Assert.equal(row.metaText, "Mounting…")
    c.service.drive = { mounted: true, path: "/home/u/TresoritDrive", pending: false }
    Assert.equal(row.metaText, "~/TresoritDrive")
    c.service.drive = { mounted: true, path: "/home/u/TresoritDrive", pending: true }
    Assert.equal(row.metaText, "Unmounting…")
  }

  function test_paused_opens_app_only() {
    var c = make({ phase: "stopped", running: false })
    Assert.ok(footer(c), "footer shown while paused")
    Assert.deepEqual(items(c), ["account:openApp"], "no Drive, sign out or unlink to focus")
    Assert.ok(!find(footer(c), function(k) { return k.text === "Sign out" && k.visible }), "Sign out hidden")
    Assert.ok(!find(footer(c), function(k) { return k.text === "Unlink device…" && k.visible }), "Unlink hidden")
    var row = find(footer(c), function(k) { return "metaText" in k && "canOpen" in k })
    Assert.ok(row && row.visible, "Drive row shown")
    Assert.equal(row.metaText, "Resume syncing to use Drive")
    var sw = find(row, function(k) { return typeof k.toggled === "function" && "busy" in k })
    Assert.ok(!sw.interactive, "switch disabled")
    sw.toggled()
    footer(c).activate({ section: "footer", id: "drive", part: "switch" }, { toggle: true })
    footer(c).press("signOut")
    footer(c).press("unlink")
    c.showCursorAt({ section: "footer", id: "account" })
    enter(c)
    Assert.deepEqual(names(c), ["openApp()"], "only Open Tresorit acts")
  }

  function test_resume_brings_controls_back() {
    var c = make({ phase: "stopped", running: false })
    c.service.startDaemon()
    Assert.deepEqual(items(c), ["drive:switch", "account:openApp,signOut,unlink"])
  }

  function test_restricted_keeps_drive() {
    var c = make({ phase: "restricted", restrictionState: "Restricted" })
    Assert.deepEqual(items(c), ["drive:switch", "account:openApp,signOut,unlink"])
    c.showCursorAt({ section: "footer", id: "drive" })
    c.handleActivate(0)
    Assert.deepEqual(names(c), ["mountDrive()"])
  }

  function test_hidden_without_account_or_install() {
    Assert.ok(!footer(make({ phase: "signedOut", authenticated: false, account: "" })), "signed out")
    Assert.ok(!footer(make({ phase: "stopped", running: false, account: "" })), "paused, account unknown")
    Assert.ok(!footer(make({ phase: "notInstalled", installed: false, running: false })), "not installed")
    Assert.ok(!footer(make({ hasSnapshot: false, phase: "" })), "loading")
  }

  function test_unreachable_only_opens_app() {
    var c = make({ phase: "unavailable", reachable: false })
    Assert.deepEqual(items(c), ["account:openApp"])
    c.service.appPath = ""
    Assert.deepEqual(items(c), [], "nothing to focus without appPath")
  }

  function test_open_app_needs_app_path() {
    var c = make({ appPath: "" })
    Assert.deepEqual(items(c)[1], "account:signOut,unlink")
  }

  function test_pending_action_blocks_sign_out() {
    var c = make({ pendingAction: "stopping" })
    c.showCursorAt({ section: "footer", id: "account", part: "signOut" })
    enter(c)
    c.handleMove(1, 0)
    enter(c)
    Assert.deepEqual(names(c), [], "waits for the other action")
    c.service.pendingAction = ""
    enter(c)
    Assert.deepEqual(names(c), ["unlinkDevice()"])
  }

  function test_account_is_plain_text() {
    var c = make({ account: "<b>user</b>@example.com" })
    var label = find(footer(c), function(k) { return k.text === "<b>user</b>@example.com" })
    Assert.ok(label, "account shown as it is")
    Assert.equal(label.textFormat, Text.PlainText)
  }
}
