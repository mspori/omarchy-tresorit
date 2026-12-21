pragma ComponentBehavior: Bound
import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "../Model.js" as Model

// One file on the Activity tab (ui/ActivityList.qml): a file being
// transferred ("SYNCING NOW", contracts §5 activeFiles) or a recently changed
// one ("RECENT", recentFiles).
//
//   [glyph]  report-q4.pdf                                   [folder]
//            Documents · uploading · 42 %
//            ▓▓▓▓▓▓▓░░░░░░░░░                  (active, when progress known)
//
// Click or Enter opens the file when it can be opened; the trailing button
// shows it in the file manager. Cursor parts: "main", then "show" when the
// row has a local path.
CursorSurface {
  id: root

  property var row: null
  // An activeFiles row (true) or a recentFiles row (false).
  property bool active: false
  // This row's id in the panel's "files" cursor section.
  property string cursorId: ""
  property var service: null
  property var strings: null
  property var host: null
  property var cursor: null
  // Date.now() of the list's last minute tick, for the relative times.
  property real now: Date.now()
  property color dim: Qt.darker(foreground, 1.55)
  property string fontFamily: Style.font.family

  readonly property string fileName: Model.activityFileName(row, active)
  readonly property bool canOpen: Model.activityCanOpen(row, active)
  readonly property bool canShow: Model.activityCanShow(row, active)
  readonly property real progress: active ? Model.activityProgress(row) : -1

  // A recent file seen finishing a transfer reads "synced 2 min ago" (T58),
  // any other its modified time.
  readonly property var when: active || !row ? "" : Model.relativeTime(Model.recentTimestamp(row), now,
    strings ? strings.tn : undefined, strings ? strings.t : undefined, Commons.I18n.formatNumber, true)
  readonly property string whenText: Model.recentWhenText(row, Model.isDateMarker(when)
    ? when.date.toLocaleDateString(Qt.locale(Commons.I18n.formatLocale), Locale.ShortFormat)
    : String(when), strings ? strings.t : undefined)
  readonly property string meta: !row ? "" : active
    ? Model.activeFileMeta(row, strings ? strings.t : undefined, Commons.I18n.formatNumber)
    : Model.recentFileMeta(row, whenText, strings ? strings.t : undefined)

  readonly property bool cursorHere: !!cursor && cursor.section === "files" && String(cursor.id) === cursorId
  hasCursor: cursorHere && cursor.part !== "show"

  function open() {
    if (canOpen && service) service.openFile(row)
  }

  function show() {
    if (canShow && service) service.showFileInFiles(row)
  }

  MouseArea {
    anchors.fill: parent
    hoverEnabled: true
    // A file that can't be opened (not on this device yet) isn't a link.
    cursorShape: root.canOpen ? Qt.PointingHandCursor : Qt.ArrowCursor
    onPositionChanged: function(mouse) { if (root.host) root.host.hoverAt(root, mouse, "files", root.cursorId, "main") }
    onClicked: root.open()
  }

  // Plain anchors and arithmetic rather than Layouts: a Layout reports its
  // implicit size only after its polish, so a row created by a poll would be
  // short until then and ActivityList.cursorTarget() would hand PanelContent
  // a position that is about to move.
  readonly property real gap: Style.space(8)
  readonly property real lineSpacing: Style.space(1)
  readonly property real barGap: Style.space(3)
  readonly property real linesHeight: nameText.implicitHeight
    + (metaText.visible ? lineSpacing + metaText.implicitHeight : 0)
    + (bar.visible ? barGap + bar.height : 0)

  implicitHeight: Math.max(linesHeight, glyph.implicitHeight, showButton.visible ? showButton.implicitHeight : 0)
    + Style.spacing.rowPaddingX

  PlainText {
    id: glyph
    anchors.left: parent.left
    anchors.leftMargin: Style.space(10)
    anchors.verticalCenter: parent.verticalCenter
    text: Model.fileGlyph(root.fileName)
    color: root.foreground
    font.family: root.fontFamily
    font.pixelSize: Style.font.icon
    elide: Text.ElideNone
  }

  Item {
    id: lines
    anchors.left: glyph.right
    anchors.leftMargin: root.gap
    anchors.right: showButton.visible ? showButton.left : parent.right
    anchors.rightMargin: showButton.visible ? root.gap : Style.space(10)
    anchors.verticalCenter: parent.verticalCenter
    height: root.linesHeight

    PlainText {
      id: nameText
      width: parent.width
      text: root.fileName
      color: root.foreground
      font.family: root.fontFamily
      // Long names keep their start and their extension.
      elide: Text.ElideMiddle
    }

    PlainText {
      id: metaText
      y: nameText.implicitHeight + root.lineSpacing
      width: parent.width
      visible: text !== ""
      text: root.meta
      color: root.dim
      font.family: root.fontFamily
      font.pixelSize: Style.font.caption
      // Keeps the status or time at the end in view.
      elide: Text.ElideMiddle
    }

    Item {
      id: bar
      y: root.linesHeight - height
      width: parent.width
      height: Math.max(2, Math.round(Style.space(3)))
      visible: root.progress >= 0

      Rectangle {
        anchors.fill: parent
        radius: height / 2
        color: root.foreground
        opacity: 0.15
      }

      Rectangle {
        width: Math.round(parent.width * Math.max(0, root.progress))
        height: parent.height
        radius: height / 2
        color: root.foreground
        Behavior on width { NumberAnimation { duration: Style.duration(200); easing.type: Easing.OutCubic } }
      }
    }
  }

  PanelActionButton {
    id: showButton
    visible: root.canShow
    anchors.right: parent.right
    anchors.rightMargin: Style.space(6)
    anchors.verticalCenter: parent.verticalCenter
    // md-folder_open
    iconText: String.fromCodePoint(0xF0770)
    tooltipText: root.strings ? root.strings.t("activity.showInFiles") : ""
    foreground: root.foreground
    fontFamily: root.fontFamily
    hasCursor: root.cursorHere && root.cursor.part === "show"
    onHovered: function(isHovered) { if (isHovered && root.host) root.host.pointAt("files", root.cursorId, "show") }
    onClicked: root.show()
  }
}
