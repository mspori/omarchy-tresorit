import QtQuick
import "Assert.js" as Assert

// ui/AccountSection.qml inside ui/PanelContent.qml: the footer shows whenever
// an account is known (paused too), says which account, lays its three
// buttons out over the full width without clipping a label, the cursor
// reaches every usable button in reading order, and each button (keys and
// clicks) calls the right FakeService method. While paused, sign out and
// unlink stay visible but disabled, with the reason on hover.
TestCase {
  id: root

  // A right-to-left layout, as tst_panel_content_keys uses.
  Item {
    id: mirrored
    width: 400
    height: 600
    LayoutMirroring.enabled: true
    LayoutMirroring.childrenInherit: true
  }

  property var made: []

  function make(serviceProps, width, parentItem) {
    var sc = Qt.createComponent("../../tools/preview/FakeService.qml")
    Assert.equal(sc.status, Component.Ready, sc.errorString())
    // Assigned after creation, as tst_panel_content_keys does.
    var service = sc.createObject(root)
    for (var key in serviceProps || {}) service[key] = serviceProps[key]
    var cc = Qt.createComponent("../../ui/PanelContent.qml")
    Assert.equal(cc.status, Component.Ready, cc.errorString())
    var content = cc.createObject(parentItem || root, { service: service, width: width || 380 })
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

  function area(c) {
    var a = find(footer(c), function(k) { return k.objectName === "buttonArea" })
    Assert.ok(a, "button area")
    return a
  }

  // The shown buttons (not the hidden width probes), in model order.
  function buttons(c) {
    var out = []
    var kids = area(c).children
    for (var i = 0; i < kids.length; i++) {
      var b = find(kids[i], function(k) { return typeof k.clicked === "function" && "bordered" in k })
      if (b && kids[i].visible) out.push(b)
    }
    return out
  }

  function buttonLabelled(c, label) {
    var list = buttons(c).filter(function(b) { return b.text === label })
    Assert.equal(list.length, 1, "button " + label)
    return list[0]
  }

  // The hover area that explains a disabled button, and its tooltip text;
  // null when there is none.
  function reasonFor(c, label) {
    var cell = buttonLabelled(c, label).parent
    var hover = cell.children.filter(function(k) { return "hoverEnabled" in k && "containsMouse" in k && k.visible })[0]
    if (!hover) return null
    var tips = hover.data.filter(function(k) { return k && "delay" in k && "text" in k })
    Assert.equal(tips.length, 1, "tooltip of " + label)
    return { hover: hover, text: tips[0].text }
  }

  function mapped(item, to) {
    return item.mapToItem(to, 0, 0)
  }

  function test_running_offers_everything() {
    var c = make()
    Assert.ok(footer(c), "footer shown")
    Assert.deepEqual(items(c), ["account:openApp,signOut,unlink"])
    var label = find(footer(c), function(k) { return k.text === "Account: user@example.com" })
    Assert.ok(label, "Account: line")
    Assert.equal(buttons(c).map(function(b) { return b.text }).join("|"),
      "Open Tresorit|Sign out|Unlink device…")
  }

  function test_three_equal_buttons_over_the_full_width() {
    var c = make()
    var f = footer(c)
    Assert.equal(f.buttonLayout, "row")
    var list = buttons(c)
    var first = mapped(list[0], f)
    var last = mapped(list[2], f)
    Assert.equal(first.x, 0, "starts at the left edge")
    Assert.ok(Math.abs(last.x + list[2].width - f.width) < 0.5, "ends at the right edge")
    for (var i = 0; i < list.length; i++) {
      Assert.ok(Math.abs(list[i].width - list[0].width) < 0.5, "equal widths")
      Assert.equal(mapped(list[i], f).y, first.y, "one line")
      Assert.ok(list[i].bordered, list[i].text + " is a real button")
      Assert.ok(list[i].enabled, list[i].text + " enabled")
      Assert.equal(String(list[i].foreground), String(list[0].foreground), list[i].text + " not dimmed")
    }
  }

  function checkNotClipped(c, what) {
    var f = footer(c)
    var list = buttons(c)
    Assert.equal(list.length, 3, what + ": three buttons")
    for (var i = 0; i < list.length; i++) {
      var b = list[i]
      var p = mapped(b, f)
      Assert.ok(b.width + 0.5 >= b.implicitWidth, what + ": " + b.text + " fits its label ("
        + b.width + " < " + b.implicitWidth + ")")
      Assert.ok(p.x >= -0.5 && p.x + b.width <= f.width + 0.5, what + ": " + b.text + " inside the panel")
      for (var j = 0; j < i; j++) {
        var q = mapped(list[j], f)
        var overlap = p.x < q.x + list[j].width - 0.5 && q.x < p.x + b.width - 0.5
          && p.y < q.y + list[j].height - 0.5 && q.y < p.y + b.height - 0.5
        Assert.ok(!overlap, what + ": " + b.text + " overlaps " + list[j].text)
      }
      Assert.ok(p.y + b.height <= mapped(area(c), f).y + area(c).height + 0.5,
        what + ": " + b.text + " inside its area")
    }
  }

  function test_narrow_widths_wrap_without_clipping() {
    var widths = [380, 260, 200, 140]
    for (var i = 0; i < widths.length; i++) {
      checkNotClipped(make({}, widths[i]), widths[i] + " px")
      checkNotClipped(make({ phase: "stopped", running: false }, widths[i]), widths[i] + " px paused")
    }
    Assert.ok(footer(make({}, 140)).buttonLayout !== "row", "wraps at 140 px")
  }

  function test_split_keeps_open_tresorit_on_top() {
    var c = make({}, 380)
    var f = footer(c)
    // Narrow it until the three no longer share a line.
    for (var w = 380; w > 100 && f.buttonLayout === "row"; w -= 10) c.width = w
    Assert.equal(f.buttonLayout, "split", "two lines before one per line")
    var list = buttons(c)
    Assert.ok(Math.abs(list[0].width - f.width) < 0.5, "Open Tresorit alone, full width")
    Assert.equal(mapped(list[1], f).y, mapped(list[2], f).y, "sign out and unlink share a line")
    Assert.ok(mapped(list[1], f).y > mapped(list[0], f).y, "below Open Tresorit")
    Assert.ok(Math.abs(list[1].width - list[2].width) < 0.5, "equal halves")
  }

  function test_mirrored_layout_reads_right_to_left() {
    var c = make({}, 380, mirrored)
    var f = footer(c)
    Assert.ok(f.LayoutMirroring.enabled, "inherits mirroring")
    var list = buttons(c)
    Assert.ok(mapped(list[0], f).x > mapped(list[1], f).x, "Open Tresorit right of Sign out")
    Assert.ok(mapped(list[1], f).x > mapped(list[2], f).x, "Sign out right of Unlink")
    Assert.ok(Math.abs(mapped(list[0], f).x + list[0].width - f.width) < 0.5, "Open Tresorit at the right edge")
    Assert.ok(Math.abs(mapped(list[2], f).x) < 0.5, "Unlink at the left edge")
    checkNotClipped(c, "mirrored 380 px")
    // PanelKeyCatcher mirrors Left/Right itself; the cursor moves in reading order.
    c.showCursorAt({ section: "footer", id: "account" })
    Assert.equal(at(c), "footer:account:openApp")
    c.handleMove(1, 0)
    Assert.equal(at(c), "footer:account:signOut")
  }

  function test_mirrored_split() {
    var c = make({}, 380, mirrored)
    var f = footer(c)
    for (var w = 380; w > 100 && f.buttonLayout === "row"; w -= 10) c.width = w
    Assert.equal(f.buttonLayout, "split")
    var list = buttons(c)
    Assert.ok(Math.abs(mapped(list[0], f).x) < 0.5 && Math.abs(list[0].width - f.width) < 0.5,
      "Open Tresorit full width")
    Assert.ok(mapped(list[1], f).x > mapped(list[2], f).x, "Sign out on the right, Unlink on the left")
    checkNotClipped(c, "mirrored split")
  }

  function test_keys_reach_each_button_in_order() {
    var c = make()
    c.showCursorAt({ section: "footer", id: "account" })
    Assert.equal(at(c), "footer:account:openApp", "never lands on unlink first")
    c.handleMove(1, 0)
    Assert.equal(at(c), "footer:account:signOut")
    c.handleMove(1, 0)
    Assert.equal(at(c), "footer:account:unlink")
    c.handleMove(1, 0)
    Assert.equal(at(c), "footer:account:unlink", "stops at the last")
  }

  function test_entering_from_above_lands_on_open_tresorit() {
    var c = make()
    c.showCursorAt({ section: "header", id: "hero", part: "switch" })
    for (var i = 0; i < 20 && c.cursor.section !== "footer"; i++) c.handleMove(0, 1)
    Assert.equal(at(c), "footer:account:openApp")
  }

  function test_enter_calls_the_right_method(done) {
    var c = make()
    var steps = [
      ["openApp", "openApp()"],
      ["signOut", "signOut()"],
      ["unlink", "unlinkDevice()"]
    ]
    var expected = []
    function next(i) {
      if (i >= steps.length) {
        Assert.deepEqual(names(c), expected)
        done()
        return
      }
      c.showCursorAt({ section: "footer", id: "account", part: steps[i][0] })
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

  function test_clicks_call_the_right_method() {
    var c = make()
    buttonLabelled(c, "Open Tresorit").clicked()
    buttonLabelled(c, "Sign out").clicked()
    c.service.cancelPending()
    buttonLabelled(c, "Unlink device…").clicked()
    c.service.cancelPending()
    Assert.deepEqual(names(c), ["openApp()", "signOut()", "cancelPending()",
      "unlinkDevice()", "cancelPending()"])
  }

  function test_running_buttons_have_no_reason() {
    var c = make()
    Assert.equal(reasonFor(c, "Sign out"), null)
    Assert.equal(reasonFor(c, "Unlink device…"), null)
  }

  function test_paused_shows_every_button_but_only_open_tresorit_acts() {
    var c = make({ phase: "stopped", running: false })
    Assert.ok(footer(c), "footer shown while paused")
    Assert.ok(find(footer(c), function(k) { return k.text === "Account: user@example.com" }), "Account: line")
    Assert.equal(buttons(c).map(function(b) { return b.text }).join("|"),
      "Open Tresorit|Sign out|Unlink device…", "the same three buttons")
    Assert.deepEqual(items(c), ["account:openApp"], "the cursor skips sign out and unlink")
    Assert.ok(buttonLabelled(c, "Open Tresorit").enabled)
    Assert.ok(!buttonLabelled(c, "Sign out").enabled, "Sign out disabled")
    Assert.ok(!buttonLabelled(c, "Unlink device…").enabled, "Unlink disabled")

    buttonLabelled(c, "Sign out").clicked()
    buttonLabelled(c, "Unlink device…").clicked()
    footer(c).press("signOut")
    footer(c).press("unlink")
    footer(c).activate({ section: "footer", id: "account", part: "unlink" }, {})
    c.showCursorAt({ section: "footer", id: "account" })
    Assert.equal(at(c), "footer:account:openApp")
    c.handleMove(1, 0)
    Assert.equal(at(c), "footer:account:openApp", "nothing else to move to")
    enter(c)
    c.handleActivate(0)  // Space
    Assert.deepEqual(names(c), ["openApp()", "openApp()"], "only Open Tresorit acts")
  }

  function test_paused_reasons_show_on_hover() {
    var c = make({ phase: "stopped", running: false })
    var signOut = reasonFor(c, "Sign out")
    var unlink = reasonFor(c, "Unlink device…")
    Assert.ok(signOut && unlink, "hover areas over the disabled buttons")
    Assert.equal(signOut.text, "Resume syncing to sign out")
    Assert.equal(unlink.text, "Resume syncing to unlink this device")
    Assert.equal(signOut.hover.acceptedButtons, Qt.NoButton, "takes no clicks")
    Assert.equal(reasonFor(c, "Open Tresorit"), null, "Open Tresorit needs no reason")
  }

  function test_paused_cursor_starts_on_the_switch() {
    var c = make({ phase: "stopped", running: false })
    c.handleMove(0, 1)  // the first key only shows the cursor
    Assert.equal(at(c), "header:hero:switch")
    c.handleMove(0, 1)
    Assert.equal(at(c), "footer:account:openApp", "no resume button in between")
  }

  function test_resume_brings_controls_back() {
    var c = make({ phase: "stopped", running: false })
    c.service.startDaemon()
    Assert.deepEqual(items(c), ["account:openApp,signOut,unlink"])
    Assert.equal(reasonFor(c, "Sign out"), null)
    Assert.ok(buttonLabelled(c, "Unlink device…").enabled)
  }

  function test_restricted_offers_everything() {
    var c = make({ phase: "restricted", restrictionState: "Restricted" })
    Assert.deepEqual(items(c), ["account:openApp,signOut,unlink"])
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
    Assert.equal(buttons(c).length, 1)
    Assert.ok(Math.abs(buttons(c)[0].width - footer(c).width) < 0.5, "one button takes the full width")
    c.service.appPath = ""
    Assert.deepEqual(items(c), [], "nothing to focus without appPath")
  }

  function test_open_app_needs_app_path() {
    var c = make({ appPath: "" })
    Assert.deepEqual(items(c), ["account:signOut,unlink"])
    Assert.equal(buttons(c).length, 2)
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
    var label = find(footer(c), function(k) { return k.text === "Account: <b>user</b>@example.com" })
    Assert.ok(label, "account shown as it is")
    Assert.equal(label.textFormat, Text.PlainText)
    Assert.equal(label.elide, Text.ElideMiddle)
  }
}
