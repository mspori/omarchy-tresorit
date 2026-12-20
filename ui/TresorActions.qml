pragma ComponentBehavior: Bound
import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "../Model.js" as Model

// The action strip under an expanded tresor row (contracts §12):
//
//   ▣ Documents                [⋯] (on)
//     Open folder  Show in Files  Change location…  Use default location
//
// Only the actions that apply to the row show (Model.tresorActions). An
// available tresor offers "Sync to <folder>" first, so syncing it stays one
// step away (Enter, Enter from the keyboard: opening the strip by key puts
// the cursor on its first action). The strip only reports which action was chosen: ui/TresorList.qml
// decides what it does. The buttons wrap onto a second line when the panel
// is narrow; each one elides its own label when it is wider than the strip.
Item {
  id: root

  // A snapshot row (contracts §4) plus `pending` (§10).
  property var row: null
  property var strings: null
  property bool running: false
  property string home: ""
  // The action id that has the panel cursor, or "".
  property string cursorPart: ""
  property color foreground: Commons.Color.foreground
  property color dim: Qt.darker(foreground, 1.55)
  property string fontFamily: Style.font.family
  // Where the row's name starts: the labels line up with it.
  property real indent: Style.space(30)

  // An action button was clicked.
  signal triggered(string action)
  // The pointer entered an action button (for host.pointAt()).
  signal hovered(string action)

  readonly property var actions: Model.tresorActions(row, running)
  readonly property real buttonPadding: Style.space(8)

  function label(action) {
    if (!strings) return ""
    switch (action) {
    case "sync": return strings.t("tresor.action.sync").arg(Model.shortPath(Model.rowTargetFolder(row), home))
    case "syncDefault": return strings.t("tresor.action.syncDefault")
    case "custom": return strings.t("tresor.action.custom")
    case "open": return strings.t("tresor.action.open")
    case "reveal": return strings.t("tresor.action.reveal")
    case "change": return strings.t("tresor.action.change")
    case "default": return strings.t("tresor.action.default")
    case "forget": return strings.t("tresor.action.forget")
    }
    return ""
  }

  // The button for an action id, for tests.
  function buttonFor(action) {
    for (var i = 0; i < repeater.count; i++) {
      var b = repeater.itemAt(i)
      if (b && b.action === action) return b
    }
    return null
  }

  implicitHeight: flow.implicitHeight + Style.space(2)

  Accessible.role: Accessible.Grouping
  Accessible.name: strings && row ? strings.t("tresor.action.listName").arg(String(row.name || "")) : ""

  Flow {
    id: flow
    objectName: "tresorActionsFlow"
    anchors.left: parent.left
    anchors.right: parent.right
    anchors.top: parent.top
    // Under the row's text, past its glyph.
    anchors.leftMargin: Math.max(0, root.indent - buttonPadding)
    anchors.rightMargin: Style.space(4)
    spacing: Style.space(4)

    Repeater {
      id: repeater
      model: root.actions

      Button {
        id: button
        required property string modelData
        readonly property string action: modelData
        objectName: "tresorAction_" + action
        // The whole label, before eliding (tests, accessibility).
        readonly property string fullText: root.label(action)
        width: Math.min(implicitWidth, flow.width)
        // Elided here to fit the strip at full size: Button itself would
        // shrink the font and let the label run into its right padding.
        text: fitted.elidedText

        TextMetrics {
          id: fitted
          font.family: root.fontFamily
          font.pixelSize: Style.font.bodySmall
          text: button.fullText
          elide: Text.ElideRight
          // A pixel of slack for rounding; borders are reserved by Button.
          elideWidth: Math.max(0, flow.width - root.buttonPadding * 2 - Style.space(4) - 1)
        }

        hasCursor: root.cursorPart === action
        foreground: root.foreground
        fontFamily: root.fontFamily
        fontSize: Style.font.bodySmall
        horizontalPadding: root.buttonPadding
        verticalPadding: Style.space(3)
        onHovered: function(on) { if (on) root.hovered(button.action) }
        onClicked: root.triggered(button.action)
        Accessible.role: Accessible.Button
        Accessible.name: fullText
      }
    }

    PlainText {
      objectName: "tresorActionsNone"
      visible: root.actions.length === 0
      text: root.strings ? root.strings.t("tresor.action.none") : ""
      color: root.dim
      font.family: root.fontFamily
      font.pixelSize: Style.font.caption
      leftPadding: root.buttonPadding
      topPadding: Style.space(3)
      bottomPadding: Style.space(3)
    }
  }
}
