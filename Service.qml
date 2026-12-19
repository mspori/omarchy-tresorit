import QtQuick
import Quickshell
import Quickshell.Io

// Tresorit state for the panel: reads the settings, polls the helper's
// `status` command and applies its schema 3 snapshot (contracts §4, §10).
//
// Every state property below is read-only for the UI by convention: only
// this file writes them. Actions, optimistic overrides, confirmations and
// notifications are added by T31, T32 and T35. Activity-tab polling
// (`activity`, `recent`) is below (T33).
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

  // Sign-in fast poll: after signIn() opens the terminal, poll every
  // signInPollIntervalMs until `authenticated` is true, for at most
  // signInPollTicks ticks (2 s × 60 = 2 minutes).
  property int signInPollIntervalMs: 2000
  property int signInPollTicks: 60

  // Starts another app from an argument list (never a shell string). Tests
  // replace it with a function that records the argv instead.
  property var launcher: function (argv) { Quickshell.execDetached(argv) }

  // Activity tab polling (contracts §5): the cheap `activity` command every
  // activityIntervalMs while the tab is visible, and `recent` when it opens,
  // then at most every recentIntervalMs. Tests shorten these.
  property int activityIntervalMs: 2000
  property int recentIntervalMs: 30000
  // Consecutive bad activity/recent results before lastError is set, so one
  // odd reply doesn't make the panel flicker.
  property int activityErrorThreshold: 3
  // Most active-file rows kept; the UI never shows more than a screenful.
  property int activeFilesCap: 200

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
  // True when the last `recent` scan stopped at its limit, so the list may
  // miss newer files (contracts §5). Not in §10 yet; added by T33.
  property bool recentTruncated: false
  property var drive: ({ mounted: false, path: "", pending: false })
  property bool busy: false
  property bool refreshing: false
  property var lastError: null
  property var notice: null
  property var pendingConfirmation: null

  readonly property bool startupRampActive: startupRamp.running
  readonly property bool signInPollActive: signInPoll.running
  // True while the Activity tab is live: activity is polled and recent kept fresh.
  readonly property bool activityActive: panelOpen && activityVisible && authenticated && running

  // ---- internals ---------------------------------------------------------
  property bool _refreshPending: false
  property bool _statusStarted: false
  // True while lastError came from a status poll, so the next good snapshot
  // clears it. Errors set elsewhere (actions, T31) stay until clearError().
  property bool _lastErrorFromStatus: false
  property int _progressMax: 0
  property var _tresorSigs: []
  property var _activeFileSigs: []
  property var _recentFileSigs: []
  // The exact error object the activity/recent debounce set, so it only
  // ever clears its own error, never one from a status poll or an action.
  property var _activityError: null
  property bool _activityStarted: false
  property bool _recentStarted: false
  property bool _recentPending: false
  property int _activityFailures: 0
  property int _recentFailures: 0
  // Date.now() when the last accepted `recent` run ended; 0 = never.
  property real _recentLastEnd: 0
  // The phase the last activity result implies ("idle" | "syncing" |
  // "error"), to spot transitions; "" = none yet.
  property string _activityState: ""
  // Bumped when the tab closes or the account changes. A reply whose run
  // started under an older generation is dropped when it lands.
  property int _activityGeneration: 0
  property int _activityRunGeneration: -1
  property int _recentRunGeneration: -1

  readonly property var _tresorFields: [
    "id", "name", "rawName", "owner", "synced", "syncPath", "linkedPath",
    "linkedPathUsable", "defaultPath", "usesDefaultPath",
    "canEnable", "canDisable", "canMove", "canForget"
  ]
  readonly property var _transferFields: ["status", "filesLeft", "errors"]
  readonly property var _activeFileFields: [
    "key", "tresorId", "tresorName", "fileName", "status", "progress", "localPath", "canOpen"
  ]
  readonly property var _recentFileFields: [
    "key", "tresorId", "tresorName", "name", "folder", "path", "modifiedTs", "sizeBytes"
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
    _activityError = null
  }

  function setActivityError(error) {
    lastError = error
    _lastErrorFromStatus = false
    _activityError = error
  }

  // Clears lastError only while it is still the error the debounce set
  // (identity, not content), so an error a status poll or an action set
  // afterwards stays.
  function _clearActivityError() {
    if (_activityError === null || _activityFailures !== 0 || _recentFailures !== 0) return
    if (lastError === _activityError) clearError()
    else _activityError = null
  }

  // The tab closed: replies still running are dropped, the debounce starts
  // over and its error banner goes away with the tab. The lists stay for
  // when the tab opens again.
  function _deactivateActivity() {
    _activityGeneration++
    _activityFailures = 0
    _recentFailures = 0
    _recentPending = false
    _activityState = ""
    _clearActivityError()
  }

  // Signed out or another account: nothing of the old account may show.
  // Clears the lists and drops replies started before the change.
  function _resetActivity() {
    _deactivateActivity()
    _activeFileSigs = []
    activeFiles = []
    _recentFileSigs = []
    recentFiles = []
    recentTruncated = false
    _recentLastEnd = 0
    // Forced, so a run still going (now dropped) queues a rerun for when it
    // ends instead of leaving the tab empty until the next tick.
    if (activityActive) fetchRecent(true)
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

    // The account first: a changed accountKey resets the Activity tab, and
    // doing that before `authenticated`/`running` make the tab live means the
    // first recent run is already the new account's.
    account = str(snapshot.account)
    accountKey = str(snapshot.accountKey)
    installed = snapshot.installed === true
    running = snapshot.running === true
    authenticated = snapshot.authenticated === true
    phase = str(snapshot.phase)
    restrictionState = str(snapshot.restrictionState)
    appPath = str(snapshot.appPath)
    syncRoot = str(snapshot.syncRoot)
    _applyDrive(snapshot.drive)
    _applyTotals(snapshot.totals)
    _applyTresors(snapshot.tresors)
    // While the Activity tab is live, `activity` owns the file rows; the
    // snapshot's (usually empty) list would make them flicker.
    if (Array.isArray(snapshot.activeFiles) && !activityActive) _applyActiveFiles(snapshot.activeFiles)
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
    var rows = objects(list).slice(0, Math.max(0, activeFilesCap))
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

  // ---- launchers (contracts §14) -----------------------------------------
  // Everything that hands off to another app. Each method returns true when
  // it launched something. Only absolute paths are launched, which also rules
  // out option injection into xdg-open / folio; anything else is ignored.
  function _launch(argv) {
    if (typeof launcher === "function") launcher(argv)
  }

  // Absolute, and not the filesystem root itself ("/", "//", ...).
  function _isAbsolutePath(path) {
    return typeof path === "string" && path.charAt(0) === "/" && /[^\/]/.test(path)
  }

  function _findTresor(tresorId) {
    var rows = tresors || []
    for (var i = 0; i < rows.length; i++)
      if (rows[i] && rows[i].id === tresorId) return rows[i]
    return null
  }

  // The tresor's local folder: the synced path, else a usable linked path.
  function _tresorPath(tresorId) {
    var row = _findTresor(tresorId)
    if (!row) return ""
    if (row.synced === true && _isAbsolutePath(row.syncPath)) return row.syncPath
    if (row.linkedPathUsable === true && _isAbsolutePath(row.linkedPath)) return row.linkedPath
    return ""
  }

  // An active-file row (it has `canOpen`) opens its localPath only when
  // canOpen is true; a recent-file row opens its path.
  function _filePath(row) {
    if (!row || typeof row !== "object") return ""
    if (row.canOpen !== undefined) return row.canOpen === true && _isAbsolutePath(row.localPath) ? row.localPath : ""
    return _isAbsolutePath(row.path) ? row.path : ""
  }

  function _openPath(path) {
    if (!_isAbsolutePath(path)) return false
    _launch(["uwsm-app", "--", "xdg-open", path])
    return true
  }

  function _showInFiles(path) {
    if (!_isAbsolutePath(path)) return false
    _launch(["uwsm-app", "--", "folio", path])
    return true
  }

  function openTresor(tresorId) { return _openPath(_tresorPath(tresorId)) }
  function showTresorInFiles(tresorId) { return _showInFiles(_tresorPath(tresorId)) }
  function openFile(row) { return _openPath(_filePath(row)) }
  // folio selects the file in its folder, as in the Dropbox panel.
  function showFileInFiles(row) { return _showInFiles(_filePath(row)) }

  function openDrive() {
    var d = drive || {}
    return d.mounted === true ? _openPath(d.path) : false
  }

  function openApp() {
    if (!_isAbsolutePath(appPath)) return false
    _launch(["uwsm-app", "--", appPath])
    return true
  }

  // Opens the terminal sign-in (the helper starts the daemon first if
  // needed), then polls faster so the panel updates soon after it finishes.
  // While that fast poll runs, further calls are ignored, so a double click
  // doesn't open a second login terminal.
  function signIn(method) {
    if (method !== "email" && method !== "sso") return false
    if (signInPoll.running) return false
    _launch(["uwsm-app", "--", "xdg-terminal-exec", "--app-id=org.omarchy.terminal",
            "--title=Tresorit Login", "--hold", "--"]
           .concat(helperCommand || [], ["login", "--method", method]))
    signInPoll.ticks = 0
    signInPoll.restart()
    return true
  }

  // ---- activity and recent (contracts §5) --------------------------------
  // Parses an activity/recent reply. Returns the object, or an error (from
  // makeError) when the reply is unusable.
  function _parseReply(raw, stderr, listName) {
    var text = String(raw || "").trim()
    var reply = null
    try {
      reply = text === "" ? null : JSON.parse(text)
    } catch (e) {
      reply = null
    }
    if (!reply || typeof reply !== "object" || Array.isArray(reply))
      return { failed: parseFailedError(stderr || text) }
    if (reply.schema !== 3)
      return { failed: parseFailedError("schema " + String(reply.schema)) }
    if (reply.ok !== true || (reply.error && typeof reply.error === "object"))
      return { failed: helperError(reply.error, stderr) }
    if (!Array.isArray(reply[listName]))
      return { failed: parseFailedError(listName + " missing") }
    return { reply: reply }
  }

  // One bad result keeps the previous lists; only `activityErrorThreshold`
  // consecutive ones surface lastError.
  function _activityFailed(error) {
    _activityFailures++
    if (_activityFailures >= activityErrorThreshold) setActivityError(error)
  }

  function _recentFailed(error) {
    _recentFailures++
    if (_recentFailures >= activityErrorThreshold) setActivityError(error)
  }

  // One activity tick. Skipped while an action runs or waits (`busy`) and
  // while the previous activity run is still going.
  function pollActivity() {
    if (!activityActive || busy || activityProcess.running) return false
    _activityStarted = false
    _activityRunGeneration = _activityGeneration
    activityProcess.command = helperArgs(["activity"])
    activityProcess.running = true
    return true
  }

  function _activityFinished() {
    if (_activityRunGeneration !== _activityGeneration) return
    applyActivity(String(activityStdout.text || ""), String(activityStderr.text || ""))
  }

  function _activityStartFailed() {
    if (_activityRunGeneration !== _activityGeneration) return
    _activityFailed(parseFailedError("could not start " + String((helperCommand || [])[0] || "")))
  }

  // Applies `activeFiles` and totals.filesLeft/errors; every other snapshot
  // field is left alone.
  function applyActivity(raw, stderr) {
    var parsed = _parseReply(raw, stderr, "activeFiles")
    if (parsed.failed) {
      _activityFailed(parsed.failed)
      return false
    }
    var reply = parsed.reply
    _activityFailures = 0
    _applyActiveFiles(reply.activeFiles)
    var t = reply.totals && typeof reply.totals === "object" ? reply.totals : {}
    var filesLeft = num(t.filesLeft)
    var errors = num(t.errors)
    if (filesLeft !== totals.filesLeft || errors !== totals.errors)
      totals = { filesLeft: filesLeft, errors: errors,
                 syncedCount: totals.syncedCount, tresorCount: totals.tresorCount }
    _updateProgress()
    // Phase comes from `status`. When activity sees syncing or errors start
    // or end, ask for a snapshot so the phase (and hero) catch up without
    // waiting for the next regular poll. Other phases (stopped, restricted…)
    // take precedence over these, so they never trigger it.
    var state = errors > 0 ? "error" : (filesLeft > 0 ? "syncing" : "idle")
    var follows = phase === "idle" || phase === "syncing" || phase === "error"
    if (state !== _activityState) {
      _activityState = state
      if (follows && state !== phase && !busy) refresh()
    }
    _clearActivityError()
    return true
  }

  // Fetches `recent`. Without `force` it runs only when the last run ended
  // at least recentIntervalMs ago, and is skipped (not queued) while a run
  // or an action is going, so a slow scan never runs back to back. A forced
  // call during a run or an action is kept and runs once it is over.
  function fetchRecent(force) {
    if (!activityActive) return false
    if (!force && _recentLastEnd > 0 && Date.now() - _recentLastEnd < recentIntervalMs)
      return false
    if (busy || recentProcess.running) {
      if (force) _recentPending = true
      return false
    }
    _recentPending = false
    _recentStarted = false
    _recentRunGeneration = _activityGeneration
    recentProcess.command = helperArgs(["recent", "--limit", String(recentFilesLimit)])
    recentProcess.running = true
    return true
  }

  function _recentFinished() {
    if (_recentRunGeneration !== _activityGeneration) {
      _runPendingRecent()
      return
    }
    _recentLastEnd = Date.now()
    applyRecent(String(recentStdout.text || ""), String(recentStderr.text || ""))
    _runPendingRecent()
  }

  function _recentStartFailed() {
    if (_recentRunGeneration !== _activityGeneration) {
      _runPendingRecent()
      return
    }
    _recentLastEnd = Date.now()
    _recentFailed(parseFailedError("could not start " + String((helperCommand || [])[0] || "")))
    _runPendingRecent()
  }

  function _runPendingRecent() {
    if (_recentPending) {
      _recentPending = false
      fetchRecent(true)
    }
  }

  function applyRecent(raw, stderr) {
    var parsed = _parseReply(raw, stderr, "recentFiles")
    if (parsed.failed) {
      _recentFailed(parsed.failed)
      return false
    }
    var reply = parsed.reply
    _recentFailures = 0
    var rows = objects(reply.recentFiles).slice(0, recentFilesLimit)
    var sigs = []
    for (var i = 0; i < rows.length; i++) sigs.push(signature(rows[i], _recentFileFields))
    if (!sameSignatures(sigs, _recentFileSigs)) {
      _recentFileSigs = sigs
      recentFiles = rows
    }
    recentTruncated = reply.truncated === true
    _clearActivityError()
    return true
  }

  // ---- triggers ----------------------------------------------------------
  onPanelOpenChanged: if (panelOpen) refresh()

  // The tab became live (opened, or the daemon came up while it was open):
  // fetch recent right away, unless it was fetched recently.
  onActivityActiveChanged: {
    if (activityActive) fetchRecent(false)
    else _deactivateActivity()
  }

  // Signed out or another account signed in: drop the old account's rows.
  onAccountKeyChanged: _resetActivity()
  onAuthenticatedChanged: {
    if (authenticated) signInPoll.stop()
    else _resetActivity()
  }

  // An action finished: its files may have moved, so refresh recent now.
  onBusyChanged: if (!busy && activityActive) fetchRecent(true)

  Timer {
    id: activityTimer
    interval: root.activityIntervalMs
    repeat: true
    running: root.activityActive
    triggeredOnStart: true
    onTriggered: {
      root.pollActivity()
      root.fetchRecent(false)
    }
  }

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

  Timer {
    id: signInPoll
    property int ticks: 0
    interval: root.signInPollIntervalMs
    repeat: true
    running: false
    onTriggered: {
      ticks += 1
      if (root.authenticated) {
        signInPoll.stop()
        return
      }
      root.refresh()
      if (ticks >= root.signInPollTicks) signInPoll.stop()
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

  Process {
    id: activityProcess
    running: false
    command: []
    stdout: StdioCollector { id: activityStdout; waitForEnd: true }
    stderr: StdioCollector { id: activityStderr; waitForEnd: true }
    onStarted: root._activityStarted = true
    onRunningChanged: if (!running && !root._activityStarted) root._activityStartFailed()
    onExited: root._activityFinished()
  }

  Process {
    id: recentProcess
    running: false
    command: []
    stdout: StdioCollector { id: recentStdout; waitForEnd: true }
    stderr: StdioCollector { id: recentStderr; waitForEnd: true }
    onStarted: root._recentStarted = true
    onRunningChanged: if (!running && !root._recentStarted) root._recentStartFailed()
    onExited: root._recentFinished()
  }
}
