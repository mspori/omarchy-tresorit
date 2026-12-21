// Desktop notification rules (T35). Pure functions, no QML: Service.qml
// calls evaluate() after every applied snapshot and buildArgv() for each
// event it returns, then hands the argv to its launcher (never a shell).
//
// Per event the memory holds the condition's last known value:
//   undefined = not seen yet (seeded without notifying, so nothing fires
//               for the state Tresorit was already in when the shell started)
//   true      = condition on (already notified, or suppressed)
//   false     = condition off
// An event fires only on a known false → true change, once, and again only
// after its condition went false. A snapshot that can't tell (daemon not
// running, signed out for errors/restriction) leaves the memory alone, so
// pausing and resuming never re-notifies.

var EVENTS = ["syncErrors", "restricted", "signedOut"]

var KEYS = {
  syncErrors: { headline: "notify.syncErrors", body: "notify.syncErrorsBody" },
  restricted: { headline: "notify.restricted", body: "notify.restrictedBody" },
  signedOut: { headline: "notify.signedOut", body: "notify.signedOutBody" }
}

// nf-md-alert, nf-md-logout
var GLYPHS = { syncErrors: "\u{F0026}", restricted: "\u{F0026}", signedOut: "\u{F0343}" }

// The plugin id (manifest.json), which is also Panel.qml's IPC target.
var PLUGIN_ID = "io.github.mspori.tresorit"
var OPEN_EXEC = ["omarchy-shell", PLUGIN_ID, "open"]

function isRestricted(text) {
  var value = String(text || "").trim()
  return value !== "" && value.toLowerCase() !== "normal"
}

// Whether a snapshot can't see transfer errors even though it reports 0:
// the transfers call failed (ok false), no tresor rows yet (daemon just
// started or signed in), or a synced tresor without a transfers row
// (status "unknown").
function errorsHidden(snap) {
  if (snap.ok === false) return true
  if (!Array.isArray(snap.tresors) || snap.tresors.length === 0) return true
  for (var i = 0; i < snap.tresors.length; i++) {
    var row = snap.tresors[i]
    if (row && row.synced === true && row.transfer && row.transfer.status === "unknown") return true
  }
  return false
}

// syncErrors for one snapshot: true when it shows errors, false when it
// shows none and could have seen them, null otherwise.
function errorCondition(snap, signedIn) {
  if (!signedIn) return null
  var errors = Number(snap.totals && snap.totals.errors)
  if (isFinite(errors) && errors > 0) return true
  return errorsHidden(snap) ? null : false
}

// The condition per event for one snapshot: true, false or null (unknown).
function conditions(s) {
  var snap = s && typeof s === "object" ? s : {}
  var live = snap.installed !== false && snap.running === true
  var signedIn = live && snap.authenticated === true
  return {
    syncErrors: errorCondition(snap, signedIn),
    restricted: signedIn ? isRestricted(snap.restrictionState) : null,
    signedOut: live ? snap.authenticated !== true : null
  }
}

// memory: object from the previous call ({} or null on the first snapshot).
// snapshot: the applied snapshot (contracts §4 fields).
// context: {enabled: bool (the `notifications` setting),
//           userCaused: {eventName: true} for events a user action explains
//           (Service sets signedOut after signOut()/unlinkDevice())}.
// Returns {memory, events: [{event, count?, text?}]}.
function evaluate(memory, snapshot, context) {
  var prev = memory && typeof memory === "object" ? memory : {}
  var ctx = context || {}
  var userCaused = ctx.userCaused || {}
  var now = conditions(snapshot)
  var next = {}
  // Sync errors and restrictions belong to one account: when another account
  // shows up, the previous account's "already notified" doesn't carry over,
  // so the new account's errors or restriction notify. Signed-out memory is
  // kept. "" (signed out) keeps the remembered account; the first account
  // after start is seeded silently like everything else.
  var key = snapshot && typeof snapshot === "object" ? String(snapshot.accountKey || "") : ""
  next.accountKey = key !== "" ? key : (prev.accountKey || "")
  if (key !== "" && prev.accountKey && prev.accountKey !== key) {
    var copy = {}
    for (var k in prev) copy[k] = prev[k]
    copy.syncErrors = false
    copy.restricted = false
    prev = copy
  }
  var events = []
  for (var i = 0; i < EVENTS.length; i++) {
    var name = EVENTS[i]
    var value = now[name]
    var before = prev[name]
    if (value === null) {
      next[name] = before
      continue
    }
    next[name] = value
    if (value !== true || before !== false) continue
    if (ctx.enabled === false || userCaused[name] === true) continue
    var event = { event: name }
    if (name === "syncErrors") event.count = Number(snapshot.totals.errors)
    if (name === "restricted") event.text = String(snapshot.restrictionState || "")
    events.push(event)
  }
  return { memory: next, events: events }
}

// Untrusted text for a notification body: no control characters, one line,
// at most 200 characters, and nothing the notification daemon reads as
// markup. Its renderer (plugins/notifications/Markup.js) decodes entities up
// to three times before it restores allowed tags and links, so escaping
// is undone there. Instead & < > become lookalikes that are never markup
// (U+FF06 ＆, U+2039 ‹, U+203A ›), and a word joiner between ":" and "//"
// stops bare URLs (https://…) from being linked.
function cleanText(text) {
  var value = String(text || "").replace(/[\u0000-\u001f\u007f]+/g, " ").replace(/\s+/g, " ").trim()
  if (value.length > 200) value = value.substring(0, 199) + "…"
  return value.replace(/&/g, "\uFF06").replace(/</g, "\u2039").replace(/>/g, "\u203A")
    .replace(/:\/\//g, ":" + WORD_JOINER + "//")
}

// Fills %1 like QString.arg(): the value is inserted literally, so "$&" or
// "$`" in it are not expanded as String.replace patterns.
function fill(template, value) {
  var text = String(template)
  var at = text.indexOf("%1")
  return at === -1 ? text : text.substring(0, at) + String(value) + text.substring(at + 2)
}

// omarchy-notification-send has no "--": a headline or body that starts with
// "-" could be read as one of its options (-u, --exec, --image=…). A leading
// word joiner (U+2060, invisible) keeps it text.
var WORD_JOINER = "\u2060"
function notOption(text) {
  var value = String(text)
  return value.charAt(0) === "-" ? WORD_JOINER + value : value
}

// The omarchy-notification-send argv for one event. `tr(key)` returns a plain
// string, `trn(key, count)` a plural form, `formatNumber(n)` a localized
// number. Untrusted text only ever fills a placeholder of a translated body
// and is one argv item. A headline or body that would start with "-" gets a
// leading word joiner (notOption), so the script never reads it as an option.
function buildArgv(event, tr, trn, formatNumber) {
  var keys = KEYS[event.event]
  if (!keys) return null
  var argv = ["omarchy-notification-send", "-g", GLYPHS[event.event]]
  var headline
  var body
  if (event.event === "syncErrors") {
    var count = Number(event.count) || 0
    var shown = typeof formatNumber === "function" ? formatNumber(count) : String(count)
    headline = fill(trn("notify.syncErrors", count), shown)
    body = tr("notify.syncErrorsBody")
  } else if (event.event === "restricted") {
    argv.push("-u", "critical")
    headline = tr("notify.restricted")
    body = fill(tr("notify.restrictedBody"), cleanText(event.text))
  } else {
    headline = tr("notify.signedOut")
    body = tr("notify.signedOutBody")
  }
  return argv.concat([notOption(headline), notOption(body), "--exec"], OPEN_EXEC)
}

if (typeof module !== "undefined")
  module.exports = { EVENTS: EVENTS, KEYS: KEYS, GLYPHS: GLYPHS, OPEN_EXEC: OPEN_EXEC,
                     conditions: conditions, evaluate: evaluate, buildArgv: buildArgv,
                     cleanText: cleanText, isRestricted: isRestricted, fill: fill,
                     notOption: notOption, WORD_JOINER: WORD_JOINER }
