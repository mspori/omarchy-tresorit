const assert = require("node:assert/strict")
const Model = require("../../Model.js")
const en = require("../../i18n/en.json")

const HOME = "/home/u"
const PHASES = ["notInstalled", "unavailable", "stopped", "signedOut", "restricted", "error", "syncing", "idle"]

// Fake lookups that record what was asked, as the shell's strings.t/tn would.
function recorder() {
  const calls = []
  return {
    calls,
    tr: (key, fallback) => { calls.push(["t", key]); return "T(" + key + ")" },
    trn: (key, n, fallback) => { calls.push(["tn", key, n]); return "N(" + key + ":%1)" },
    fmt: (v) => "<" + v + ">"
  }
}

// ---------------------------------------------------------------------------
// The English table matches en.json, key for key and form for form.

for (const [key, english] of Object.entries(Model.ENGLISH)) {
  assert.ok(key in en, key + " is in en.json")
  if (Array.isArray(english)) {
    assert.deepEqual(en[key], { one: english[0], other: english[1] }, key)
  } else {
    assert.equal(en[key], english, key)
  }
}

// ---------------------------------------------------------------------------
// iconStatus / phaseTone (contracts §11)

const ICON = {
  notInstalled: "missing", unavailable: "attention", stopped: "paused", signedOut: "signedOut",
  restricted: "attention", error: "attention", syncing: "syncing", idle: "idle"
}
const TONE = {
  notInstalled: "dim", unavailable: "urgent", stopped: "dim", signedOut: "dim",
  restricted: "urgent", error: "urgent", syncing: "foreground", idle: "foreground"
}
for (const phase of PHASES) {
  assert.equal(Model.iconStatus(phase), ICON[phase], "iconStatus " + phase)
  assert.equal(Model.phaseTone(phase), TONE[phase], "phaseTone " + phase)
}
assert.equal(Model.iconStatus(""), "idle")
assert.equal(Model.iconStatus(undefined), "idle")
assert.equal(Model.iconStatus("bogus"), "attention")
assert.equal(Model.iconStatus("constructor"), "attention")
assert.equal(Model.iconStatus("__proto__"), "attention")
assert.equal(Model.phaseTone(""), "dim")
assert.equal(Model.phaseTone("toString"), "urgent")

// ---------------------------------------------------------------------------
// phaseEntry: whole literal keys, counts only for the plural phases.

for (const phase of PHASES) {
  const entry = Model.phaseEntry(phase, { filesLeft: 4, errors: 2 })
  assert.equal(entry.key, "phase." + phase)
  const plural = typeof en[entry.key] === "object"
  assert.equal(entry.count !== undefined, plural, phase + ": count iff plural")
}
assert.equal(Model.phaseEntry("syncing", { filesLeft: 4, errors: 2 }).count, 4)
assert.equal(Model.phaseEntry("error", { filesLeft: 4, errors: 2 }).count, 2)
assert.deepEqual(Model.phaseEntry("syncing", null), { key: "hero.syncingUnknown", count: undefined })
assert.deepEqual(Model.phaseEntry("syncing", { filesLeft: 0 }), { key: "hero.syncingUnknown", count: undefined })
assert.deepEqual(Model.phaseEntry("error", { filesLeft: 3, errors: 0 }), { key: "hero.errorsUnknown", count: undefined })
for (const totals of [null, {}, { filesLeft: 0, errors: 0 }]) {
  for (const phase of ["syncing", "error"]) {
    const entry = Model.phaseEntry(phase, totals)
    assert.equal(typeof en[entry.key], "string", phase + " without a count reads a plain entry")
  }
}
assert.equal(Model.phaseEntry("", {}), null)
assert.equal(Model.phaseEntry("hasOwnProperty", {}), null)

// ---------------------------------------------------------------------------
// heroMeta: every phase

const hero = (s) => Model.heroMeta(Object.assign({ hasSnapshot: true, totals: {} }, s))
const heroText = (s) => hero(s).text

assert.deepEqual(hero({ phase: "idle" }), { text: "Up to date", urgent: false })
assert.deepEqual(hero({ phase: "notInstalled" }), { text: "Not installed", urgent: false })
assert.deepEqual(hero({ phase: "unavailable" }), { text: "Can't reach Tresorit", urgent: true })
assert.deepEqual(hero({ phase: "stopped" }), { text: "Paused", urgent: false })
assert.deepEqual(hero({ phase: "signedOut" }), { text: "Signed out", urgent: false })
assert.deepEqual(hero({ phase: "syncing", totals: { filesLeft: 12 } }), { text: "Syncing 12 files", urgent: false })
assert.deepEqual(hero({ phase: "error", totals: { errors: 3 } }), { text: "3 files can't sync", urgent: true })

// Plural boundaries.
assert.equal(heroText({ phase: "syncing", totals: { filesLeft: 1 } }), "Syncing 1 file")
assert.equal(heroText({ phase: "syncing", totals: { filesLeft: 2 } }), "Syncing 2 files")
// No count (indexing, or no totals): no "0 files", a plain line instead.
assert.deepEqual(hero({ phase: "syncing", totals: { filesLeft: 0 } }), { text: "Syncing…", urgent: false })
assert.equal(heroText({ phase: "syncing", totals: undefined }), "Syncing…")
assert.equal(heroText({ phase: "syncing", totals: { filesLeft: "abc" } }), "Syncing…")
assert.equal(heroText({ phase: "error", totals: { errors: 1 } }), "1 file can't sync")
assert.deepEqual(hero({ phase: "error", totals: { errors: 0 } }), { text: "Some files can't sync", urgent: true })
assert.equal(heroText({ phase: "error", totals: undefined }), "Some files can't sync")
// Files left but no error count: not "· 0 errors".
assert.equal(heroText({ phase: "error", totals: { filesLeft: 5, errors: 0 } }), "Some files can't sync")

// Syncing with failed files: one pattern with two filled placeholders.
assert.deepEqual(hero({ phase: "error", totals: { filesLeft: 12, errors: 2 } }),
  { text: "Syncing 12 files · 2 errors", urgent: true })
assert.equal(heroText({ phase: "error", totals: { filesLeft: 1, errors: 1 } }), "Syncing 1 file · 1 error")

// Restricted: one friendly line; the raw CLI value is never shown.
const RESTRICTED = "Your Tresorit account is restricted. Open Tresorit to see why."
for (const state of ["", "Restricted", "SubscriptionExpired", "<b>x</b> %2 $&"]) {
  assert.deepEqual(hero({ phase: "restricted", restrictionState: state }), { text: RESTRICTED, urgent: true }, "restricted " + state)
}

// Before the first snapshot: a quiet loading line, never an error.
assert.deepEqual(Model.heroMeta({ phase: "", hasSnapshot: false }), { text: "Checking status…", urgent: false })
assert.deepEqual(Model.heroMeta(null), { text: "Checking status…", urgent: false })
// An unknown phase reads like unavailable.
for (const phase of ["weird", "constructor", "__proto__"]) {
  assert.deepEqual(hero({ phase }), { text: "Can't reach Tresorit", urgent: true }, "unknown phase " + phase)
}

// Error precedence over the phase, for every phase.
const error = { messageKey: "error.cli.invalidTresorId", message: "The tresor doesn't exist", detail: "" }
for (const phase of PHASES.concat(["weird"])) {
  assert.deepEqual(hero({ phase, lastError: error, totals: { filesLeft: 3 } }),
    { text: "The tresor doesn't exist", urgent: true }, "error over " + phase)
}
// Before the first snapshot: the loading line, never the error.
assert.deepEqual(Model.heroMeta({ phase: "", hasSnapshot: false, lastError: error }), { text: "Checking status…", urgent: false })
assert.deepEqual(Model.heroMeta({ phase: "idle", hasSnapshot: false, lastError: error }), { text: "Checking status…", urgent: false })
assert.deepEqual(Model.heroMeta({ phase: "", lastError: error }), { text: "Checking status…", urgent: false })
// A pending action still wins over loading.
assert.equal(Model.heroMeta({ phase: "", hasSnapshot: false, pendingAction: "starting" }).text, "Starting sync…")
// messageKey translated; its message is the fallback; missing both → generic.
assert.equal(Model.heroMeta({ phase: "idle", lastError: error }, (k, f) => k === "error.cli.invalidTresorId" ? "Kein Tresor" : f).text, "Kein Tresor")
assert.equal(Model.heroMeta({ phase: "idle", lastError: error }, (k, f) => f !== undefined ? f : k).text, "The tresor doesn't exist")
assert.equal(Model.heroMeta({ phase: "idle", lastError: error }, (k) => k).text, "The tresor doesn't exist") // catalog without the key
assert.equal(Model.heroMeta({ phase: "idle", lastError: { messageKey: "", message: "Plain" } }).text, "Plain")
assert.equal(Model.heroMeta({ phase: "idle", lastError: { messageKey: "error.x" } }, (k, f) => f !== undefined ? f : k).text, "Something went wrong")
assert.equal(Model.heroMeta({ phase: "idle", lastError: {} }).text, "Something went wrong")
assert.equal(Model.heroMeta({ phase: "idle", lastError: { message: "<i>%1</i>" } }).text, "<i>%1</i>")

// Pending action labels win over errors and the phase.
const PENDING = {
  starting: "Starting sync…", stopping: "Pausing sync…", signingIn: "Signing in…",
  signingOut: "Signing out…", unlinking: "Unlinking this device…"
}
for (const [action, label] of Object.entries(PENDING)) {
  assert.deepEqual(hero({ phase: "stopped", pendingAction: action, lastError: error }), { text: label, urgent: false })
}
assert.equal(heroText({ phase: "idle", pendingAction: "" }), "Up to date")
assert.equal(heroText({ phase: "idle", pendingAction: "constructor" }), "Up to date")

// Lookups: keys and counts reach the injected functions; numbers through fmt.
{
  const r = recorder()
  const meta = Model.heroMeta({ phase: "error", hasSnapshot: true, totals: { filesLeft: 1234, errors: 5 } }, r.tr, r.trn, r.fmt)
  assert.equal(meta.text, "T(hero.syncingWithErrors)")
  assert.deepEqual(r.calls, [["tn", "phase.syncing", 1234], ["tn", "hero.errorCount", 5], ["t", "hero.syncingWithErrors"]])
  const tn = (k, n) => k === "phase.syncing" ? "%1 Dateien" : k === "hero.errorCount" ? "%1 Fehler" : k
  const t = (k, f) => k === "hero.syncingWithErrors" ? "%2 — %1" : f
  assert.equal(Model.heroMeta({ phase: "error", totals: { filesLeft: 1234, errors: 5 } }, t, tn, (v) => v === 1234 ? "1.234" : String(v)).text,
    "5 Fehler — 1.234 Dateien")
}
{
  const r = recorder()
  for (const phase of PHASES) Model.heroMeta({ phase, totals: phase === "error" ? { errors: 2 } : { filesLeft: 2 } }, r.tr, r.trn, r.fmt)
  const tCalls = r.calls.filter((c) => c[0] === "t").map((c) => c[1])
  const tnCalls = r.calls.filter((c) => c[0] === "tn").map((c) => c[1])
  for (const key of tCalls) assert.equal(typeof en[key], "string", "t() on plain " + key)
  for (const key of tnCalls) assert.equal(typeof en[key], "object", "tn() on plural " + key)
  assert.deepEqual(tnCalls.sort(), ["phase.error", "phase.syncing"])
}

// ---------------------------------------------------------------------------
// tooltip

const TOOLTIP = {
  notInstalled: "Tresorit isn't installed", unavailable: "Tresorit needs attention",
  stopped: "Tresorit: paused", signedOut: "Tresorit: signed out", restricted: "Tresorit needs attention",
  error: "Tresorit needs attention", syncing: "Tresorit: syncing", idle: "Tresorit: up to date"
}
for (const phase of PHASES) {
  assert.equal(Model.tooltip({ phase }), TOOLTIP[phase], "tooltip " + phase)
  assert.equal(Model.tooltipEntry(phase).key, "tooltip." + Model.iconStatus(phase))
}
assert.equal(Model.tooltip({ phase: "" }), "Tresorit")
assert.equal(Model.tooltip(undefined), "Tresorit")
{
  const r = recorder()
  assert.equal(Model.tooltip({ phase: "syncing" }, r.tr, r.trn, r.fmt), "T(tooltip.syncing)")
}

// ---------------------------------------------------------------------------
// progressValue: one syncing run

let run = Model.progressValue({ filesLeft: 10 }, 0, "syncing") // start
assert.deepEqual(run, { value: 0, max: 10 })
run = Model.progressValue({ filesLeft: 4 }, run.max, "syncing") // decrease
assert.equal(run.max, 10)
assert.ok(Math.abs(run.value - 0.6) < 1e-9)
run = Model.progressValue({ filesLeft: 25 }, run.max, "syncing") // increase mid-run: new max
assert.deepEqual(run, { value: 0, max: 25 })
run = Model.progressValue({ filesLeft: 5 }, run.max, "syncing")
assert.ok(Math.abs(run.value - 0.8) < 1e-9)
assert.equal(run.max, 25)
run = Model.progressValue({ filesLeft: 0 }, run.max, "syncing") // end
assert.deepEqual(run, { value: -1, max: 0 })
run = Model.progressValue({ filesLeft: 3 }, run.max, "syncing") // a new run starts fresh
assert.deepEqual(run, { value: 0, max: 3 })
// Not syncing, unknown or broken input: -1 and the run ends.
assert.deepEqual(Model.progressValue({ filesLeft: 3 }, 10, "idle"), { value: -1, max: 0 })
assert.deepEqual(Model.progressValue({ filesLeft: 3 }, 10, "error"), { value: -1, max: 0 })
assert.deepEqual(Model.progressValue({ filesLeft: 3 }, 10, "stopped"), { value: -1, max: 0 })
assert.deepEqual(Model.progressValue(null, 10), { value: -1, max: 0 })
assert.deepEqual(Model.progressValue({}, 10), { value: -1, max: 0 })
assert.deepEqual(Model.progressValue({ filesLeft: "abc" }, 10), { value: -1, max: 0 })
assert.deepEqual(Model.progressValue({ filesLeft: -2 }, 10), { value: -1, max: 0 })
// Without a phase the totals decide; a broken previous max starts over.
assert.deepEqual(Model.progressValue({ filesLeft: 2 }, 8), { value: 0.75, max: 8 })
assert.deepEqual(Model.progressValue({ filesLeft: 2 }, NaN), { value: 0, max: 2 })
assert.deepEqual(Model.progressValue({ filesLeft: 2 }, undefined), { value: 0, max: 2 })
assert.deepEqual(Model.progressValue({ filesLeft: "6" }, "12"), { value: 0.5, max: 12 })

// ---------------------------------------------------------------------------
// tresorGroups

function row(name, extra) {
  return Object.assign({
    id: name, name, synced: false, syncPath: "", linkedPath: "", linkedPathUsable: false,
    defaultPath: HOME + "/Tresorit/" + name, usesDefaultPath: true,
    transfer: { status: "idle", filesLeft: 0, errors: 0 },
    canEnable: true, canDisable: false, canMove: false, canForget: false, pending: ""
  }, extra || {})
}
const synced = (name, extra) => row(name, Object.assign({
  synced: true, syncPath: HOME + "/Tresorit/" + name, linkedPath: HOME + "/Tresorit/" + name,
  linkedPathUsable: true, canEnable: false, canDisable: true, canMove: true
}, extra || {}))

const input = [
  synced("photos"), row("Zeta"), synced("Älpler"), row("archive"), synced("Documents"),
  row("Beta", { pending: "enabling" }), synced("Music", { pending: "disabling" }),
  synced("Code", { pending: "moving" }), row("Old", { pending: "forgetting", linkedPath: "/x" }),
  "junk", null, row("alpha")
]
const frozen = JSON.stringify(input)
const groups = Model.tresorGroups(input)
assert.equal(JSON.stringify(input), frozen, "input not changed")
assert.deepEqual(groups.synced.map((r) => r.name), ["Älpler", "Beta", "Code", "Documents", "photos"])
assert.deepEqual(groups.available.map((r) => r.name), ["alpha", "archive", "Music", "Old", "Zeta"])
assert.strictEqual(groups.synced[1], input[5], "rows are passed through, not copied")
// Same name in different case: stable, then by id.
const twins = Model.tresorGroups([row("docs", { id: "c" }), row("Docs", { id: "a" }), row("docs", { id: "b" })])
assert.deepEqual(twins.available.map((r) => r.name + "/" + r.id), ["docs/b", "docs/c", "Docs/a"])
assert.deepEqual(Model.tresorGroups(undefined), { synced: [], available: [] })
assert.deepEqual(Model.tresorGroups({}), { synced: [], available: [] })
assert.deepEqual(Model.tresorGroups("Docs"), { synced: [], available: [] })
// An array-like (a QML list wrapper is one: Array.isArray is false) is read
// like an array.
const arrayLike = { length: 2, 0: synced("Docs"), 1: row("Archive") }
assert.deepEqual(Model.tresorGroups(arrayLike).synced.map((r) => r.name), ["Docs"])
assert.deepEqual(Model.tresorGroups(arrayLike).available.map((r) => r.name), ["Archive"])
assert.deepEqual(Model.listOf({ length: -1 }), [])
assert.deepEqual(Model.listOf({ length: 1.5 }), [])
assert.deepEqual(Model.listOf(null), [])
assert.deepEqual(Model.listOf(3), [])
// A repeated id shows once: the first row wins, wherever it would group.
const dupes = Model.tresorGroups([
  synced("Docs", { id: "d" }), row("Docs copy", { id: "d" }), row("Other", { id: "o" }),
  row("Other again", { id: "o", pending: "enabling" }), row("__proto__", { id: "__proto__" }), row("p2", { id: "__proto__" }),
  row("NoId1", { id: "" }), row("NoId2", { id: "" })
])
assert.deepEqual(dupes.synced.map((r) => r.name), ["Docs"])
assert.deepEqual(dupes.available.map((r) => r.name), ["__proto__", "NoId1", "NoId2", "Other"])
// Markup names pass through untouched.
const markup = Model.tresorGroups([row("<b>Bold</b>"), row("&amp;")])
assert.deepEqual(markup.available.map((r) => r.name), ["&amp;", "<b>Bold</b>"])

// ---------------------------------------------------------------------------
// tresorMeta

const meta = (r) => Model.tresorMeta(r, HOME)
assert.deepEqual(meta(synced("Documents")), {
  text: "~/Tresorit/Documents · Up to date", location: "~/Tresorit/Documents", status: "Up to date", custom: false, urgent: false
})
const custom = synced("Docs", {
  syncPath: HOME + "/Work/Docs", linkedPath: HOME + "/Work/Docs", usesDefaultPath: false,
  transfer: { status: "syncing", filesLeft: 3, errors: 0 }
})
assert.deepEqual(meta(custom), {
  text: "~/Work/Docs · 3 files left", location: "~/Work/Docs", status: "3 files left", custom: true, urgent: false
})
assert.equal(meta(synced("D", { transfer: { status: "syncing", filesLeft: 1, errors: 0 } })).text, "~/Tresorit/D · 1 file left")
assert.equal(meta(synced("D", { transfer: { status: "indexing", filesLeft: 0, errors: 0 } })).text, "~/Tresorit/D · Syncing…")
const failing = meta(synced("D", { transfer: { status: "syncing", filesLeft: 4, errors: 1 } }))
assert.equal(failing.text, "~/Tresorit/D · 1 file can't sync")
assert.equal(failing.urgent, true)
assert.equal(meta(synced("D", { transfer: { status: "idle", filesLeft: 0, errors: 2 } })).status, "2 files can't sync")
assert.equal(meta(synced("D", { transfer: undefined })).status, "Up to date")
// Outside home: the full path. No home: the full path too.
assert.equal(meta(synced("Ext", { syncPath: "/run/media/u/disk/Ext", usesDefaultPath: false })).text, "/run/media/u/disk/Ext · Up to date")
assert.equal(Model.tresorMeta(synced("Documents"), "").location, "/home/u/Tresorit/Documents")
// Synced with no path at all: just the status.
assert.equal(meta(synced("D", { syncPath: "", linkedPath: "" })).text, "Up to date")

// Not synced.
assert.deepEqual(meta(row("Archive")), { text: "Not on this device", location: "", status: "Not on this device", custom: false, urgent: false })
const unusable = meta(row("Old", { linkedPath: HOME + "/Old", linkedPathUsable: false }))
assert.equal(unusable.text, "Last folder ~/Old isn't available")
assert.equal(unusable.urgent, false)
const usable = meta(row("Old", { linkedPath: HOME + "/Work/Old", linkedPathUsable: true, usesDefaultPath: false }))
assert.equal(usable.text, "Not syncing · ~/Work/Old")
assert.equal(usable.location, "~/Work/Old")
assert.equal(usable.custom, true)

// Pending labels replace the rest.
const PENDING_ROW = { enabling: "Starting sync…", disabling: "Stopping sync…", moving: "Moving…", forgetting: "Forgetting folder…" }
for (const [pending, label] of Object.entries(PENDING_ROW)) {
  assert.deepEqual(meta(synced("D", { pending })), { text: label, location: "", status: label, custom: false, urgent: false })
}
assert.equal(meta(synced("D", { pending: "bogus" })).text, "~/Tresorit/D · Up to date")
// Enabling and moving name the folder they go to (pendingPath, T59): a sync
// with no confirmation still shows where the files will land. The location
// is a part of its own, so the view elides the path and keeps the label.
assert.deepEqual(meta(row("A", { pending: "enabling", pendingPath: HOME + "/Tresorit/A" })),
  { text: "~/Tresorit/A · Starting sync…", location: "~/Tresorit/A", status: "Starting sync…", custom: false, urgent: false })
assert.equal(meta(synced("D", { pending: "moving", pendingPath: "/mnt/x/D" })).text, "/mnt/x/D · Moving…")
// Other pending states ignore it.
assert.equal(meta(synced("D", { pending: "disabling", pendingPath: HOME + "/Tresorit/D" })).text, "Stopping sync…")
assert.equal(meta(row("A", { pending: "forgetting", pendingPath: HOME + "/A" })).text, "Forgetting folder…")

// Markup and placeholder-looking names and paths pass through untouched.
const evil = synced("<b>x</b>", { syncPath: HOME + "/<i>%2 $& %1</i>", usesDefaultPath: false, transfer: { status: "syncing", filesLeft: 2, errors: 0 } })
assert.equal(meta(evil).text, "~/<i>%2 $& %1</i> · 2 files left")
assert.equal(meta(row("x", { linkedPath: HOME + "/%1<b>", linkedPathUsable: false })).text, "Last folder ~/%1<b> isn't available")

// Lookups.
{
  const r = recorder()
  Model.tresorMeta(custom, HOME, r.tr, r.trn, r.fmt)
  assert.deepEqual(r.calls, [["tn", "tresor.filesLeft", 3], ["t", "tresor.meta"]])
  const t = (k, f) => k === "tresor.meta" ? "%2 — %1" : f
  assert.equal(Model.tresorMeta(custom, HOME, t, undefined, (v) => "[" + v + "]").text, "[3] files left — ~/Work/Docs")
}

// ---------------------------------------------------------------------------
// rowSwitch

const sw = Model.rowSwitch
assert.deepEqual(sw(synced("D"), true), { visible: true, checked: true, enabled: true, busy: false })
assert.deepEqual(sw(row("A"), true), { visible: true, checked: false, enabled: true, busy: false })
assert.deepEqual(sw(synced("D"), false), { visible: true, checked: true, enabled: false, busy: false })
assert.deepEqual(sw(row("A"), false), { visible: true, checked: false, enabled: false, busy: false })
assert.deepEqual(sw(row("A", { pending: "enabling" }), true), { visible: true, checked: true, enabled: false, busy: true })
assert.deepEqual(sw(synced("D", { pending: "disabling" }), true), { visible: true, checked: false, enabled: false, busy: true })
assert.deepEqual(sw(synced("D", { pending: "moving" }), true), { visible: true, checked: true, enabled: false, busy: true })
assert.deepEqual(sw(row("A", { pending: "forgetting" }), true), { visible: true, checked: false, enabled: false, busy: true })
// Neither direction allowed: hidden (unless synced or pending).
assert.deepEqual(sw(row("A", { canEnable: false }), true), { visible: false, checked: false, enabled: false, busy: false })
assert.deepEqual(sw(synced("D", { canDisable: false }), true), { visible: true, checked: true, enabled: false, busy: false })
// Only the direction the row would go counts.
assert.equal(sw(row("A", { canEnable: false, canDisable: true }), true).enabled, false)
assert.equal(sw(row("A"), "yes").enabled, false)
assert.deepEqual(sw(undefined, true), { visible: false, checked: false, enabled: false, busy: false })
// Why it can't be used.
assert.equal(Model.rowSwitchReason(synced("D"), true), "")
assert.equal(Model.rowSwitchReason(synced("D"), false), "paused")
assert.equal(Model.rowSwitchReason(row("A", { pending: "enabling" }), true), "pending")
assert.equal(Model.rowSwitchReason(synced("D", { canDisable: false }), true), "cantChange")

// ---------------------------------------------------------------------------
// Row kinds, the row icon (T62), opening and asking where to sync

{
  const linked = { linkedPath: "/home/u/Work/Old", linkedPathUsable: true, usesDefaultPath: false, canForget: true }
  const gone = { linkedPath: "/home/u/Gone", linkedPathUsable: false, canForget: true }
  const icon = Model.rowIcon

  // Kinds, as drawn: pending rows sit where they are going.
  assert.equal(Model.rowKind(synced("D")), "synced")
  assert.equal(Model.rowKind(row("A")), "available")
  assert.equal(Model.rowKind(row("A", linked)), "remembered")
  assert.equal(Model.rowKind(row("A", gone)), "remembered", "a remembered folder that is gone")
  assert.equal(Model.rowKind(row("A", { pending: "enabling" })), "synced")
  assert.equal(Model.rowKind(synced("D", { pending: "disabling" })), "remembered", "keeps its folder")
  assert.equal(Model.rowKind(row("A", Object.assign({ pending: "forgetting" }, linked))), "remembered")
  assert.equal(Model.rowKind(undefined), "available")

  // Synced: change folder, needs the daemon and move rights.
  assert.deepEqual(icon(synced("D"), true), { action: "change", enabled: true, reason: "" })
  assert.deepEqual(icon(synced("D"), false), { action: "change", enabled: false, reason: "paused" })
  assert.deepEqual(icon(synced("D", { pending: "moving" }), true), { action: "change", enabled: false, reason: "pending" })
  assert.deepEqual(icon(synced("D", { canMove: false }), true), { action: "", enabled: false, reason: "" }, "no move rights")
  // Remembered: forget folder, also while paused.
  assert.deepEqual(icon(row("A", linked), true), { action: "forget", enabled: true, reason: "" })
  assert.deepEqual(icon(row("A", linked), false), { action: "forget", enabled: true, reason: "" })
  assert.deepEqual(icon(row("A", gone), true), { action: "forget", enabled: true, reason: "" })
  assert.deepEqual(icon(row("A", Object.assign({ pending: "forgetting" }, linked)), true),
    { action: "forget", enabled: false, reason: "pending" })
  assert.deepEqual(icon(row("A", Object.assign({}, linked, { canForget: false })), true), { action: "", enabled: false, reason: "" })
  // Not on this device: only the switch.
  assert.deepEqual(icon(row("A"), true), { action: "", enabled: false, reason: "" })
  assert.deepEqual(icon(undefined, true), { action: "", enabled: false, reason: "" })
  // Starting or stopping keeps the icon the row has now, disabled.
  assert.deepEqual(icon(synced("D", { pending: "disabling" }), true), { action: "change", enabled: false, reason: "pending" })
  assert.deepEqual(icon(row("A", Object.assign({ pending: "enabling" }, linked)), true),
    { action: "forget", enabled: false, reason: "pending" })
  assert.deepEqual(icon(row("A", { pending: "enabling" }), true), { action: "", enabled: false, reason: "" }, "nothing before, nothing now")

  // One-line names and one-pass placeholders.
  assert.equal(Model.oneLine("Q1\nReports\r\nfinal\u2028x"), "Q1 Reports final x")
  assert.equal(Model.oneLine(null), "")
  assert.equal(Model.fillPlaceholders("%1 (%2)", ["Sync to /home/u/%2 and %1", "Space"]), "Sync to /home/u/%2 and %1 (Space)")

  // Opening: the synced folder, or a remembered one that is still there.
  assert.equal(Model.rowOpenable(synced("D")), true)
  assert.equal(Model.rowOpenable(row("A", linked)), true)
  assert.equal(Model.rowOpenable(row("A", gone)), false)
  assert.equal(Model.rowOpenable(row("A")), false)
  assert.equal(Model.rowOpenable(null), false)

  // Asking where to sync: only when the default location would be used.
  assert.equal(Model.rowAsksWhere(row("A")), true)
  assert.equal(Model.rowAsksWhere(row("A", gone)), true, "the remembered folder is gone")
  assert.equal(Model.rowAsksWhere(row("A", linked)), false, "one click back to the remembered folder")
  assert.equal(Model.rowAsksWhere(synced("D")), false)

  assert.equal(Model.rowTargetFolder(row("A", linked)), "/home/u/Work/Old")
  assert.equal(Model.rowTargetFolder(row("A", { linkedPath: "/home/u/Gone", linkedPathUsable: false })), row("A").defaultPath)
  assert.equal(Model.rowTargetFolder(null), "")
}

// ---------------------------------------------------------------------------
// confirmationText

const ct = (c) => Model.confirmationText(c, undefined, undefined, undefined, HOME)
// Names and paths carry invisible break opportunities (U+200B); most checks
// compare the text without them.
const ZWSP = "\u200B"
const plain = (s) => s.split(ZWSP).join("")
const base = { tresorId: "docs", tresorName: "Documents", path: HOME + "/Tresorit/Documents", entryCount: 0 }

const merge = ct(Object.assign({}, base, { kind: "merge-folder", entryCount: 14 }))
assert.equal(merge.title, "Sync into a folder that isn't empty?")
assert.equal(plain(merge.message), "Documents will sync to ~/Tresorit/Documents. Files go directly into this folder. The 14 items already in it stay and are uploaded too.")
assert.equal(merge.confirmLabel, "Sync here")
assert.equal(merge.destructive, false)
assert.equal(plain(ct(Object.assign({}, base, { kind: "merge-folder", entryCount: 1 })).message),
  "Documents will sync to ~/Tresorit/Documents. Files go directly into this folder. The 1 item already in it stays and is uploaded too.")

const move = ct(Object.assign({}, base, { kind: "move-folder", path: HOME + "/Work/Docs" }))
assert.equal(move.title, "Move the sync folder?")
assert.equal(plain(move.message), "Documents will sync to ~/Work/Docs. Files go directly into this folder. The old folder stays on disk with its files.")
assert.equal(move.confirmLabel, "Move")
assert.equal(move.destructive, false)

const forget = ct(Object.assign({}, base, { kind: "forget-folder", path: HOME + "/Old" }))
assert.equal(forget.title, "Forget this tresor's folder?")
assert.equal(plain(forget.message), "Tresorit will no longer remember ~/Old as the folder for Documents. No files are deleted.")
assert.ok(!/plugin/i.test(forget.message))
assert.ok(/No files are deleted/.test(forget.message))
assert.equal(forget.confirmLabel, "Forget")
assert.equal(forget.destructive, false)

const signOut = ct({ kind: "sign-out", tresorId: "", tresorName: "", path: "", entryCount: 0 })
assert.equal(signOut.title, "Sign out of Tresorit?")
assert.ok(/stops until you sign in again/.test(signOut.message))
assert.equal(signOut.confirmLabel, "Sign out")
assert.equal(signOut.destructive, false)

const unlink = ct({ kind: "unlink-device" })
assert.equal(unlink.title, "Unlink this device?")
assert.ok(/removed from your Tresorit account/.test(unlink.message))
assert.ok(/stay where they are/.test(unlink.message))
assert.equal(unlink.confirmLabel, "Unlink")
assert.equal(unlink.destructive, true)

assert.deepEqual(ct({ kind: "something-new" }), {
  title: "Continue?", message: "Tresorit needs your confirmation to go on.", confirmLabel: "Continue", destructive: false
})
assert.equal(ct(null), null)
assert.equal(ct(undefined), null)
// Without home the path stays absolute; without a name the id stands in.
assert.equal(plain(Model.confirmationText({ kind: "move-folder", tresorId: "t1", path: "/home/u/X" }).message),
  "t1 will sync to /home/u/X. Files go directly into this folder. The old folder stays on disk with its files.")
// Markup and placeholders in names and paths pass through untouched.
assert.equal(plain(ct({ kind: "forget-folder", tresorName: "<b>%2</b>", path: "/p/$&%1" }).message),
  "Tresorit will no longer remember /p/$&%1 as the folder for <b>%2</b>. No files are deleted.")
// Lookups: the plural entry gets the count, everything else t().
{
  const r = recorder()
  Model.confirmationText(Object.assign({}, base, { kind: "merge-folder", entryCount: 3 }), r.tr, r.trn, r.fmt, HOME)
  assert.deepEqual(r.calls, [["t", "confirm.mergeTitle"], ["tn", "confirm.mergeMessage", 3], ["t", "confirm.mergeConfirm"]])
  const tn = () => "%3: %1 Einträge in %2"
  assert.equal(plain(Model.confirmationText(Object.assign({}, base, { kind: "merge-folder", entryCount: 3 }), undefined, tn, (v) => "drei", HOME).message),
    "Documents: drei Einträge in ~/Tresorit/Documents")
}
{
  // Every kind uses only keys of the right type.
  const r = recorder()
  for (const kind of ["merge-folder", "move-folder", "forget-folder", "sign-out", "unlink-device", "x"]) {
    Model.confirmationText(Object.assign({}, base, { kind }), r.tr, r.trn, r.fmt)
  }
  for (const c of r.calls) assert.equal(typeof en[c[1]], c[0] === "t" ? "string" : "object", c.join(" "))
}

// Break opportunities: after each "/" (not a trailing one) and inside long
// runs; the characters shown stay the same.
assert.ok(move.message.indexOf(" to ~/" + ZWSP + "Work/" + ZWSP + "Docs. Files") >= 0, move.message)
assert.equal(Model.breakable("/a/b/"), "/" + ZWSP + "a/" + ZWSP + "b/")
assert.equal(Model.breakable("short name"), "short name")
assert.equal(Model.breakable(""), "")
{
  const run = "x".repeat(60)
  const broken = Model.breakable(run)
  assert.equal(plain(broken), run)
  for (const piece of broken.split(ZWSP)) assert.ok(piece.length <= 24, piece)
  // No break added right before a space or a slash, or at the end.
  assert.equal(Model.breakable("y".repeat(24) + " z"), "y".repeat(24) + " z")
  assert.equal(Model.breakable("y".repeat(24) + "/z"), "y".repeat(24) + "/" + ZWSP + "z")
  assert.equal(Model.breakable("y".repeat(24)), "y".repeat(24))
  // A surrogate pair is never split.
  const emoji = "\u{1F600}".repeat(30)
  assert.equal(plain(Model.breakable(emoji)), emoji)
  assert.ok(Model.breakable(emoji).split(ZWSP).every((p) => !/^[\uDC00-\uDFFF]/.test(p)))
}
// Names over 60 code points are cut with an ellipsis; paths never.
{
  const long = "N".repeat(80)
  assert.equal(Model.confirmName(long), "N".repeat(59) + "\u2026")
  assert.equal(Model.confirmName("N".repeat(60)), "N".repeat(60))
  assert.equal(Model.confirmName("a ".repeat(40)), ("a ".repeat(30)).trimEnd().slice(0, 59).trimEnd() + "\u2026")
  const longPath = HOME + "/" + "P".repeat(100)
  const m = ct({ kind: "forget-folder", tresorName: long, path: longPath })
  assert.ok(plain(m.message).indexOf("~/" + "P".repeat(100)) >= 0, "path kept whole")
  assert.ok(plain(m.message).indexOf("N".repeat(59) + "\u2026.") >= 0, "name cut")
  assert.ok(m.message.split(/[\s\u200B]/).every((w) => w.length <= 25), "every unbroken piece is short")
}

// ---------------------------------------------------------------------------
// Activity tab rows (contracts §5)

{
  const up = { key: "k", tresorName: "Documents", fileName: "Reports/2026/q4.pdf", status: "uploading",
    progress: 0.429, localPath: "/home/u/Tresorit/Documents/Reports/2026/q4.pdf", canOpen: true }
  assert.equal(Model.activityFileName(up, true), "q4.pdf", "active fileName is a path inside the tresor")
  assert.equal(Model.activeFileMeta(up), "Documents · uploading · 42 %")
  assert.equal(Model.activeFileMeta(Object.assign({}, up, { progress: 0.999 })), "Documents · uploading · 99 %", "floored")
  assert.equal(Model.activeFileMeta(Object.assign({}, up, { status: "downloading", progress: null })), "Documents · downloading")
  assert.equal(Model.activeFileMeta(Object.assign({}, up, { status: "indexing", progress: 1 })), "Documents · syncing · 100 %")
  assert.equal(Model.activeFileMeta(Object.assign({}, up, { status: "constructor" })), "Documents · syncing · 42 %")
  assert.equal(Model.activeFileMeta(Object.assign({}, up, { tresorName: "" })), "uploading · 42 %")
  assert.equal(Model.activityCanOpen(up, true), true)
  assert.equal(Model.activityCanOpen(Object.assign({}, up, { canOpen: false }), true), false)
  assert.equal(Model.activityCanOpen(Object.assign({}, up, { localPath: "" }), true), false, "nothing to open")
  // Show acts on the same file as open (Service._filePath): canOpen true and
  // an absolute path.
  assert.equal(Model.activityCanShow(up, true), true)
  assert.equal(Model.activityCanShow(Object.assign({}, up, { canOpen: false }), true), false)
  assert.equal(Model.activityCanShow(Object.assign({}, up, { canOpen: "true" }), true), false)
  assert.equal(Model.activityCanShow(Object.assign({}, up, { localPath: "" }), true), false)
  assert.equal(Model.activityCanOpen(Object.assign({}, up, { localPath: "Reports/q4.pdf" }), true), false, "relative path")
  assert.equal(Model.activityFilePath(Object.assign({}, up, { canOpen: false }), true), "")

  for (const [p, expected] of [[0.5, 0.5], [null, -1], [undefined, -1], ["", -1], ["x", -1], [true, -1], [-1, 0], [2, 1], ["0.25", 0.25]]) {
    assert.equal(Model.activityProgress({ progress: p }), expected, "progress " + String(p))
  }
  assert.equal(Model.activityProgress(null), -1)

  // Every key is a plain string entry; the count goes through fmt.
  const r = recorder()
  Model.activeFileMeta(up, r.tr, r.fmt)
  for (const c of r.calls) assert.equal(typeof en[c[1]], "string", c.join(" "))
  assert.deepEqual(r.calls.map((c) => c[1]), ["activity.uploading", "activity.percent", "activity.metaThree"])
  assert.equal(Model.activeFileMeta(up, (key, english) => english, (v) => "<" + v + ">"), "Documents · uploading · <42> %")
}
{
  const file = { key: "k", tresorName: "Documents", name: "report.pdf", folder: "Reports/2026",
    path: "/home/u/Tresorit/Documents/Reports/2026/report.pdf", modifiedTs: 1, sizeBytes: 1 }
  assert.equal(Model.activityFileName(file, false), "report.pdf")
  assert.equal(Model.activityFileName({ name: "<b>x</b>.txt" }, false), "<b>x</b>.txt", "a name is shown as it is")
  assert.equal(Model.activityFileName({ path: "/a/b/c.txt" }, false), "c.txt")
  assert.equal(Model.recentFileMeta(file, "5 min ago"), "Documents · Reports/2026 · 5 min ago")
  assert.equal(Model.recentFileMeta(Object.assign({}, file, { folder: "" }), "5 min ago"), "Documents · 5 min ago")
  assert.equal(Model.recentFileMeta(Object.assign({}, file, { folder: "/" }), "5 min ago"), "Documents · 5 min ago")
  const long = Model.recentFileMeta(Object.assign({}, file, { folder: "a/".repeat(40) + "end" }), "now")
  assert.ok(long.endsWith("/end · now") && long.includes("…"), long)
  assert.equal(Model.activityCanOpen(file, false), true)
  assert.equal(Model.activityCanOpen(Object.assign({}, file, { path: "" }), false), false)
  assert.equal(Model.activityCanOpen(Object.assign({}, file, { path: "Reports/report.pdf" }), false), false, "relative path")
  assert.equal(Model.activityCanShow(file, false), true)
  assert.equal(Model.activityCanShow(Object.assign({}, file, { path: "" }), false), false)
  assert.equal(Model.recentFileMeta(null, ""), "")
}
{
  assert.deepEqual(Model.activityIds([{ key: "a" }, { key: "b" }, { key: "a" }, {}, null], "active"),
    ["active:a", "active:b", "active:a#2", "active:#3", "active:#4"])
  assert.deepEqual(Model.activityIds([{ key: "a" }], "recent"), ["recent:a"])
  assert.deepEqual(Model.activityIds(undefined, "recent"), [])
}

{
  const synced = { synced: true, syncPath: "/home/u/Work/Docs/", linkedPath: "/home/u/Old", linkedPathUsable: true }
  assert.equal(Model.pickerStartFolder(synced, "/home/u/Tresorit", "/home/u"), "/home/u/Work/Docs/")
  const remembered = { synced: false, syncPath: "", linkedPath: "/home/u/Old//", linkedPathUsable: true }
  assert.equal(Model.pickerStartFolder(remembered, "/home/u/Tresorit", "/home/u"), "/home/u/Old/")
  const gone = Object.assign({}, remembered, { linkedPathUsable: false })
  assert.equal(Model.pickerStartFolder(gone, "/home/u/Tresorit", "/home/u"), "/home/u/Tresorit/")
  assert.equal(Model.pickerStartFolder({ synced: true, syncPath: "" }, "", "/home/u"), "/home/u/")
  assert.equal(Model.pickerStartFolder(null, "relative/root", "/home/u"), "/home/u/", "a relative root is skipped")
  assert.equal(Model.pickerStartFolder({}, "/", ""), "", "/ alone is never a start folder")
  assert.equal(Model.pickerStartFolder(undefined, undefined, undefined), "")
}

// T58: a recent row seen finishing a transfer reads by its sync time.
{
  const modified = { tresorName: "Documents", folder: "", modifiedTs: 100 }
  const synced = Object.assign({}, modified, { syncedTs: 200, direction: "download" })
  assert.equal(Model.recentSynced(modified), false)
  assert.equal(Model.recentSynced(synced), true)
  assert.equal(Model.recentSynced(Object.assign({}, modified, { syncedTs: 0 })), false, "0 is no time")
  assert.equal(Model.recentSynced(Object.assign({}, modified, { syncedTs: "x" })), false)
  assert.equal(Model.recentSynced(null), false)
  assert.equal(Model.recentTimestamp(modified), 100)
  assert.equal(Model.recentTimestamp(synced), 200)
  assert.equal(Model.recentTimestamp(null), undefined)
  assert.equal(Model.recentWhenText(modified, "5 min ago"), "5 min ago")
  assert.equal(Model.recentWhenText(synced, "5 min ago"), "synced 5 min ago")
  assert.equal(Model.recentWhenText(synced, "just now"), "synced just now")
  assert.equal(Model.recentWhenText(synced, ""), "", "no time, no label")
  const tr = function(key, english) { return key === "activity.syncedWhen" ? "sync: %1" : english }
  assert.equal(Model.recentWhenText(synced, "2 h ago", tr), "sync: 2 h ago", "translated")
  const now = 1766150000 * 1000
  const when = Model.relativeTime(Model.recentTimestamp({ modifiedTs: 1, syncedTs: 1766150000 - 120 }), now,
    undefined, undefined, undefined, true)
  assert.equal(Model.recentWhenText({ syncedTs: 1 }, when), "synced 2 min ago")
}

console.log("test_model_display: ok")
