import QtQuick
import Quickshell
import qs.Commons as Commons
import "../../Model.js" as Model
import "Assert.js" as Assert

// The display half of Model.js in Qt's JS engine with the shell's lookups:
// plural and plain entries come from en.json, placeholders fill in one pass,
// and names sort as in node. Full behaviour is covered by
// tests/js/test_model_display.js.
TestCase {
  id: root

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("../..") + "i18n" }

  function test_hero_and_tooltip() {
    var f = Commons.I18n.formatNumber
    Assert.equal(Model.heroMeta({ phase: "syncing", hasSnapshot: true, totals: { filesLeft: 1 } }, strings.t, strings.tn, f).text, "Syncing 1 file")
    Assert.equal(Model.heroMeta({ phase: "error", hasSnapshot: true, totals: { filesLeft: 12, errors: 2 } }, strings.t, strings.tn, f).text,
      "Syncing 12 files · 2 errors")
    Assert.equal(Model.heroMeta({ phase: "restricted", hasSnapshot: true, restrictionState: "<b>%2</b>" }, strings.t, strings.tn, f).text,
      "Your Tresorit account is restricted. Open Tresorit to see why.")
    Assert.equal(Model.heroMeta({ phase: "syncing", hasSnapshot: true, totals: { filesLeft: 0 } }, strings.t, strings.tn, f).text, "Syncing…")
    Assert.equal(Model.heroMeta({ phase: "idle", hasSnapshot: true, lastError: { messageKey: "error.not.inCatalog", message: "Fallback" } },
      strings.t, strings.tn, f).text, "Fallback")
    Assert.equal(Model.tooltip({ phase: "stopped" }, strings.t, strings.tn, f), "Tresorit: paused")
    Assert.equal(Model.iconStatus("signedOut"), "signedOut")
  }

  function test_rows_and_confirmations() {
    var f = Commons.I18n.formatNumber
    var rows = [
      { id: "b", name: "beta", synced: false, pending: "enabling" },
      { id: "a", name: "Alpha", synced: true, syncPath: "/home/u/Work/A", usesDefaultPath: false,
        transfer: { status: "syncing", filesLeft: 3, errors: 0 } },
      { id: "z", name: "zeta", synced: false }
    ]
    var groups = Model.tresorGroups(rows)
    Assert.equal(groups.synced.map(function(r) { return r.name }).join(","), "Alpha,beta")
    Assert.equal(Model.tresorMeta(rows[1], "/home/u", strings.t, strings.tn, f).text, "~/Work/A · 3 files left")
    Assert.equal(Model.tresorMeta(rows[2], "/home/u", strings.t, strings.tn, f).text, "Not on this device")
    var c = Model.confirmationText({ kind: "merge-folder", tresorName: "Docs", path: "/home/u/D", entryCount: 2 },
      strings.t, strings.tn, f, "/home/u")
    // Names and paths carry invisible break opportunities (U+200B).
    Assert.equal(c.message.split(String.fromCharCode(0x200B)).join(""), "Docs will sync to ~/D. Files go directly into this folder. The 2 items already in it stay and are uploaded too.")
    Assert.ok(Model.confirmationText({ kind: "unlink-device" }, strings.t, strings.tn, f).destructive)
  }
}
