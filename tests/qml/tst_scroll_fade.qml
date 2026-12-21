import QtQuick
import qs.Commons
import "Assert.js" as Assert

// ui/PanelContent.qml's edge fades (handoff T59): a list that scrolls shows
// a soft fade at each edge with more rows past it, on both tabs. The fades
// follow the cursor's scrolling, take no input, and appear at once with
// reduced motion. They are about a row tall (T62), so some fade shows even
// when the edge falls in the gap between two rows, and the cursor keeps the
// focused row clear of them.
TestCase {
  id: root

  property var made: []

  function many(count) {
    var list = []
    for (var i = 0; i < count; i++) {
      var id = "T" + (i < 10 ? "0" : "") + i
      list.push({ id: id, name: id, synced: false, pending: "", canEnable: true,
        defaultPath: "/home/u/Tresorit/" + id })
    }
    return list
  }

  function recent(count) {
    var list = []
    for (var i = 0; i < count; i++) {
      var key = "r" + (i < 10 ? "0" : "") + i
      list.push({ key: key, tresorId: "Documents", tresorName: "Documents", name: key + ".txt", folder: "",
        path: "/home/u/Tresorit/Documents/" + key + ".txt", modifiedTs: 1000 - i, sizeBytes: 1 })
    }
    return list
  }

  function make(serviceProps) {
    var sc = Qt.createComponent("../../tools/preview/FakeService.qml")
    Assert.equal(sc.status, Component.Ready, sc.errorString())
    var props = { tresors: many(3), totals: { filesLeft: 0, errors: 0, syncedCount: 0, tresorCount: 3 } }
    for (var k in serviceProps || {}) props[k] = serviceProps[k]
    var service = sc.createObject(root)
    for (var key in props) service[key] = props[key]
    var cc = Qt.createComponent("../../ui/PanelContent.qml")
    Assert.equal(cc.status, Component.Ready, cc.errorString())
    var content = cc.createObject(root, { service: service, width: 380, maxHeight: 400 })
    Assert.ok(content, "PanelContent created")
    made.push(content, service)
    return content
  }

  function cleanup() {
    Style.reduceMotion = false
    for (var i = 0; i < made.length; i++) made[i].destroy()
    made = []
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

  function fadeAbove(c) { return find(c, "scrollFadeTop") }
  function fadeBelow(c) { return find(c, "scrollFadeBottom") }
  function shown(fade) { return fade.visible && fade.opacity === 1 }
  function hidden(fade) { return !fade.visible && fade.opacity === 0 }
  function laidOut(c) { return c.panelFlick.height > 0 && c.panelFlick.contentHeight > 0 }

  function test_short_list_has_no_fades(done) {
    var c = make()
    waitFor(function() { return laidOut(c) }, done, function() {
      Assert.ok(!c.moreAbove && !c.moreBelow, "everything fits")
      Assert.ok(hidden(fadeAbove(c)) && hidden(fadeBelow(c)), "no fades")
      done()
    })
  }

  // The 15-tresor case from the live test: the bottom fade shows there is
  // more; the cursor walking down moves it to the top.
  function test_long_list_fades_follow_cursor(done) {
    var c = make({ tresors: many(15) })
    waitFor(function() { return laidOut(c) && shown(fadeBelow(c)) }, done, function() {
      Assert.ok(c.moreBelow, "more below")
      Assert.ok(!c.moreAbove && hidden(fadeAbove(c)), "nothing above at the start")
      Assert.ok(c.panelFlick.contentHeight > c.panelFlick.height, "the list scrolls")
      c.showCursorAt({ section: "rows", id: "T14" })
      waitFor(function() { return shown(fadeAbove(c)) && hidden(fadeBelow(c)) }, done, function() {
        Assert.ok(c.moreAbove && !c.moreBelow, "at the end: only above")
        c.showCursorAt({ section: "rows", id: "T07" })
        waitFor(function() { return c.panelFlick.contentY > 0 }, done, function() {
          c.handleMove(0, -40)  // up to the header: the list's top again
          waitFor(function() { return hidden(fadeAbove(c)) && shown(fadeBelow(c)) }, done)
        })
      })
    })
  }

  // The fades cover rows (and their switches at the right edge) but take no
  // clicks or wheel: no input handlers, nothing to grab the pointer.
  function test_fades_take_no_input(done) {
    var c = make({ tresors: many(15) })
    waitFor(function() { return shown(fadeBelow(c)) }, done, function() {
      Assert.equal(fadeAbove(c).children.length, 0, "top fade has no children (no MouseArea)")
      Assert.equal(fadeBelow(c).children.length, 0, "bottom fade has no children (no MouseArea)")
      Assert.ok(fadeBelow(c).height <= c.panelFlick.height / 3 + 0.5, "at most a third of the list")
      // The row under the bottom fade still answers a click.
      var flick = c.panelFlick
      var body = flick.contentItem.children[0].item
      var probe = fadeBelow(c).mapToItem(flick.contentItem, fadeBelow(c).width - 20, fadeBelow(c).height / 2)
      var hit = flick.contentItem.childAt(probe.x, probe.y)
      Assert.ok(hit !== null && hit !== fadeBelow(c), "the list is what lies under the fade")
      Assert.ok(body, "list loaded")
      done()
    })
  }

  // About one row tall: wherever the edge falls, part of a row lies under
  // the fade's denser half. The focused row at an edge stays out of it.
  function test_fade_about_a_row_and_cursor_clear(done) {
    var c = make({ tresors: many(15) })
    waitFor(function() { return shown(fadeBelow(c)) }, done, function() {
      var flick = c.panelFlick
      var body = flick.contentItem.children[0].item
      var first = body.cursorTarget("T01")
      var second = body.cursorTarget("T02")
      var rowH = first.height
      var gap = second.y - (first.y + first.height)
      Assert.ok(c.scrollFadeHeight >= rowH * 0.75, "about a row: fade " + c.scrollFadeHeight + ", row " + rowH)
      Assert.ok(c.scrollFadeHeight * 0.35 > gap, "the dense part is wider than the gap between rows")
      c.showCursorAt({ section: "rows", id: "T07" })
      c.handleMove(0, 1)
      c.handleMove(0, 1)
      waitFor(function() { return flick.contentY > 0 }, done, function() {
        var item = body.cursorTarget(c.cursor.id)
        var bottom = item.mapToItem(flick.contentItem, 0, 0).y + item.height
        Assert.ok(bottom <= flick.contentY + flick.height - c.scrollFadeHeight + 0.5,
          "the focused row is above the bottom fade")
        done()
      })
    })
  }

  function test_activity_list_fades(done) {
    var c = make({ recentFiles: recent(20) })
    c.initialTab = "activity"
    waitFor(function() { return laidOut(c) && shown(fadeBelow(c)) }, done, function() {
      Assert.ok(hidden(fadeAbove(c)))
      c.showCursorAt({ section: "files", id: "recent:r19" })
      waitFor(function() { return shown(fadeAbove(c)) && hidden(fadeBelow(c)) }, done)
    })
  }

  function test_reduced_motion_is_instant(done) {
    Style.reduceMotion = true
    var c = make({ tresors: many(15) })
    Assert.equal(c.scrollFadeMs, 0, "no fade animation")
    waitFor(function() { return c.moreBelow }, done, function() {
      // With a zero duration the opacity is already there when moreBelow flips.
      Assert.equal(fadeBelow(c).opacity, 1)
      Style.reduceMotion = false
      Assert.ok(c.scrollFadeMs > 0 && c.scrollFadeMs < 300, "short ease-out otherwise: " + c.scrollFadeMs)
      done()
    })
  }
}
