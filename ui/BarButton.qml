pragma ComponentBehavior: Bound

import QtQuick
import qs.Commons as Commons
import qs.Ui
import "../Model.js" as Model

// The Tresorit icon in the bar (contracts §11): the pixel logo with the
// status overlay, in the bar's colours, and a one-line tooltip.
//
//   BarButton {
//     bar: root.bar
//     service: tresorit
//     onLeftClicked: root.toggle()
//     onRightClicked: tresorit.refresh()
//   }
//
// While the first snapshot loads (service.phase is "") the logo shows
// without an overlay, dimmed like paused, and the tooltip says "Tresorit".
//
// The tooltip goes through WidgetButton.tooltipText to the bar's own
// tooltip, whose Text is Text.PlainText (plugins/bar/Bar.qml), so the text is
// passed raw: Safe.plain() would show its entities. It is also the button's
// accessible name.
BarIconButton {
  id: root

  // A Service (or tools/preview/FakeService.qml); only phase is read.
  property var service: null

  signal leftClicked()
  signal rightClicked()

  readonly property string phase: service && service.phase ? String(service.phase) : ""
  readonly property bool loading: phase === ""
  readonly property string iconStatus: Model.iconStatus(phase)
  readonly property string tooltip: Model.tooltip(service, strings.t, strings.tn, Commons.I18n.formatNumber)

  // The bar's colours. Outside a real bar (no bar, or a PluginBarApi whose
  // colours aren't mirrored yet and still read "transparent") they fall back
  // to the theme, so the icon never draws invisible and nothing assigns
  // undefined to a color.
  readonly property color barForeground: usable(bar ? bar.barForeground : undefined) ? bar.barForeground : Commons.Color.foreground
  readonly property color barUrgent: usable(bar ? bar.urgent : undefined) ? bar.urgent : Commons.Color.urgent

  function usable(value) {
    return value !== undefined && value !== null && value.a !== undefined && value.a > 0
  }

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("..") + "i18n" }

  foreground: barForeground
  activeColor: barUrgent
  tooltipText: tooltip

  Accessible.role: Accessible.Button
  Accessible.name: tooltip

  iconComponent: Component {
    TresoritIcon {
      status: root.iconStatus
      foreground: root.loading ? Qt.darker(root.barForeground, 1.55) : root.barForeground
      urgent: root.barUrgent
      statusLabel: root.tooltip
    }
  }

  onPressed: function(button) {
    if (button === Qt.LeftButton) root.leftClicked()
    else if (button === Qt.RightButton) root.rightClicked()
  }
}
