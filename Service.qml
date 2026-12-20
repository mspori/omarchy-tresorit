import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons as Commons
import "Model.js" as Model
import "ui/NotificationRules.js" as NotificationRules

// Tresorit state for the panel: reads the settings, polls the helper's
// `status` command and applies its schema 3 snapshot (contracts §4, §10).
//
// User actions (contracts §2, §3) run through the helper one at a time, with
// optimistic overrides of `phase`, the tresor rows' `pending` and
// `drive.pending` until a snapshot shows the result.
//
// Every state property below is read-only for the UI by convention: only
// this file writes them. Confirmations are added by T32. Activity-tab
// polling (`activity`, `recent`) is below (T33). Desktop notifications
// (T35) follow each applied snapshot; the rules are in
// ui/NotificationRules.js.
Item {
  id: root

  // ---- inputs ------------------------------------------------------------
  property var settings: ({})
  property bool panelOpen: false
  property bool activityVisible: false

  // The helper as an argument list. Tests point this at a fake helper.
  property var helperCommand: ["python3", "-I", "-B", localPath(Qt.resolvedUrl("helper.py"))]

  // Startup ramp: after login the daemon is often still starting, so poll
  // every startupRampIntervalMs until `running` is true, for at most
  // startupRampTicks ticks (2 s × 15 = 30 s, as the Dropbox panel does).
  property int startupRampIntervalMs: 2000
  property int startupRampTicks: 15

  // A status run that takes longer than this is killed (plugin.timeout).
  property int statusTimeoutMs: 60000

  // After an action: refresh after settleFirstMs, then every settleIntervalMs
  // for settleTicks more refreshes; then optimistic state left from finished
  // actions is dropped. A notice clears after noticeMs.
  property int settleFirstMs: 900
  property int settleIntervalMs: 1400
  property int settleTicks: 5
  property int noticeMs: 2500

  // An action run that takes longer than this is killed and reported as
  // indeterminate: above the helper's own 60 s mutation timeout plus grace.
  property int actionTimeoutMs: 90000

  // Sign-in fast poll: after signIn() opens the terminal, poll every
  // signInPollIntervalMs until `authenticated` is true, for at most
  // signInPollTicks ticks (2 s × 60 = 2 minutes).
  property int signInPollIntervalMs: 2000
  property int signInPollTicks: 60

  // Loading poll: right after the daemon starts it lists its tresors a few
  // at a time (T50: 6 of 15 at first). While a snapshot says
  // `tresorsLoading`, poll every loadingPollIntervalMs, for at most
  // loadingPollTicks ticks (3 s × 60 = 3 minutes, the helper's window).
  property int loadingPollIntervalMs: 3000
  property int loadingPollTicks: 60

  // Starts another app from an argument list (never a shell string). Tests
  // replace it with a function that records the argv instead.
  property var launcher: function (argv) { Quickshell.execDetached(argv) }

  // A sign-out within this long after signOut()/unlinkDevice() was asked for
  // is the user's own, so it doesn't notify.
  property int userSignOutWindowMs: 120000

  // Activity tab polling (contracts §5): the cheap `activity` command every
  // activityIntervalMs while the tab is visible, and `recent` when it opens,
  // then at most every recentIntervalMs. Tests shorten these.
  property int activityIntervalMs: 2000
  property int recentIntervalMs: 30000
  // A file left SYNCING NOW, or a tresor stopped syncing: refresh `recent`
  // so it shows up there, but never closer than this to the last run.
  property int recentSoonMs: 3000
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
  // The snapshot's phase with the optimistic daemon state applied (only
  // pausing overrides it; see effectivePhase()).
  readonly property string phase: effectivePhase(_snapshotPhase, _daemonOpt)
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
  // Whether this user's tresorit-daemon process runs: true, false, or null
  // when unknown (no snapshot yet, or the helper couldn't tell). Taken even
  // from a snapshot that is otherwise kept back, so "can't reach Tresorit"
  // can offer to start it when nothing runs. Not in §10 yet (T56).
  property var daemonProcess: null
  // The daemon started moments ago and has listed fewer tresors than last
  // time: more are probably on the way (loadingPoll). Not in §10 yet (T56).
  property bool tresorsLoading: false
  // True while an action runs or waits in the queue.
  readonly property bool busy: _actionActive || _queuedAction !== null
  // A service-level change in progress, for the hero ("Starting sync…"):
  // "" | "starting" | "stopping" | "signingIn" | "signingOut" | "unlinking".
  // See pendingActionFor().
  readonly property string pendingAction: pendingActionFor(_daemonOpt, _currentAction, _actionActive,
                                                           signInPollActive)
  property bool refreshing: false
  property var lastError: null
  property var notice: null
  property var pendingConfirmation: null
  // The action behind pendingConfirmation (with its opt and accountKey).
  property var _confirmAction: null

  readonly property bool startupRampActive: startupRamp.running
  readonly property bool signInPollActive: signInPoll.running
  readonly property bool loadingPollActive: loadingPoll.running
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
  // The last `recent` reply's rows; recentFiles is these minus SYNCING NOW.
  property var _recentRows: []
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
  // Ids of the tresors the last snapshot showed syncing; null = no snapshot yet.
  property var _syncingTresorIds: null
  // Bumped when the tab closes or the account changes. A reply whose run
  // started under an older generation is dropped when it lands.
  property int _activityGeneration: 0
  property int _activityRunGeneration: -1
  property int _recentRunGeneration: -1
  property bool _statusTimedOut: false
  // NotificationRules memory: each event's last known condition.
  property var _notifyMemory: null
  // Date.now() when signOut()/unlinkDevice() was last queued; 0 = never.
  property real _userSignOutAt: 0

  // Snapshot values before optimistic overrides.
  property string _snapshotPhase: ""
  property var _snapshotTresors: []
  property var _snapshotDrive: ({ mounted: false, path: "" })

  // Optimistic state. Each entry remembers the action that set it (`owner`)
  // and is `armed` once that action finished, so the end of the settle
  // window only drops entries whose action is done.
  //   _daemonOpt: null | {running, owner, armed}
  //   _driveOpt:  null | {mounted, owner, armed}
  //   _tresorOpt: {tresorId: {pending, path, useDefault, owner, armed}}
  property var _daemonOpt: null
  property var _driveOpt: null
  property var _tresorOpt: ({})

  // The running action and at most one waiting action:
  //   {id, key, command, argv, options, tail, confirmedArgv, args, opt,
  //    accountKey, confirmed}
  // `options` is argv up to the `-- <id>` `tail`, so a confirmed rerun can
  // put its flags before the `--` (contracts §2, §3).
  property var _currentAction: null
  property var _queuedAction: null
  property bool _actionActive: false
  property bool _actionStarted: false
  // True from a watchdog kill until the killed run has exited.
  property bool _actionKilling: false
  // The last indeterminate result: {action, error}, cleared with its error
  // once a snapshot shows that action's target reached.
  property var _indeterminate: null
  property int _actionSeq: 0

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
    "key", "tresorId", "tresorName", "name", "folder", "path", "modifiedTs", "sizeBytes",
    "syncedTs", "direction"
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

  // Milliseconds as seconds for an error detail: "90", "0.4"; never below
  // "0.1", so a tiny test timeout doesn't read "0 s".
  function secondsText(ms) {
    return String(Math.max(1, Math.round(Number(ms) / 100)) / 10)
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
    recentSoonTimer.stop()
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
    _syncingTresorIds = null
    _activeFileSigs = []
    activeFiles = []
    _recentFileSigs = []
    _recentRows = []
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
  // An action that runs also holds polls back until it ends.
  function refresh() {
    if (statusProcess.running || refreshing || _actionActive) {
      _refreshPending = true
      return
    }
    _refreshPending = false
    _statusStarted = false
    _statusTimedOut = false
    refreshing = true
    statusProcess.command = helperArgs(["status"])
    statusProcess.running = true
    statusWatchdog.restart()
  }

  function _statusFinished(exitCode) {
    statusWatchdog.stop()
    if (_statusTimedOut) {
      // Killed by the watchdog: its output is incomplete, the error is set.
      _statusTimedOut = false
    } else {
      const stdout = String(statusStdout.text || "")
      const stderr = String(statusStderr.text || "")
      // The helper's JSON is the truth; the exit code only matters for logs.
      applySnapshot(stdout, stderr)
    }
    refreshing = false
    _pump()
  }

  // The helper never started (e.g. python3 missing): no exited() follows, so
  // finish the run here instead of leaving `refreshing` stuck.
  function _statusStartFailed() {
    statusWatchdog.stop()
    setStatusError(parseFailedError("could not start " + String((helperCommand || [])[0] || "")))
    refreshing = false
    _refreshPending = false
    _pump()
  }

  // A hung helper: kill it so the panel doesn't freeze on stale data. The
  // exited() that follows ends the run; the next poll runs as usual.
  function _statusHung() {
    if (!statusProcess.running) return
    _statusTimedOut = true
    setStatusError(makeError("error.plugin.timeout", "Tresorit didn't answer in time",
                             "status took longer than " + secondsText(statusTimeoutMs) + " s"))
    statusProcess.running = false
  }

  // Starts what waits once nothing runs: a queued action first, then a
  // refresh asked for meanwhile.
  function _pump() {
    if (statusProcess.running || refreshing || _actionActive) return
    if (_queuedAction !== null && !_actionKilling) {
      const next = _queuedAction
      // Active before the queue empties, so `busy` stays true across the
      // hand-over: a dip would fire onBusyChanged (an extra recent run).
      _actionActive = true
      _queuedAction = null
      _launchAction(next)
      return
    }
    if (_refreshPending) refresh()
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
    daemonProcess = typeof snapshot.daemonProcess === "boolean" ? snapshot.daemonProcess : null
    if (snapshot.snapshotValid === false) {
      // Keep the previous state, only surface the error.
      setStatusError(helperError(snapshot.error, stderr))
      return false
    }

    // The account first: a changed accountKey resets the Activity tab, and
    // doing that before `authenticated`/`running` make the tab live means the
    // first recent run is already the new account's.
    // While paused the CLI doesn't say who is signed in (it prints `-`).
    // Nobody can sign in or out while the daemon is down, so the account
    // last seen is still the one: keep it for the footer.
    const pausedWithoutAccount = str(snapshot.phase) === "stopped" && str(snapshot.account) === ""
    if (!pausedWithoutAccount) {
      account = str(snapshot.account)
      accountKey = str(snapshot.accountKey)
    }
    installed = snapshot.installed === true
    running = snapshot.running === true
    authenticated = snapshot.authenticated === true
    _snapshotPhase = str(snapshot.phase)
    restrictionState = str(snapshot.restrictionState)
    appPath = str(snapshot.appPath)
    syncRoot = str(snapshot.syncRoot)
    _applyDrive(snapshot.drive)
    _applyTotals(snapshot.totals)
    _applyTresors(snapshot.tresors)
    tresorsLoading = snapshot.tresorsLoading === true
    _noteSyncEnds(snapshot.tresors)
    // While the Activity tab is live, `activity` owns the file rows; the
    // snapshot's (usually empty) list would make them flicker.
    if (Array.isArray(snapshot.activeFiles) && !activityActive) _applyActiveFiles(snapshot.activeFiles)
    _updateProgress()
    _reconcileOptimistic()
    _expirePendingConfirmation()
    hasSnapshot = true
    _notify(snapshot)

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
    _snapshotTresors = rows
    _publishTresors()
  }

  // The exposed rows: snapshot rows plus `pending` ("" when none) and
  // `pendingPath`, the folder an enabling or moving row is headed for, so
  // the row can name it while the action runs (handoff T59).
  function _publishTresors() {
    const rows = []
    for (let i = 0; i < _snapshotTresors.length; i++) {
      const source = _snapshotTresors[i]
      const row = {}
      for (const k in source) row[k] = source[k]
      const opt = _tresorOpt[str(source.id)]
      row.pending = opt ? opt.pending : ""
      row.pendingPath = opt ? _pendingFolder(opt, source) : ""
      rows.push(row)
    }
    tresors = rows
  }

  // A tresor that was syncing in the last snapshot and isn't now has
  // finished files RECENT should show: refresh it soon if the Activity tab
  // is live, or on its next opening otherwise (no polling while closed).
  function _noteSyncEnds(list) {
    const rows = objects(list)
    const now = {}
    for (let i = 0; i < rows.length; i++) {
      const t = rows[i].transfer && typeof rows[i].transfer === "object" ? rows[i].transfer : {}
      if (str(t.status) === "syncing" || num(t.filesLeft) > 0) now[str(rows[i].id)] = true
    }
    const before = _syncingTresorIds
    _syncingTresorIds = now
    if (before === null) return
    for (const id in before) {
      if (!now[id]) {
        _recentSoon()
        return
      }
    }
  }

  // Asks for one `recent` run soon (see recentSoonMs). While the tab is not
  // live, only marks the last run as old, so opening the tab fetches at once.
  function _recentSoon() {
    if (!activityActive) {
      _recentLastEnd = 0
      return
    }
    const wait = _recentLastEnd + recentSoonMs - Date.now()
    if (wait <= 0) {
      recentSoonTimer.stop()
      fetchRecent(true)
    } else if (!recentSoonTimer.running) {
      recentSoonTimer.interval = Math.max(1, Math.ceil(wait))
      recentSoonTimer.start()
    }
  }

  function _applyActiveFiles(list) {
    var rows = objects(list).slice(0, Math.max(0, activeFilesCap))
    var sigs = []
    for (var i = 0; i < rows.length; i++) sigs.push(signature(rows[i], _activeFileFields))
    if (sameSignatures(sigs, _activeFileSigs)) return
    _activeFileSigs = sigs
    activeFiles = rows
    _publishRecent()
  }

  // recentFiles: the recent rows without the files in SYNCING NOW, so a
  // file is never listed in both (T58).
  function _publishRecent() {
    const active = {}
    for (let a = 0; a < activeFiles.length; a++) active[str(activeFiles[a].key)] = true
    const rows = _recentRows.filter(function (row) { return !active[str(row.key)] })
    const sigs = []
    for (let i = 0; i < rows.length; i++) sigs.push(signature(rows[i], _recentFileFields))
    if (sameSignatures(sigs, _recentFileSigs)) return
    _recentFileSigs = sigs
    recentFiles = rows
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
    _snapshotDrive = { mounted: d.mounted === true, path: str(d.path) }
    _publishDrive()
  }

  function _publishDrive() {
    const mounted = _snapshotDrive.mounted
    const path = _snapshotDrive.path
    const pending = _driveOpt !== null
    if (mounted !== drive.mounted || path !== drive.path || pending !== drive.pending)
      drive = { mounted: mounted, path: path, pending: pending }
  }

  // Progress of the current syncing run (Model.progressValue): the largest
  // filesLeft seen in the run is the total, so progress = 1 − left / max;
  // -1 when not syncing or unknown, which also ends the run.
  function _updateProgress() {
    const next = Model.progressValue(totals, _progressMax, _snapshotPhase)
    _progressMax = next.max
    progress = next.value
  }

  // ---- optimistic state ------------------------------------------------
  // Pausing shows `stopped` at once. Resuming keeps the snapshot's phase
  // until a snapshot shows the daemon running; meanwhile pendingAction is
  // "starting", which the hero reads ("Starting sync…").
  function effectivePhase(snapshotPhase, daemonOpt) {
    if (!daemonOpt || daemonOpt.running || snapshotPhase === "" || snapshotPhase === "notInstalled"
        || snapshotPhase === "unavailable")
      return snapshotPhase
    return "stopped"
  }

  // "starting"/"stopping" while the daemon change is pending (from the click
  // until a snapshot shows it, the action fails or the settle window ends),
  // "signingOut"/"unlinking" while that action runs, "signingIn" while the
  // sign-in poll runs and no action does.
  function pendingActionFor(daemonOpt, action, active, signingIn) {
    if (daemonOpt) return daemonOpt.running ? "starting" : "stopping"
    if (active && action)
      return Object.prototype.hasOwnProperty.call(_pendingActions, action.command)
        ? _pendingActions[action.command] : ""
    return signingIn ? "signingIn" : ""
  }

  function samePath(a, b) {
    const x = str(a).replace(/\/+$/, "")
    const y = str(b).replace(/\/+$/, "")
    return x !== "" && x === y
  }

  // Where an enabling or moving tresor will sync: the folder the action
  // named, else (enable without one) the remembered or default folder the
  // helper picks (contracts §9), or the default for "use default"; "" for
  // other actions.
  function _pendingFolder(opt, row) {
    if (opt.pending === "enabling") return str(opt.path) !== "" ? str(opt.path) : Model.rowTargetFolder(row)
    if (opt.pending === "moving") return opt.useDefault ? str(row.defaultPath) : str(opt.path)
    return ""
  }

  function _findSnapshotTresor(id) {
    for (let i = 0; i < _snapshotTresors.length; i++)
      if (str(_snapshotTresors[i].id) === id) return _snapshotTresors[i]
    return null
  }

  function _tresorReached(opt, row) {
    if (opt.pending === "enabling") return row.synced === true
    if (opt.pending === "disabling") return row.synced !== true
    if (opt.pending === "forgetting") return str(row.linkedPath) === ""
    if (opt.pending === "moving")
      return row.synced === true
        && (opt.useDefault ? row.usesDefaultPath === true : samePath(row.syncPath, opt.path))
    return true
  }

  // Whether the snapshot shows what an action set out to do. Sign-out and
  // unlink are reached once signed out; an action without a target never is.
  function _targetReached(action) {
    const opt = action.opt || {}
    if (opt.daemon !== undefined) return running === opt.daemon
    if (opt.drive !== undefined) return _snapshotDrive.mounted === opt.drive
    if (opt.tresor) {
      const row = _findSnapshotTresor(opt.tresor.id)
      return !!row && _tresorReached({ pending: opt.tresor.pending, path: str(opt.tresor.path),
                                       useDefault: opt.tresor.useDefault === true }, row)
    }
    if (action.command === "logout" || action.command === "unlink") return !authenticated
    return false
  }

  // Drops the optimistic state the snapshot shows as reached. An
  // indeterminate error (from the envelope or the watchdog) is cleared once
  // its action's target was reached.
  function _reconcileOptimistic() {
    if (_daemonOpt && running === _daemonOpt.running) _daemonOpt = null
    if (_driveOpt && _snapshotDrive.mounted === _driveOpt.mounted) {
      _driveOpt = null
      _publishDrive()
    }
    const next = {}
    let tresorsChanged = false
    for (const id in _tresorOpt) {
      const entry = _tresorOpt[id]
      const row = _findSnapshotTresor(id)
      if (row && !_tresorReached(entry, row)) {
        next[id] = entry
        continue
      }
      tresorsChanged = true
    }
    if (tresorsChanged) {
      _tresorOpt = next
      _publishTresors()
    }
    if (_indeterminate && _targetReached(_indeterminate.action)) {
      if (lastError === _indeterminate.error) clearError()
      _indeterminate = null
    }
  }

  // Applies the optimistic state of an action when it is requested.
  function _setOptimistic(action) {
    const opt = action.opt || {}
    if (opt.daemon !== undefined)
      _daemonOpt = { running: opt.daemon, owner: action.id, armed: false }
    if (opt.drive !== undefined) {
      _driveOpt = { mounted: opt.drive, owner: action.id, armed: false }
      _publishDrive()
    }
    if (opt.tresor) {
      const next = {}
      for (const id in _tresorOpt) next[id] = _tresorOpt[id]
      next[opt.tresor.id] = { pending: opt.tresor.pending, path: str(opt.tresor.path),
                              useDefault: opt.tresor.useDefault === true,
                              owner: action.id, armed: false }
      _tresorOpt = next
      _publishTresors()
    }
  }

  // Drops (`which` = "owner": the action failed) or arms (`which` = "arm":
  // the action finished) one action's entries; `which` = "armed" drops every
  // armed entry (end of the settle window).
  function _updateOptimistic(which, owner) {
    const hit = function (entry) {
      return which === "armed" ? entry.armed === true : entry.owner === owner
    }
    const arm = function (entry) {
      const copy = {}
      for (const k in entry) copy[k] = entry[k]
      copy.armed = true
      return copy
    }
    const dropping = which !== "arm"
    if (_daemonOpt && hit(_daemonOpt)) _daemonOpt = dropping ? null : arm(_daemonOpt)
    if (_driveOpt && hit(_driveOpt)) {
      _driveOpt = dropping ? null : arm(_driveOpt)
      _publishDrive()
    }
    const next = {}
    let changed = false
    for (const id in _tresorOpt) {
      const entry = _tresorOpt[id]
      if (!hit(entry)) {
        next[id] = entry
        continue
      }
      changed = true
      if (!dropping) next[id] = arm(entry)
    }
    if (changed) {
      _tresorOpt = next
      if (dropping) _publishTresors()
    }
  }

  // ---- actions (contracts §2, §3) --------------------------------------
  readonly property var _pendingActions: ({
    "logout": "signingOut",
    "unlink": "unlinking"
  })

  // English fallbacks for the notice after a finished action; the UI shows
  // strings.t(messageKey).
  readonly property var _notices: ({
    "start": { messageKey: "action.daemonStarted", message: "Tresorit is running" },
    "stop": { messageKey: "action.daemonStopped", message: "Syncing paused" },
    "sync-enable": { messageKey: "action.syncStarted", message: "Syncing started" },
    "sync-disable": { messageKey: "action.syncStopped", message: "Syncing stopped. Your files stay on this device" },
    "sync-move": { messageKey: "action.syncMoved", message: "Sync folder changed" },
    "forget": { messageKey: "action.folderForgotten", message: "Folder forgotten" },
    "drive-mount": { messageKey: "action.driveMounted", message: "Tresorit Drive mounted" },
    "drive-unmount": { messageKey: "action.driveUnmounted", message: "Tresorit Drive unmounted" },
    "logout": { messageKey: "action.signedOut", message: "Signed out" },
    "unlink": { messageKey: "action.deviceUnlinked", message: "Device unlinked. Your files stay on this device" }
  })

  function usableError(error) {
    return !!error && typeof error === "object" && typeof error.messageKey === "string"
      && error.messageKey !== ""
  }

  function unknownError(detail) {
    return makeError("error.plugin.unknown", "Something went wrong", detail)
  }

  function indeterminateError(detail) {
    return makeError("error.plugin.indeterminate", "Tresorit didn't confirm the change in time", detail)
  }

  function showNotice(messageKey, message) {
    notice = { messageKey: messageKey, message: message }
    noticeTimer.restart()
  }

  // Queues one action. `spec`: {command, target, options, needsKey, args,
  // opt}. The argument list is the command, `--account-key K` when needed,
  // the options, then `-- <target>` (contracts §2: ids can start with "-").
  // Returns false, with a notice or an error saying why, when it is refused:
  // no snapshot yet, Tresorit isn't installed, no account key (signed out),
  // the same action for the same target already runs or waits, or another
  // action already waits.
  function _request(spec) {
    // At most one pending confirmation: a new action cancels it first.
    if (pendingConfirmation !== null) cancelPending()
    if (!hasSnapshot) {
      showNotice("action.notReady", "Tresorit is still loading. Try again in a moment")
      return false
    }
    if (!installed) {
      lastError = makeError("error.plugin.notInstalled", "Tresorit isn't installed", "")
      _lastErrorFromStatus = false
      return false
    }
    if (spec.needsKey && accountKey === "") {
      showNotice("action.signInFirst", "Sign in to Tresorit first")
      return false
    }
    const target = str(spec.target)
    const key = spec.command + "\u0001" + target
    const busyNow = statusProcess.running || refreshing || _actionActive || _actionKilling
    if ((_currentAction && _currentAction.key === key)
        || (_queuedAction && _queuedAction.key === key)
        || (busyNow && _queuedAction !== null)) {
      showNotice("action.waitForChange", "Wait for the current change to finish")
      return false
    }
    const head = [spec.command]
    if (spec.needsKey) head.push("--account-key", accountKey)
    const options = head.concat(spec.options || [])
    const tail = target !== "" ? ["--", target] : []
    _actionSeq += 1
    const action = {
      id: _actionSeq,
      key: key,
      command: spec.command,
      argv: options.concat(tail),
      options: options,
      tail: tail,
      confirmedArgv: _confirmedArgv(options, tail, ""),
      args: spec.args || {},
      opt: spec.opt || {},
      accountKey: accountKey,
      confirmed: false
    }
    // A new request clears the previous action's error; a queued action
    // starting later doesn't, so an error set meanwhile stays visible.
    if (!_lastErrorFromStatus) clearError()
    _indeterminate = null
    _setOptimistic(action)
    if (busyNow) _queuedAction = action
    else _launchAction(action)
    return true
  }

  function _launchAction(action) {
    _markUserSignOut(action)
    _currentAction = action
    _actionActive = true
    _actionStarted = false
    actionProcess.command = helperArgs(action.argv)
    actionProcess.running = true
    actionWatchdog.restart()
  }

  function _actionFinished(exitCode) {
    actionWatchdog.stop()
    if (_actionKilling) {
      // The run the watchdog killed: it was already handled.
      _actionKilling = false
      _pump()
      return
    }
    const action = _currentAction
    const stdout = String(actionStdout.text || "")
    const stderr = String(actionStderr.text || "")
    _markUserSignOut(action)
    _currentAction = null
    _actionActive = false
    if (action) applyEnvelope(action, stdout, stderr)
    _pump()
  }

  function _actionStartFailed() {
    actionWatchdog.stop()
    const action = _currentAction
    _currentAction = null
    _actionActive = false
    if (action) _actionFailed(action, unknownError("could not start " + String((helperCommand || [])[0] || "")))
    _pump()
  }

  // A hung action helper (above its own mutation timeout): kill it, end the
  // action as indeterminate and look at the real state. The killed run's
  // late output is ignored; nothing else launches until it has exited.
  function _actionHung() {
    if (!_actionActive || !actionProcess.running) return
    const action = _currentAction
    _markUserSignOut(action)
    _actionKilling = true
    _currentAction = null
    _actionActive = false
    if (action) {
      _actionFailed(action, indeterminateError(
        action.command + " took longer than " + secondsText(actionTimeoutMs) + " s"))
      // It may still have happened: clear the error once a snapshot shows it.
      _indeterminate = { action: action, error: lastError }
    }
    actionProcess.running = false
    refresh()
  }

  function _actionFailed(action, error) {
    _updateOptimistic("owner", action.id)
    lastError = error
    _lastErrorFromStatus = false
  }

  // Handles the action result envelope (contracts §3). The JSON is the
  // truth; the exit code only matters for logs.
  function applyEnvelope(action, raw, stderr) {
    const text = String(raw || "").trim()
    let envelope = null
    try {
      envelope = text === "" ? null : JSON.parse(text)
    } catch (e) {
      envelope = null
    }
    const results = ["done", "needs-confirmation", "indeterminate", "failed"]
    if (!envelope || typeof envelope !== "object" || Array.isArray(envelope)
        || envelope.schema !== 3 || results.indexOf(envelope.result) === -1) {
      _actionFailed(action, unknownError(String(stderr || "").trim() || text))
      return
    }

    if (envelope.result === "done") {
      _updateOptimistic("arm", action.id)
      const done = _notices[action.command]
      if (done) showNotice(done.messageKey, done.message)
      _startSettle()
    } else if (envelope.result === "failed") {
      _actionFailed(action, usableError(envelope.error)
                    ? helperError(envelope.error, stderr)
                    : unknownError(String(stderr || "").trim()))
    } else if (envelope.result === "indeterminate") {
      // It may have happened: keep the optimistic state and keep polling.
      // The error goes away when a snapshot shows the target reached.
      _updateOptimistic("arm", action.id)
      lastError = usableError(envelope.error)
        ? helperError(envelope.error, stderr)
        : indeterminateError(String(stderr || "").trim())
      _lastErrorFromStatus = false
      _indeterminate = { action: action, error: lastError }
      _startSettle()
    } else {
      // needs-confirmation: nothing happened yet. The UI shows the dialog;
      // confirmPending() runs `confirmedArgv` (argv with --confirmed, and
      // --confirmed-path when the confirmation names a folder, before the
      // `--`) and re-applies the optimistic state.
      _updateOptimistic("owner", action.id)
      if (action.confirmed) {
        // Asked again despite --confirmed: never loop on dialogs.
        _actionFailed(action, unknownError("confirmation requested again"))
        return
      }
      if (pendingConfirmation !== null) cancelPending()
      const confirmation = envelope.confirmation && typeof envelope.confirmation === "object"
        ? envelope.confirmation : {}
      const pending = {}
      for (const k in confirmation) pending[k] = confirmation[k]
      pending.action = action.command
      pending.args = action.args
      pending.argv = action.argv.slice()
      // The folder the user is shown is the one the rerun pins (contracts
      // §3): the helper refuses with plugin.folderChanged if it differs.
      const confirmedArgv = _confirmedArgv(action.options, action.tail, str(confirmation.path))
      pending.confirmedArgv = confirmedArgv.slice()
      if (str(pending.tresorId) === "" && action.args && action.args.tresorId !== undefined)
        pending.tresorId = str(action.args.tresorId)
      if (str(pending.tresorName) === "" && str(pending.tresorId) !== "") {
        const row = _findSnapshotTresor(str(pending.tresorId))
        pending.tresorName = row ? str(row.name) : ""
      }
      const stored = {}
      for (const k in action) stored[k] = action[k]
      stored.confirmedArgv = confirmedArgv
      _confirmAction = stored
      pendingConfirmation = pending
    }
  }

  // ---- confirmations (contracts §3, §10) ---------------------------------
  // The rerun of a confirmed action: its options, `--confirmed`, then
  // `--confirmed-path P` when `path` isn't empty, then the `-- <id>` tail.
  function _confirmedArgv(options, tail, path) {
    const flags = ["--confirmed"]
    if (path !== "") flags.push("--confirmed-path", path)
    return (options || []).concat(flags, tail || [])
  }

  // Re-runs the pending action with --confirmed and re-applies its
  // optimistic state. Returns false (keeping the confirmation) when another
  // action already waits.
  function confirmPending() {
    const original = _confirmAction
    if (pendingConfirmation === null || original === null) return false
    if (_expirePendingConfirmation()) return false
    const busyNow = statusProcess.running || refreshing || _actionActive || _actionKilling
    if ((_currentAction && _currentAction.key === original.key)
        || (_queuedAction && _queuedAction.key === original.key)
        || (busyNow && _queuedAction !== null)) {
      showNotice("action.waitForChange", "Wait for the current change to finish")
      return false
    }
    _actionSeq += 1
    const action = {
      id: _actionSeq,
      key: original.key,
      command: original.command,
      argv: original.confirmedArgv.slice(),
      options: original.options,
      tail: original.tail,
      confirmedArgv: original.confirmedArgv.slice(),
      args: original.args,
      opt: original.opt,
      accountKey: original.accountKey,
      confirmed: true
    }
    pendingConfirmation = null
    _confirmAction = null
    if (!_lastErrorFromStatus) clearError()
    _indeterminate = null
    _setOptimistic(action)
    if (busyNow) _queuedAction = action
    else _launchAction(action)
    return true
  }

  // Drops the pending confirmation and any optimistic state of its action.
  // A cancelled sign-out or unlink didn't happen, so a later sign-out
  // is no longer the user's own (notifications, T35).
  function cancelPending() {
    if (_confirmAction) _updateOptimistic("owner", _confirmAction.id)
    if (_confirmAction && (_confirmAction.command === "logout" || _confirmAction.command === "unlink"))
      _userSignOutAt = 0
    _confirmAction = null
    pendingConfirmation = null
  }

  // Cancels the pending confirmation, with a notice, when the account
  // changed or its tresor left the snapshot. Returns true if it did.
  function _expirePendingConfirmation() {
    if (pendingConfirmation === null || _confirmAction === null) return false
    const id = str(pendingConfirmation.tresorId)
    const gone = _confirmAction.accountKey !== accountKey
      || (id !== "" && _findSnapshotTresor(id) === null)
    if (!gone) return false
    cancelPending()
    showNotice("action.confirmationExpired", "That change is no longer possible. Try again")
    return true
  }

  function _startSettle() {
    settleTimer.stop()
    settleTimer.ticks = 0
    settleFirst.restart()
  }

  function _settleEnded() {
    _updateOptimistic("armed")
  }

  // ---- action methods (contracts §10) ----------------------------------
  // Each returns true when the action was queued, false when it was refused
  // (with a notice or lastError saying why) or its arguments are empty.
  function startDaemon() {
    return _request({ command: "start", opt: { daemon: true } })
  }

  function stopDaemon() {
    return _request({ command: "stop", opt: { daemon: false } })
  }

  // Follows the optimistic state, so a second click undoes the first.
  function toggleDaemon() {
    const active = _daemonOpt ? _daemonOpt.running : running
    return active ? stopDaemon() : startDaemon()
  }

  function enableSync(tresorId, path) {
    const id = str(tresorId)
    const folder = str(path)
    if (id === "") return false
    return _request({ command: "sync-enable", target: id, needsKey: true,
                      options: folder !== "" ? ["--path", folder] : [],
                      args: folder !== "" ? { tresorId: id, path: folder } : { tresorId: id },
                      opt: { tresor: { id: id, pending: "enabling", path: folder } } })
  }

  function disableSync(tresorId) {
    const id = str(tresorId)
    if (id === "") return false
    return _request({ command: "sync-disable", target: id, args: { tresorId: id },
                      opt: { tresor: { id: id, pending: "disabling" } } })
  }

  function moveSync(tresorId, path) {
    const id = str(tresorId)
    const folder = str(path)
    if (id === "" || folder === "") return false
    return _request({ command: "sync-move", target: id, needsKey: true, options: ["--path", folder],
                      args: { tresorId: id, path: folder },
                      opt: { tresor: { id: id, pending: "moving", path: folder } } })
  }

  function useDefaultLocation(tresorId) {
    const id = str(tresorId)
    if (id === "") return false
    return _request({ command: "sync-move", target: id, needsKey: true, options: ["--default"],
                      args: { tresorId: id, useDefault: true },
                      opt: { tresor: { id: id, pending: "moving", useDefault: true } } })
  }

  function forgetFolder(tresorId) {
    const id = str(tresorId)
    if (id === "") return false
    return _request({ command: "forget", target: id, needsKey: true, args: { tresorId: id },
                      opt: { tresor: { id: id, pending: "forgetting" } } })
  }

  function mountDrive() {
    return _request({ command: "drive-mount", opt: { drive: true } })
  }

  function unmountDrive() {
    return _request({ command: "drive-unmount", opt: { drive: false } })
  }

  function signOut() {
    const queued = _request({ command: "logout" })
    if (queued) _userSignOutAt = Date.now()
    return queued
  }

  function unlinkDevice() {
    const queued = _request({ command: "unlink", needsKey: true })
    if (queued) _userSignOutAt = Date.now()
    return queued
  }

  // ---- desktop notifications (T35, contracts §14) ------------------------
  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  // A logout/unlink run can start long after it was asked for (it may wait
  // for a confirmation), so the window restarts when it starts and when it
  // ends, not only when it was requested.
  function _markUserSignOut(action) {
    if (action && (action.command === "logout" || action.command === "unlink"))
      _userSignOutAt = Date.now()
  }

  function _signOutByUser() {
    const own = function (action) {
      return !!action && (action.command === "logout" || action.command === "unlink")
    }
    if (own(_currentAction) || own(_queuedAction)) return true
    return _userSignOutAt > 0 && Date.now() - _userSignOutAt < userSignOutWindowMs
  }

  // Runs the rules on an applied snapshot and sends what they return. The
  // argv goes to the launcher as a list, never through a shell.
  function _notify(snapshot) {
    const result = NotificationRules.evaluate(_notifyMemory, snapshot, {
      enabled: notifications,
      userCaused: { signedOut: _signOutByUser() }
    })
    _notifyMemory = result.memory
    for (let i = 0; i < result.events.length; i++) {
      const argv = NotificationRules.buildArgv(result.events[i],
        function (key) { return strings.t(key) },
        function (key, count) { return strings.tn(key, count) },
        function (n) { return Commons.I18n.formatNumber(n) })
      if (argv) _launch(argv)
    }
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
    const before = {}
    for (let b = 0; b < activeFiles.length; b++) before[str(activeFiles[b].key)] = true
    _applyActiveFiles(reply.activeFiles)
    // A file left SYNCING NOW: the helper has recorded it, RECENT shows it.
    const after = {}
    for (let a = 0; a < activeFiles.length; a++) after[str(activeFiles[a].key)] = true
    for (const key in before) {
      if (!after[key]) {
        _recentSoon()
        break
      }
    }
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
    // The snapshot's phase, not the optimistic one: this compares what
    // status last said with what activity sees now.
    var follows = _snapshotPhase === "idle" || _snapshotPhase === "syncing" || _snapshotPhase === "error"
    if (state !== _activityState) {
      _activityState = state
      if (follows && state !== _snapshotPhase && !busy) refresh()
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
    _recentRows = objects(reply.recentFiles).slice(0, recentFilesLimit)
    _publishRecent()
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
  // A short tresor list after a start: poll until it's complete.
  onTresorsLoadingChanged: {
    if (tresorsLoading && !loadingPoll.running) {
      loadingPoll.ticks = 0
      loadingPoll.restart()
    }
  }
  onAuthenticatedChanged: {
    if (authenticated) signInPoll.stop()
    else _resetActivity()
  }

  // An action finished: its files may have moved, so refresh recent now.
  onBusyChanged: if (!busy && activityActive) fetchRecent(true)

  Timer {
    id: recentSoonTimer
    repeat: false
    onTriggered: root.fetchRecent(true)
  }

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
    id: loadingPoll
    property int ticks: 0
    interval: root.loadingPollIntervalMs
    repeat: true
    running: false
    onTriggered: {
      ticks += 1
      if (!root.tresorsLoading || ticks > root.loadingPollTicks) {
        loadingPoll.stop()
        return
      }
      root.refresh()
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

  Timer {
    id: statusWatchdog
    interval: root.statusTimeoutMs
    repeat: false
    onTriggered: root._statusHung()
  }

  Timer {
    id: settleFirst
    interval: root.settleFirstMs
    repeat: false
    onTriggered: {
      root.refresh()
      settleTimer.ticks = 0
      settleTimer.restart()
    }
  }

  Timer {
    id: settleTimer
    property int ticks: 0
    interval: root.settleIntervalMs
    repeat: true
    onTriggered: {
      ticks += 1
      root.refresh()
      if (ticks >= root.settleTicks) {
        stop()
        ticks = 0
        root._settleEnded()
      }
    }
  }

  Timer {
    id: actionWatchdog
    interval: root.actionTimeoutMs
    repeat: false
    onTriggered: root._actionHung()
  }

  Timer {
    id: noticeTimer
    interval: root.noticeMs
    repeat: false
    onTriggered: root.notice = null
  }

  Process {
    id: actionProcess
    running: false
    command: []
    stdout: StdioCollector { id: actionStdout; waitForEnd: true }
    stderr: StdioCollector { id: actionStderr; waitForEnd: true }
    onStarted: root._actionStarted = true
    onRunningChanged: if (!running && !root._actionStarted && root._actionActive) root._actionStartFailed()
    onExited: function(exitCode) { root._actionFinished(exitCode) }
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
