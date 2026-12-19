pragma ComponentBehavior: Bound
import QtQuick
import qs.Commons
import qs.Commons as Commons

// PLACEHOLDER from T29 (preview harness). T37 replaces this file with the
// real panel body. It only proves tools/preview-panel.sh end to end: it lists
// the service phase and every tresor name as plain text, so a fixture with
// markup-shaped names shows them literally.
Item {
  id: root

  property var service: null
  // Harness hints (tools/preview/fixtures/*.json "ui"), kept for T37.
  property string initialTab: "tresors"
  property var previewCursor: null
  property string expandedTresorId: ""

  implicitWidth: Style.space(380)
  implicitHeight: column.implicitHeight

  Column {
    id: column
    width: parent.width
    spacing: Style.space(6)

    PlainText {
      width: parent.width
      font.bold: true
      text: root.service ? root.service.phase : ""
    }

    PlainText {
      width: parent.width
      color: Commons.Color.muted
      text: root.initialTab
    }

    Repeater {
      model: root.service && root.service.tresors ? root.service.tresors : []

      PlainText {
        required property var modelData
        width: column.width
        text: (modelData.synced ? "▣ " : "▢ ") + modelData.name
      }
    }
  }
}
