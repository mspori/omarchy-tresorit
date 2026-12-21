import QtQuick
import qs.Commons
import qs.Commons as Commons
import "../../ui"
import "../../tools/preview"
import "Assert.js" as Assert

// ui/StatusHero.qml: the meta in sentence case; lastError only in the phases
// with the lists; a notice in place of the meta; the switch position, busy
// state and hiding; the progress caption only when the meta doesn't already
// give the count.
TestCase {
  id: root

  timeout: 10000

  Item {
    id: host
    width: 380
    height: 200
  }

  FakeService { id: fake }

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("../..") + "i18n" }

  Component {
    id: heroComponent
    StatusHero { width: 380 }
  }

  property var created: []

  function make(phase) {
    var hero = heroComponent.createObject(host, { service: fake, strings: strings, phase: phase })
    Assert.ok(hero, "StatusHero created")
    created.push(hero)
    return hero
  }

  function find(item, pred) {
    var kids = item.children || []
    for (var i = 0; i < kids.length; i++) {
      if (pred(kids[i])) return kids[i]
      var found = find(kids[i], pred)
      if (found) return found
    }
    return null
  }

  function progressOf(hero) {
    return find(hero, function(k) { return k.showCaption !== undefined && k.captionText !== undefined })
  }

  function cleanup() {
    for (var i = 0; i < created.length; i++) created[i].destroy()
    created = []
    fake.phase = "idle"
    fake.lastError = null
    fake.notice = null
    fake.pendingAction = ""
    fake.busy = false
    fake.running = true
    fake.progress = -1
    fake.totals = { filesLeft: 0, errors: 0, syncedCount: 0, tresorCount: 0 }
  }

  function test_meta_sentence_case() {
    var hero = make("unavailable")
    Assert.equal(hero.metaText, "Can't reach Tresorit")
    var meta = find(hero, function(k) { return k.text === "Can't reach Tresorit" })
    Assert.ok(meta, "meta shown as is, not uppercased")
  }

  function test_last_error_only_with_lists() {
    fake.lastError = { messageKey: "", message: "<b>Timed out</b>", detail: "" }
    var setupPhases = ["unavailable", "notInstalled", "stopped", "signedOut"]
    var plain = ["Can't reach Tresorit", "Not installed", "Paused", "Signed out"]
    for (var i = 0; i < setupPhases.length; i++)
      Assert.equal(make(setupPhases[i]).metaText, plain[i], setupPhases[i])
    var listPhases = ["restricted", "error", "syncing", "idle"]
    for (var j = 0; j < listPhases.length; j++) {
      var hero = make(listPhases[j])
      Assert.equal(hero.metaText, "<b>Timed out</b>", listPhases[j])
      Assert.ok(hero.metaUrgent, listPhases[j] + " urgent")
    }
  }

  function test_notice_replaces_meta() {
    fake.notice = { messageKey: "notice.none", message: "Link copied" }
    var hero = make("idle")
    Assert.equal(hero.metaText, "Link copied")
    Assert.ok(!hero.metaUrgent, "notice is not urgent")
  }

  function test_switch() {
    Assert.ok(!make("unavailable").hasSwitch, "no switch when unreachable")
    Assert.ok(!make("notInstalled").hasSwitch, "no switch when not installed")
    Assert.ok(!make("loading").hasSwitch, "no switch while loading")
    var idle = make("idle")
    Assert.ok(idle.hasSwitch && idle.switchOn && !idle.switchBusy, "idle: on")
    fake.running = false
    var stopped = make("stopped")
    Assert.ok(stopped.hasSwitch && !stopped.switchOn, "stopped: off")
    fake.pendingAction = "starting"
    Assert.ok(stopped.switchOn && stopped.switchBusy, "starting: on and busy")
    Assert.equal(stopped.metaText, "Starting sync…")
    var before = fake.calls.length
    stopped.activate({ section: "header", part: "switch" }, { toggle: true })
    Assert.equal(fake.calls.length, before, "busy switch ignores activation")
    fake.pendingAction = ""
    stopped.activate({ section: "header", part: "switch" }, { toggle: true })
    Assert.equal(fake.calls[fake.calls.length - 1].name, "startDaemon")
  }

  function test_caption_only_when_meta_lacks_count() {
    fake.totals = { filesLeft: 12, errors: 0, syncedCount: 3, tresorCount: 5 }
    fake.progress = 0.5
    var hero = make("syncing")
    var bar = progressOf(hero)
    Assert.ok(bar && bar.visible, "bar shown while syncing")
    Assert.ok(hero.metaShowsFilesLeft, "meta says Syncing 12 files")
    Assert.equal(bar.captionText, "", "no repeated count")
    fake.lastError = { messageKey: "", message: "Something failed", detail: "" }
    Assert.ok(!hero.metaShowsFilesLeft, "the error took the meta")
    Assert.equal(bar.captionText, "12 files left")
    fake.lastError = null
    fake.progress = -1
    Assert.ok(!bar.visible, "no bar without a known progress")
  }

  // T56: pausing closes the Tresorit app; the switch's tooltip says so.
  function test_switch_tooltip_warns_that_pausing_closes_the_app() {
    var running = make("idle")
    var sw = find(running, function(k) { return k.tooltip !== undefined && k.hint !== undefined })
    Assert.ok(sw, "switch found")
    Assert.equal(sw.tooltip, "Pause syncing. This also closes the Tresorit app")
    Assert.equal(sw.hint, "Pause syncing", "accessible name stays short")
    var paused = make("stopped")
    var sw2 = find(paused, function(k) { return k.tooltip !== undefined && k.hint !== undefined })
    Assert.ok(paused.hasSwitch && !paused.switchOn && !paused.switchBusy, "off and usable while paused")
    Assert.equal(sw2.tooltip, "Resume syncing")
  }
}
