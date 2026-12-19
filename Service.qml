import QtQuick
import Quickshell
import Quickshell.Io

// Tresorit state for the panel: reads the settings, polls the helper's
// `status` command and applies its schema 3 snapshot (contracts §4, §10).
//
// Every state property below is read-only for the UI by convention: only
// this file writes them. Actions, optimistic overrides, confirmations,
// activity polling, launchers and notifications are added by T31–T35.
Item {
  id: root

  // ---- inputs ------------------------------------------------------------
  property var settings: ({})
  property bool panelOpen: false
  property bool activityVisible: false

  // The helper as an argument list. Tests point this at a fake helper.
  property var helperCommand: ["python3", "-I", localPath(Qt.resolvedUrl("helper.py"))]

  // Startup ramp: after login the daemon is often still starting, so poll
  // every startupRampIntervalMs until `running` is true, for at most
  // startupRampTicks ticks (2 s × 15 = 30 s, as the Dropbox panel does).
  property int startupRampIntervalMs: 2000
  property int startupRampTicks: 15

  // ---- settings (contracts §7), clamped ----------------------------------
  readonly property int refreshIntervalSec: intSetting("refreshIntervalSec", 30, 10, 3600)
  readonly property int recentFilesLimit: intSetting("recentFilesLimit", 25, 10, 100)
  readonly property bool notifications: boolSetting("notifications", true)
  // The syncRoot *setting*; `syncRoot` below is the resolved root from the
  // snapshot. Empty means the helper's default (~/Tresorit).
  readonly property string syncRootSetting: String(setting("syncRoot", "")).trim()

  // ---- state (contracts §10) ---------------------------------------------
  // False until the first valid snapshot arrived; `phase` is "" until then.
  property bool hasSnapshot: false
  property string phase: ""
  property bool installed: false
  property bool running: false
  property bool authenticated: false
  property string account: ""
  property string accountKey: ""
  property string restrictionState: ""
  property string appPath: ""
  property string syncRoot: ""
  property var tresors: []
  property var totals: ({ filesLeft: 0, errors: 0, syncedCount: 0, tresorCount: 0 })
  property real progress: -1
  property var activeFiles: []
  property var recentFiles: []
  property var drive: ({ mounted: false, path: "", pending: false })
  property bool busy: false
  property bool refreshing: false
  property var lastError: null
  property var notice: null
  property var pendingConfirmation: null

  readonly property bool startupRampActive: startupRamp.running

  // ---- internals ---------------------------------------------------------
  property bool _refreshPending: false
  property bool _statusStarted: false
  // True while lastError came from a status poll, so the next good snapshot
  // clears it. Errors set elsewhere (actions, T31) stay until clearError().
  property bool _lastErrorFromStatus: false
  property int _progressMax: 0
  property var _tresorSigs: []
  property var _activeFileSigs: []

  readonly property var _tresorFields: [
    "id", "name", "rawName", "owner", "synced", "syncPath", "linkedPath",
    "linkedPathUsable", "defaultPath", "usesDefaultPath",
    "canEnable", "canDisable", "canMove", "canForget"
  ]
  readonly property var _transferFields: ["status", "filesLeft", "errors"]
  readonly property var _activeFileFields: [
    "key", "tresorId", "tresorName", "fileName", "status", "progress", "localPath", "canOpen"
  ]

  // ---- settings helpers --------------------------------------------------
  function localPath(url) {
    var value = String(url || "")
    if (value.indexOf("file://") === 0) value = value.substring(7)
    return decodeURIComponent(value)
  }

  function setting(name, fallback) {
    var value = settings ? settings[name] : undefined
    return value === undefined || value === null ? fallback : value
  }

  function intSetting(name, fallback, minimum, maximum) {
    var value = parseInt(String(setting(name, fallback)), 10)
    if (!isFinite(value)) value = fallback
    return Math.max(minimum, Math.min(maximum, value))
  }

  function boolSetting(name, fallback) {
    var value = setting(name, fallback)
    if (value === true || value === false) return value
    var text = String(value).trim().toLowerCase()
    if (text === "true" || text === "1") return true
    if (text === "false" || text === "0") return false
    return fallback
  }

  // ---- helper invocation (contracts §2) ----------------------------------
  // Full argument list for one helper command: the helper, the global
  // options, then the command and its arguments.
  function helperArgs(commandArgs) {
    var args = (helperCommand || []).slice()
    if (syncRootSetting !== "") args.push("--sync-root", syncRootSetting)
    return args.concat(commandArgs || [])
  }

  // ---- errors ------------------------------------------------------------
  function elide(text) {
    var value = String(text || "").replace(/\s+/g, " ").trim()
    return value.length > 240 ? value.substring(0, 239) + "…" : value
  }

  function makeError(messageKey, message, detail) {
    return { messageKey: messageKey, message: message, detail: elide(detail) }
  }

  function parseFailedError(detail) {
    // English fallback; the UI shows strings.t(messageKey).
    return makeError("error.plugin.parseFailed", "Couldn't read Tresorit's status", detail)
  }

  // Normalises an error object from the helper ({code, messageKey, message,
  // detail}); anything unusable becomes a parse failure.
  function helperError(error, fallbackDetail) {
    if (!error || typeof error !== "object" || typeof error.messageKey !== "string"
        || error.messageKey === "")
      return parseFailedError(fallbackDetail)
    return makeError(error.messageKey, String(error.message || ""), String(error.detail || ""))
  }

  function setStatusError(error) {
    lastError = error
    _lastErrorFromStatus = true
  }

  function clearError() {
    lastError = null
    _lastErrorFromStatus = false
  }

  // ---- polling -----------------------------------------------------------
  // Coalesces: while a status run is active, further calls only mark one
  // rerun that starts when the current run ends.
  function refresh() {
    if (statusProcess.running) {
      _refreshPending = true
      return
    }
    _refreshPending = false
    _statusStarted = false
    refreshing = true
    statusProcess.command = helperArgs(["status"])
    statusProcess.running = true
  }

  function _statusFinished(exitCode) {
    var stdout = String(statusStdout.text || "")
    var stderr = String(statusStderr.text || "")
    // The helper's JSON is the truth; the exit code only matters for logs.
    applySnapshot(stdout, stderr)
    refreshing = false
    if (_refreshPending) refresh()
  }

  // The helper never started (e.g. python3 missing): no exited() follows, so
  // finish the run here instead of leaving `refreshing` stuck.
  function _statusStartFailed() {
    setStatusError(parseFailedError("could not start " + String((helperCommand || [])[0] || "")))
    refreshing = false
    _refreshPending = false
  }

  // ---- applying a snapshot (contracts §4) --------------------------------
  function applySnapshot(raw, stderr) {
    var text = String(raw || "").trim()
    var snapshot = null
    try {
      snapshot = text === "" ? null : JSON.parse(text)
    } catch (e) {
      snapshot = null
    }
    if (!snapshot || typeof snapshot !== "object" || Array.isArray(snapshot)) {
      setStatusError(parseFailedError(stderr || text))
      return false
    }
    if (snapshot.schema !== 3) {
      setStatusError(parseFailedError("schema " + String(snapshot.schema)))
      return false
    }
    if (snapshot.snapshotValid === false) {
      // Keep the previous state, only surface the error.
      setStatusError(helperError(snapshot.error, stderr))
      return false
    }

    installed = snapshot.installed === true
    running = snapshot.running === true
    authenticated = snapshot.authenticated === true
    phase = str(snapshot.phase)
    account = str(snapshot.account)
    accountKey = str(snapshot.accountKey)
    restrictionState = str(snapshot.restrictionState)
    appPath = str(snapshot.appPath)
    syncRoot = str(snapshot.syncRoot)
    _applyDrive(snapshot.drive)
    _applyTotals(snapshot.totals)
    _applyTresors(snapshot.tresors)
    if (Array.isArray(snapshot.activeFiles)) _applyActiveFiles(snapshot.activeFiles)
    _updateProgress()
    hasSnapshot = true

    if (snapshot.error && typeof snapshot.error === "object")
      setStatusError(helperError(snapshot.error, stderr))
    else if (_lastErrorFromStatus)
      clearError()
    return true
  }

  function str(value) {
    return value === undefined || value === null ? "" : String(value)
  }

  function num(value) {
    var n = Number(value)
    return isFinite(n) ? n : 0
  }

  function objects(list) {
    var out = []
    if (!Array.isArray(list)) return out
    for (var i = 0; i < list.length; i++) {
      var item = list[i]
      if (item && typeof item === "object" && !Array.isArray(item)) out.push(item)
    }
    return out
  }

  // A cheap per-row signature over the fields the UI reads.
  function signature(row, fields) {
    var parts = []
    for (var i = 0; i < fields.length; i++) {
      var value = row[fields[i]]
      parts.push(value === undefined || value === null ? "" : typeof value + ":" + String(value))
    }
    return parts.join("\u0001")
  }

  function sameSignatures(a, b) {
    if (a.length !== b.length) return false
    for (var i = 0; i < a.length; i++) if (a[i] !== b[i]) return false
    return true
  }

  function _applyTresors(list) {
    var rows = objects(list)
    var sigs = []
    for (var i = 0; i < rows.length; i++) {
      var transfer = rows[i].transfer && typeof rows[i].transfer === "object" ? rows[i].transfer : {}
      sigs.push(signature(rows[i], _tresorFields) + "\u0002" + signature(transfer, _transferFields))
    }
    // Same rows as before: keep the old array so lists don't rebuild.
    if (sameSignatures(sigs, _tresorSigs)) return
    _tresorSigs = sigs
    tresors = rows
  }

  function _applyActiveFiles(list) {
    var rows = objects(list)
    var sigs = []
    for (var i = 0; i < rows.length; i++) sigs.push(signature(rows[i], _activeFileFields))
    if (sameSignatures(sigs, _activeFileSigs)) return
    _activeFileSigs = sigs
    activeFiles = rows
  }

  function _applyTotals(value) {
    var t = value && typeof value === "object" ? value : {}
    var next = {
      filesLeft: num(t.filesLeft),
      errors: num(t.errors),
      syncedCount: num(t.syncedCount),
      tresorCount: num(t.tresorCount)
    }
    if (next.filesLeft !== totals.filesLeft || next.errors !== totals.errors
        || next.syncedCount !== totals.syncedCount || next.tresorCount !== totals.tresorCount)
      totals = next
  }

  function _applyDrive(value) {
    var d = value && typeof value === "object" ? value : {}
    var mounted = d.mounted === true
    var path = str(d.path)
    if (mounted !== drive.mounted || path !== drive.path)
      drive = { mounted: mounted, path: path, pending: drive.pending === true }
  }

  // Progress of the current syncing run: the largest filesLeft seen in the
  // run is the total, so progress = 1 − left / max; -1 when not syncing or
  // unknown. TODO(T47): switch to Model.progressValue (T28) once Model.js on
  // this branch is v2.
  function _updateProgress() {
    if (phase !== "syncing") {
      _progressMax = 0
      progress = -1
      return
    }
    var left = totals.filesLeft
    if (!(left > 0)) {
      progress = -1
      return
    }
    _progressMax = Math.max(_progressMax, left)
    progress = 1 - left / _progressMax
  }

  // ---- triggers ----------------------------------------------------------
  onPanelOpenChanged: if (panelOpen) refresh()

  Timer {
    id: pollTimer
    interval: root.refreshIntervalSec * 1000
    repeat: true
    running: true
    triggeredOnStart: true
    onTriggered: root.refresh()
  }

  Timer {
    id: startupRamp
    property int ticks: 0
    interval: root.startupRampIntervalMs
    repeat: true
    running: true
    onTriggered: {
      ticks += 1
      if (root.running || ticks >= root.startupRampTicks) startupRamp.running = false
      else root.refresh()
    }
  }

  Process {
    id: statusProcess
    running: false
    command: []
    stdout: StdioCollector { id: statusStdout; waitForEnd: true }
    stderr: StdioCollector { id: statusStderr; waitForEnd: true }
    onStarted: root._statusStarted = true
    onRunningChanged: if (!running && !root._statusStarted && root.refreshing) root._statusStartFailed()
    onExited: function(exitCode) { root._statusFinished(exitCode) }
  }
}
