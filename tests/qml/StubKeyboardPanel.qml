import QtQuick

// The part of qs.Ui's KeyboardPanel that Panel.qml uses, as a plain Item:
// the real one is a layer-shell PanelWindow, which the offscreen test runner
// can't create. Same lazy content: built on the first open (or
// ensureContent()) and kept after closing. tst_panel_entry.qml loads
// Panel.qml with KeyboardPanel replaced by this.
Item {
  id: root

  property Item anchorItem: null
  property var owner: null
  property QtObject bar: null
  property bool open: false
  property Item focusTarget: null
  property int contentWidth: 400
  property int contentHeight: 600
  property Component content: null
  property bool contentRequested: false
  readonly property Item loadedContent: loader.item
  readonly property real loadedContentHeight: loader.item ? loader.item.implicitHeight : 0

  width: contentWidth
  height: contentHeight

  function ensureContent() {
    if (content) contentRequested = true
    return loader.item
  }

  function fittedContentWidth(width, cap) {
    var w = Math.max(1, Number(width) || 1)
    return Math.round(cap !== undefined && Number(cap) > 0 ? Math.min(w, Number(cap)) : w)
  }

  function fittedContentHeight(implicitHeight, cap) {
    var h = Math.max(1, Number(implicitHeight) || 1)
    return Math.round(cap !== undefined && Number(cap) > 0 ? Math.min(h, Number(cap)) : h)
  }

  onOpenChanged: if (open) {
    if (content) contentRequested = true
    if (focusTarget) Qt.callLater(function() { if (root.open && root.focusTarget) root.focusTarget.forceActiveFocus() })
  }

  Loader {
    id: loader
    anchors.fill: parent
    focus: true
    active: !!root.content && (root.open || root.contentRequested)
    sourceComponent: root.content
  }
}
