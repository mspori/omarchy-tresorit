// Display helpers shared by the panel and the bar: relative times, sizes,
// file icons and paths. Pure functions, no Qt: tests/js/test_model_format.js
// runs them in node.
//
// Every function that returns text takes the plugin's lookups as optional
// arguments, the way the Dropbox panel's model does:
//   tr  (key, fallback)        strings.t from Commons.Translations
//   trn (key, count, fallback) strings.tn
//   fmt (value, decimals)      Commons.I18n.formatNumber
// QML passes them; node tests leave them out and get English with plain
// digits. Keys live in i18n/en.json (contracts §13).

// ---------------------------------------------------------------------------
// Lookups

function translator(tr) {
  return typeof tr === "function" ? tr : function(key, english) { return english !== undefined ? english : key }
}

function pluralTranslator(trn) {
  return typeof trn === "function" ? trn : function(key, count, english) { return english !== undefined ? english : key }
}

function formatter(fmt) {
  return typeof fmt === "function" ? fmt : function(v, d) { return d === undefined ? String(v) : Number(v).toFixed(d) }
}

// English forms of the plural entries read here, for node tests (no trn) and
// as the fallback trn gets. Keep in step with en.json.
var ENGLISH_PLURALS = {
  "time.minutesAgo": ["%1 min ago", "%1 min ago"],
  "time.hoursAgo": ["%1 h ago", "%1 h ago"],
  "time.daysAgo": ["%1 day ago", "%1 days ago"]
}

function fillPlaceholder(pattern, value) {
  return String(pattern).split("%1").join(value)
}

// The plural entry `key` for `count`, with %1 filled by fmt(count). In QML:
//   Model.plural(strings.tn, "time.daysAgo", n, Commons.I18n.formatNumber)
function plural(trn, key, count, fmt) {
  var forms = ENGLISH_PLURALS[key]
  var english = forms ? forms[count === 1 ? 0 : 1] : undefined
  return fillPlaceholder(pluralTranslator(trn)(key, count, english), formatter(fmt)(count))
}

// ---------------------------------------------------------------------------
// Times

// A timestamp up to this far in the future still reads "Just now" (clock
// skew between devices); further out it shows its date.
var FUTURE_SKEW_SEC = 3600

// "Just now", "5 min ago", "3 h ago", "2 days ago" within the last week, then
// a date marker { date: Date }. JS can't see the shell's locale, so QML
// formats the date itself:
//   readonly property var when: Model.relativeTime(ts, now, strings.tn, strings.t, Commons.I18n.formatNumber)
//   text: Model.isDateMarker(when)
//       ? when.date.toLocaleDateString(Qt.locale(Commons.I18n.formatLocale), Locale.ShortFormat)
//       : when
// A missing or invalid timestamp (not a number, zero or negative, or beyond
// the range a JS Date can hold) gives "Unknown time".
function relativeTime(timestampSec, nowMs, trn, tr, fmt) {
  var t = translator(tr)
  var ts = typeof timestampSec === "number" || (typeof timestampSec === "string" && timestampSec.trim() !== "")
    ? Number(timestampSec) : NaN
  if (!isFinite(ts) || ts <= 0) return t("time.unknown", "Unknown time")
  var date = new Date(ts * 1000)
  // Above ~8.64e12 s a Date is invalid; QML would show "Invalid Date".
  if (!isFinite(date.getTime())) return t("time.unknown", "Unknown time")
  var now = nowMs === undefined || nowMs === null ? Date.now() : Number(nowMs)
  if (!isFinite(now)) now = Date.now()
  var diff = Math.floor(now / 1000 - ts)
  if (diff < -FUTURE_SKEW_SEC) return { date: date }
  if (diff < 60) return t("time.justNow", "Just now")
  var minutes = Math.floor(diff / 60)
  if (minutes < 60) return plural(trn, "time.minutesAgo", minutes, fmt)
  var hours = Math.floor(minutes / 60)
  if (hours < 24) return plural(trn, "time.hoursAgo", hours, fmt)
  var days = Math.floor(hours / 24)
  if (days < 7) return plural(trn, "time.daysAgo", days, fmt)
  return { date: date }
}

function isDateMarker(value) {
  return !!value && typeof value === "object" && value.date instanceof Date
}

// ---------------------------------------------------------------------------
// Sizes

var BYTE_UNITS = ["B", "KB", "MB", "GB", "TB", "PB"]

// 1000-based like Dropbox: "0 B", "999 B", "1.5 KB", "12.3 MB", "456 GB",
// three significant digits at most. Unit symbols aren't translated.
function formatBytes(bytes, fmt) {
  var f = formatter(fmt)
  var value = Number(bytes)
  if (!isFinite(value) || value <= 0) return f(0) + " B"
  var index = 0
  while (value >= 1000 && index < BYTE_UNITS.length - 1) {
    value = value / 1000
    index++
  }
  var rounded = roundForDisplay(value, index)
  // 999.6 KB rounds to 1000: show 1 MB instead.
  if (rounded >= 1000 && index < BYTE_UNITS.length - 1) {
    index++
    rounded = roundForDisplay(rounded / 1000, index)
  }
  return f(rounded) + " " + BYTE_UNITS[index]
}

function roundForDisplay(value, unitIndex) {
  var decimals = unitIndex === 0 || value >= 100 ? 0 : value >= 10 ? 1 : 2
  // Through Number so trailing zeros drop ("1.50" reads 1.5).
  return Number(value.toFixed(decimals))
}

// ---------------------------------------------------------------------------
// Files

function extensionSet(list) {
  var set = {}
  for (var i = 0; i < list.length; i++) set[list[i]] = true
  return set
}

var FILE_KINDS = [
  ["pdf", extensionSet(["pdf"])],
  ["image", extensionSet(["jpg", "jpeg", "png", "gif", "webp", "avif", "heic", "heif", "svg", "bmp", "tif", "tiff", "ico", "raw", "cr2", "nef", "dng", "psd", "xcf"])],
  ["video", extensionSet(["mp4", "mov", "mkv", "webm", "avi", "m4v", "mpg", "mpeg", "wmv", "flv", "3gp"])],
  ["audio", extensionSet(["mp3", "wav", "flac", "ogg", "oga", "opus", "m4a", "aac", "wma", "aiff", "aif", "mid", "midi"])],
  ["archive", extensionSet(["zip", "tar", "gz", "tgz", "bz2", "xz", "zst", "7z", "rar", "iso", "dmg", "deb", "rpm"])],
  ["spreadsheet", extensionSet(["xls", "xlsx", "xlsm", "ods", "csv", "tsv", "numbers"])],
  ["presentation", extensionSet(["ppt", "pptx", "odp"])],
  ["document", extensionSet(["txt", "md", "doc", "docx", "odt", "rtf", "pages", "tex", "epub"])],
  ["code", extensionSet(["js", "mjs", "tsx", "jsx", "py", "rb", "go", "rs", "c", "h", "cpp", "hpp", "cc", "java", "kt", "swift", "cs", "php", "sh", "bash", "zsh", "fish", "lua", "qml", "json", "yaml", "yml", "toml", "xml", "html", "htm", "css", "scss", "sql", "ini", "conf"])]
]

// Nerd Font Material Design glyphs; codepoints checked against the glyph
// names in the installed Nerd Font.
var FILE_GLYPHS = {
  image: String.fromCodePoint(0xF021F),        // md-file_image
  video: String.fromCodePoint(0xF022B),        // md-file_video
  audio: String.fromCodePoint(0xF0223),        // md-file_music
  archive: String.fromCodePoint(0xF05C4),      // md-zip_box
  document: String.fromCodePoint(0xF0219),     // md-file_document
  spreadsheet: String.fromCodePoint(0xF0C7E),  // md-file_table
  presentation: String.fromCodePoint(0xF0229), // md-file_presentation_box
  code: String.fromCodePoint(0xF022E),         // md-file_code
  pdf: String.fromCodePoint(0xF0226),          // md-file_pdf_box
  misc: String.fromCodePoint(0xF0214)          // md-file
}

// Lower-case extension of the last path component, "" when there is none.
// A leading dot (".bashrc") marks a hidden file, not an extension.
function fileExtension(name) {
  var value = String(name === undefined || name === null ? "" : name)
  value = value.substring(value.lastIndexOf("/") + 1).toLowerCase()
  var index = value.lastIndexOf(".")
  return index > 0 ? value.substring(index + 1) : ""
}

// One of: image, video, audio, archive, document, spreadsheet, presentation,
// code, pdf, misc. Ambiguous extensions stay misc: .key (Keynote or a key
// file), .ts (TypeScript or MPEG-TS video).
function fileKind(name) {
  var ext = fileExtension(name)
  if (ext === "") return "misc"
  for (var i = 0; i < FILE_KINDS.length; i++) {
    if (FILE_KINDS[i][1][ext] === true) return FILE_KINDS[i][0]
  }
  return "misc"
}

function fileGlyph(name) {
  return FILE_GLYPHS[fileKind(name)]
}

// ---------------------------------------------------------------------------
// Paths

// "/home/u/Tresorit/Documents" → "~/Tresorit/Documents" when home is
// "/home/u". Paths outside home, and an empty or root home, stay as they are.
function shortPath(absPath, home) {
  var path = String(absPath === undefined || absPath === null ? "" : absPath)
  var base = String(home === undefined || home === null ? "" : home).replace(/\/+$/, "")
  if (base === "") return path
  if (path === base || path === base + "/") return "~"
  if (path.indexOf(base + "/") === 0) return "~" + path.substring(base.length)
  return path
}

// The string's characters, a surrogate pair kept as one. Not Array.from(),
// which in Qt's JS engine doesn't split a string (tests/qml/tst_model_format.qml).
function codePoints(text) {
  var chars = []
  for (var i = 0; i < text.length; i++) {
    var code = text.charCodeAt(i)
    var next = i + 1 < text.length ? text.charCodeAt(i + 1) : 0
    if (code >= 0xD800 && code <= 0xDBFF && next >= 0xDC00 && next <= 0xDFFF) {
      chars.push(text.substring(i, i + 2))
      i++
    } else {
      chars.push(text.charAt(i))
    }
  }
  return chars
}

// Cuts the middle out of a long path so its start and its file name both
// stay visible: "~/Tresorit/Pro…/report.pdf". The result has at most
// maxChars code points: a surrogate pair is never split, though a grapheme
// cluster (a flag, a ZWJ emoji) can be. The end gets the larger share. A path
// that fits, or a missing or non-positive maxChars, returns it unchanged.
function elidePathMiddle(path, maxChars) {
  var text = String(path === undefined || path === null ? "" : path)
  var max = Math.floor(Number(maxChars))
  if (!isFinite(max) || max <= 0) return text
  var chars = codePoints(text)
  if (chars.length <= max) return text
  if (max === 1) return "…"
  var keep = max - 1
  var head = Math.floor(keep / 2)
  var tail = keep - head
  return chars.slice(0, head).join("") + "…" + chars.slice(chars.length - tail).join("")
}

if (typeof module !== "undefined") {
  module.exports = {
    plural: plural,
    relativeTime: relativeTime,
    isDateMarker: isDateMarker,
    formatBytes: formatBytes,
    fileExtension: fileExtension,
    fileKind: fileKind,
    fileGlyph: fileGlyph,
    shortPath: shortPath,
    elidePathMiddle: elidePathMiddle
  }
}
