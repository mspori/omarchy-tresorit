pragma ComponentBehavior: Bound
import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// PLACEHOLDER from T37: the Activity tab body of ui/PanelContent.qml
// (section "files"). T44 replaces the body; keep the slot interface below,
// which PanelContent.bindSlot() sets and reads (see its header comment).
Item {
  id: root

  // Slot interface (PanelContent)
  property var service: null
  property var strings: null
  property var host: null
  property var cursor: null
  property string phase: ""
  property color foreground: Commons.Color.foreground
  property color urgent: Commons.Color.urgent
  property color dim: Qt.darker(foreground, 1.55)
  property string fontFamily: Style.font.family

  // Syncing now, then recent: one "files" section for both (ui/Cursor.js).
  readonly property var files: (service && service.activeFiles ? service.activeFiles : [])
    .concat(service && service.recentFiles ? service.recentFiles : [])
  readonly property var cursorItems: files.map(function(file, i) {
    return { id: fileId(file, i), kind: "file", parts: ["main"] }
  })

  function fileId(file, index) {
    return file && file.key ? String(file.key) : "#" + index
  }

  function activate(target, how) {
    var file = files[target.index]
    if (file && root.service) root.service.openFile(file)
  }

  // Must return a laid-out item (see TresorList.cursorTarget).
  function cursorTarget(id) {
    column.forceLayout()
    for (var i = 0; i < repeater.count; i++) {
      var item = repeater.itemAt(i)
      if (item && item.fileKey === String(id)) return item
    }
    return null
  }

  implicitHeight: column.implicitHeight

  Column {
    id: column
    width: parent.width
    spacing: Style.space(6)

    Repeater {
      id: repeater
      model: root.files

      CursorSurface {
        id: fileItem
        required property var modelData
        required property int index
        readonly property string fileKey: root.fileId(modelData, index)
        width: column.width
        implicitHeight: label.implicitHeight + Style.spacing.rowPaddingX
        hasCursor: !!root.cursor && root.cursor.section === "files" && String(root.cursor.id) === fileKey
        foreground: root.foreground

        PlainText {
          id: label
          anchors.left: parent.left
          anchors.right: parent.right
          anchors.verticalCenter: parent.verticalCenter
          anchors.leftMargin: Style.space(10)
          anchors.rightMargin: Style.space(10)
          text: fileItem.modelData ? (fileItem.modelData.fileName || fileItem.modelData.name || "") : ""
          color: root.foreground
          font.family: root.fontFamily
        }

        MouseArea {
          anchors.fill: parent
          hoverEnabled: true
          cursorShape: Qt.PointingHandCursor
          onPositionChanged: function(mouse) { if (root.host) root.host.hoverAt(fileItem, mouse, "files", fileItem.fileKey, "main") }
          onClicked: if (root.service) root.service.openFile(fileItem.modelData)
        }
      }
    }
  }
}
