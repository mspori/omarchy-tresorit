// Safe.plain(): make untrusted text render as itself in components whose
// internal Text uses the default Text.AutoText, where the plugin can't set
// textFormat.
//
// Only use it for such components. A sink that already renders PlainText
// (ui/PlainText.qml, and today every Omarchy Ui component, see
// tools/lint-text.py) would show the entities literally: "&lt;b&gt;".
//
// How Qt decides (Qt 6.12, QQuickText + Qt::mightBeRichText in
// qtextdocument.cpp): an AutoText Text is shown as StyledText when
// Qt::mightBeRichText(text) is true, otherwise as plain text. The heuristic
// looks only at the first line, after skipping leading whitespace and a
// leading "<?xml ... ?>":
//   1. it starts with "<!doc" (case-insensitive)                -> rich
//   2. "&lt;" occurs before the first "<" on that line           -> rich
//   3. the first "<" on that line has a matching ">" and the text
//      between is a known HTML element name ("b", "img", "a", "br",
//      "span", ...), optionally with attributes or "/>"         -> rich
//   4. anything else                                             -> plain
// Every rich case needs a "<" or "&lt;" in the text. plain() leaves alone
// strings with neither (the overwhelmingly common case) and escapes the rest,
// which is a superset of Qt's rule: it doesn't depend on Qt's element list or
// first-line rule, which could change between versions.
//
// Escaped text has to render the same once StyledText parses it. Measured
// against Qt 6.12 (see tests/js/test_safe.js for the cases), StyledText:
//   - decodes &lt; &gt; &amp; &quot; &nbsp; and drops a bare "&",
//   - collapses runs of spaces and turns "\n" and tabs into one space,
//   - treats <br> as a line break.
// So plain() escapes & < >, writes line breaks ("\n", "\r\n", U+2028) as
// <br>, keeps extra spaces and spaces at the start or end of a line with
// &nbsp;, and drops a lone "\r" and U+2029, which PlainText doesn't draw.
// A tab still renders as one space rather than a tab stop.
// With wrapping on, text with runs of spaces or spaces at the start or end of
// a line can wrap at a slightly different place than in PlainText: &nbsp;
// doesn't break, and doesn't hang past the right edge the way a plain space
// does. This is cosmetic, not a safety issue: the characters shown are the
// same.
// Escaping "&lt;" gives "&amp;lt;", which no longer looks rich to Qt and would
// show raw. When the escaped string wouldn't be detected as rich, plain()
// puts an empty "<b></b>" in front, which forces rich mode and shows nothing.

var FORCE_RICH_PREFIX = "<b></b>"

// Measured in a PlainText Text (Qt 6.12): "\r\n" and LINE SEPARATOR (U+2028)
// break the line like "\n"; a lone "\r" and PARAGRAPH SEPARATOR (U+2029) draw
// nothing. StyledText would draw U+2029 as a space and needs <br> for breaks.
// Built from char codes: QML's lexer rejects \u2028 inside a regex literal.
var LINE_BREAKS = new RegExp("\r\n|" + String.fromCharCode(0x2028), "g")
var INVISIBLE_IN_PLAIN = new RegExp("[\r" + String.fromCharCode(0x2029) + "]", "g")

// Element names Qt's HTML parser knows (QTextHtmlParser element table).
// Used only by qtMightBeRichText, which mirrors Qt for documentation and
// tests; plain() itself doesn't rely on this list.
var QT_HTML_ELEMENTS = [
  "a", "address", "b", "big", "blockquote", "body", "br", "caption", "center",
  "cite", "code", "dd", "dfn", "div", "dl", "dt", "em", "font", "h1", "h2",
  "h3", "h4", "h5", "h6", "head", "hr", "html", "i", "img", "kbd", "li",
  "meta", "nobr", "ol", "p", "pre", "qt", "s", "samp", "small", "span",
  "strong", "style", "sub", "sup", "table", "tbody", "td", "tfoot", "th",
  "thead", "title", "tr", "tt", "u", "ul", "var"
]

function isSpaceChar(ch) {
  return /\s/.test(ch)
}

// ASCII is enough: every name in QT_HTML_ELEMENTS is ASCII, so a tag with
// any other character fails the lookup whether Qt counts it as a letter or
// not. (QML's JS engine has no \p{...} regex classes.)
function isLetterOrDigit(ch) {
  return /[A-Za-z0-9]/.test(ch)
}

// A port of Qt::mightBeRichText (Qt 6). Exported so tests can show which
// strings Qt would treat as rich; plain() uses the broader looksLikeMarkup.
function qtMightBeRichText(value) {
  var text = String(value)
  if (text === "") return false
  var start = 0
  while (start < text.length && isSpaceChar(text[start])) ++start

  if (text.substr(start, 5) === "<?xml") {
    while (start < text.length) {
      if (text[start] === "?" && start + 2 < text.length && text[start + 1] === ">") {
        start += 2
        break
      }
      ++start
    }
    while (start < text.length && isSpaceChar(text[start])) ++start
  }

  if (text.substr(start, 5).toLowerCase() === "<!doc") return true

  var open = start
  while (open < text.length && text[open] !== "<" && text[open] !== "\n") {
    if (text[open] === "&" && text.substr(open + 1, 3) === "lt;") return true
    ++open
  }
  if (open < text.length && text[open] === "<") {
    var close = text.indexOf(">", open)
    if (close > -1) {
      var tag = ""
      for (var i = open + 1; i < close; ++i) {
        var ch = text[i]
        if (isLetterOrDigit(ch)) tag += ch.toLowerCase()
        else if (tag !== "" && isSpaceChar(ch)) break
        else if (tag !== "" && ch === "/" && i + 1 === close) break
        else if (!isSpaceChar(ch) && (tag !== "" || ch !== "!")) return false
      }
      return QT_HTML_ELEMENTS.indexOf(tag) !== -1
    }
  }
  return false
}

// True when an AutoText sink might render the string as markup: it has a
// "<" or an "&lt;" (any case). Every string Qt treats as rich matches.
function looksLikeMarkup(value) {
  var text = String(value)
  return text.indexOf("<") !== -1 || /&lt;/i.test(text)
}

function escapeForStyledText(text) {
  // Normalise first, so the space rules below see every line break.
  var out = text
    .replace(LINE_BREAKS, "\n")
    .replace(INVISIBLE_IN_PLAIN, "")
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/\t/g, " ")
  // StyledText collapses whitespace: keep the first space of a run as a real
  // (breakable) space and the rest as &nbsp;; spaces at the start or end of a
  // line would be dropped, so make those &nbsp; too.
  out = out.replace(/ {2,}/g, function (run) {
    return " " + new Array(run.length).join("&nbsp;")
  })
  out = out.replace(/(^|\n) /g, "$1&nbsp;").replace(/ (\n|$)/g, "&nbsp;$1")
  out = out.replace(/\n/g, "<br>")
  return out
}

// Returns a string that shows exactly `value`'s characters in a Text using
// Text.AutoText. null/undefined become "". Plain-looking strings are returned
// unchanged.
function plain(value) {
  if (value === null || value === undefined) return ""
  var text = String(value)
  if (!looksLikeMarkup(text)) return text
  var escaped = escapeForStyledText(text)
  if (!qtMightBeRichText(escaped)) escaped = FORCE_RICH_PREFIX + escaped
  return escaped
}

if (typeof module !== "undefined") {
  module.exports = {
    plain: plain,
    looksLikeMarkup: looksLikeMarkup,
    qtMightBeRichText: qtMightBeRichText,
    FORCE_RICH_PREFIX: FORCE_RICH_PREFIX
  }
}
