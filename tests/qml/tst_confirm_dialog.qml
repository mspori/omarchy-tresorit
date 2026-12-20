import QtQuick
import qs.Commons
import "Assert.js" as Assert
import "../../Model.js" as Model

// The confirmation dialog in ui/PanelContent.qml (contracts §3, §12): the
// five kinds, keys from both the catcher API (handleMove/handleReturn/
// handleActivate/handleClose) and raw events (handleKey), which button each
// kind starts on, labels that fit ConfirmDialog's fixed buttons, untrusted
// text shown literally, and focus and cursor given back after it closes.
TestCase {
  id: root

  property var made: []

  readonly property string markup: '<b>Q4</b> & "Plans" %2 &lt;i&gt;'

  function rows() {
    return [
      { id: "Documents", name: "Documents", synced: true, syncPath: "/home/u/Tresorit/Documents", pending: "",
        defaultPath: "/home/u/Tresorit/Documents", transfer: { status: "idle", filesLeft: 0, errors: 0 } },
      { id: "Photos", name: "Photos", synced: true, syncPath: "/home/u/Tresorit/Photos", pending: "",
        defaultPath: "/home/u/Tresorit/Photos", transfer: { status: "idle", filesLeft: 0, errors: 0 } },
      { id: "Markup", name: root.markup, synced: false, linkedPath: "/home/u/" + root.markup, pending: "" }
    ]
  }

  function make(serviceProps) {
    var sc = Qt.createComponent("../../tools/preview/FakeService.qml")
    Assert.equal(sc.status, Component.Ready, sc.errorString())
    var props = { tresors: rows(), totals: { filesLeft: 0, errors: 0, syncedCount: 2, tresorCount: 3 } }
    for (var k in serviceProps || {}) props[k] = serviceProps[k]
    var service = sc.createObject(root)
    for (var key in props) service[key] = props[key]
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

  function names(c) {
    return c.service.calls.map(function(call) { return call.name })
  }

  function at(c) {
    return c.cursor ? c.cursor.section + ":" + c.cursor.id + ":" + c.cursor.part : "none"
  }

  function key(k, text, repeat) {
    return { key: k, text: text || "", modifiers: 0, accepted: false, isAutoRepeat: !!repeat }
  }

  // The dialog's message without the invisible break opportunities.
  function shown(c) {
    return c.dialog.message.split(String.fromCharCode(0x200B)).join("")
  }

  function enter(c) {
    c.handleReturn()
    c.handleActivate(0)
  }

  // One way to raise each kind on the fake.
  function raise(c, kind) {
    if (kind === "merge-folder") {
      c.service.pendingConfirmation = { kind: "merge-folder", action: "sync-enable", tresorId: "Markup",
        tresorName: root.markup, path: "/home/u/Tresorit/Markup", entryCount: 3, args: {} }
    } else if (kind === "move-folder") c.service.moveSync("Photos", "/home/u/Elsewhere")
    else if (kind === "forget-folder") c.service.forgetFolder("Markup")
    else if (kind === "sign-out") c.service.signOut()
    else if (kind === "unlink-device") c.service.unlinkDevice()
    Assert.ok(c.dialogOpen, kind + " opens the dialog")
  }

  readonly property var kinds: ["merge-folder", "move-folder", "forget-folder", "sign-out", "unlink-device"]

  function test_default_button_per_kind() {
    for (var i = 0; i < kinds.length; i++) {
      var c = make()
      raise(c, kinds[i])
      var expected = kinds[i] === "unlink-device" ? 0 : 1
      Assert.equal(c.dialog.selectedIndex, expected, kinds[i] + " default button")
      enter(c)
      Assert.ok(!c.dialogOpen, kinds[i] + " closed by Return")
      Assert.equal(names(c).pop(), expected === 0 ? "cancelPending" : "confirmPending", kinds[i] + " Return")
    }
  }

  function test_unlink_return_cancels_then_left_confirms() {
    var c = make()
    c.service.unlinkDevice()
    enter(c)
    Assert.deepEqual(names(c), ["unlinkDevice", "cancelPending"], "Return on the default backs out")
    Assert.ok(c.service.authenticated, "still signed in")
    c.service.unlinkDevice()
    Assert.equal(c.dialog.selectedIndex, 0, "starts on Cancel again")
    c.handleMove(1, 0)
    Assert.equal(c.dialog.selectedIndex, 1)
    enter(c)
    Assert.deepEqual(names(c), ["unlinkDevice", "cancelPending", "unlinkDevice", "confirmPending"])
  }

  function test_catcher_keys() {
    var c = make()
    raise(c, "move-folder")
    c.handleMove(-1, 0)
    Assert.equal(c.dialog.selectedIndex, 0, "Left switches to Cancel")
    c.handleMove(0, 1)
    Assert.equal(c.dialog.selectedIndex, 0, "Up/Down do nothing")
    c.handleMove(1, 0)
    Assert.equal(c.dialog.selectedIndex, 1, "Right back to Confirm")
    c.handleMove(1, 0)
    enter(c)
    Assert.deepEqual(names(c), ["moveSync", "cancelPending"], "Return activates the selected button")
    raise(c, "sign-out")
    var closed = 0
    c.closeRequested.connect(function() { closed++ })
    c.handleClose()
    Assert.ok(!c.dialogOpen)
    Assert.equal(closed, 0, "Esc only closes the dialog")
    Assert.deepEqual(names(c), ["moveSync", "cancelPending", "signOut", "cancelPending"])
  }

  function test_raw_keys() {
    var c = make()
    raise(c, "forget-folder")
    Assert.ok(c.handleKey(key(Qt.Key_Left)))
    Assert.equal(c.dialog.selectedIndex, 0)
    Assert.ok(c.handleKey(key(Qt.Key_Right)))
    Assert.equal(c.dialog.selectedIndex, 1)
    Assert.ok(c.handleKey(key(Qt.Key_Return)))
    Assert.deepEqual(names(c), ["forgetFolder", "confirmPending"])
    raise(c, "unlink-device")
    Assert.ok(c.handleKey(key(Qt.Key_Return)))
    Assert.deepEqual(names(c).slice(2), ["unlinkDevice", "cancelPending"], "Return on Cancel")
    raise(c, "sign-out")
    Assert.ok(c.handleKey(key(Qt.Key_Escape)))
    Assert.deepEqual(names(c).slice(4), ["signOut", "cancelPending"], "Esc cancels")
    raise(c, "sign-out")
    Assert.ok(!c.handleKey(key(Qt.Key_R, "r")), "other keys are not taken by the dialog")
    Assert.ok(c.dialogOpen)
    Assert.deepEqual(names(c).slice(6), ["signOut"], "R doesn't refresh under the dialog")
  }

  function test_replaced_confirmation_resets_default() {
    var c = make()
    raise(c, "sign-out")
    c.handleMove(-1, 0)
    Assert.equal(c.dialog.selectedIndex, 0)
    c.service.unlinkDevice()  // replaces it without closing
    Assert.equal(c.dialog.selectedIndex, 0, "unlink starts on Cancel")
    c.handleMove(1, 0)
    raise(c, "move-folder")
    Assert.equal(c.dialog.selectedIndex, 1, "move starts on Confirm")
  }

  function test_labels_fit_buttons() {
    var metrics = Qt.createQmlObject("import QtQuick; TextMetrics {}", root)
    made.push(metrics)
    metrics.font.family = Style.font.family
    metrics.font.pixelSize = Style.font.caption
    // ConfirmDialog's buttons are Style.space(88) wide and don't grow.
    var room = Style.space(88) - Style.space(8)
    var c = make()
    var labels = [c.strings.t("action.cancel")]
    for (var i = 0; i < kinds.concat(["unknown"]).length; i++) {
      var t = Model.confirmationText({ kind: kinds.concat(["unknown"])[i] }, c.strings.t, c.strings.tn)
      labels.push(t.confirmLabel)
    }
    for (var j = 0; j < labels.length; j++) {
      Assert.ok(labels[j] !== "" && labels[j].indexOf("confirm.") !== 0, "translated: " + labels[j])
      metrics.text = labels[j]
      Assert.ok(metrics.advanceWidth <= room, labels[j] + " is " + metrics.advanceWidth + " px, room " + room)
    }
  }

  function test_untrusted_text_shown_literally() {
    var c = make()
    raise(c, "forget-folder")
    var msg = shown(c)
    Assert.ok(msg.indexOf(root.markup) >= 0, "tresor name as is: " + msg)
    Assert.ok(msg.indexOf("/home/u/" + root.markup) >= 0, "path as is: " + msg)
    Assert.ok(msg.indexOf("Forget this tresor's folder?\n\n") === 0, "title paragraph first")
    Assert.equal(msg.indexOf("&amp;"), -1, "not escaped")
    c.service.cancelPending()
    raise(c, "merge-folder")
    Assert.ok(shown(c).indexOf(root.markup) >= 0)
    Assert.ok(shown(c).indexOf("3 items") >= 0, c.dialog.message)
  }

  function test_focus_back_to_key_target_and_cursor_kept() {
    var c = make()
    var catcher = Qt.createQmlObject("import QtQuick; Item { focus: true }", c)
    made.push(catcher)
    c.keyTarget = catcher
    catcher.forceActiveFocus()
    c.showCursorAt({ section: "rows", id: "Photos" })
    c.handleText(".", 0)
    c.service.forgetFolder("Photos")
    Assert.ok(!catcher.activeFocus, "dialog took the focus")
    Assert.ok(c.dialog.activeFocus)
    c.handleClose()
    Assert.ok(catcher.activeFocus, "focus back on the catcher")
    // `.` put the cursor on the strip's first action (T41); it stays there.
    Assert.equal(at(c), "rows:Photos:open", "cursor where it was when the dialog opened")
    Assert.equal(c.expandedTresorId, "Photos", "its actions still open")

    c.showCursorAt({ section: "footer", id: "account" })
    var footerPos = at(c)
    c.service.signOut()
    c.handleClose()
    Assert.ok(catcher.activeFocus)
    Assert.equal(at(c), footerPos, "cursor back on the footer button")
  }

  function test_focus_back_to_previous_item() {
    var c = make()
    var catcher = Qt.createQmlObject("import QtQuick; Item {}", c)
    var field = Qt.createQmlObject("import QtQuick; Item {}", c)
    made.push(catcher, field)
    c.keyTarget = catcher
    field.forceActiveFocus()
    c.service.signOut()
    c.service.cancelPending()
    Assert.ok(field.activeFocus, "the item that had the focus gets it back")
    field.forceActiveFocus()
    c.service.signOut()
    field.visible = false
    c.service.cancelPending()
    Assert.ok(catcher.activeFocus, "a hidden item can't: the key target takes it")
  }

  // Repro from review: confirming sign-out puts the cursor on the pause
  // switch; a fast second Enter must not stop the daemon.
  function test_double_enter_confirms_once(done) {
    var c = make()
    c.showCursorAt({ section: "footer", id: "account" })
    c.service.signOut()
    enter(c)
    Assert.ok(!c.dialogOpen)
    enter(c)
    c.handleActivate(0)  // Space
    Assert.ok(c.handleKey(key(Qt.Key_Return)), "raw Return swallowed too")
    Assert.deepEqual(names(c), ["signOut", "confirmPending"], "the second Enter didn't reach the panel")
    delay(c.activationGuardMs + 100, done, function() {
      enter(c)
      // Now the cursor is on the pause switch (signed out), and Enter flips it.
      Assert.equal(names(c)[2], "toggleDaemon", "Enter works again after the pause: " + names(c).join(","))
      done()
    })
  }

  function test_confirmation_withdrawn_then_enter(done) {
    var c = make()
    c.showCursorAt({ section: "rows", id: "Photos" })
    c.service.forgetFolder("Photos")
    c.service.pendingConfirmation = null  // the service drops it (e.g. the tresor went away)
    Assert.ok(!c.dialogOpen)
    enter(c)
    Assert.deepEqual(names(c), ["forgetFolder"], "Enter calls nothing")
    delay(c.activationGuardMs + 100, done, function() {
      enter(c)
      Assert.deepEqual(names(c), ["forgetFolder", "openTresor"], "then opens the row under the cursor")
      done()
    })
  }

  function test_held_key_repeat_blocked_until_fresh_press(done) {
    var c = make()
    c.showCursorAt({ section: "rows", id: "Photos" })
    c.service.forgetFolder("Photos")
    Assert.ok(c.handleKey(key(Qt.Key_Escape)))
    delay(c.activationGuardMs + 100, done, function() {
      Assert.ok(c.handleKey(key(Qt.Key_Return, "", true)), "repeat swallowed")
      Assert.deepEqual(names(c), ["forgetFolder", "cancelPending"])
      Assert.ok(c.handleKey(key(Qt.Key_Return)))
      Assert.deepEqual(names(c), ["forgetFolder", "cancelPending", "openTresor"], "a fresh press works")
      Assert.ok(c.handleKey(key(Qt.Key_Return, "", true)))
      Assert.equal(names(c).length, 4, "repeats of a fresh press aren't blocked")
      done()
    })
  }

  // A long unbroken name and path wrap inside the card, and the panel grows
  // so the card fits.
  function test_long_text_fits(done) {
    var c = make()
    var name = "Quarterly-Financial-Reports-And-Board-Presentations-For-The-Whole-Organisation-2026"
    c.service.pendingConfirmation = { kind: "forget-folder", action: "forget", tresorId: "x", tresorName: name,
      path: "/home/u/Archive/" + name + "/" + name, entryCount: 0, args: {} }
    var shortHeight = 0
    waitFor(function() { return c.dialogCardHeight > 0 }, done, function() {
      Assert.ok(shown(c).indexOf(name.slice(0, 59) + "\u2026") >= 0, "name cut")
      Assert.ok(shown(c).indexOf(name + "/" + name) >= 0, "path whole")
      Assert.ok(c.implicitHeight >= c.dialogCardHeight + 32, c.implicitHeight + " vs card " + c.dialogCardHeight)
      shortHeight = c.dialogCardHeight
      c.service.cancelPending()
      Assert.equal(c.dialogCardHeight, 0)
      c.service.signOut()
      waitFor(function() { return c.dialogCardHeight > 0 }, done, function() {
        Assert.ok(c.dialogCardHeight < shortHeight, "a short message makes a smaller card")
        done()
      })
    })
  }
}
