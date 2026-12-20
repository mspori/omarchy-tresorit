import QtQuick

// Stand-in for Service.qml (contracts §10) for previews and QML tests. It
// never runs a process or reads a file: every state property is a plain
// writable property that a fixture (tools/preview/fixtures/*.json) or a test
// sets directly, and every method prints
//
//   FAKE_CALL <name> <json array of arguments>
//
// to the console and applies a cheap local effect, so a preview or test can
// show the state that follows (enableSync marks the row `pending: "enabling"`,
// forgetFolder raises a forget-folder confirmation, and so on).
//
// Keep it in step with contracts §10: a property Service.qml has and this
// lacks makes fixtures that set it warn in tools/preview-panel.sh.
QtObject {
  id: root

  // inputs
  property var settings: ({})
  property bool panelOpen: true
  property bool activityVisible: false

  // state (read-only for the UI)
  property string phase: "idle"
  property bool installed: true
  property bool running: true
  property bool authenticated: true
  property string account: "user@example.com"
  property string restrictionState: ""
  property string syncRoot: "/home/u/Tresorit"
  property string appPath: "/home/u/.local/share/tresorit/tresorit"
  property var tresors: []
  property var totals: ({ filesLeft: 0, errors: 0, syncedCount: 0, tresorCount: 0 })
  property real progress: -1
  property var activeFiles: []
  property var recentFiles: []
  // the recent scan stopped at a limit (contracts §5 truncated)
  property bool recentTruncated: false
  property var drive: ({ mounted: false, path: "", pending: false })
  // true | false | null (unknown); false lets "Can't reach Tresorit" offer
  // "Start Tresorit" (T56)
  property var daemonProcess: null
  property bool tresorsLoading: false
  property bool busy: false
  property string pendingAction: ""
  property bool refreshing: false
  property var lastError: null
  property var notice: null
  property var pendingConfirmation: null
  // false until the first snapshot arrives; phase is "" then (contracts §10)
  property bool hasSnapshot: true

  // Fake-only, not part of §10: false stands for "the CLI failed or its
  // output was unparseable", so _recomputePhase() can produce "unavailable"
  // after an action, as the real service would keep doing.
  property bool reachable: true

  // Every call, in order, as {name, args}. Tests read it instead of the log.
  property var calls: []

  function _log(name, args) {
    var list = Array.prototype.slice.call(args)
    console.log("FAKE_CALL " + name + " " + JSON.stringify(list))
    calls = calls.concat([{ name: name, args: list }])
  }

  function _row(tresorId) {
    for (var i = 0; i < tresors.length; i++) {
      if (tresors[i] && tresors[i].id === tresorId) return tresors[i]
    }
    return null
  }

  function _patchRow(tresorId, patch) {
    tresors = tresors.map(function(row) {
      return row && row.id === tresorId ? Object.assign({}, row, patch) : row
    })
  }

  function _confirm(kind, action, tresorId, path) {
    var row = tresorId ? _row(tresorId) : null
    pendingConfirmation = {
      kind: kind,
      action: action,
      tresorId: tresorId || "",
      tresorName: row ? row.name : "",
      path: path || (row ? (row.syncPath || row.linkedPath || "") : ""),
      entryCount: 0,
      args: { path: path || "" }
    }
  }

  // §4 precedence, from the booleans and totals the fake holds.
  function _recomputePhase() {
    if (!hasSnapshot) phase = ""
    else if (!installed) phase = "notInstalled"
    else if (!reachable) phase = "unavailable"
    else if (!running) phase = "stopped"
    else if (!authenticated) phase = "signedOut"
    else if (restrictionState !== "" && restrictionState !== "Normal") phase = "restricted"
    else if (totals && totals.errors > 0) phase = "error"
    else if (totals && totals.filesLeft > 0) phase = "syncing"
    else phase = "idle"
  }

  property Timer _refreshTimer: Timer {
    interval: 400
    onTriggered: root.refreshing = false
  }

  property Timer _noticeTimer: Timer {
    interval: 2500
    onTriggered: root.notice = null
  }
  onNoticeChanged: if (notice) _noticeTimer.restart()

  // methods
  function refresh() {
    _log("refresh", arguments)
    refreshing = true
    _refreshTimer.restart()
  }

  function toggleDaemon() {
    _log("toggleDaemon", arguments)
    if (running) stopDaemon()
    else startDaemon()
  }

  function startDaemon() {
    _log("startDaemon", arguments)
    running = true
    _recomputePhase()
  }

  function stopDaemon() {
    _log("stopDaemon", arguments)
    running = false
    _recomputePhase()
  }

  function enableSync(tresorId, path) {
    _log("enableSync", arguments)
    _patchRow(tresorId, { pending: "enabling" })
  }

  function disableSync(tresorId) {
    _log("disableSync", arguments)
    _patchRow(tresorId, { pending: "disabling" })
  }

  // Moving always asks first (contracts §3).
  function moveSync(tresorId, path) {
    _log("moveSync", arguments)
    _confirm("move-folder", "sync-move", tresorId, path)
  }

  function useDefaultLocation(tresorId) {
    _log("useDefaultLocation", arguments)
    var row = _row(tresorId)
    _confirm("move-folder", "sync-move", tresorId, row ? row.defaultPath : "")
  }

  function forgetFolder(tresorId) {
    _log("forgetFolder", arguments)
    _confirm("forget-folder", "forget", tresorId, "")
  }

  function confirmPending() {
    _log("confirmPending", arguments)
    var c = pendingConfirmation
    pendingConfirmation = null
    if (!c) return
    if (c.action === "sync-enable") _patchRow(c.tresorId, { pending: "enabling" })
    else if (c.action === "sync-move") _patchRow(c.tresorId, { pending: "moving" })
    else if (c.action === "forget") _patchRow(c.tresorId, { pending: "forgetting" })
    else if (c.action === "logout" || c.action === "unlink") {
      authenticated = false
      account = ""
      tresors = []
      activeFiles = []
      recentFiles = []
      recentTruncated = false
      _recomputePhase()
    }
  }

  function cancelPending() {
    _log("cancelPending", arguments)
    pendingConfirmation = null
  }

  function mountDrive() {
    _log("mountDrive", arguments)
    drive = Object.assign({}, drive, { pending: true })
  }

  function unmountDrive() {
    _log("unmountDrive", arguments)
    drive = Object.assign({}, drive, { pending: true })
  }

  function openDrive() { _log("openDrive", arguments) }

  // Starts the daemon first if needed, like the real one; the terminal login
  // itself is out of the fake's reach.
  function signIn(method) {
    _log("signIn", arguments)
    if (!running) {
      running = true
      _recomputePhase()
    }
  }

  function signOut() {
    _log("signOut", arguments)
    _confirm("sign-out", "logout", "", "")
  }

  function unlinkDevice() {
    _log("unlinkDevice", arguments)
    _confirm("unlink-device", "unlink", "", "")
  }

  function openTresor(tresorId) { _log("openTresor", arguments) }
  function openFile(row) { _log("openFile", arguments) }
  function showFileInFiles(row) { _log("showFileInFiles", arguments) }
  function openApp() { _log("openApp", arguments) }

  function clearError() {
    _log("clearError", arguments)
    lastError = null
  }
}
