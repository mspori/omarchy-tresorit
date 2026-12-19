const assert = require("node:assert/strict")
const Safe = require("../../ui/Safe.js")

// Expected outputs were checked against Qt 6.12: a Text with Text.AutoText
// showing plain(x) was pixel-identical to Text.PlainText showing x with NoWrap
// and ElideRight. With Wrap it matched at the widths tested, but not at every
// width: inputs with runs of spaces or spaces at a line edge can wrap at a
// different place, because &nbsp; doesn't break (see ui/Safe.js). Known gap
// in every mode: a tab renders as a single space.
//
// Keep these inputs in step with tests/qml/tst_safe_render.qml, which renders
// each one in Qt and compares it with PlainText.
const cases = [
  ["<img src=x>", "&lt;img src=x&gt;"],
  ["<b>x</b>", "&lt;b&gt;x&lt;/b&gt;"],
  ["a < b", "a &lt; b"],
  ["&amp;", "&amp;"],                       // no "<": Qt shows it as plain
  ["&lt;", "<b></b>&amp;lt;"],              // escaping alone would no longer look rich
  ["x &amp; <b>", "x &amp;amp; &lt;b&gt;"],
  ["📁 Photos <3", "📁 Photos &lt;3"],
  ["שלום <b>עולם</b>", "שלום &lt;b&gt;עולם&lt;/b&gt;"],
  ["  lead <b>", "&nbsp;&nbsp;lead &lt;b&gt;"],
  ["a   b <c>", "a &nbsp;&nbsp;b &lt;c&gt;"],
  ["line1\n<b>x</b>", "line1<br>&lt;b&gt;x&lt;/b&gt;"],
  ["x\r\ny <z>", "x<br>y &lt;z&gt;"],
  // Line breaks as PlainText draws them: U+2028 and "\r\n" break the line,
  // a lone "\r" and U+2029 draw nothing. Spaces next to any break stay.
  ["a\u2028 lead <b>", "a<br>&nbsp;lead &lt;b&gt;"],
  ["x \u2028y <b>", "x&nbsp;<br>y &lt;b&gt;"],
  ["a\r\n <b>", "a<br>&nbsp;&lt;b&gt;"],
  ["a\rb <c>", "ab &lt;c&gt;"],
  ["a \r b <c>", "a &nbsp;b &lt;c&gt;"],
  ["a\u2029b <c>", "ab &lt;c&gt;"],
  ["\u2028<b>", "<br>&lt;b&gt;"],
  ["Documents", "Documents"],
  ["x & y", "x & y"],
  ["📁 مرحبا", "📁 مرحبا"],
]
for (const [input, expected] of cases) assert.equal(Safe.plain(input), expected, JSON.stringify(input))

assert.equal(Safe.plain(null), "")
assert.equal(Safe.plain(undefined), "")
assert.equal(Safe.plain(42), "42")

// Every escaped output must itself be detected as rich, or entities would show.
for (const [input] of cases) {
  const out = Safe.plain(input)
  if (out !== input) assert.ok(Safe.qtMightBeRichText(out), JSON.stringify(out))
}

// The Qt port: rich only for known tags / &lt; / <!doc on the first line.
assert.equal(Safe.qtMightBeRichText("<b>x</b>"), true)
assert.equal(Safe.qtMightBeRichText("<foo>x</foo>"), false)
assert.equal(Safe.qtMightBeRichText("a < b"), false)
assert.equal(Safe.qtMightBeRichText("&lt;"), true)
assert.equal(Safe.qtMightBeRichText("<!DOCTYPE html>"), true)
assert.equal(Safe.qtMightBeRichText("line\n<b>x</b>"), false)
// looksLikeMarkup is a superset of Qt's rule.
for (const s of ["<b>x</b>", "&lt;", "<!doctype>", "a < b", "x\n<b>"]) assert.ok(Safe.looksLikeMarkup(s), s)
