import QtQuick
import "Assert.js" as Assert

// ui/SetupCard.qml inside ui/PanelContent.qml: each not-ready phase offers
// its own buttons (none while paused: the hero's switch resumes), the
// keyboard cursor reaches them, and Enter or Space on each one calls the
// right FakeService method (or opens the download page).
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

  function card(c) {
    var slot = c.slotFor("setup")
    Assert.ok(slot && slot.item, "setup card loaded")
    return slot.item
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

  // Down from wherever the cursor starts until it reaches the setup card.
  function toSetup(c) {
    c.handleMove(0, 1)
    for (var i = 0; i < 3 && (!c.cursor || c.cursor.section !== "setup"); i++) c.handleMove(0, 1)
    Assert.equal(c.cursor ? c.cursor.section : "none", "setup", "cursor reached the setup card")
  }

  function test_stopped_points_to_the_switch() {
    var c = make({ phase: "stopped", running: false })
    var s = card(c)
    Assert.equal(s.title, "Tresorit is paused")
    Assert.equal(s.body, "Your files won't sync. Turn on the switch above to resume.")
    Assert.deepEqual(s.buttons, [], "no second resume control")
    Assert.deepEqual(s.cursorItems, [])
    c.handleMove(0, 1)  // the first key only shows the cursor
    Assert.equal(at(c), "header:hero:switch", "the cursor starts on the switch")
    enter(c)
    Assert.ok(c.service.running, "the switch resumes")
  }

  // The paused card's body wraps to as many lines as it needs at narrow
  // widths, never cut off with "…".
  function test_stopped_body_wraps_not_elided() {
    var c = make({ phase: "stopped", running: false })
    c.width = 200
    var body = find(card(c), "setupBody")
    Assert.ok(body, "body text")
    Assert.equal(body.elide, Text.ElideNone)
    Assert.ok(body.lineCount >= 2, "wrapped: " + body.lineCount + " lines")
    Assert.ok(!body.truncated, "nothing cut off")
  }

  function find(item, name) {
    if (!item) return null
    if (item.objectName === name) return item
    var kids = item.children || []
    for (var i = 0; i < kids.length; i++) {
      var hit = find(kids[i], name)
      if (hit) return hit
    }
    return null
  }

  function test_stopped_while_starting_says_so() {
    var c = make({ phase: "stopped", running: false, pendingAction: "starting" })
    var s = card(c)
    Assert.equal(s.body, "Tresorit is starting. Your files sync again in a moment.")
    c.service.pendingAction = ""
    Assert.equal(s.body, "Your files won't sync. Turn on the switch above to resume.")
  }

  // T56: can't reach Tresorit and no daemon process: never a dead end.
  function test_unavailable_without_daemon_offers_start() {
    var c = make({ phase: "unavailable", running: false, reachable: false, daemonProcess: false })
    var s = card(c)
    Assert.equal(s.title, "Can't reach Tresorit")
    Assert.deepEqual(s.cursorItems, [{ id: "setup", parts: ["start", "retry"] }])
    Assert.equal(s.body, "Tresorit isn't running. Start it to sync again.", "no contradicting error text")
    Assert.equal(s.hint, "")
    toSetup(c)
    Assert.equal(at(c), "setup:setup:start")
    enter(c)
    c.handleMove(1, 0)
    Assert.equal(at(c), "setup:setup:retry")
    enter(c)
    Assert.deepEqual(names(c), ["startDaemon()", "refresh()"])
  }

  function test_unavailable_with_daemon_or_unknown_retries_only() {
    var values = [true, null]
    for (var i = 0; i < values.length; i++) {
      var c = make({ phase: "unavailable", running: false, reachable: false, daemonProcess: values[i] })
      var s = card(c)
      Assert.deepEqual(s.cursorItems, [{ id: "setup", parts: ["retry"] }], "daemonProcess " + values[i])
      Assert.equal(s.hint, "")
      Assert.notEqual(s.body, "Tresorit isn't running. Start it to sync again.")
    }
  }

  function test_start_waits_while_busy_but_retry_works() {
    var c = make({ phase: "unavailable", running: false, reachable: false, daemonProcess: false,
                   pendingAction: "starting" })
    var s = card(c)
    Assert.ok(!s.canPress("start"), "start waits")
    Assert.ok(s.canPress("retry"), "retry stays")
    s.press("start")
    s.press("retry")
    Assert.deepEqual(names(c), ["refresh()"])
  }

  function test_signed_out_email_and_sso() {
    var c = make({ phase: "signedOut", authenticated: false })
    var s = card(c)
    Assert.equal(s.title, "Sign in to start syncing")
    Assert.equal(s.hint, "A terminal window opens to finish signing in.")
    toSetup(c)
    Assert.equal(at(c), "setup:setup:email", "lands on the first button")
    enter(c)
    c.handleMove(1, 0)
    Assert.equal(at(c), "setup:setup:sso")
    enter(c)
    c.handleMove(1, 0)
    Assert.equal(at(c), "setup:setup:sso", "stops at the last button")
    c.handleActivate(0)  // Space presses a button too
    Assert.deepEqual(names(c), ["signIn(email)", "signIn(sso)", "signIn(sso)"])
  }

  function test_signed_out_while_stopped_still_signs_in() {
    // The fake starts the daemon from signIn(), like the real service.
    var c = make({ phase: "signedOut", authenticated: false, running: false })
    toSetup(c)
    c.handleMove(1, 0)
    enter(c)
    Assert.deepEqual(names(c), ["signIn(sso)"])
    Assert.ok(c.service.running, "sign-in started the daemon")
  }

  function test_unavailable_shows_error_and_retries() {
    var c = make({ phase: "unavailable", reachable: false,
      lastError: { messageKey: "error.plugin.timeout", message: "Tresorit didn't answer in time.", detail: "/home/u/secret" } })
    var s = card(c)
    Assert.equal(s.title, "Can't reach Tresorit")
    Assert.equal(s.body, "Tresorit didn't answer in time. Try again.", "the message, never the detail")
    toSetup(c)
    Assert.equal(at(c), "setup:setup:retry")
    enter(c)
    Assert.deepEqual(names(c), ["refresh()"])
  }

  function test_unavailable_without_error() {
    var c = make({ phase: "unavailable", reachable: false, lastError: null })
    Assert.equal(card(c).body, "Tresorit didn't answer. It may still be starting.")
  }

  function test_not_installed_opens_download_page() {
    var c = make({ phase: "notInstalled", installed: false, running: false, authenticated: false })
    var s = card(c)
    var opened = []
    s.openExternally = function(url) { opened.push(String(url)); return true }
    Assert.equal(s.title, "Tresorit isn't installed")
    Assert.ok(s.hint.indexOf("~/.local/share/tresorit") >= 0, "says where it looks")
    toSetup(c)
    Assert.equal(at(c), "setup:setup:install")
    enter(c)
    Assert.deepEqual(opened, ["https://tresorit.com/download/linux"])
    Assert.deepEqual(names(c), [], "no service call")
  }

  function test_busy_ignores_presses() {
    var c = make({ phase: "signedOut", authenticated: false, busy: true })
    toSetup(c)
    enter(c)
    Assert.deepEqual(names(c), [], "signing in already")
    c.service.busy = false
    enter(c)
    Assert.deepEqual(names(c), ["signIn(email)"])
  }

  function test_pending_action_ignores_presses() {
    // After the action ends, the next status check may not show the change
    // yet; pendingAction still says what is on its way.
    var c = make({ phase: "signedOut", authenticated: false, pendingAction: "signingIn" })
    toSetup(c)
    enter(c)
    Assert.deepEqual(names(c), [], "still signing in")
    c.service.pendingAction = ""
    enter(c)
    Assert.deepEqual(names(c), ["signIn(email)"])
  }

  function test_buttons_follow_phase() {
    var c = make({ phase: "stopped", running: false })
    c.service.phase = "signedOut"
    Assert.deepEqual(card(c).cursorItems, [{ id: "setup", parts: ["email", "sso"] }])
    c.service.phase = "somethingNew"
    Assert.deepEqual(card(c).cursorItems, [{ id: "setup", parts: ["retry"] }], "unknown reads as unavailable")
  }
}
