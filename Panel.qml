pragma ComponentBehavior: Bound
import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Model.js" as Model
import "ui"

// The plugin's entry point (contracts §1): the Service, the bar button, the
// keyboard panel with ui/PanelContent.qml inside, and IPC. Everything the
// panel shows and does lives in ui/; this file only wires it together.
Panel {
  id: root
  moduleName: "mspori.tresorit"
  ipcTarget: "mspori.tresorit"
  manageIpc: false

  // The service, for tests.
  readonly property alias service: tresorit
  // Test hooks: the helper command and launcher the Service uses. Set them
  // through createObject() so they apply before the first poll.
  property alias helperCommand: tresorit.helperCommand
  property alias launcher: tresorit.launcher
  // The IPC handler, for tests.
  readonly property alias ipcHandler: ipc

  // The panel body and its key catcher, null until the panel first opens
  // (KeyboardPanel builds its content lazily and keeps it after that).
  readonly property Item keyCatcher: panel.loadedContent
  readonly property PanelContent body: panel.loadedContent ? panel.loadedContent.body : null
  readonly property alias keyboardPanel: panel

  readonly property color foreground: bar ? bar.foreground : Commons.Color.foreground
  readonly property color urgent: bar ? bar.urgent : Commons.Color.urgent
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family

  // Set when the folder chooser finished while the panel was closed: the
  // next open puts the cursor back on that tresor (restoreFocus) instead of
  // resetting it.
  property bool _restorePending: false
  property string _restoreTresorId: ""

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  Commons.Translations { id: catalog; directory: Qt.resolvedUrl("i18n") }

  Service {
    id: tresorit
    settings: root.settings
    // Opening refreshes (Service.onPanelOpenChanged), and the hero's logo
    // only shows while the panel is open.
    panelOpen: root.opened
  }

  // ---------------------------------------------------------------------
  // Opening, focus and the folder chooser

  // The keys go to the catcher, as in the agents panel; the content's
  // dialog hands them back to it (PanelContent.keyTarget).
  function focusKeys() {
    if (panel.loadedContent) panel.loadedContent.forceActiveFocus()
  }

  // On open: no cursor, nothing expanded, top of the list (as v1 did), or,
  // back from the folder chooser, the cursor where it was. The Service
  // refreshes on its own when panelOpen turns true.
  onOpenedChanged: if (opened) {
    var content = panel.ensureContent()
    var b = content ? content.body : null
    if (b) {
      if (_restorePending) b.restoreFocus(_restoreTresorId)
      else b.reset()
    }
    _restorePending = false
    _restoreTresorId = ""
    Qt.callLater(function() { if (root.opened) root.focusKeys() })
  }

  // Zenity needs the keyboard, so the panel closes while it's open. The
  // content, and the chooser in it, stays loaded when the panel closes, so
  // closing doesn't cancel the pick.
  function pickFolder(tresorId) {
    var b = body
    if (!b) return
    // A chooser is already open (the panel was reopened meanwhile): its own
    // pickerFinished brings the panel back. Nothing to do.
    if (b.folderPicker.running) return
    close()
    b.requestPicker(tresorId)
  }

  // Only after pickerFinished: reopen and put the cursor back.
  function pickerFinished(tresorId) {
    var id = String(tresorId)
    if (opened) {
      // Reopened by hand while the chooser was open.
      if (body) body.restoreFocus(id)
      return
    }
    _restoreTresorId = id
    _restorePending = true
    open()
  }

  // ---------------------------------------------------------------------
  // IPC

  // v1's requestTresorSync results: not-installed, daemon-stopped,
  // invalid-target, unchanged, busy, queued, plus cant-sync for a tresor
  // Tresorit refused to sync on this device (hidden from the list, T63).
  // A folder that needs confirmation asks in the panel.
  function ipcSync(tresorId, enable) {
    var id = String(tresorId === undefined || tresorId === null ? "" : tresorId)
    if (!tresorit.installed) return "not-installed"
    if (!tresorit.running) return "daemon-stopped"
    var rows = tresorit.tresors || []
    var row = null
    for (let i = 0; i < rows.length && id !== ""; i++) {
      if (rows[i] && String(rows[i].id) === id) {
        row = rows[i]
        break
      }
    }
    if (!row) {
      var hidden = tresorit.hiddenTresorIds || []
      return enable && id !== "" && hidden.indexOf(id) !== -1 ? "cant-sync" : "invalid-target"
    }
    if ((row.synced === true) === enable) return "unchanged"
    var started = enable ? tresorit.enableSync(id) : tresorit.disableSync(id)
    return started === false ? "busy" : "queued"
  }

  // Lists hidden tresors again (T63): the way back when Tresorit refused a
  // tresor by mistake. Returns how many come back to the list ("0", "1", …),
  // or not-installed, daemon-stopped, signed-out, busy.
  function ipcShowHidden() {
    if (!tresorit.installed) return "not-installed"
    if (!tresorit.running) return "daemon-stopped"
    if (!tresorit.authenticated) return "signed-out"
    var count = (tresorit.hiddenTresorIds || []).length
    return tresorit.showHiddenTresors() === false ? "busy" : String(count)
  }

  function ipcDaemon(start) {
    if (!tresorit.installed) return "not-installed"
    var started = start ? tresorit.startDaemon() : tresorit.stopDaemon()
    return started === false ? "busy" : "ok"
  }

  // English, whatever language the shell uses: scripts parse it.
  function englishT(key, fallback) {
    var value = catalog.englishStrings[key]
    if (value && typeof value === "object") value = value.other
    if (typeof value === "string" && value !== "") return value
    return fallback !== undefined ? fallback : key
  }

  function englishTn(key, count, fallback) {
    var value = catalog.englishStrings[key]
    if (value && typeof value === "object") value = Number(count) === 1 && value.one ? value.one : value.other
    if (typeof value === "string" && value !== "") return value
    return fallback !== undefined ? fallback : key
  }

  // The phase's hero text in English (v1 returned statusText): "Up to
  // date", "Syncing 3 files", "Paused", ...; "Checking status…" before the
  // first snapshot.
  function statusText() {
    return Model.heroMeta({ phase: tresorit.phase, totals: tresorit.totals, hasSnapshot: tresorit.hasSnapshot },
      englishT, englishTn, function(n) { return String(n) }).text
  }

  // A compact snapshot for scripts. No account, no owners.
  function statusJson() {
    var rows = tresorit.tresors || []
    var tresors = []
    for (let i = 0; i < rows.length; i++) {
      const r = rows[i] || {}
      const transfer = r.transfer || {}
      tresors.push({
        id: String(r.id || ""),
        name: String(r.name || ""),
        synced: r.synced === true,
        path: r.synced === true ? String(r.syncPath || "") : "",
        status: String(transfer.status || ""),
        filesLeft: Number(transfer.filesLeft) || 0,
        errors: Number(transfer.errors) || 0,
        pending: String(r.pending || "")
      })
    }
    var t = tresorit.totals || {}
    return JSON.stringify({
      phase: String(tresorit.phase || ""),
      status: statusText(),
      installed: tresorit.installed === true,
      running: tresorit.running === true,
      authenticated: tresorit.authenticated === true,
      totals: {
        filesLeft: Number(t.filesLeft) || 0,
        errors: Number(t.errors) || 0,
        syncedCount: Number(t.syncedCount) || 0,
        tresorCount: Number(t.tresorCount) || 0
      },
      tresors: tresors
    })
  }

  Commons.ShellIpc {
    id: ipc
    target: root.ipcTarget
    function open(): void { root.open() }
    function close(): void { root.close() }
    function show(): void { root.open() }
    function hide(): void { root.close() }
    function toggle(): void { root.toggle() }
    function refresh(): string { tresorit.refresh(); return "ok" }
    function status(): string { return root.statusText() }
    function statusJson(): string { return root.statusJson() }
    function pause(): string { return root.ipcDaemon(false) }
    function resume(): string { return root.ipcDaemon(true) }
    function startSync(id: string): string { return root.ipcSync(id, true) }
    function stopSync(id: string): string { return root.ipcSync(id, false) }
    function showHiddenTresors(): string { return root.ipcShowHidden() }
  }

  // ---------------------------------------------------------------------
  // Bar button and panel

  BarButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    service: tresorit
    onLeftClicked: root.toggle()
    onRightClicked: tresorit.refresh()
  }

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: panel.loadedContent
    contentWidth: panel.fittedContentWidth(Style.space(400))
    contentHeight: panel.fittedContentHeight(panel.loadedContentHeight, Style.space(600))

    content: PanelKeyCatcher {
      id: keyCatcher
      readonly property alias body: content
      anchors.fill: parent
      implicitHeight: content.implicitHeight

      onMoveRequested: function(dx, dy) { content.handleMove(dx, dy) }
      onReturnRequested: content.handleReturn()
      onActivateRequested: function(modifiers) { content.handleActivate(modifiers) }
      onTextKey: function(t, modifiers) { content.handleText(t, modifiers) }
      onCloseRequested: content.handleClose()
      onDeleteRequested: content.handleDelete()
      // The confirmation dialog holds the focus and takes every key while
      // it's open; this guard only matters if a Tab ever slips past it.
      onTabRequested: function(direction) { if (!content.dialogOpen) root.switchPanel(direction) }

      PanelContent {
        id: content
        anchors.fill: parent
        service: tresorit
        strings: catalog
        keyTarget: keyCatcher
        foreground: root.foreground
        urgent: root.urgent
        fontFamily: root.fontFamily
        maxHeight: Style.space(600)
        onCloseRequested: root.close()
        onPickFolderRequested: function(tresorId) { root.pickFolder(tresorId) }
        onPickerFinished: function(tresorId) { root.pickerFinished(tresorId) }
      }
    }
  }
}
