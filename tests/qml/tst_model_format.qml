import QtQuick
import Quickshell
import qs.Commons as Commons
import "../../Model.js" as Model
import "Assert.js" as Assert

// Model.js runs in Qt's JS engine, not only in node: String.fromCodePoint and
// the code-point split in elidePathMiddle work there, the shell's lookups plug in,
// and a date marker formats with the shell locale as Model.js documents.
// Full behaviour is covered by tests/js/test_model_format.js.
TestCase {
  id: root

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("../..") + "i18n" }

  function test_glyphs_and_elision() {
    Assert.equal(Model.fileGlyph("a.PNG").codePointAt(0), 0xF021F)
    Assert.equal(Model.fileGlyph("README").codePointAt(0), 0xF0214)
    Assert.equal(Model.elidePathMiddle("📁📁📁📁📁📁", 3), "📁…📁")
  }

  function test_shell_lookups() {
    var now = Date.UTC(2026, 5, 15, 12, 0, 0)
    var f = Commons.I18n.formatNumber
    Assert.equal(Model.relativeTime(now / 1000 - 30, now, strings.tn, strings.t, f), "Just now")
    Assert.equal(Model.relativeTime(now / 1000 - 300, now, strings.tn, strings.t, f), "5 min ago")
    Assert.equal(Model.relativeTime(now / 1000 - 86400, now, strings.tn, strings.t, f), "1 day ago")
    Assert.equal(Model.relativeTime(now / 1000 - 3 * 86400, now, strings.tn, strings.t, f), "3 days ago")
    Assert.equal(Model.relativeTime(0, now, strings.tn, strings.t, f), "Unknown time")
    Assert.equal(Model.formatBytes(1500, f), "1.5 KB")
  }

  function test_date_marker_formats_in_qml() {
    var now = Date.UTC(2026, 5, 15, 12, 0, 0)
    var when = Model.relativeTime(now / 1000 - 30 * 86400, now)
    Assert.ok(Model.isDateMarker(when))
    var text = when.date.toLocaleDateString(Qt.locale(Commons.I18n.formatLocale), Locale.ShortFormat)
    Assert.ok(text.length > 0, "formatted date")
  }
}
