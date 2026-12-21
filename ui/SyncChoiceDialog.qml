pragma ComponentBehavior: Bound
import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// "Where should <name> sync?" (T62): asked when turning on a tresor that
// isn't on this device. Looks like Omarchy's ConfirmDialog (a card over a
// scrim inside the panel), with its choices always stacked, one full-width
// button per line:
//
//   [      Use default      ]   selected when it opens
//   [   Choose a folder…    ]
//   [        Cancel         ]
//
// Without a default folder (hasDefault false, e.g. the sync root can't be
// used) "Use default" isn't offered and "Choose a folder…" is selected.
//
// Up/Down (and j/k, Left/Right, h/l, Tab/Backtab) move between the buttons
// and stop at the ends; Enter chooses; Esc and a click on the scrim cancel.
// Space never chooses: a Space meant for a row switch must not answer the
// dialog. The pointer selects a button only when it really moves over it
// (PointerMoveGate), so a pointer resting where the card appears keeps
// "Use default" selected; and for guardMs after opening no click counts, so
// the second click of a double click on a switch doesn't cancel or choose.
// ui/PanelContent.qml owns it, decides what each choice does, and holds back
// a held Enter.
Item {
  id: root

  property bool opened: false
  property string title: ""
  // The default folder in full, or the line saying there is none.
  property string detail: ""
  property bool hasDefault: true
  property string cancelText: ""
  property string chooseText: ""
  property string defaultText: ""
  // 0 = Cancel, 1 = Choose a folder…, 2 = Use default.
  property int selectedIndex: defaultIndex
  // Clicks are ignored this long after opening.
  property int guardMs: 300
  property color background: Commons.Color.background
  property color foreground: Commons.Color.foreground
  property color scrim: Util.alpha(Commons.Color.background, 0.7)
  property color selectedBackground: Util.alpha(Commons.Color.foreground, 0.08)
  property color selectedText: Commons.Color.accent
  property string fontFamily: Style.font.family
  property int cornerRadius: Style.cornerRadius

  signal canceled()
  signal chooseFolder()
  signal useDefault()

  // The card, for the host's height (PanelContent.dialogCardHeight).
  readonly property alias cardHeight: card.height
  readonly property var labels: [cancelText, chooseText, defaultText]
  // The button selected when it opens, and the top one.
  readonly property int defaultIndex: hasDefault ? 2 : 1
  // Button indexes top to bottom.
  readonly property var order: hasDefault ? [2, 1, 0] : [1, 0]
  readonly property real buttonHeight: Style.space(34)
  readonly property real buttonGap: Style.space(6)
  readonly property real buttonsHeight: buttonHeight * order.length + buttonGap * (order.length - 1)
  readonly property bool clickGuarded: clickGuard.running

  function choose(index) {
    if (index === 0) canceled()
    else if (index === 1) chooseFolder()
    else if (hasDefault) useDefault()
  }

  // A step down (+1) or up (-1) the stack; it stops at either end.
  function move(dx, dy) {
    var step = dy !== 0 ? dy : dx
    if (step === 0) return
    var at = order.indexOf(selectedIndex)
    if (at < 0) at = 0
    selectedIndex = order[Math.max(0, Math.min(order.length - 1, at + (step > 0 ? 1 : -1)))]
  }

  // The pointer over a button (index) moved to mouse in item's coordinates:
  // selects it only when the pointer really moved (see the header).
  function pointerOver(index, item, mouse) {
    if (pointerGate.moved(item, mouse)) selectedIndex = index
  }

  // A raw key event; true when used. Return/Enter choose; the host filters
  // held keys before this.
  function handleKey(event) {
    if (!opened) return false
    var key = Util.readingKey(event, true)
    var t = event.text || ""
    if (key === Qt.Key_Escape) canceled()
    else if (key === Qt.Key_Down || t === "j" || key === Qt.Key_Right || t === "l" || key === Qt.Key_Tab) move(0, 1)
    else if (key === Qt.Key_Up || t === "k" || key === Qt.Key_Left || t === "h" || key === Qt.Key_Backtab) move(0, -1)
    else if (key === Qt.Key_Return || key === Qt.Key_Enter) choose(selectedIndex)
    else if (key === Qt.Key_Space) return true
    else return false
    return true
  }

  onOpenedChanged: if (opened) {
    selectedIndex = defaultIndex
    pointerGate.reset()
    clickGuard.restart()
  }
  // The default button can settle after `opened` (both follow the tresor
  // being asked about): the selection follows it.
  onDefaultIndexChanged: selectedIndex = defaultIndex

  Timer {
    id: clickGuard
    interval: root.guardMs
  }

  PointerMoveGate {
    id: pointerGate
    referenceItem: root
  }

  visible: opened

  Rectangle {
    anchors.fill: parent
    color: root.scrim

    MouseArea {
      anchors.fill: parent
      onClicked: if (!root.clickGuarded) root.canceled()
    }

    BorderSurface {
      id: card
      objectName: "syncChoiceCard"
      width: Math.min(parent.width - Style.space(32), Style.space(370))
      height: card.contentTopInset + card.contentBottomInset + texts.implicitHeight + Style.space(20) + root.buttonsHeight
      anchors.centerIn: parent
      color: root.background
      borderSpec: Border.flat(root.selectedText, Style.normalBorderWidth)
      padding: Style.space(18)
      radius: root.cornerRadius

      MouseArea { anchors.fill: parent; onClicked: {} }

      Item {
        anchors.fill: parent
        anchors.topMargin: card.contentTopInset
        anchors.rightMargin: card.contentRightInset
        anchors.bottomMargin: card.contentBottomInset
        anchors.leftMargin: card.contentLeftInset

        Column {
          id: texts
          anchors.left: parent.left
          anchors.right: parent.right
          anchors.top: parent.top
          spacing: Style.space(8)

          PlainText {
            objectName: "syncChoiceTitle"
            width: parent.width
            text: root.title
            color: root.foreground
            font.family: root.fontFamily
            font.pixelSize: Style.font.title
            wrapMode: Text.WrapAtWordBoundaryOrAnywhere
            elide: Text.ElideNone
          }

          PlainText {
            objectName: "syncChoiceDetail"
            width: parent.width
            text: root.detail
            color: Qt.darker(root.foreground, 1.55)
            font.family: root.fontFamily
            font.pixelSize: Style.font.bodySmall
            wrapMode: Text.WrapAtWordBoundaryOrAnywhere
            elide: Text.ElideNone
          }
        }

        Column {
          objectName: "syncChoiceButtons"
          anchors.left: parent.left
          anchors.right: parent.right
          anchors.bottom: parent.bottom
          spacing: root.buttonGap

          Repeater {
            model: root.order

            BorderSurface {
              id: button
              required property int modelData
              readonly property int index: modelData
              objectName: "syncChoiceButton" + index
              readonly property bool selected: root.selectedIndex === index
              width: parent.width
              height: root.buttonHeight
              color: selected ? root.selectedBackground : "transparent"
              borderSpec: Border.flat(selected ? root.selectedText : Util.alpha(root.foreground, 0.38), Style.normalBorderWidth)
              radius: 0

              PlainText {
                anchors.centerIn: parent
                width: Math.min(implicitWidth, parent.width - Style.space(8))
                text: root.labels[button.index]
                color: button.selected ? root.selectedText : root.foreground
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
                horizontalAlignment: Text.AlignHCenter
              }

              MouseArea {
                id: buttonMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                // Only real movement selects (see the header).
                onPositionChanged: function(mouse) { root.pointerOver(button.index, buttonMouse, mouse) }
                onClicked: if (!root.clickGuarded) root.choose(button.index)
              }

              Accessible.role: Accessible.Button
              Accessible.name: root.labels[button.index]
            }
          }
        }
      }
    }
  }
}
