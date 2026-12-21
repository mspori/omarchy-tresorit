const assert = require("node:assert/strict")
const Model = require("../../Model.js")

// ---------------------------------------------------------------------------
// relativeTime

const NOW = Date.UTC(2026, 5, 15, 12, 0, 0) // ms
const nowSec = NOW / 1000
const ago = (sec) => Model.relativeTime(nowSec - sec, NOW)

assert.equal(ago(0), "Just now")
assert.equal(ago(59), "Just now")
// Mid-line ("Documents · just now") it's lowercase, from its own key; the
// other forms are the same either way.
{
  const ts = NOW / 1000 - 30
  assert.equal(Model.relativeTime(ts, NOW, undefined, undefined, undefined, true), "just now")
  assert.equal(Model.relativeTime(ts - 300, NOW, undefined, undefined, undefined, true), "5 min ago")
  const asked = []
  Model.relativeTime(ts, NOW, undefined, (key, english) => { asked.push(key); return english }, undefined, true)
  assert.deepEqual(asked, ["time.justNowInline"])
  assert.equal(require("../../i18n/en.json")["time.justNowInline"], "just now")
}
assert.equal(ago(60), "1 min ago")
assert.equal(ago(5 * 60), "5 min ago")
assert.equal(ago(59 * 60 + 59), "59 min ago")
assert.equal(ago(60 * 60), "1 h ago")
assert.equal(ago(3 * 3600), "3 h ago")
assert.equal(ago(23 * 3600 + 3599), "23 h ago")
assert.equal(ago(24 * 3600), "1 day ago")
assert.equal(ago(2 * 86400), "2 days ago")
assert.equal(ago(6 * 86400 + 86399), "6 days ago")

// A week and more: a date marker that QML formats with the shell locale.
for (const sec of [7 * 86400, 30 * 86400, 400 * 86400]) {
  const marker = ago(sec)
  assert.ok(Model.isDateMarker(marker), "date marker for " + sec + " s")
  assert.equal(marker.date.getTime(), (nowSec - sec) * 1000)
}
assert.equal(Model.isDateMarker("Just now"), false)
assert.equal(Model.isDateMarker(null), false)
assert.equal(Model.isDateMarker({ date: "2026-01-01" }), false)

// Future: up to an hour of clock skew is "Just now", further out shows the date.
assert.equal(ago(-1), "Just now")
assert.equal(ago(-61), "Just now")
assert.equal(ago(-3600), "Just now")
assert.ok(Model.isDateMarker(ago(-3601)))
assert.ok(Model.isDateMarker(ago(-86400 * 3)))

// Fractional seconds and numeric strings.
assert.equal(Model.relativeTime(nowSec - 90.7, NOW), "1 min ago")
assert.equal(Model.relativeTime(String(nowSec - 120), NOW), "2 min ago")

// Beyond the range of a JS Date (8.64e15 ms): "Unknown time", never an
// Invalid Date marker.
assert.ok(Model.isDateMarker(Model.relativeTime(8.64e12, NOW)))
assert.equal(Model.relativeTime(8.64e12 + 1, NOW), "Unknown time")
assert.equal(Model.relativeTime(1e300, NOW), "Unknown time")

// Invalid input.
for (const bad of [undefined, null, 0, -5, NaN, Infinity, "", "  ", "abc", {}, [], true]) {
  assert.equal(Model.relativeTime(bad, NOW), "Unknown time", "invalid: " + String(bad))
}

// nowMs defaults to the clock.
assert.equal(Model.relativeTime(Date.now() / 1000 - 10), "Just now")
assert.equal(Model.relativeTime(Date.now() / 1000 - 10, null), "Just now")

// Lookups: keys, counts and the formatter reach the injected functions.
const calls = []
const tr = (key, fallback) => { calls.push(["t", key]); return "T:" + key }
const trn = (key, count, fallback) => { calls.push(["tn", key, count, fallback]); return "[" + key + "] %1 %1" }
const fmt = (v) => "<" + v + ">"
assert.equal(Model.relativeTime(nowSec - 10, NOW, trn, tr, fmt), "T:time.justNow")
assert.equal(Model.relativeTime(0, NOW, trn, tr, fmt), "T:time.unknown")
assert.equal(Model.relativeTime(nowSec - 300, NOW, trn, tr, fmt), "[time.minutesAgo] <5> <5>")
assert.equal(Model.relativeTime(nowSec - 7200, NOW, trn, tr, fmt), "[time.hoursAgo] <2> <2>")
assert.equal(Model.relativeTime(nowSec - 86400, NOW, trn, tr, fmt), "[time.daysAgo] <1> <1>")
assert.deepEqual(calls.filter((c) => c[0] === "tn").map((c) => c.slice(1)), [
  ["time.minutesAgo", 5, "%1 min ago"],
  ["time.hoursAgo", 2, "%1 h ago"],
  ["time.daysAgo", 1, "%1 day ago"]
])

// ---------------------------------------------------------------------------
// plural

assert.equal(Model.plural(undefined, "time.daysAgo", 1), "1 day ago")
assert.equal(Model.plural(undefined, "time.daysAgo", 2), "2 days ago")
assert.equal(Model.plural(undefined, "time.daysAgo", 0), "0 days ago")
assert.equal(Model.plural(undefined, "time.daysAgo", 1234, (v) => "1,234"), "1,234 days ago")
assert.equal(Model.plural((k, n) => "%1 $& x", "time.daysAgo", 3), "3 $& x") // no replace() patterns
assert.equal(Model.plural(undefined, "time.notAKey", 3), "time.notAKey")

// The English fallbacks match en.json.
const en = require("../../i18n/en.json")
for (const key of ["time.minutesAgo", "time.hoursAgo", "time.daysAgo"]) {
  assert.equal(Model.plural(undefined, key, 1, () => "%1"), en[key].one, key + " one")
  assert.equal(Model.plural(undefined, key, 2, () => "%1"), en[key].other, key + " other")
}
assert.equal(Model.relativeTime(nowSec, NOW), en["time.justNow"])
assert.equal(Model.relativeTime(0, NOW), en["time.unknown"])

// ---------------------------------------------------------------------------
// formatBytes

const bytes = [
  [0, "0 B"], [-1, "0 B"], [NaN, "0 B"], [undefined, "0 B"], [null, "0 B"], ["abc", "0 B"],
  [1, "1 B"], [999, "999 B"], [1000, "1 KB"], [1500, "1.5 KB"], [1234, "1.23 KB"],
  [1006, "1.01 KB"], [9994, "9.99 KB"], [9996, "10 KB"], [12345, "12.3 KB"],
  [99949, "99.9 KB"], [99960, "100 KB"], [123456, "123 KB"], [999499, "999 KB"],
  [999500, "1 MB"], [999999, "1 MB"], [1e6, "1 MB"], [12.3e6, "12.3 MB"],
  [456e9, "456 GB"], [2.5e12, "2.5 TB"], [1e15, "1 PB"], [5e18, "5000 PB"],
  ["2048", "2.05 KB"]
]
for (const [input, expected] of bytes) {
  assert.equal(Model.formatBytes(input), expected, "formatBytes(" + input + ")")
}
assert.equal(Model.formatBytes(1500, (v) => String(v).replace(".", ",")), "1,5 KB")
assert.equal(Model.formatBytes(0, (v) => "zero"), "zero B")

// ---------------------------------------------------------------------------
// fileKind / fileGlyph

const kinds = [
  ["photo.jpg", "image"], ["PHOTO.JPEG", "image"], ["scan.Png", "image"],
  ["clip.mp4", "video"], ["Clip.MOV", "video"],
  ["song.mp3", "audio"], ["track.FLAC", "audio"],
  ["backup.zip", "archive"], ["src.tar.gz", "archive"], ["x.7z", "archive"],
  ["notes.txt", "document"], ["Letter.DOCX", "document"], ["readme.md", "document"],
  ["budget.xlsx", "spreadsheet"], ["data.csv", "spreadsheet"], ["sheet.ODS", "spreadsheet"],
  ["deck.pptx", "presentation"], ["talk.odp", "presentation"],
  ["Slides.key", "misc"], ["server.KEY", "misc"], ["app.ts", "misc"], ["clip.TS", "misc"],
  ["main.py", "code"], ["App.QML", "code"], ["config.json", "code"],
  ["Report.PDF", "pdf"], ["report.pdf", "pdf"],
  ["Makefile", "misc"], ["README", "misc"], [".bashrc", "misc"], ["trailing.", "misc"],
  ["file.unknownext", "misc"], ["", "misc"], [undefined, "misc"], [null, "misc"],
  ["/home/u/Tresorit/Documents/photo.jpg", "image"], ["/home/u/some.dir/README", "misc"],
  ["photos/.hidden.png", "image"], ["constructor", "misc"], ["x.constructor", "misc"],
  ["x.__proto__", "misc"], ["x.toString", "misc"]
]
for (const [name, kind] of kinds) {
  assert.equal(Model.fileKind(name), kind, "fileKind(" + name + ")")
}

const glyphs = {
  image: 0xF021F, video: 0xF022B, audio: 0xF0223, archive: 0xF05C4, document: 0xF0219,
  spreadsheet: 0xF0C7E, presentation: 0xF0229, code: 0xF022E, pdf: 0xF0226, misc: 0xF0214
}
const sample = {
  image: "a.PNG", video: "a.mkv", audio: "a.Ogg", archive: "a.rar", document: "a.odt",
  spreadsheet: "a.xls", presentation: "a.PPT", code: "a.rs", pdf: "a.pdf", misc: "noext"
}
for (const kind of Object.keys(glyphs)) {
  const glyph = Model.fileGlyph(sample[kind])
  assert.equal(glyph.codePointAt(0), glyphs[kind], "glyph for " + kind)
  assert.equal(Array.from(glyph).length, 1)
}
assert.equal(new Set(Object.keys(glyphs).map((k) => Model.fileGlyph(sample[k]))).size, 10)

assert.equal(Model.fileExtension("A.TAR.GZ"), "gz")
assert.equal(Model.fileExtension(".bashrc"), "")
assert.equal(Model.fileExtension("dir.d/file"), "")

// ---------------------------------------------------------------------------
// shortPath

const HOME = "/home/u"
assert.equal(Model.shortPath("/home/u/Tresorit/Documents", HOME), "~/Tresorit/Documents")
assert.equal(Model.shortPath("/home/u/Tresorit/Documents", HOME + "/"), "~/Tresorit/Documents")
assert.equal(Model.shortPath("/home/u", HOME), "~")
assert.equal(Model.shortPath("/home/u/", HOME), "~")
assert.equal(Model.shortPath("/home/user2/Documents", HOME), "/home/user2/Documents")
assert.equal(Model.shortPath("/home/u2", HOME), "/home/u2")
assert.equal(Model.shortPath("/mnt/data/Documents", HOME), "/mnt/data/Documents")
assert.equal(Model.shortPath("relative/home/u/x", HOME), "relative/home/u/x")
assert.equal(Model.shortPath("/home/u/Documents", ""), "/home/u/Documents")
assert.equal(Model.shortPath("/home/u/Documents", undefined), "/home/u/Documents")
assert.equal(Model.shortPath("/home/u/Documents", "/"), "/home/u/Documents")
assert.equal(Model.shortPath(undefined, HOME), "")
assert.equal(Model.shortPath(null, HOME), "")

// ---------------------------------------------------------------------------
// elidePathMiddle

const long = "~/Tresorit/Projects/2026/Quarterly/report.pdf" // 45 chars
assert.equal(Model.elidePathMiddle(long, 100), long)
assert.equal(Model.elidePathMiddle(long, long.length), long)
const cut = Model.elidePathMiddle(long, 20)
assert.equal(cut.length, 20)
assert.equal(cut, "~/Tresori…report.pdf") // head 9, ellipsis, tail 10: the end gets more
assert.equal(Model.elidePathMiddle(long, long.length - 1).length, long.length - 1)
assert.equal(Model.elidePathMiddle("abcdef", 4), "a…ef")
assert.equal(Model.elidePathMiddle("abcdef", 2), "…f")
assert.equal(Model.elidePathMiddle("abcdef", 1), "…")
assert.equal(Model.elidePathMiddle("abcdef", 0), "abcdef")
assert.equal(Model.elidePathMiddle("abcdef", undefined), "abcdef")
assert.equal(Model.elidePathMiddle("abcdef", 3.9), "a…f")
assert.equal(Model.elidePathMiddle("", 5), "")
assert.equal(Model.elidePathMiddle(undefined, 5), "")
// Code points, not UTF-16 units: a surrogate pair is never split (grapheme
// clusters such as flags or ZWJ emoji can be).
const emoji = "📁📁📁📁📁📁📁📁"
const emojiCut = Model.elidePathMiddle(emoji, 5)
assert.equal(Array.from(emojiCut).length, 5)
assert.equal(emojiCut, "📁📁…📁📁")
assert.ok(!/[\uD800-\uDBFF](?![\uDC00-\uDFFF])/.test(emojiCut))

console.log("test_model_format: ok")
