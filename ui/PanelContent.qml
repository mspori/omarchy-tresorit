pragma ComponentBehavior: Bound
import QtQuick
import Quickshell
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "../Model.js" as Model
import "Cursor.js" as Cursor

// The panel body (contracts §12): the frame the content components plug into.
//
//   hero slot      ui/StatusHero.qml     always (quiet loading line first)
//   setup slot     ui/SetupCard.qml      not installed / unreachable / paused / signed out
//   tabs           Tresors | Activity    signed in and running
//   separator
//   body slot      ui/TresorList.qml or ui/ActivityList.qml, in a Flickable
//   footer slot    ui/AccountSection.qml installed and an account known,
//                                        paused included (showFooter)
//
// It owns the keyboard cursor (ui/Cursor.js), the selected tab, the key hint
// line, the confirmation dialog and the "where should it sync" dialog. Panel.qml (T47) puts it inside a
// PanelKeyCatcher and forwards the catcher's signals:
//
//   onMoveRequested:     function(dx, dy) { content.handleMove(dx, dy) }
//   onReturnRequested:   content.handleReturn()
//   onActivateRequested: function(m) { content.handleActivate(m) }
//   onTextKey:           function(t, m) { content.handleText(t, m) }
//   onCloseRequested:    content.handleClose()
//   onDeleteRequested:   content.handleDelete()
//
// connects closeRequested() / pickFolderRequested(tresorId), sets
// keyTarget to the catcher (the dialog gives the focus back to it), and calls
// reset() when the panel opens. handleKey(event) does the same from a raw key
// event, for a host without a catcher.
//
// Custom folder picker (T43). "Change folder" and "Choose a folder…" (in the
// "where should it sync" dialog) emit pickFolderRequested(tresorId). Zenity needs the keyboard,
// so the host answers:
//
//   onPickFolderRequested: function(id) { <close the panel>; content.requestPicker(id) }
//   onPickerFinished:      function(id) { <open the panel>; content.restoreFocus(id) }
//
// requestPicker(id) remembers where the cursor was, then runs ui/FolderPicker.qml from the tresor's folder. pickerFinished
// follows every requestPicker() exactly once (picked, cancelled, failed, or
// not started: an unknown tresor), except one refused because a chooser is
// already open; that chooser's own pickerFinished follows. A picked folder goes to service.moveSync(id, path) when the
// tresor syncs at that moment and to service.enableSync(id, path) when it
// doesn't; the helper's merge/move confirmation then opens in the panel. A
// chooser that fails shows a short notice in the hero; a cancel says nothing.
// On that reopen the host calls restoreFocus(id) instead of reset(): it puts
// the cursor back on the control that asked (or the row, if that is gone)
// and gives the keys back.
//
// Slot components all take the same properties, set by bindSlot():
//   service, strings, host (this item), cursor (position or null),
//   phase (displayPhase), foreground, urgent, dim, fontFamily
// A slot reports what it can focus through:
//   readonly property var cursorItems   Cursor.js items of its section, top to
//                                       bottom (hero -> "header", setup ->
//                                       "setup", tresors -> "rows", activity
//                                       -> "files", account -> "footer")
//   function activate(target, how)      Enter/Space on one of them; target is
//                                       Cursor.activate()'s result, how =
//                                       {toggle, modifiers}: toggle is true
//                                       for Space (flip the switch, §12)
//   function keyAction(id, action)      (TresorList) C / F on a row:
//                                       "change" or "forget"; true if it ran
//   function cursorTarget(id)           (body slots) the Item to scroll to.
//                                       It must return a laid-out item:
//                                       rebuilt Repeater rows sit at y=0 until
//                                       the next polish, so call forceLayout()
//                                       on their Column/positioner first
//   function deleteRequested(target)    (optional) Delete / x
// and calls back into the host:
//   host.hoverAt(item, mouse, section, id, part)
//                                       from a hover MouseArea's
//                                       onPositionChanged: moves the cursor
//                                       only when the pointer really moved
//                                       (rows rebuilt or scrolled under a
//                                       resting pointer don't count)
//   host.pointAt(section, id, part)     the same without that check, for
//                                       controls that only report hovered
//                                       (ToggleSwitch)
//   host.pickFolder(tresorId)           custom folder picker (T43)
//   host.askWhereToSync(tresorId)       the "where should it sync" dialog
//
// Keys (one per plugin action, T62): Space turns the focused row's sync on
// or off, Enter opens its folder or presses the focused control, C changes
// a synced row's folder, F forgets a remembered one, R refreshes. Arrows (and
// h/j/k/l), Tab, Esc and Delete/x come from the shell's PanelKeyCatcher.
Item {
  id: root

  property var service: null
  // A Commons.Translations; one reading ../i18n is used when none is passed.
  property var strings: ownStrings
  property color foreground: Commons.Color.foreground
  property color urgent: Commons.Color.urgent
  readonly property color dim: Qt.darker(foreground, 1.55)
  property string fontFamily: Style.font.family
  // Tallest the content asks for before the body scrolls. A host that sets
  // height itself (KeyboardPanel's fittedContentHeight) wins.
  property real maxHeight: Style.space(560)

  // Harness hints (tools/preview/fixtures/*.json "ui").
  property string initialTab: "tresors"
  property var previewCursor: null
  // Shows the key hint line, as after a key press (tools/preview fixtures).
  property bool previewKeyboard: false
  // Opens the "where should it sync" dialog for this tresor id.
  property string previewAskWhere: ""

  // The body's scrolling list, for the host (as in the Dropbox panel).
  readonly property alias panelFlick: flick
  // The list has more rows above / below what it shows (the edge fades).
  // A pixel of slack, so rounding at the bottom doesn't leave a fade.
  readonly property bool moreAbove: bodyArea.visible && flick.contentY > 1
  readonly property bool moreBelow: bodyArea.visible
    && flick.contentY + flick.height < flick.contentHeight - 1
  // About one row tall, so some fade always shows over the next row, also
  // when the edge falls in the gap between two rows; never more than a third
  // of a short list.
  readonly property real scrollFadeHeight: Math.min(Style.space(40), Math.max(Style.space(16), flick.height / 3))
  // 0 with reduced motion: the fades then appear and go at once.
  readonly property int scrollFadeMs: Style.duration(140)
  // The panel surface the fades blend into.
  property color fadeColor: Commons.Color.popups.background
  // The item that takes the keys (Panel.qml's PanelKeyCatcher). The dialog
  // hands the focus back to it when it closes, like the agents panel's
  // focusKeys(); without one, to this item's parent.
  property Item keyTarget: null

  signal closeRequested()
  signal pickFolderRequested(string tresorId)
  signal pickerFinished(string tresorId)

  // The folder chooser's program and leading arguments (FolderPicker.program);
  // tests point it at a fake script.
  property var pickerProgram: ["zenity"]
  readonly property alias folderPicker: picker
  // A notice from the panel itself ({messageKey, message, urgent}); the hero
  // shows it over service.notice. Clears after a few seconds.
  property var localNotice: null

  // ---------------------------------------------------------------------
  // Phase and visibility

  readonly property var knownPhases: ["notInstalled", "unavailable", "stopped", "signedOut", "restricted", "error", "syncing", "idle"]
  // "loading" until the first snapshot; after it, a phase that isn't one of
  // §4's (including "") reads as "unavailable".
  readonly property string displayPhase: {
    if (!service || !service.hasSnapshot) return "loading"
    var p = String(service.phase || "")
    return knownPhases.indexOf(p) >= 0 ? p : "unavailable"
  }
  readonly property bool loading: displayPhase === "loading"
  // Only the phase decides, never running/authenticated: the service flips
  // the phase optimistically (pausing reads "stopped" at once) while those
  // follow at the next snapshot, and the view must agree with the hero.
  readonly property bool showTabs: ["restricted", "error", "syncing", "idle"].indexOf(displayPhase) >= 0
  readonly property bool showSetup: ["notInstalled", "unavailable", "stopped", "signedOut"].indexOf(displayPhase) >= 0
  // The account footer: whenever Tresorit is installed and an account is
  // known, also while paused, so the user can still open the app.
  // AccountSection disables or hides what can't work in the phase.
  readonly property bool showFooter: ["loading", "notInstalled", "signedOut"].indexOf(displayPhase) < 0
    && !!service && service.installed !== false && String(service.account || "") !== ""

  property string currentTab: initialTab === "activity" ? "activity" : "tresors"
  onInitialTabChanged: currentTab = initialTab === "activity" ? "activity" : "tresors"

  // The service watches activity only while the tab is on screen.
  Binding {
    target: root.service
    property: "activityVisible"
    value: root.showTabs && root.currentTab === "activity"
    when: root.service !== null
  }

  function selectTab(tab) {
    if (tab !== "tresors" && tab !== "activity") return
    currentTab = tab
    flick.contentY = 0
  }

  // ---------------------------------------------------------------------
  // Cursor

  // The focused position (Cursor.js), kept on the same item id across data
  // changes. `cursor` is what slots highlight: null until a key or the mouse
  // shows it.
  property var cursorPos: null
  property bool cursorActive: false
  // Whether the keys (or a preview hint) placed the cursor last. Only then
  // does the list follow the focused row when data moves it: a cursor the
  // pointer placed stays put, so the list never moves under the mouse.
  property bool _cursorByKeys: false
  readonly property var cursor: cursorActive ? cursorPos : null

  function _items(slot) {
    return slot && slot.item && slot.item.cursorItems ? slot.item.cursorItems : []
  }

  readonly property var layout: ({
    rtl: false,  // PanelKeyCatcher already mirrors Left/Right (see Cursor.js)
    sections: [
      { id: "header", items: _items(heroSlot) },
      { id: "setup", items: showSetup ? _items(setupSlot) : [] },
      { id: "tabs", items: showTabs ? [{ id: "tabs", parts: ["tresors", "activity"], current: currentTab }] : [] },
      { id: "rows", items: showTabs && currentTab === "tresors" ? _items(bodySlot) : [] },
      { id: "files", items: showTabs && currentTab === "activity" ? _items(bodySlot) : [] },
      { id: "footer", items: showFooter ? _items(footerSlot) : [] }
    ]
  })

  onLayoutChanged: {
    // Rows may now sit under a resting pointer: only real movement after
    // this counts as hover.
    pointerGate.reset()
    if (cursorPos) {
      // A part that is gone (an icon that no longer applies) falls back to
      // the row's name.
      cursorPos = Cursor.normalize(cursorPos, layout)
      // The focused row may have moved (renamed, started syncing, ...).
      if (cursorActive && _cursorByKeys) scrollCursorIntoView()
    }
  }
  // The "where should it sync" dialog follows its tresor: it closes when the
  // tresor is gone, starts syncing some other way, can't be turned on any
  // more, or the list isn't shown.
  Connections {
    target: root.service
    ignoreUnknownSignals: true
    function onTresorsChanged() { root._checkAskWhere() }
    function onRunningChanged() { root._checkAskWhere() }
  }
  onShowTabsChanged: _checkAskWhere()
  onCurrentTabChanged: _checkAskWhere()

  // ---------------------------------------------------------------------
  // "Where should <name> sync?" (T62)

  // The tresor the dialog asks about, "" while it's closed.
  property string askWhereTresorId: ""
  readonly property var askWhereRow: askWhereTresorId !== "" && service ? _serviceRow(askWhereTresorId) : null

  function _canAskWhere(row) {
    return !!row && !!service && Model.rowAsksWhere(row) && Model.rowSwitch(row, service.running === true).enabled
  }

  // Opens the dialog for a tresor that would sync to the default location
  // (TresorList.toggleSync). Returns whether it opened.
  function askWhereToSync(tresorId) {
    var id = String(tresorId === undefined || tresorId === null ? "" : tresorId)
    if (dialogOpen || !_canAskWhere(_serviceRow(id))) return false
    askWhereTresorId = id
    return true
  }

  function _checkAskWhere() {
    if (askWhereTresorId === "") return
    if (!showTabs || currentTab !== "tresors" || !_canAskWhere(_serviceRow(askWhereTresorId))) askWhereTresorId = ""
  }

  // Whether the asked-about tresor has a default folder to offer.
  readonly property bool askWhereHasDefault: !!askWhereRow && String(askWhereRow.defaultPath || "") !== ""

  // "default": sync to the default folder (enableSync with no path: the
  // helper picks it, and asks before merging into a folder that isn't
  // empty); "choose": the folder chooser, then the same flow with that
  // folder; anything else cancels. The dialog closes first, so a merge
  // confirmation opens on its own. No default folder, no "default".
  function _answerAskWhere(choice) {
    var id = askWhereTresorId
    var hasDefault = askWhereHasDefault
    askWhereTresorId = ""
    if (id === "" || !_canAskWhere(_serviceRow(id))) return
    if (choice === "default" && hasDefault) service.enableSync(id)
    else if (choice === "choose") pickFolder(id)
  }
  onPreviewCursorChanged: showCursorAt(previewCursor)
  onPreviewKeyboardChanged: keyboardMode = previewKeyboard
  onPreviewAskWhereChanged: if (previewAskWhere !== "") Qt.callLater(function() { root.askWhereToSync(root.previewAskWhere) })

  // Puts the cursor on a position ({section, index | id, part}) and shows it.
  function showCursorAt(pos) {
    if (!pos) return
    cursorPos = Cursor.normalize(pos, layout)
    cursorActive = cursorPos !== null
    _cursorByKeys = true
    scrollCursorIntoView()
  }

  // A slot reports the mouse over one of its items. No scrolling: the item
  // is already under the pointer, and a pending keyboard scroll ends.
  function pointAt(section, id, part) {
    // The pointer is over the dialog's scrim, not the row beneath it.
    if (dialogOpen) return
    var pos = Cursor.normalize({ section: section, id: id, index: 0, part: part }, layout)
    if (!pos) return
    _scrollPending = false
    _cursorByKeys = false
    keyboardMode = false
    cursorPos = pos
    cursorActive = true
  }

  // Hover from a MouseArea's onPositionChanged(mouse) on `item`. Ignored
  // unless the pointer moved in this item's coordinates (PointerMoveGate):
  // a list rebuilt or scrolled under a resting pointer sends hover events
  // too, and following them would move the cursor to whatever row landed
  // there.
  function hoverAt(item, mouse, section, id, part) {
    if (dialogOpen) return
    if (!pointerGate.moved(item, mouse)) return
    pointAt(section, id, part)
  }

  PointerMoveGate {
    id: pointerGate
    referenceItem: root
  }

  // Any press of the pointer in the panel, moved or not: the hint line
  // hides (the mouse is in use).
  function pointerPressed() {
    keyboardMode = false
  }

  function pickFolder(tresorId) {
    pickFolderRequested(String(tresorId))
  }

  // Where the cursor was when the picker opened: {tresorId, pos}.
  property var _pickerReturn: null

  function _serviceRow(tresorId) {
    var rows = service && service.tresors ? service.tresors : []
    for (let i = 0; i < rows.length; i++) {
      if (rows[i] && String(rows[i].id) === String(tresorId)) return rows[i]
    }
    return null
  }

  // Runs the folder chooser for one tresor (the panel is closed by then).
  // Returns whether it started; pickerFinished(tresorId) follows either way,
  // unless a chooser is already open.
  function requestPicker(tresorId) {
    var id = String(tresorId === undefined || tresorId === null ? "" : tresorId)
    var row = _serviceRow(id)
    if (picker.running) return false
    _pickerReturn = {
      tresorId: id,
      pos: cursorActive && cursorPos ? Object.assign({}, cursorPos) : null
    }
    if (row && picker.pick(row, service ? service.syncRoot : "")) return true
    Qt.callLater(function() { root.pickerFinished(id) })
    return false
  }

  function _pickerPicked(tresorId, path) {
    // The row as it is now: it may have started or stopped syncing while
    // the chooser was open.
    var row = _serviceRow(tresorId)
    if (row && service) {
      if (row.synced === true) service.moveSync(tresorId, path)
      else service.enableSync(tresorId, path)
    }
    pickerFinished(tresorId)
  }

  function _pickerFailed(tresorId, detail) {
    console.warn("mspori.tresorit: folder chooser failed: " + detail)
    localNotice = { messageKey: "tresor.pickerFailed", message: "Couldn't open the folder chooser", urgent: true }
    pickerFinished(tresorId)
  }

  // After the panel reopens from the picker: the cursor back where it was,
  // on this tresor's row, and the keys back to the panel.
  function restoreFocus(tresorId) {
    var id = String(tresorId)
    var saved = _pickerReturn && _pickerReturn.tresorId === id ? _pickerReturn : null
    _pickerReturn = null
    if (currentTab !== "tresors") selectTab("tresors")
    var want = saved && saved.pos && saved.pos.section === "rows" && String(saved.pos.id) === id
      ? saved.pos
      : cursorPos && cursorPos.section === "rows" && String(cursorPos.id) === id ? cursorPos
      : { section: "rows", id: id, index: 0, part: "main" }
    var pos = Cursor.normalize(want, layout)
    if (pos && pos.section === "rows" && String(pos.id) === id) {
      cursorPos = pos
      cursorActive = true
      _cursorByKeys = true
      scrollCursorIntoView()
    }
    if (!dialogOpen) focusKeys()
  }

  Timer {
    id: localNoticeTimer
    interval: 4000
    onTriggered: root.localNotice = null
  }
  onLocalNoticeChanged: if (localNotice) localNoticeTimer.restart()

  FolderPicker {
    id: picker
    strings: root.strings
    program: root.pickerProgram
    onPicked: function(tresorId, path) { root._pickerPicked(tresorId, path) }
    onCancelled: function(tresorId) { root.pickerFinished(tresorId) }
    onFailed: function(tresorId, detail) { root._pickerFailed(tresorId, detail) }
  }

  // For the panel opening: no cursor, no key hints, top of the list.
  function reset() {
    _scrollPending = false
    _scrollItem = null
    cursorActive = false
    cursorPos = null
    keyboardMode = false
    flick.contentY = 0
  }

  // ---------------------------------------------------------------------
  // Keys

  readonly property bool dialogOpen: confirmDialog.opened || askWhereDialog.opened
  // The ConfirmDialog, for tests (selectedIndex, labels).
  readonly property alias dialog: confirmDialog
  // The "where should it sync" dialog (ui/SyncChoiceDialog.qml), for tests.
  readonly property alias askWhere: askWhereDialog
  property bool _returnPending: false

  // Whether the keyboard was used in the panel last (the hint line shows):
  // set by a key press, cleared by real pointer movement and on open.
  property bool keyboardMode: false

  function _keyUsed() {
    keyboardMode = true
    keyActivation.restart()
  }

  // Running for a moment after a key acted: a dialog that opens meanwhile
  // was opened by that key, and an Enter right after it (the same key still
  // held, or pressed twice) mustn't answer it.
  Timer {
    id: keyActivation
    interval: root.activationGuardMs
  }

  Timer {
    id: openGuard
    interval: root.activationGuardMs
  }

  function _dialogOpened() {
    if (!keyActivation.running) return
    openGuard.restart()
    _repeatBlocked = true
  }

  function handleMove(dx, dy) {
    if (askWhereDialog.opened) {
      askWhereDialog.move(dx, dy)
      return
    }
    if (dialogOpen) {
      if (dx !== 0) confirmDialog.selectedIndex = confirmDialog.selectedIndex === 0 ? 1 : 0
      return
    }
    _keyUsed()
    // The keys reflow nothing under the pointer by themselves, but a moved
    // cursor must not be taken back by the next stray hover event.
    pointerGate.reset()
    _cursorByKeys = true
    // The first key only shows the cursor, as in the Dropbox panel.
    if (!cursorActive || !cursorPos) {
      cursorPos = Cursor.normalize(cursorPos, layout)
      cursorActive = cursorPos !== null
    } else {
      cursorPos = Cursor.move(cursorPos, layout, dx, dy)
    }
    scrollCursorIntoView()
  }

  // PanelKeyCatcher sends returnRequested() just before activateRequested()
  // for Enter, and only activateRequested() for Space.
  function handleReturn() {
    _returnPending = true
  }

  function handleActivate(modifiers) {
    var isReturn = _returnPending
    _returnPending = false
    // Just after a dialog closed: a fast second Enter or a held key would
    // act on whatever the cursor sits on now (after signing out, the pause
    // switch).
    if (!dialogOpen && activationGuard.running) return
    if (dialogOpen) {
      // Only Enter answers a dialog, as in ConfirmDialog.handleKey: a Space
      // meant for a row switch must not confirm. Nor does an Enter right
      // after the dialog opened (a key still held from what opened it).
      if (!isReturn || openGuard.running) return
      if (askWhereDialog.opened) askWhereDialog.choose(askWhereDialog.selectedIndex)
      else if (confirmDialog.selectedIndex === 0) confirmDialog.canceled()
      else confirmDialog.confirmed()
      return
    }
    _keyUsed()
    if (!cursorActive || !cursorPos) return
    var target = Cursor.activate(cursorPos, layout)
    if (!target) return
    if (target.section === "tabs") {
      selectTab(target.part)
      return
    }
    var slot = slotFor(target.section)
    if (slot && slot.item && typeof slot.item.activate === "function")
      slot.item.activate(target, { toggle: !isReturn, modifiers: modifiers || 0 })
  }

  // The plugin's letter keys: R refreshes; C and F change or forget the
  // focused row's folder, when that row offers it.
  function handleText(text, modifiers) {
    if (dialogOpen) return
    // Plain letters only (Shift is fine): Alt+C, Ctrl+C or Super+F belong to
    // someone else.
    if ((modifiers || 0) & (Qt.ControlModifier | Qt.AltModifier | Qt.MetaModifier)) return
    var t = String(text || "").toLowerCase()
    if (t !== "r" && t !== "c" && t !== "f") return
    _keyUsed()
    if (t === "r") {
      if (service) service.refresh()
      return
    }
    if (!cursorActive || !cursorPos || cursorPos.section !== "rows") return
    var list = bodySlot.item
    if (list && typeof list.keyAction === "function") list.keyAction(cursorPos.id, t === "c" ? "change" : "forget")
  }

  // Esc: cancel a dialog, else close.
  function handleClose() {
    if (askWhereDialog.opened) askWhereDialog.canceled()
    else if (confirmDialog.opened) confirmDialog.canceled()
    else closeRequested()
  }

  function handleDelete() {
    if (dialogOpen || !cursorActive || !cursorPos) return
    var target = Cursor.activate(cursorPos, layout)
    var slot = target ? slotFor(target.section) : null
    if (slot && slot.item && typeof slot.item.deleteRequested === "function")
      slot.item.deleteRequested(target)
  }

  // Raw keys while a dialog has the focus: a held Enter (auto-repeat, or
  // any Enter right after the dialog opened) answers nothing.
  function _dialogKey(dialog, event) {
    var key = event.key
    if (key === Qt.Key_Return || key === Qt.Key_Enter) {
      if (openGuard.running || (event.isAutoRepeat && _repeatBlocked)) return true
    }
    if (!event.isAutoRepeat) _repeatBlocked = false
    return dialog.handleKey(event)
  }

  // A raw key event, mapped like PanelKeyCatcher maps it. True when used.
  function handleKey(event) {
    if (askWhereDialog.opened) return _dialogKey(askWhereDialog, event)
    if (dialogOpen) return _dialogKey(confirmDialog, event)
    var key = Util.readingKey(event, true)
    var t = event.text || ""
    if (key === Qt.Key_Return || key === Qt.Key_Enter || key === Qt.Key_Space) {
      // The key that answered the dialog, still held down, doesn't act again
      // until it is pressed afresh.
      if (event.isAutoRepeat && _repeatBlocked) return true
    }
    if (!event.isAutoRepeat) _repeatBlocked = false
    if (key === Qt.Key_Escape) handleClose()
    else if (key === Qt.Key_Down || t === "j") handleMove(0, 1)
    else if (key === Qt.Key_Up || t === "k") handleMove(0, -1)
    else if (key === Qt.Key_Right) handleMove(1, 0)
    else if (key === Qt.Key_Left) handleMove(-1, 0)
    else if (key === Qt.Key_Return || key === Qt.Key_Enter) {
      handleReturn()
      handleActivate(event.modifiers)
    } else if (key === Qt.Key_Space) handleActivate(event.modifiers)
    else if (key === Qt.Key_Delete || t === "x" || t === "X") handleDelete()
    else if (["r", "R", "c", "C", "f", "F"].indexOf(t) >= 0) handleText(t, event.modifiers)
    else return false
    return true
  }

  function focusKeys() {
    var target = keyTarget || parent
    if (target) target.forceActiveFocus()
  }

  function slotFor(section) {
    if (section === "header") return heroSlot
    if (section === "setup") return setupSlot
    if (section === "rows" || section === "files") return bodySlot
    if (section === "footer") return footerSlot
    return null
  }

  // ---------------------------------------------------------------------
  // Scrolling (v1 scrollCursorIntoView)

  // Asks for the focused item to be kept in view. The request stays open
  // (_scrollPending) until the user scrolls by hand or the cursor goes, and
  // is applied again whenever the list's geometry changes: right after
  // creation, or after a data change, the rows aren't laid out yet and the
  // Flickable hasn't reached its final height.
  property bool _scrollPending: false
  // The focused item last scrolled to: rebuilt rows are positioned at the
  // next polish, so its move or resize applies the request again.
  property Item _scrollItem: null

  Connections {
    target: root._scrollItem
    function onYChanged() { if (root._scrollPending) Qt.callLater(root._applyScroll) }
    function onHeightChanged() { if (root._scrollPending) Qt.callLater(root._applyScroll) }
  }

  function scrollCursorIntoView() {
    var target = Cursor.scrollTarget(cursorPos)
    if (!target) {
      _scrollPending = false
      // Above the list: show its top.
      if (cursorPos && (cursorPos.section === "header" || cursorPos.section === "tabs")) flick.contentY = 0
      return
    }
    _scrollPending = true
    Qt.callLater(_applyScroll)
  }

  function _applyScroll() {
    if (!_scrollPending || !cursorActive) return
    var target = Cursor.scrollTarget(cursorPos)
    var body = bodySlot.item
    var item = target && body && typeof body.cursorTarget === "function" ? body.cursorTarget(target.id) : null
    _scrollItem = item
    if (!item || !item.visible || item.height <= 0 || flick.height <= 0) return
    // Clear of the edge fades, so the focused row stays readable, while the
    // list is tall enough for that.
    var margin = Math.max(Style.space(6), Math.min(scrollFadeHeight, (flick.height - item.height) / 2))
    var itemTop = item.mapToItem(flick.contentItem, 0, 0).y
    var itemBottom = itemTop + item.height
    var maxY = Math.max(0, flick.contentHeight - flick.height)
    var y = Math.min(flick.contentY, maxY)
    if (itemTop < y + margin) y = itemTop - margin
    else if (itemBottom > y + flick.height - margin) y = itemBottom + margin - flick.height
    y = Math.max(0, Math.min(maxY, y))
    if (y !== flick.contentY) flick.contentY = y
  }

  // ---------------------------------------------------------------------
  // Layout

  Commons.Translations { id: ownStrings; directory: Qt.resolvedUrl("..") + "i18n" }

  readonly property real sectionSpacing: Style.space(12)
  // Under the list: room for the key hint line, reserved whether it shows
  // or not, so it appears without moving anything.
  // Below the hint the same gap as between the footer's separator and its
  // Account line (AccountSection's spacing), so the hint, the line and the
  // footer read as evenly spaced; above it a smaller one, over the list's
  // fade.
  readonly property real hintGapBelow: Style.space(8)
  readonly property real hintGapAbove: Style.space(4)
  readonly property real hintLaneHeight: Math.max(sectionSpacing, Math.ceil(hintFont.height) + hintGapAbove + hintGapBelow)
  readonly property real fixedHeight: fixedTop.implicitHeight
    + (bodyArea.visible ? sectionSpacing + hintLaneHeight : 0)
    + (footerSlot.visible ? footerSlot.implicitHeight + (bodyArea.visible ? 0 : sectionSpacing) : 0)

  implicitWidth: Style.space(380)
  // Tall enough for the confirmation card while it's open, even over the
  // short setup and loading states, and when a long name or path makes the
  // card grow taller than the list.
  implicitHeight: Math.max(dialogOpen ? Math.max(Style.space(220), dialogCardHeight + Style.space(32)) : 0,
    Math.min(maxHeight, fixedHeight + (bodyArea.visible ? bodySlot.implicitHeight : 0)))

  // The slots' common properties, bound once each one loads.
  function bindSlot(item) {
    if (!item) return
    item.service = Qt.binding(function() { return root.service })
    item.strings = Qt.binding(function() { return root.strings })
    item.host = root
    item.cursor = Qt.binding(function() { return root.cursor })
    item.phase = Qt.binding(function() { return root.displayPhase })
    item.foreground = Qt.binding(function() { return root.foreground })
    item.urgent = Qt.binding(function() { return root.urgent })
    item.dim = Qt.binding(function() { return root.dim })
    item.fontFamily = Qt.binding(function() { return root.fontFamily })
  }

  Column {
    id: fixedTop
    width: parent.width
    spacing: root.sectionSpacing

    Loader {
      id: heroSlot
      width: parent.width
      source: "StatusHero.qml"
      onLoaded: root.bindSlot(item)
    }

    Loader {
      id: setupSlot
      width: parent.width
      visible: root.showSetup
      active: root.showSetup
      source: "SetupCard.qml"
      onLoaded: root.bindSlot(item)
    }

    Row {
      id: tabs
      visible: root.showTabs
      spacing: Style.space(6)

      Repeater {
        model: ["tresors", "activity"]

        CursorSurface {
          id: tab
          required property string modelData
          readonly property bool selected: root.currentTab === modelData
          hasCursor: !!root.cursor && root.cursor.section === "tabs" && root.cursor.part === modelData
          current: selected
          foreground: root.foreground
          implicitWidth: tabLabel.implicitWidth + Style.space(20)
          implicitHeight: tabLabel.implicitHeight + Style.space(10)

          PlainText {
            id: tabLabel
            anchors.centerIn: parent
            text: tab.modelData === "activity" ? root.strings.t("tabs.activity") : root.strings.t("tabs.tresors")
            color: tab.selected ? root.foreground : root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.bodySmall
          }

          MouseArea {
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onPositionChanged: function(mouse) { root.hoverAt(tab, mouse, "tabs", "tabs", tab.modelData) }
            onClicked: root.selectTab(tab.modelData)
          }
        }
      }
    }

    PanelSeparator {
      visible: root.showTabs
      foreground: root.foreground
    }
  }

  Item {
    id: bodyArea
    visible: root.showTabs
    anchors.top: fixedTop.bottom
    anchors.topMargin: root.sectionSpacing
    anchors.bottom: footerSlot.visible ? footerSlot.top : parent.bottom
    anchors.bottomMargin: root.hintLaneHeight
    width: parent.width

    // The wheel, a flick or the cursor scrolls it. A soft fade at an edge
    // with more content past it shows that the list scrolls (handoff T59:
    // with no hint the user didn't notice the rest of a long list). Not a
    // ScrollBar: one would take clicks at the right edge, where the row
    // switches are, and Omarchy's AsNeeded bar shows only while moving.
    Flickable {
      id: flick
      anchors.fill: parent
      contentWidth: width
      contentHeight: bodySlot.implicitHeight
      clip: true
      boundsBehavior: Flickable.StopAtBounds
      flickableDirection: Flickable.VerticalFlick
      interactive: contentHeight > height
      onContentHeightChanged: if (root._scrollPending) Qt.callLater(root._applyScroll)
      onHeightChanged: if (root._scrollPending) Qt.callLater(root._applyScroll)
      // Scrolling by hand (wheel, flick) ends the request to follow the
      // cursor, and data changes stop pulling the list back to it.
      onMovementStarted: {
        root._scrollPending = false
        root._cursorByKeys = false
      }

      Loader {
        id: bodySlot
        width: flick.width
        active: root.showTabs
        source: root.currentTab === "activity" ? "ActivityList.qml" : "TresorList.qml"
        onLoaded: root.bindSlot(item)
      }
    }

    // Edge fades: plain Rectangles with no MouseArea, drawn over the list,
    // so clicks and the wheel reach the rows below. They follow contentY,
    // so they track cursor scrolling as well as the wheel; fading in and
    // out takes no time with reduced motion (Style.duration).
    Rectangle {
      id: fadeTop
      objectName: "scrollFadeTop"
      anchors.top: parent.top
      width: parent.width
      height: root.scrollFadeHeight
      opacity: root.moreAbove ? 1 : 0
      visible: opacity > 0
      gradient: Gradient {
        GradientStop { position: 0.0; color: root.fadeColor }
        GradientStop { position: 0.35; color: Qt.rgba(root.fadeColor.r, root.fadeColor.g, root.fadeColor.b, 0.7) }
        GradientStop { position: 1.0; color: Qt.rgba(root.fadeColor.r, root.fadeColor.g, root.fadeColor.b, 0) }
      }
      Behavior on opacity { NumberAnimation { duration: root.scrollFadeMs; easing.type: Easing.OutCubic } }
    }

    Rectangle {
      id: fadeBottom
      objectName: "scrollFadeBottom"
      anchors.bottom: parent.bottom
      width: parent.width
      height: root.scrollFadeHeight
      opacity: root.moreBelow ? 1 : 0
      visible: opacity > 0
      gradient: Gradient {
        GradientStop { position: 0.0; color: Qt.rgba(root.fadeColor.r, root.fadeColor.g, root.fadeColor.b, 0) }
        GradientStop { position: 0.65; color: Qt.rgba(root.fadeColor.r, root.fadeColor.g, root.fadeColor.b, 0.7) }
        GradientStop { position: 1.0; color: root.fadeColor }
      }
      Behavior on opacity { NumberAnimation { duration: root.scrollFadeMs; easing.type: Easing.OutCubic } }
    }
  }

  // ---------------------------------------------------------------------
  // Key hints (T62). Omarchy's panels name actions in tooltips and, in the
  // notifications panel, put a key next to a button in keyboard mode; this
  // line does the same for the focused item, once a key was pressed in the
  // panel: "Space sync · Enter open · C change folder · R refresh". It sits
  // in a lane reserved under the list, never wraps, and drops the least
  // important hints when narrow.

  FontMetrics { id: hintFont; font.family: root.fontFamily; font.pixelSize: Style.font.caption }
  FontMetrics { id: hintKeyFont; font.family: root.fontFamily; font.pixelSize: Style.font.caption; font.bold: true }

  // [{key, pattern, rank}] for the focused item, in drawn order; rank 1 is
  // the most important. pattern is the whole hint with %1 where the key
  // goes ("%1 sync"), so a translation can put the key anywhere.
  readonly property var keyHints: {
    if (!keyboardMode || dialogOpen || !strings || !bodyArea.visible) return []
    var t = strings.t
    var pos = cursor
    var out = []
    if (pos && pos.section === "rows") {
      var list = bodySlot.item
      var row = list && typeof list.rowById === "function" ? list.rowById(pos.id) : null
      var running = !!service && service.running === true
      if (row) {
        if (Model.rowSwitch(row, running).enabled)
          out.push({ key: t("action.key.space"), pattern: t(row.synced === true ? "action.hint.stopSync" : "action.hint.sync"), rank: 1 })
        if (pos.part === "main" && Model.rowOpenable(row) && Model.rowPending(row) === "")
          out.push({ key: t("action.key.enter"), pattern: t("action.hint.open"), rank: 3 })
        var icon = Model.rowIcon(row, running)
        if (icon.enabled) out.push(icon.action === "change"
          ? { key: t("action.key.c"), pattern: t("action.hint.change"), rank: 2 }
          : { key: t("action.key.f"), pattern: t("action.hint.forget"), rank: 2 })
      }
    } else if (pos) {
      out.push({ key: t("action.key.enter"), pattern: t("action.hint.select"), rank: 3 })
    }
    out.push({ key: t("action.key.r"), pattern: t("action.hint.refresh"), rank: 4 })
    return out
  }

  // A hint's text around its key: {before, key, after}.
  function _hintParts(hint) {
    var pattern = String(hint.pattern || "")
    var at = pattern.indexOf("%1")
    if (at < 0) return { before: pattern, key: "", after: "" }
    return { before: pattern.slice(0, at), key: hint.key, after: pattern.slice(at + 2) }
  }

  function _hintWidth(list) {
    var w = 0
    var sep = hintFont.advanceWidth(strings ? strings.t("action.hint.separator") : "")
    for (var i = 0; i < list.length; i++) {
      var p = _hintParts(list[i])
      w += hintFont.advanceWidth(p.before) + hintKeyFont.advanceWidth(p.key) + hintFont.advanceWidth(p.after)
      if (i > 0) w += sep
    }
    return w
  }

  // keyHints with the least important dropped until the line fits.
  readonly property var shownKeyHints: {
    var list = keyHints.slice()
    var room = width - Style.space(4)
    while (list.length > 1 && _hintWidth(list) > room) {
      var worst = 0
      for (var i = 1; i < list.length; i++) if (list[i].rank > list[worst].rank) worst = i
      list.splice(worst, 1)
    }
    return list
  }

  Item {
    id: hintLine
    objectName: "keyHintLine"
    visible: opacity > 0
    opacity: root.shownKeyHints.length > 0 ? 1 : 0
    anchors.top: bodyArea.bottom
    anchors.left: parent.left
    anchors.right: parent.right
    height: root.hintLaneHeight
    Behavior on opacity { NumberAnimation { duration: Style.duration(120); easing.type: Easing.OutCubic } }

    // The text, for tests.
    readonly property string text: {
      var parts = []
      for (var i = 0; i < root.shownKeyHints.length; i++) {
        var p = root._hintParts(root.shownKeyHints[i])
        parts.push(p.before + p.key + p.after)
      }
      return parts.join(root.strings ? root.strings.t("action.hint.separator") : " · ")
    }

    Row {
      id: hintRow
      anchors.left: parent.left
      anchors.bottom: parent.bottom
      anchors.bottomMargin: root.hintGapBelow
      width: Math.min(implicitWidth, parent.width)
      clip: true

      Repeater {
        model: root.shownKeyHints

        // The separator follows the layout (it sits towards the previous
        // hint, also mirrored); each hint reads in its own language's
        // direction, so a mirrored layout with English text keeps "Space
        // sync" as it is.
        Row {
          id: hint
          required property var modelData
          required property int index
          readonly property var parts: root._hintParts(modelData)

          PlainText {
            visible: hint.index > 0
            text: root.strings ? root.strings.t("action.hint.separator") : ""
            color: root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            elide: Text.ElideNone
          }

          Row {
            LayoutMirroring.enabled: Commons.I18n.rightToLeft
            LayoutMirroring.childrenInherit: true

            PlainText {
              visible: text !== ""
              text: hint.parts.before
              color: root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              elide: Text.ElideNone
            }
            PlainText {
              text: hint.parts.key
              color: root.foreground
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              font.bold: true
              elide: Text.ElideNone
            }
            PlainText {
              visible: text !== ""
              text: hint.parts.after
              color: root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              elide: Text.ElideNone
            }
          }
        }
      }
    }
  }

  Loader {
    id: footerSlot
    visible: root.showFooter
    active: root.showFooter
    anchors.bottom: parent.bottom
    width: parent.width
    source: "AccountSection.qml"
    onLoaded: root.bindSlot(item)
  }

  // ---------------------------------------------------------------------
  // Confirmation dialog (pattern: Omarchy's agents panel, deleteConfirm).
  // While it's open it has the focus and takes every key; the handle*()
  // functions route to it too.

  readonly property var confirmation: service ? Model.confirmationText(service.pendingConfirmation, strings.t, strings.tn,
    Commons.I18n.formatNumber, Quickshell.env("HOME")) : null
  // Unlinking the device can't be undone from here, so its dialog starts on
  // Cancel and a stray Return backs out. Everything else starts on Confirm:
  // the user just asked for it, and Return goes ahead, as in Omarchy's other
  // confirmations.
  readonly property bool confirmationDestructive: !!confirmation && confirmation.destructive === true
  readonly property int confirmationDefaultIndex: confirmationDestructive ? 0 : 1
  // ConfirmDialog draws one PlainText message, so the title goes on its own
  // paragraph above it. Joined rather than filled into a "%1\n\n%2" string:
  // a path or tresor name containing "%2" would be replaced by .arg().
  readonly property string confirmationMessage: confirmation
    ? (confirmation.title !== "" ? confirmation.title + "\n\n" : "") + confirmation.message : ""

  // The item inside the content that had the keyboard focus when the dialog
  // opened, to give it back. Usually there is none: the key target (Panel's
  // catcher) holds the focus and the cursor marks the item, which stays put
  // while the dialog is open.
  property Item _focusBeforeDialog: null

  // Return, Enter and Space are ignored for a moment after the dialog
  // closes, and (raw events, handleKey) auto-repeats until a fresh press.
  // PanelKeyCatcher reports neither repeats nor releases, so through it only
  // the time applies.
  readonly property int activationGuardMs: 300
  property bool _repeatBlocked: false

  Timer {
    id: activationGuard
    interval: root.activationGuardMs
  }

  function _restoreFocusAfterDialog() {
    activationGuard.restart()
    _repeatBlocked = true
    var before = _focusBeforeDialog
    _focusBeforeDialog = null
    // A row rebuilt or a footer hidden while the dialog was open is gone or
    // invisible: the key target takes the focus instead.
    if (before && before.visible) before.forceActiveFocus()
    else focusKeys()
    // The cursor stayed on the item that asked (hover and moves are blocked
    // while the dialog is open). A pointer resting on the scrim is now over
    // some row; it must not take the cursor away without moving.
    pointerGate.reset()
    if (cursorActive && _cursorByKeys) scrollCursorIntoView()
  }

  // Whether item is part of the content, outside the dialogs.
  function _inContent(item) {
    for (var p = item; p; p = p.parent) {
      if (p === confirmDialog || p === askWhereDialog) return false
      if (p === root) return true
    }
    return false
  }

  // The height of ConfirmDialog's card, which grows with the wrapped message.
  // ConfirmDialog doesn't expose it: the card is the scrim's child that isn't
  // its MouseArea. 0 if that ever changes (the 220 px floor still applies).
  readonly property real dialogCardHeight: {
    if (askWhereDialog.opened) return askWhereDialog.cardHeight
    if (!confirmDialog.opened) return 0
    var scrim = confirmDialog.children.length > 0 ? confirmDialog.children[0] : null
    var kids = scrim ? scrim.children : []
    for (var i = 0; i < kids.length; i++) {
      var kid = kids[i]
      if (kid && !(kid instanceof MouseArea) && kid.height > 0) return kid.height
    }
    return 0
  }

  // A different confirmation replacing an open one starts on its own
  // default button too.
  Connections {
    target: root.service
    ignoreUnknownSignals: true
    function onPendingConfirmationChanged() {
      if (confirmDialog.opened) confirmDialog.selectedIndex = root.confirmationDefaultIndex
      // One dialog at a time: a confirmation replaces the question.
      if (root.service.pendingConfirmation) root.askWhereTresorId = ""
    }
  }

  ConfirmDialog {
    id: confirmDialog
    anchors.fill: parent
    z: 20
    opened: !!root.service && !!root.service.pendingConfirmation
    // Tresor names and paths are untrusted, but ConfirmDialog renders
    // message, confirmText and cancelText as PlainText (tools/lint-text.py),
    // so they go in as they are: Safe.plain() would show "&lt;".
    message: root.confirmationMessage
    confirmText: root.confirmation ? root.confirmation.confirmLabel : ""
    cancelText: root.strings.t("action.cancel")
    foreground: root.foreground
    fontFamily: root.fontFamily
    onOpenedChanged: {
      var current = opened ? root.Window.activeFocusItem : null
      if (opened) {
        root._focusBeforeDialog = current && current !== root && root._inContent(current) ? current : null
        selectedIndex = root.confirmationDefaultIndex
        forceActiveFocus()
        root._dialogOpened()
      } else {
        root._restoreFocusAfterDialog()
      }
    }
    Keys.onPressed: function(event) {
      root._dialogKey(confirmDialog, event)
      event.accepted = true
    }
    onCanceled: if (root.service) root.service.cancelPending()
    onConfirmed: if (root.service) root.service.confirmPending()
  }

  SyncChoiceDialog {
    id: askWhereDialog
    objectName: "askWhereDialog"
    anchors.fill: parent
    z: 20
    opened: root.askWhereRow !== null
    // Names and paths are untrusted: the dialog draws them as PlainText.
    // The name on one line (a line break in it becomes a space).
    title: root.askWhereRow ? root.strings.t("tresor.where.title").arg(Model.confirmName(Model.oneLine(root.askWhereRow.name))) : ""
    detail: !root.askWhereRow ? ""
      : root.askWhereHasDefault ? root.strings.t("tresor.where.detail").arg(Model.breakable(String(root.askWhereRow.defaultPath)))
      : root.strings.t("tresor.where.noDefault")
    hasDefault: root.askWhereHasDefault
    guardMs: root.activationGuardMs
    cancelText: root.strings.t("action.cancel")
    chooseText: root.strings.t("tresor.where.choose")
    defaultText: root.strings.t("tresor.where.useDefault")
    foreground: root.foreground
    fontFamily: root.fontFamily
    onOpenedChanged: {
      var current = opened ? root.Window.activeFocusItem : null
      if (opened) {
        root._focusBeforeDialog = current && current !== root && root._inContent(current) ? current : null
        forceActiveFocus()
        root._dialogOpened()
      } else {
        root._restoreFocusAfterDialog()
      }
    }
    Keys.onPressed: function(event) {
      root._dialogKey(askWhereDialog, event)
      event.accepted = true
    }
    onCanceled: root._answerAskWhere("")
    onChooseFolder: root._answerAskWhere("choose")
    onUseDefault: root._answerAskWhere("default")
  }

  // Sees every press in the panel and lets it through (accepted = false),
  // so the controls below still get their clicks; hover and the wheel pass
  // untouched (no hover, no wheel handler).
  MouseArea {
    objectName: "pointerPressWatch"
    anchors.fill: parent
    z: 100
    acceptedButtons: Qt.AllButtons
    onPressed: function(mouse) {
      root.pointerPressed()
      mouse.accepted = false
    }
  }
}
