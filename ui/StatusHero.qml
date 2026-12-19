pragma ComponentBehavior: Bound
import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "../Model.js" as Model

// PLACEHOLDER from T37: the hero slot of ui/PanelContent.qml (section
// "header"). T38 replaces the body; keep the slot interface below, which
// PanelContent.bindSlot() sets and reads (see its header comment).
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

  // The pause/resume switch, once the CLI is there to answer.
  readonly property bool hasSwitch: !!service && phase !== "loading" && phase !== "notInstalled" && phase !== "unavailable"
  readonly property var cursorItems: hasSwitch ? [{ id: "hero", parts: ["switch"] }] : []

  function activate(target, how) {
    if (root.service && target.part === "switch") root.service.toggleDaemon()
  }

  readonly property var meta: strings ? Model.heroMeta({
    phase: phase === "loading" ? "" : phase,
    hasSnapshot: phase !== "loading",
    pendingAction: service ? service.pendingAction : "",
    lastError: service ? service.lastError : null,
    totals: service ? service.totals : null,
    restrictionState: service ? service.restrictionState : ""
  }, strings.t, strings.tn, Commons.I18n.formatNumber) : ({ text: "", urgent: false })

  implicitHeight: hero.implicitHeight

  PanelHero {
    id: hero
    width: parent.width
    title: root.strings ? root.strings.t("hero.title") : ""
    meta: root.meta.text
    foreground: root.meta.urgent ? root.urgent : root.foreground
    fontFamily: root.fontFamily
    trailingControl: Component {
      ToggleSwitch {
        visible: root.hasSwitch
        checked: !!root.service && root.service.running
        busy: !!root.service && root.service.busy
        hasCursor: !!root.cursor && root.cursor.section === "header" && root.cursor.part === "switch"
        foreground: root.foreground
        onHovered: function(on) { if (on && root.host) root.host.pointAt("header", "hero", "switch") }
        onToggled: if (root.service) root.service.toggleDaemon()
      }
    }
  }
}
