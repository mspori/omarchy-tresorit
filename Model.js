// Display helpers shared by the panel and the bar: relative times, sizes,
// file icons and paths, and what the hero, bar tooltip, tresor rows and
// confirmations say. Pure functions, no Qt: tests/js/test_model_format.js
// and tests/js/test_model_display.js run them in node.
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
// the range a JS Date can hold) gives "Unknown time". With `inline` true the
// time sits mid-line ("Documents · just now") and "Just now" is lowercase.
function relativeTime(timestampSec, nowMs, trn, tr, fmt, inline) {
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
  if (diff < 60) return inline === true ? t("time.justNowInline", "just now") : t("time.justNow", "Just now")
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

// ===========================================================================
// Display logic: what the hero, the bar tooltip, the tresor rows and the
// confirmation dialogs say, from Service state (contracts §10, §11). The
// view only renders the text; escaping is its job (PlainText / Safe.plain),
// so names and paths pass through here untouched.

// English for every display key, the fallback tr/trn get and what node
// tests see. A string is a plain entry, a [one, other] pair a plural one.
// Keep in step with en.json (tests/js/test_model_display.js checks it).
var ENGLISH = {
  "hero.title": "Tresorit",
  "hero.loading": "Checking status…",
  "hero.syncingWithErrors": "%1 · %2",
  "hero.errorCount": ["%1 error", "%1 errors"],
  "hero.errorUnknown": "Something went wrong",
  "hero.syncingUnknown": "Syncing…",
  "hero.errorsUnknown": "Some files can't sync",
  "hero.starting": "Starting sync…",
  "hero.stopping": "Pausing sync…",
  "hero.signingIn": "Signing in…",
  "hero.signingOut": "Signing out…",
  "hero.unlinking": "Unlinking this device…",

  "phase.notInstalled": "Not installed",
  "phase.unavailable": "Can't reach Tresorit",
  "phase.stopped": "Paused",
  "phase.signedOut": "Signed out",
  "phase.restricted": "Your Tresorit account is restricted. Open Tresorit to see why.",
  "phase.error": ["%1 file can't sync", "%1 files can't sync"],
  "phase.syncing": ["Syncing %1 file", "Syncing %1 files"],
  "phase.idle": "Up to date",

  "tooltip.idle": "Tresorit: up to date",
  "tooltip.syncing": "Tresorit: syncing",
  "tooltip.paused": "Tresorit: paused",
  "tooltip.signedOut": "Tresorit: signed out",
  "tooltip.attention": "Tresorit needs attention",
  "tooltip.missing": "Tresorit isn't installed",

  "tresor.meta": "%1 · %2",
  "tresor.upToDate": "Up to date",
  "tresor.syncing": "Syncing…",
  "tresor.filesLeft": ["%1 file left", "%1 files left"],
  "tresor.filesFailed": ["%1 file can't sync", "%1 files can't sync"],
  "tresor.notOnDevice": "Not on this device",
  "tresor.notSyncingIn": "Not syncing · %1",
  "tresor.lastFolderMissing": "Last folder %1 isn't available",
  "tresor.pendingEnabling": "Starting sync…",
  "tresor.pendingDisabling": "Stopping sync…",
  "tresor.pendingMoving": "Moving…",
  "tresor.pendingForgetting": "Forgetting folder…",

  "confirm.mergeTitle": "Sync into a folder that isn't empty?",
  "confirm.mergeMessage": [
    "%3 will sync to %2. Files go directly into this folder. The %1 item already in it stays and is uploaded too.",
    "%3 will sync to %2. Files go directly into this folder. The %1 items already in it stay and are uploaded too."
  ],
  "confirm.mergeConfirm": "Sync here",
  "confirm.moveTitle": "Move the sync folder?",
  "confirm.moveMessage": "%1 will sync to %2. Files go directly into this folder. The old folder stays on disk with its files.",
  "confirm.moveConfirm": "Move",
  "confirm.forgetTitle": "Forget this tresor's folder?",
  "confirm.forgetMessage": "Tresorit will no longer remember %2 as the folder for %1. No files are deleted.",
  "confirm.forgetConfirm": "Forget",
  "confirm.signOutTitle": "Sign out of Tresorit?",
  "confirm.signOutMessage": "Syncing stops until you sign in again. Your files stay on this device.",
  "confirm.signOutConfirm": "Sign out",
  "confirm.unlinkTitle": "Unlink this device?",
  "confirm.unlinkMessage": "This device will be removed from your Tresorit account and stop syncing. Files already on this device stay where they are.",
  "confirm.unlinkConfirm": "Unlink",
  "confirm.genericTitle": "Continue?",
  "confirm.genericMessage": "Tresorit needs your confirmation to go on.",
  "confirm.genericConfirm": "Continue",

  "activity.syncingNow": "SYNCING NOW",
  "activity.recent": "RECENT",
  "activity.nothingSyncing": "Nothing is syncing",
  "activity.noRecent": "No recent changes in synced tresors",
  "activity.truncated": "Showing the newest files found so far",
  "activity.uploading": "uploading",
  "activity.downloading": "downloading",
  "activity.transferring": "syncing",
  "activity.percent": "%1 %",
  "activity.metaTwo": "%1 · %2",
  "activity.metaThree": "%1 · %2 · %3",
  "activity.syncedWhen": "synced %1",
  "activity.showInFiles": "Show in folder"
}

// Fills %1, %2, … (and Qt's %L1) in one pass, so a value that itself
// contains "%2" or "$&" is inserted as it is.
function fillPlaceholders(pattern, values) {
  return String(pattern).replace(/%L?(\d+)/g, function(match, index) {
    var value = values[Number(index) - 1]
    return value === undefined ? match : String(value)
  })
}

// The plugin's lookups bound together: L.t(key, [values]) for plain entries,
// L.tn(key, count, [values]) for plural ones, where %1 is the formatted count
// and values fill %2, %3, … Both fall back to the English above.
function lookups(tr, trn, fmt) {
  var t = translator(tr)
  var tn = pluralTranslator(trn)
  var f = formatter(fmt)
  var bound = {
    t: function(key, values) {
      var english = ENGLISH[key]
      return fillPlaceholders(t(key, typeof english === "string" ? english : undefined), values || [])
    },
    tn: function(key, n, values) {
      var forms = ENGLISH[key]
      var english = Array.isArray(forms) ? forms[n === 1 ? 0 : 1] : undefined
      return fillPlaceholders(tn(key, n, english), [f(n)].concat(values || []))
    },
    // A {key, count} lookup from a key table: tn when it has a count.
    entry: function(found) {
      return found.count === undefined ? bound.t(found.key) : bound.tn(found.key, found.count)
    },
    // A key that comes from data (an error's messageKey), unfilled.
    raw: function(key, english) {
      return t(key, english)
    }
  }
  return bound
}

function count(value) {
  var n = Number(value)
  return isFinite(n) && n > 0 ? Math.floor(n) : 0
}

function text(value) {
  return value === undefined || value === null ? "" : String(value)
}

// ---------------------------------------------------------------------------
// Phases

// §11: bar icon status and colour per phase.
var ICON_STATUS = {
  notInstalled: "missing",
  unavailable: "attention",
  stopped: "paused",
  signedOut: "signedOut",
  restricted: "attention",
  error: "attention",
  syncing: "syncing",
  idle: "idle"
}

var PHASE_TONE = {
  notInstalled: "dim",
  unavailable: "urgent",
  stopped: "dim",
  signedOut: "dim",
  restricted: "urgent",
  error: "urgent",
  syncing: "foreground",
  idle: "foreground"
}

// Whole literal keys, so tools/lint-i18n.js checks each one. phase.error and
// phase.syncing are plurals (tn with a count), the rest plain (t).
var PHASE_KEYS = {
  notInstalled: "phase.notInstalled",
  unavailable: "phase.unavailable",
  stopped: "phase.stopped",
  signedOut: "phase.signedOut",
  restricted: "phase.restricted",
  error: "phase.error",
  syncing: "phase.syncing",
  idle: "phase.idle"
}

var TOOLTIP_KEYS = {
  idle: "tooltip.idle",
  syncing: "tooltip.syncing",
  paused: "tooltip.paused",
  signedOut: "tooltip.signedOut",
  attention: "tooltip.attention",
  missing: "tooltip.missing"
}

// Service-level actions in flight (service.pendingAction) and what the hero
// says meanwhile. Per-tresor actions show on their rows instead.
var PENDING_ACTION_KEYS = {
  starting: "hero.starting",
  stopping: "hero.stopping",
  signingIn: "hero.signingIn",
  signingOut: "hero.signingOut",
  unlinking: "hero.unlinking"
}

function own(table, name) {
  return typeof name === "string" && Object.prototype.hasOwnProperty.call(table, name) ? table[name] : undefined
}

// missing | attention | paused | signedOut | syncing | idle. Before the first
// snapshot (phase "") the plain logo ("idle"); an unknown phase needs
// attention.
function iconStatus(phase) {
  if (phase === undefined || phase === null || phase === "") return "idle"
  return own(ICON_STATUS, phase) || "attention"
}

// dim | urgent | foreground, the colour of the phase (§11).
function phaseTone(phase) {
  if (phase === undefined || phase === null || phase === "") return "dim"
  return own(PHASE_TONE, phase) || "urgent"
}

// {key, count} for the phase's hero line; count only for the plural phases
// with a known, non-zero count. Syncing or failing without one (indexing,
// no totals) reads "Syncing…" / "Some files can't sync" instead of "0 files".
// null for "" or an unknown phase.
function phaseEntry(phase, totals) {
  var key = own(PHASE_KEYS, phase)
  if (key === undefined) return null
  var t = totals || {}
  if (phase === "syncing") {
    return count(t.filesLeft) > 0 ? { key: key, count: count(t.filesLeft) } : { key: "hero.syncingUnknown", count: undefined }
  }
  if (phase === "error") {
    return count(t.errors) > 0 ? { key: key, count: count(t.errors) } : { key: "hero.errorsUnknown", count: undefined }
  }
  return { key: key, count: undefined }
}

function tooltipEntry(phase) {
  return { key: TOOLTIP_KEYS[iconStatus(phase)], count: undefined }
}

// ---------------------------------------------------------------------------
// Hero and tooltip

// The error the hero shows: lastError.messageKey translated, its English
// message as the fallback. "" without an error.
function errorText(error, L) {
  if (!error || typeof error !== "object") return ""
  var key = text(error.messageKey)
  var message = text(error.message)
  if (key !== "") {
    var translated = text(L.raw(key, message))
    if (translated !== "" && translated !== key) return translated
  }
  return message !== "" ? message : L.t("hero.errorUnknown")
}

// The hero subtitle for a Service-like object (contracts §10):
//   { text, urgent }
// Priority: the label of a service-level action in flight
// (service.pendingAction) → the loading line until the first snapshot (never
// an error then) → lastError → the phase. Syncing with failed files reads
// "Syncing 12 files · 2 errors". An unknown phase reads like unavailable.
function heroMeta(service, tr, trn, fmt) {
  var s = service || {}
  var L = lookups(tr, trn, fmt)

  var pendingKey = own(PENDING_ACTION_KEYS, s.pendingAction)
  if (pendingKey !== undefined) return { text: L.t(pendingKey), urgent: false }

  var phase = text(s.phase)
  if (phase === "" || s.hasSnapshot === false) return { text: L.t("hero.loading"), urgent: false }

  var error = errorText(s.lastError, L)
  if (error !== "") return { text: error, urgent: true }

  var totals = s.totals || {}
  if (phase === "error" && count(totals.filesLeft) > 0 && count(totals.errors) > 0) {
    return {
      text: L.t("hero.syncingWithErrors", [L.tn("phase.syncing", count(totals.filesLeft)), L.tn("hero.errorCount", count(totals.errors))]),
      urgent: true
    }
  }
  var entry = phaseEntry(phase, totals)
  if (entry === null) entry = phaseEntry("unavailable", totals)
  return { text: L.entry(entry), urgent: phaseTone(phase) === "urgent" }
}

// One line for the bar button. Before the first snapshot just "Tresorit".
function tooltip(service, tr, trn, fmt) {
  var s = service || {}
  var L = lookups(tr, trn, fmt)
  if (text(s.phase) === "") return L.t("hero.title")
  return L.entry(tooltipEntry(s.phase))
}

// ---------------------------------------------------------------------------
// Progress

// The sync progress bar, like Dropbox's syncFileTotal: max is the largest
// filesLeft seen in the current syncing run and value = 1 − left / max.
// Pure: the caller keeps max and passes it back as previousMaxFilesLeft.
// Not syncing (phase given and not "syncing"), nothing left or no count:
// {value: -1, max: 0}, which ends the run.
function progressValue(totals, previousMaxFilesLeft, phase) {
  var done = { value: -1, max: 0 }
  if (phase !== undefined && phase !== null && phase !== "syncing") return done
  if (!totals || typeof totals !== "object") return done
  var left = Number(totals.filesLeft)
  if (!isFinite(left) || left <= 0) return done
  left = Math.floor(left)
  var previous = Number(previousMaxFilesLeft)
  var max = isFinite(previous) && previous > left ? Math.floor(previous) : left
  return { value: 1 - left / max, max: max }
}

// ---------------------------------------------------------------------------
// Tresor rows

function rowPending(row) {
  return row && typeof row.pending === "string" ? row.pending : ""
}

// A row shows as synced when it is, or is about to be: enabling joins the
// synced group, disabling leaves it, moving stays.
function rowShowsSynced(row) {
  var pending = rowPending(row)
  if (pending === "enabling" || pending === "moving") return true
  if (pending === "disabling" || pending === "forgetting") return false
  return row.synced === true
}

function compareNames(a, b) {
  var x = text(a.name).toLowerCase()
  var y = text(b.name).toLowerCase()
  var c = x.localeCompare(y)
  if (c !== 0) return c
  c = text(a.name).localeCompare(text(b.name))
  if (c !== 0) return c
  var ia = text(a.id)
  var ib = text(b.id)
  return ia < ib ? -1 : ia > ib ? 1 : 0
}

// A JS array from a list: an array as it is, an array-like (a QML list
// wrapper, as createObject(…, {tresors: […]}) or a var property of a C++
// object hands over, where Array.isArray is false) copied into one, and
// anything else (undefined, a string, a plain object) as [].
function listOf(value) {
  if (Array.isArray(value)) return value
  if (value === null || value === undefined || typeof value === "string") return []
  if (typeof value !== "object" && typeof value !== "function") return []
  var n = value.length
  if (typeof n !== "number" || !(n >= 0) || n !== Math.floor(n)) return []
  return Array.prototype.slice.call(value)
}

// {synced: [], available: []}, each sorted by name (case-insensitive, locale
// order). Pending rows sit in the group they are moving to. A repeated id is
// dropped (the first row is kept). The input is not changed.
function tresorGroups(tresors) {
  var groups = { synced: [], available: [] }
  var rows = listOf(tresors)
  var seen = {}
  for (var i = 0; i < rows.length; i++) {
    var row = rows[i]
    if (!row || typeof row !== "object") continue
    // An id shows once: the first row with it wins. Prefixed so ids like
    // "__proto__" are ordinary keys.
    var id = text(row.id)
    if (id !== "") {
      if (seen["id:" + id] === true) continue
      seen["id:" + id] = true
    }
    if (rowShowsSynced(row)) groups.synced.push(row)
    else groups.available.push(row)
  }
  groups.synced.sort(compareNames)
  groups.available.sort(compareNames)
  return groups
}

var ROW_PENDING_KEYS = {
  enabling: "tresor.pendingEnabling",
  disabling: "tresor.pendingDisabling",
  moving: "tresor.pendingMoving",
  forgetting: "tresor.pendingForgetting"
}

// The second line of a tresor row:
//   { text, location, status, custom, urgent }
// text is the whole line ("~/Tresorit/Documents · Up to date"); location and
// status are its parts, so the view can elide the path and keep the status.
// custom marks a folder outside the default location (the view shows a
// marker, no words). Examples:
//   ~/Tresorit/Documents · Up to date      ~/Work/Docs · 3 files left
//   Not on this device                     Last folder ~/Old isn't available
//   ~/Tresorit/Documents · Starting sync…  (enabling or moving: the target)
//   Stopping sync…                         (other pending rows: the label only)
function tresorMeta(row, home, tr, trn, fmt) {
  var r = row || {}
  var L = lookups(tr, trn, fmt)
  var pendingKey = own(ROW_PENDING_KEYS, rowPending(r))
  if (pendingKey !== undefined) {
    var label = L.t(pendingKey)
    // Enabling and moving name the folder they sync to (pendingPath, §10),
    // so a sync that needs no confirmation still shows where it goes.
    var state = rowPending(r)
    var target = state === "enabling" || state === "moving" ? text(r.pendingPath) : ""
    if (target !== "") {
      var to = shortPath(target, home)
      return { text: L.t("tresor.meta", [to, label]), location: to, status: label, custom: false, urgent: false }
    }
    return { text: label, location: "", status: label, custom: false, urgent: false }
  }

  if (r.synced === true) {
    var folder = text(r.syncPath) || text(r.linkedPath)
    var location = shortPath(folder, home)
    var custom = r.usesDefaultPath === false
    var transfer = r.transfer || {}
    var status
    var urgent = false
    if (count(transfer.errors) > 0) {
      status = L.tn("tresor.filesFailed", count(transfer.errors))
      urgent = true
    } else if (count(transfer.filesLeft) > 0) {
      status = L.tn("tresor.filesLeft", count(transfer.filesLeft))
    } else if (text(transfer.status) !== "" && text(transfer.status) !== "idle") {
      status = L.t("tresor.syncing")
    } else {
      status = L.t("tresor.upToDate")
    }
    return {
      text: location === "" ? status : L.t("tresor.meta", [location, status]),
      location: location,
      status: status,
      custom: custom,
      urgent: urgent
    }
  }

  var linked = text(r.linkedPath)
  if (linked !== "") {
    var last = shortPath(linked, home)
    if (r.linkedPathUsable === false) {
      var missing = L.t("tresor.lastFolderMissing", [last])
      return { text: missing, location: "", status: missing, custom: false, urgent: false }
    }
    return { text: L.t("tresor.notSyncingIn", [last]), location: last, status: "", custom: r.usesDefaultPath === false, urgent: false }
  }
  var off = L.t("tresor.notOnDevice")
  return { text: off, location: "", status: off, custom: false, urgent: false }
}

// The row's sync switch: {visible, checked, enabled, busy}. On/off follows
// synced, or the target of a pending action. Enabled while the daemon runs,
// nothing is pending, and the row allows the change. Hidden when the tresor
// can neither be synced nor stop syncing.
function rowSwitch(row, running) {
  var r = row || {}
  var pending = rowPending(r)
  var busy = pending !== ""
  var checked = rowShowsSynced(r)
  var canToggle = r.canEnable === true || r.canDisable === true
  var allowed = r.synced === true ? r.canDisable === true : r.canEnable === true
  return {
    visible: canToggle || busy || r.synced === true,
    checked: checked,
    enabled: running === true && !busy && allowed,
    busy: busy
  }
}

// Why the row's switch can't be used now: "" (it can), "pending" (an
// action on the row is under way: the row says which), "paused" (the
// daemon is stopped) or "cantChange" (not allowed for this tresor). The
// view turns it into the switch's tooltip, and the same reasons explain a
// disabled row icon (rowIcon).
function rowSwitchReason(row, running) {
  var r = row || {}
  if (rowPending(r) !== "") return "pending"
  if (running !== true) return "paused"
  return rowSwitch(r, running).enabled ? "" : "cantChange"
}

// The folder enabling a tresor syncs to (contracts §9, enableSync() with no
// path): its remembered folder while that is still there, else the default.
function rowTargetFolder(row) {
  var r = row || {}
  if (text(r.linkedPath) !== "" && r.linkedPathUsable === true) return text(r.linkedPath)
  return text(r.defaultPath)
}

// Where the custom folder picker (T43) opens: the folder the tresor syncs
// to, else its remembered folder while that is still usable, else the sync
// root, else home. An absolute path ending in one "/", so Zenity opens the
// folder instead of preselecting it as a name in its parent; "" when none of
// them is an absolute path.
function pickerStartFolder(row, syncRoot, home) {
  var r = row || {}
  var candidates = []
  if (r.synced === true) candidates.push(r.syncPath)
  if (r.linkedPathUsable === true) candidates.push(r.linkedPath)
  candidates.push(syncRoot, home)
  for (var i = 0; i < candidates.length; i++) {
    var path = text(candidates[i]).replace(/\/+$/, "")
    if (path.charAt(0) === "/") return path + "/"
  }
  return ""
}

// A name on one line: line breaks (and other line separators) become a
// space, so a name can't break a title or a row across lines.
function oneLine(value) {
  return text(value).replace(/[\r\n\u000B\u000C\u0085\u2028\u2029]+/g, " ")
}

// What a tresor row is, as drawn (T62):
//   "synced"      syncing, or about to (enabling, moving)
//   "remembered"  not syncing, but its last folder is remembered
//                 ("Not syncing · <folder>", or the folder is gone)
//   "available"   not on this device
function rowKind(row) {
  var r = row || {}
  if (rowShowsSynced(r)) return "synced"
  return text(r.linkedPath) !== "" ? "remembered" : "available"
}

// Whether the row's folder can be opened: the folder it syncs to, or a
// remembered folder that is still there. Never a folder that would only
// exist once syncing starts.
function rowOpenable(row) {
  var r = row || {}
  if (r.synced === true) return text(r.syncPath) !== "" || text(r.linkedPath) !== ""
  return text(r.linkedPath) !== "" && r.linkedPathUsable === true
}

// Whether turning the row's switch on asks where to sync first (T62): a
// tresor with no remembered folder that is still there would land in the
// default location, so the user picks between it and a folder of their own.
// A remembered folder still there syncs in one click.
function rowAsksWhere(row) {
  var r = row || {}
  if (r.synced === true) return false
  return !(text(r.linkedPath) !== "" && r.linkedPathUsable === true)
}

// Why a row's icon can't be used now, in the switch's terms: "" (it can),
// "pending" (an action on the row is under way) or "paused" (it needs the
// daemon, which is stopped).
function rowBlockReason(row, running, needsDaemon) {
  if (rowPending(row) !== "") return "pending"
  return needsDaemon && running !== true ? "paused" : ""
}

// The row's icon button (T62), between the name and the switch:
//   { action, enabled, reason }
// action is "change" (a synced row that may move: pick a folder, then
// moveSync), "forget" (a remembered folder that may be forgotten) or ""
// (none: an available row, or no rights). Changing needs the daemon;
// forgetting doesn't. It follows what the row is now, not where a pending
// action takes it: while any action on the row runs (starting, stopping,
// moving, forgetting) the icon stays, disabled, with reason "pending", so it
// doesn't vanish under the pointer or the cursor.
function rowIcon(row, running) {
  var r = row || {}
  var kind = r.synced === true ? "synced" : (text(r.linkedPath) !== "" ? "remembered" : "available")
  if (kind === "synced" && r.canMove === true) {
    var why = rowBlockReason(r, running, true)
    return { action: "change", enabled: why === "", reason: why }
  }
  if (kind === "remembered" && r.canForget === true) {
    var reason = rowBlockReason(r, running, false)
    return { action: "forget", enabled: reason === "", reason: reason }
  }
  return { action: "", enabled: false, reason: "" }
}

// ---------------------------------------------------------------------------
// Confirmations

// ConfirmDialog wraps only at break opportunities (Text.WordWrap), so a long
// name or path segment without spaces would run out of the card.
var ZERO_WIDTH_SPACE = String.fromCharCode(0x200B)
var CONFIRM_NAME_MAX = 60
var CONFIRM_RUN_MAX = 24

// A name longer than CONFIRM_NAME_MAX code points, cut with an ellipsis.
function confirmName(name) {
  var chars = codePoints(name)
  if (chars.length <= CONFIRM_NAME_MAX) return name
  return chars.slice(0, CONFIRM_NAME_MAX - 1).join("").replace(/\s+$/, "") + "\u2026"
}

// Adds invisible break opportunities (U+200B): after every "/", and inside
// any run of more than CONFIRM_RUN_MAX characters without one. The
// characters shown stay the same.
function breakable(value) {
  var chars = codePoints(value)
  var out = ""
  var run = 0
  for (var i = 0; i < chars.length; i++) {
    var c = chars[i]
    var next = i + 1 < chars.length ? chars[i + 1] : ""
    out += c
    if (/\s/.test(c) || c === ZERO_WIDTH_SPACE) {
      run = 0
    } else if (c === "/") {
      if (next !== "") out += ZERO_WIDTH_SPACE
      run = 0
    } else if (++run >= CONFIRM_RUN_MAX && next !== "" && next !== "/" && !/\s/.test(next)) {
      out += ZERO_WIDTH_SPACE
      run = 0
    }
  }
  return out
}

// Title, message and confirm label for service.pendingConfirmation (contracts
// §3): {title, message, confirmLabel, destructive}; null without one. Paths
// are shortened against home when it is given, long names cut, and both get
// break opportunities (breakable()) so they wrap inside the dialog. The path
// is never cut: it is the folder being confirmed.
function confirmationText(confirmation, tr, trn, fmt, home) {
  if (!confirmation || typeof confirmation !== "object") return null
  var L = lookups(tr, trn, fmt)
  var name = breakable(confirmName(text(confirmation.tresorName) || text(confirmation.tresorId)))
  var path = breakable(shortPath(text(confirmation.path), home))
  switch (confirmation.kind) {
  case "merge-folder":
    return {
      title: L.t("confirm.mergeTitle"),
      message: L.tn("confirm.mergeMessage", count(confirmation.entryCount), [path, name]),
      confirmLabel: L.t("confirm.mergeConfirm"),
      destructive: false
    }
  case "move-folder":
    return {
      title: L.t("confirm.moveTitle"),
      message: L.t("confirm.moveMessage", [name, path]),
      confirmLabel: L.t("confirm.moveConfirm"),
      destructive: false
    }
  case "forget-folder":
    return {
      title: L.t("confirm.forgetTitle"),
      message: L.t("confirm.forgetMessage", [name, path]),
      confirmLabel: L.t("confirm.forgetConfirm"),
      destructive: false
    }
  case "sign-out":
    return {
      title: L.t("confirm.signOutTitle"),
      message: L.t("confirm.signOutMessage"),
      confirmLabel: L.t("confirm.signOutConfirm"),
      destructive: false
    }
  case "unlink-device":
    return {
      title: L.t("confirm.unlinkTitle"),
      message: L.t("confirm.unlinkMessage"),
      confirmLabel: L.t("confirm.unlinkConfirm"),
      destructive: true
    }
  default:
    return {
      title: L.t("confirm.genericTitle"),
      message: L.t("confirm.genericMessage"),
      confirmLabel: L.t("confirm.genericConfirm"),
      destructive: false
    }
  }
}

// ---------------------------------------------------------------------------
// Activity tab (contracts §5)

// Whole literal keys per transfer status; anything else reads "syncing".
var TRANSFER_STATUS_KEYS = {
  uploading: "activity.uploading",
  downloading: "activity.downloading"
}

// The last path component: active rows carry the path inside the tresor.
function baseName(path) {
  var value = text(path).replace(/\/+$/, "")
  return value.substring(value.lastIndexOf("/") + 1)
}

// The name a file row shows: the last part of an active row's fileName (a
// path inside the tresor), a recent row's name (its path's last part when
// it has none).
function activityFileName(row, active) {
  var r = row || {}
  if (active) return baseName(r.fileName)
  return text(r.name) !== "" ? text(r.name) : baseName(r.path)
}

// The local file Service.openFile/showFileInFiles act on, "" when there is
// none (as Service._filePath): an active row's localPath only while canOpen
// is true (the file may not be on this device yet), a recent row's path (a
// file the scan found on disk). Only absolute paths count.
function activityFilePath(row, active) {
  var r = row || {}
  if (active && r.canOpen !== true) return ""
  var path = text(active ? r.localPath : r.path)
  return path.charAt(0) === "/" ? path : ""
}

function activityCanOpen(row, active) {
  return activityFilePath(row, active) !== ""
}

// The service shows the same file it opens, so the two go together.
function activityCanShow(row, active) {
  return activityCanOpen(row, active)
}

// 0..1, or -1 when the CLI gave none (null, missing, not a number).
function activityProgress(row) {
  var p = row ? row.progress : null
  if (p === null || p === undefined || p === "" || typeof p === "boolean") return -1
  var n = Number(p)
  if (!isFinite(n)) return -1
  return Math.max(0, Math.min(1, n))
}

// "a · b" or "a · b · c" from the non-empty parts.
function joinMeta(L, parts) {
  var kept = parts.filter(function(part) { return part !== "" })
  if (kept.length >= 3) return L.t("activity.metaThree", kept.slice(0, 3))
  if (kept.length === 2) return L.t("activity.metaTwo", kept)
  return kept.length === 1 ? kept[0] : ""
}

// "Documents · uploading · 42 %"; the percentage only when the CLI gave one.
// Floored, so a file never reads 100 % before it's done.
function activeFileMeta(row, tr, fmt) {
  var r = row || {}
  var L = lookups(tr, undefined, fmt)
  var statusKey = own(TRANSFER_STATUS_KEYS, text(r.status))
  var status = L.t(statusKey !== undefined ? statusKey : "activity.transferring")
  var p = activityProgress(r)
  var percent = p < 0 ? "" : L.t("activity.percent", [formatter(fmt)(Math.floor(p * 100))])
  return joinMeta(L, [text(r.tresorName), status, percent])
}

// A recent row seen finishing a transfer has `syncedTs` (T58): its time is
// when it synced, else when it was modified.
function recentSynced(row) {
  var ts = row ? Number(row.syncedTs) : NaN
  return isFinite(ts) && ts > 0
}

function recentTimestamp(row) {
  if (!row) return undefined
  return recentSynced(row) ? Number(row.syncedTs) : row.modifiedTs
}

// The time part of a recent row: "synced 2 min ago" for a synced file, the
// plain "5 min ago" for a modified one. `when` is the formatted time.
function recentWhenText(row, when, tr) {
  var w = text(when)
  if (w === "" || !recentSynced(row)) return w
  return lookups(tr).t("activity.syncedWhen", [w])
}

// The folder inside the tresor is cut in the middle past this many
// characters, so the time at the end of the line stays visible.
var RECENT_FOLDER_MAX_CHARS = 32

// "Documents · Reports/2026 · 5 min ago". `when` is the already formatted
// time (Model.relativeTime, or its date marker formatted in QML); a file at
// the tresor's top level has no folder part.
function recentFileMeta(row, when, tr) {
  var r = row || {}
  var L = lookups(tr)
  var folder = elidePathMiddle(text(r.folder).replace(/^\/+|\/+$/g, ""), RECENT_FOLDER_MAX_CHARS)
  return joinMeta(L, [text(r.tresorName), folder, text(when)])
}

// Cursor ids for the "files" section: an active and a recent file can share
// a key, and a list could repeat one, so ids are prefixed by list and a
// repeat gets "#2", "#3", … Missing keys fall back to the row's position.
function activityIds(rows, prefix) {
  var seen = {}
  return (rows || []).map(function(row, index) {
    var key = row && row.key !== undefined && row.key !== null && String(row.key) !== "" ? String(row.key) : "#" + index
    var id = prefix + ":" + key
    var n = (seen[id] || 0) + 1
    seen[id] = n
    return n === 1 ? id : id + "#" + n
  })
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
    elidePathMiddle: elidePathMiddle,
    ENGLISH: ENGLISH,
    iconStatus: iconStatus,
    phaseTone: phaseTone,
    phaseEntry: phaseEntry,
    tooltipEntry: tooltipEntry,
    heroMeta: heroMeta,
    tooltip: tooltip,
    progressValue: progressValue,
    listOf: listOf,
    tresorGroups: tresorGroups,
    tresorMeta: tresorMeta,
    rowSwitch: rowSwitch,
    rowSwitchReason: rowSwitchReason,
    rowTargetFolder: rowTargetFolder,
    pickerStartFolder: pickerStartFolder,
    rowKind: rowKind,
    oneLine: oneLine,
    fillPlaceholders: fillPlaceholders,
    rowOpenable: rowOpenable,
    rowAsksWhere: rowAsksWhere,
    rowIcon: rowIcon,
    confirmationText: confirmationText,
    confirmName: confirmName,
    breakable: breakable,
    activityFileName: activityFileName,
    activityFilePath: activityFilePath,
    activityCanOpen: activityCanOpen,
    activityCanShow: activityCanShow,
    activityProgress: activityProgress,
    activeFileMeta: activeFileMeta,
    recentFileMeta: recentFileMeta,
    recentSynced: recentSynced,
    recentTimestamp: recentTimestamp,
    recentWhenText: recentWhenText,
    activityIds: activityIds
  }
}
