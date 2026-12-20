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
// It owns the keyboard cursor (ui/Cursor.js), the selected tab, the expanded
// tresor row and the confirmation dialog. Panel.qml (T47) puts it inside a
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
// Custom folder picker (T43). "Sync to a custom folder…" and "Change
// location…" emit pickFolderRequested(tresorId). Zenity needs the keyboard,
// so the host answers:
//
//   onPickFolderRequested: function(id) { <close the panel>; content.requestPicker(id) }
//   onPickerFinished:      function(id) { <open the panel>; content.restoreFocus(id) }
//
// requestPicker(id) remembers where the cursor and the open action strip
// were, then runs ui/FolderPicker.qml from the tresor's folder. pickerFinished
// follows every requestPicker() exactly once (picked, cancelled, failed, or
// not started: an unknown tresor), except one refused because a chooser is
// already open; that chooser's own pickerFinished follows. A picked folder goes to service.moveSync(id, path) when the
// tresor syncs at that moment and to service.enableSync(id, path) when it
// doesn't; the helper's merge/move confirmation then opens in the panel. A
// chooser that fails shows a short notice in the hero; a cancel says nothing.
// On that reopen the host calls restoreFocus(id) instead of reset(): it puts
// the cursor back on the button that asked (or the row's ⋯ if that is gone,
// or the row) and gives the keys back.
//
// Slot components all take the same properties, set by bindSlot():
//   service, strings, host (this item), cursor (position or null),
//   phase (displayPhase), foreground, urgent, dim, fontFamily
// TresorList also gets expandedTresorId. A slot reports what it can focus
// through:
//   readonly property var cursorItems   Cursor.js items of its section, top to
//                                       bottom (hero -> "header", setup ->
//                                       "setup", tresors -> "rows", activity
//                                       -> "files", account -> "footer")
//   function activate(target, how)      Enter/Space on one of them; target is
//                                       Cursor.activate()'s result, how =
//                                       {toggle, modifiers}: toggle is true
//                                       for Space (flip the switch, §12)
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
//   host.setExpanded(tresorId)          "" collapses; Esc collapses first
//   host.reveal(item)                   scrolls the list just enough to show
//                                       item (an opening action strip), never
//                                       past its top
//   host.pickFolder(tresorId)           custom folder picker (T43)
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
  property string expandedTresorId: ""

  // The body's scrolling list, for the host (as in the Dropbox panel).
  readonly property alias panelFlick: flick
  // The list has more rows above / below what it shows (the edge fades).
  // A pixel of slack, so rounding at the bottom doesn't leave a fade.
  readonly property bool moreAbove: bodyArea.visible && flick.contentY > 1
  readonly property bool moreBelow: bodyArea.visible
    && flick.contentY + flick.height < flick.contentHeight - 1
  readonly property real scrollFadeHeight: Style.space(28)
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
  // known, also while paused, so the user can still sign out or open the
  // app. AccountSection hides what can't work in the phase.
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
    // An expanded row on the other tab would be collapsed invisibly by Esc.
    if (tab !== currentTab) expandedTresorId = ""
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
  // The parts of a tresor row's own line (ui/TresorList.qml); any other part
  // in the rows section is an action of its strip.
  readonly property var tresorRowParts: ["main", "actions", "switch"]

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
      // A cursor on an action that is gone (the strip closed, by Esc, `.`,
      // ⋯ or a click elsewhere, or the action no longer applies) goes back
      // to the row's ⋯ button.
      cursorPos = _normalizeRowCursor(cursorPos)
      // The focused row may have moved (renamed, started syncing, ...).
      if (cursorActive && _cursorByKeys) scrollCursorIntoView()
    }
  }
  onExpandedTresorIdChanged: {
    var row = expandedTresorId !== "" ? _expandedRow() : null
    _expandedGroupSynced = !!row && Model.rowShowsSynced(row)
    _dropMissingExpanded()
  }

  // Not from onLayoutChanged: the expanded row's action strip is part of the
  // tresor list's cursorItems, so clearing the id while the layout updates
  // would re-enter that binding.
  Connections {
    target: root.showTabs && root.currentTab === "tresors" ? bodySlot.item : null
    ignoreUnknownSignals: true
    function onRowsChanged() { root._dropMissingExpanded() }
  }
  onShowTabsChanged: if (!showTabs) expandedTresorId = ""

  // Collapse when the expanded tresor isn't in the shown list any more, so
  // Esc never collapses a row nobody sees. Checked only once the tresor list
  // is loaded: an id given before that (a createObject() property, the
  // harness hint) waits for the list. Leaving the list (tab switch, tabs
  // hidden) clears it in selectTab() and onShowTabsChanged.
  //
  // Also collapses when the expanded tresor changes group (available <->
  // synced, by its switch, an action elsewhere or a snapshot): its strip
  // was for the other group, and the row moves away from where it opened.
  // The group is the drawn one (Model.rowShowsSynced), so turning the
  // switch on closes it at once.
  property bool _expandedGroupSynced: false

  function _expandedRow() {
    var list = bodySlot.status === Loader.Ready ? bodySlot.item : null
    if (!list || typeof list.rowById !== "function") return undefined
    return list.rowById(expandedTresorId)
  }

  function _dropMissingExpanded() {
    if (expandedTresorId === "") return
    if (!showTabs || currentTab !== "tresors" || bodySlot.status !== Loader.Ready) return
    var row = _expandedRow()
    if (row === undefined) return
    if (row !== null && Model.rowShowsSynced(row) === _expandedGroupSynced) return
    expandedTresorId = ""
  }
  onPreviewCursorChanged: showCursorAt(previewCursor)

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

  // Opens one row's action strip ("" closes it).
  function setExpanded(tresorId) {
    expandedTresorId = tresorId === undefined || tresorId === null ? "" : String(tresorId)
  }

  // Scrolls the body the least that shows all of item, keeping its top in
  // view when it is taller than the list. Only ever down to it: an item
  // above the view is left alone (it was opened from where it is).
  function reveal(item) {
    if (!item || !item.visible || flick.height <= 0) return
    var margin = Style.space(6)
    var top = item.mapToItem(flick.contentItem, 0, 0).y
    var bottom = top + item.height
    var maxY = Math.max(0, flick.contentHeight - flick.height)
    var y = flick.contentY
    if (bottom + margin > y + flick.height) y = Math.min(bottom + margin - flick.height, top - margin)
    y = Math.max(0, Math.min(maxY, y))
    if (y > flick.contentY) flick.contentY = y
  }

  function pickFolder(tresorId) {
    pickFolderRequested(String(tresorId))
  }

  // Where the cursor was when the picker opened: {tresorId, pos, expanded,
  // groupSynced}.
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
      pos: cursorActive && cursorPos ? Object.assign({}, cursorPos) : null,
      expanded: expandedTresorId,
      groupSynced: !!row && Model.rowShowsSynced(row)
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
    // A host that reset() on open cleared the strip; reopen it unless the
    // row changed group meanwhile (enabling moves it to SYNCED).
    if (saved && expandedTresorId === "" && saved.expanded === id) {
      const row = _serviceRow(id)
      if (row && Model.rowShowsSynced(row) === saved.groupSynced) setExpanded(id)
    }
    var want = saved && saved.pos && saved.pos.section === "rows" && String(saved.pos.id) === id
      ? saved.pos
      : cursorPos && cursorPos.section === "rows" && String(cursorPos.id) === id ? cursorPos
      : { section: "rows", id: id, index: 0, part: "main" }
    var pos = _normalizeRowCursor(want)
    if (pos && pos.section === "rows" && String(pos.id) === id) {
      cursorPos = pos
      cursorActive = true
      _cursorByKeys = true
      scrollCursorIntoView()
    }
    if (!dialogOpen) focusKeys()
  }

  // Cursor.normalize, except that a cursor on a strip action that is gone
  // goes to the row's ⋯ button, where the strip opens from. Cursor.js alone
  // would fall back to the row's first part.
  function _normalizeRowCursor(pos) {
    var next = Cursor.normalize(pos, layout)
    if (next && pos.section === "rows" && next.section === "rows" && String(next.id) === String(pos.id)
        && next.part !== pos.part && tresorRowParts.indexOf(String(pos.part)) < 0) {
      next = Cursor.normalize({ section: "rows", id: next.id, index: next.index, part: "actions" }, layout) || next
    }
    return next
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

  // For the panel opening: no cursor, nothing expanded, top of the list.
  function reset() {
    _scrollPending = false
    _scrollItem = null
    cursorActive = false
    cursorPos = null
    expandedTresorId = ""
    flick.contentY = 0
  }

  // ---------------------------------------------------------------------
  // Keys

  readonly property bool dialogOpen: confirmDialog.opened
  // The ConfirmDialog, for tests (selectedIndex, labels).
  readonly property alias dialog: confirmDialog
  property bool _returnPending: false

  function handleMove(dx, dy) {
    if (dialogOpen) {
      if (dx !== 0) confirmDialog.selectedIndex = confirmDialog.selectedIndex === 0 ? 1 : 0
      return
    }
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
    // Just after the dialog closed: a fast second Enter or a held key would
    // act on whatever the cursor sits on now (after signing out, the pause
    // switch).
    if (!dialogOpen && activationGuard.running) return
    if (dialogOpen) {
      // Only Enter answers the dialog, as in ConfirmDialog.handleKey: a
      // Space meant for a row switch must not confirm.
      if (!isReturn) return
      if (confirmDialog.selectedIndex === 0) confirmDialog.canceled()
      else confirmDialog.confirmed()
      return
    }
    if (!cursorActive || !cursorPos) return
    var target = Cursor.activate(cursorPos, layout)
    if (!target) return
    if (target.section === "tabs") {
      selectTab(target.part)
      return
    }
    var slot = slotFor(target.section)
    var wasExpanded = expandedTresorId
    if (slot && slot.item && typeof slot.item.activate === "function")
      slot.item.activate(target, { toggle: !isReturn, modifiers: modifiers || 0 })
    _focusOpenedStrip(wasExpanded)
  }

  // A strip opened from the keyboard (Enter or Space on ⋯ or on an
  // available row, `.`/M) takes the cursor onto its first action, so an
  // available tresor syncs with Enter, Enter. Opening it with the mouse
  // leaves the cursor where it is (setExpanded() alone).
  function _focusOpenedStrip(wasExpanded) {
    var id = expandedTresorId
    if (id === "" || id === wasExpanded || !cursorActive || !cursorPos) return
    if (cursorPos.section !== "rows" || String(cursorPos.id) !== id) return
    var items = layout.sections[3].items
    for (var i = 0; i < items.length; i++) {
      var item = items[i]
      if (item && String(item.id) === id && item.actions && item.actions.length > 0) {
        cursorPos = Cursor.normalize({ section: "rows", id: id, index: i, part: item.actions[0] }, layout)
        _cursorByKeys = true
        scrollCursorIntoView()
        return
      }
    }
  }

  function handleText(text, modifiers) {
    if (dialogOpen) return
    if (text === "r" || text === "R") {
      if (service) service.refresh()
    } else if (text === "." || text === "m" || text === "M") {
      if (cursorActive && cursorPos && cursorPos.section === "rows") {
        var wasExpanded = expandedTresorId
        setExpanded(expandedTresorId === String(cursorPos.id) ? "" : cursorPos.id)
        _focusOpenedStrip(wasExpanded)
      }
    }
  }

  // Esc: cancel the dialog, else collapse an expanded row, else close.
  function handleClose() {
    if (dialogOpen) confirmDialog.canceled()
    else if (expandedTresorId !== "") setExpanded("")
    else closeRequested()
  }

  function handleDelete() {
    if (dialogOpen || !cursorActive || !cursorPos) return
    var target = Cursor.activate(cursorPos, layout)
    var slot = target ? slotFor(target.section) : null
    if (slot && slot.item && typeof slot.item.deleteRequested === "function")
      slot.item.deleteRequested(target)
  }

  // A raw key event, mapped like PanelKeyCatcher maps it. True when used.
  function handleKey(event) {
    if (dialogOpen) return confirmDialog.handleKey(event)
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
    else if (["r", "R", ".", "m", "M"].indexOf(t) >= 0) handleText(t, event.modifiers)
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
    var margin = Style.space(6)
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
  readonly property real fixedHeight: fixedTop.implicitHeight
    + (bodyArea.visible ? sectionSpacing : 0)
    + (footerSlot.visible ? footerSlot.implicitHeight + sectionSpacing : 0)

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
    if ("expandedTresorId" in item) item.expandedTresorId = Qt.binding(function() { return root.expandedTresorId })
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
    anchors.bottomMargin: footerSlot.visible ? root.sectionSpacing : 0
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
        onLoaded: {
          root.bindSlot(item)
          // An id given before the list loaded: its group is known only now.
          var row = root.expandedTresorId !== "" ? root._expandedRow() : null
          if (row) root._expandedGroupSynced = Model.rowShowsSynced(row)
          root._dropMissingExpanded()
        }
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
        GradientStop { position: 1.0; color: root.fadeColor }
      }
      Behavior on opacity { NumberAnimation { duration: root.scrollFadeMs; easing.type: Easing.OutCubic } }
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

  // Whether item is part of the content, outside the dialog.
  function _inContent(item) {
    for (var p = item; p; p = p.parent) {
      if (p === confirmDialog) return false
      if (p === root) return true
    }
    return false
  }

  // The height of ConfirmDialog's card, which grows with the wrapped message.
  // ConfirmDialog doesn't expose it: the card is the scrim's child that isn't
  // its MouseArea. 0 if that ever changes (the 220 px floor still applies).
  readonly property real dialogCardHeight: {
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
      } else {
        root._restoreFocusAfterDialog()
      }
    }
    Keys.onPressed: function(event) {
      handleKey(event)
      event.accepted = true
    }
    onCanceled: if (root.service) root.service.cancelPending()
    onConfirmed: if (root.service) root.service.confirmPending()
  }
}
