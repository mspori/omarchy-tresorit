pragma ComponentBehavior: Bound
import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "../Model.js" as Model

// The top of the panel (contracts §11, §12), in ui/PanelContent.qml's hero
// slot (section "header"):
//
//   [logo]  Tresorit                          (switch)
//           Syncing 12 files · 2 errors
//   ▓▓▓▓▓▓▓▓▓░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░
//
// The layout follows Omarchy's PanelHero (icon slot, title inset, trailing
// control centred on the labels) but is its own: PanelHero draws the meta in
// one dim, uppercase colour, and errors need the urgent one and must read
// calmly, so the meta is in sentence case. Every
// string goes through PlainText, so markup in an error or restriction text
// shows literally.
//
// Meta: service.notice while set, else Model.heroMeta (action in flight →
// loading → lastError → phase). lastError only shows in the phases with the
// lists; under the setup card the hero says just the phase. The meta wraps
// to two lines at most, then elides; the switch keeps its room.
//
// The switch pauses and resumes syncing (service.toggleDaemon()). Its
// position follows the phase, which the service flips optimistically, and an
// action in flight (pendingAction starting/stopping) wins over both.
Column {
  id: root

  // Slot interface (PanelContent.bindSlot)
  property var service: null
  property var strings: null
  property var host: null
  property var cursor: null
  property string phase: ""
  property color foreground: Commons.Color.foreground
  property color urgent: Commons.Color.urgent
  property color dim: Qt.darker(foreground, 1.55)
  property string fontFamily: Style.font.family

  // The pause/resume switch, once the CLI is there to answer. Unavailable is
  // left out: whether the daemon runs is unknown there, and the setup card
  // offers the way back.
  readonly property bool hasSwitch: !!service && service.installed !== false
    && phase !== "loading" && phase !== "notInstalled" && phase !== "unavailable"
  readonly property var cursorItems: hasSwitch ? [{ id: "hero", parts: ["switch"] }] : []

  readonly property string pendingAction: service && typeof service.pendingAction === "string" ? service.pendingAction : ""
  readonly property bool switchBusy: !!service && (service.busy === true || pendingAction === "starting" || pendingAction === "stopping")
  readonly property bool switchOn: pendingAction === "starting" ? true
    : pendingAction === "stopping" ? false
    : phase !== "stopped"

  function toggle() {
    if (root.service && root.hasSwitch && !root.switchBusy) root.service.toggleDaemon()
  }

  function activate(target, how) {
    if (target && target.part === "switch") toggle()
  }

  function tr(key) { return root.strings ? root.strings.t(key) : "" }

  // The phases with the setup card under the hero: that card shows the error
  // and the way out, so the hero keeps to the plain phase line there.
  readonly property bool setupShown: ["notInstalled", "unavailable", "stopped", "signedOut"].indexOf(phase) >= 0

  readonly property var phaseMeta: strings ? Model.heroMeta({
    phase: phase === "loading" ? "" : phase,
    hasSnapshot: phase !== "loading",
    pendingAction: pendingAction,
    lastError: service && !setupShown ? service.lastError : null,
    totals: service ? service.totals : null,
    restrictionState: service ? service.restrictionState : ""
  }, strings.t, strings.tn, Commons.I18n.formatNumber) : ({ text: "", urgent: false })

  // The host's own notice (PanelContent.localNotice, e.g. the folder chooser
  // failed) while set, else service.notice ({messageKey, message}): its key
  // translated, the English message as the fallback. urgent: true draws it in
  // the urgent colour.
  readonly property var shownNotice: host && host.localNotice ? host.localNotice : service ? service.notice : null
  readonly property string noticeText: {
    var n = shownNotice
    if (!n || typeof n !== "object" || !strings) return ""
    var message = typeof n.message === "string" ? n.message : ""
    var key = typeof n.messageKey === "string" ? n.messageKey : ""
    var translated = key !== "" ? strings.t(key, message) : ""
    if (typeof translated === "string" && translated !== "" && translated !== key) return translated
    return message
  }
  readonly property string metaText: noticeText !== "" ? noticeText : phaseMeta.text
  readonly property bool metaUrgent: noticeText !== "" ? shownNotice.urgent === true : phaseMeta.urgent === true

  // Whether the meta already says how many files are left ("Syncing 12
  // files", also inside "Syncing 12 files · 2 errors"). The progress caption
  // only shows when it doesn't: a notice, an action in flight or an error
  // took the meta's place.
  readonly property int filesLeft: {
    var t = service ? service.totals : null
    var n = t ? Number(t.filesLeft) : NaN
    return isFinite(n) && n > 0 ? Math.floor(n) : 0
  }
  readonly property bool metaShowsFilesLeft: strings !== null && filesLeft > 0
    && metaText.indexOf(strings.tn("phase.syncing", filesLeft).arg(Commons.I18n.formatNumber(filesLeft))) >= 0

  readonly property string iconLabel: {
    if (!strings) return ""
    var title = tr("hero.title")
    return metaText !== "" ? title + ": " + metaText : title
  }

  spacing: Style.space(10)

  Item {
    id: hero
    width: parent.width
    implicitHeight: Math.max(iconSlot.height, labels.implicitHeight, switchSlot.implicitHeight)

    Item {
      id: iconSlot
      width: icon.width
      height: icon.height
      anchors.left: parent.left
      anchors.verticalCenter: parent.verticalCenter

      TresoritIcon {
        id: icon
        size: "large"
        iconSize: Style.font.display
        // Hidden while the panel is closed, so the syncing frames stop.
        visible: !root.service || root.service.panelOpen !== false
        status: root.phase === "loading" ? "idle" : Model.iconStatus(root.phase)
        foreground: root.phase === "loading" ? root.dim : root.foreground
        urgent: root.urgent
        statusLabel: root.iconLabel
      }
    }

    Column {
      id: labels
      anchors.left: iconSlot.right
      anchors.leftMargin: Style.heroTitleInset(iconSlot.width)
      anchors.right: parent.right
      anchors.rightMargin: switchSlot.visible ? switchSlot.width + Style.space(12) : 0
      anchors.verticalCenter: parent.verticalCenter
      spacing: Style.space(2)

      PlainText {
        width: parent.width
        text: root.tr("hero.title")
        color: root.foreground
        font.family: root.fontFamily
        font.pixelSize: Style.font.title
        font.bold: true
      }

      PlainText {
        id: meta
        width: parent.width
        visible: text !== ""
        text: root.metaText
        color: root.metaUrgent ? root.urgent : root.dim
        font.family: root.fontFamily
        font.pixelSize: Style.font.bodySmall
        wrapMode: Text.Wrap
        maximumLineCount: 2
      }
    }

    ToggleSwitch {
      id: switchSlot
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      visible: root.hasSwitch
      checked: root.switchOn
      busy: root.switchBusy
      hasCursor: !!root.cursor && root.cursor.section === "header" && root.cursor.part === "switch"
      foreground: root.foreground
      onHovered: function(on) { if (on && root.host) root.host.pointAt("header", "hero", "switch") }
      onToggled: root.toggle()

      readonly property string hint: root.switchOn ? root.tr("hero.pause") : root.tr("hero.resume")
      // Where the user decides: pausing stops the daemon, which takes the
      // open Tresorit app window with it (T50).
      readonly property string tooltip: root.switchOn ? root.tr("hero.pauseHint") : hint

      Accessible.role: Accessible.CheckBox
      Accessible.name: hint
      Accessible.description: tooltip !== hint ? tooltip : ""
      Accessible.checkable: true
      Accessible.checked: root.switchOn
      Accessible.onPressAction: root.toggle()
      Accessible.onToggleAction: root.toggle()

      PanelToolTip {
        visible: switchSlot.containsMouse
        text: switchSlot.tooltip
        fontFamily: root.fontFamily
      }
    }
  }

  SyncProgress {
    id: progress
    width: parent.width
    service: root.service
    strings: root.strings
    phase: root.phase
    showCaption: !root.metaShowsFilesLeft
    foreground: root.foreground
    dim: root.dim
    fontFamily: root.fontFamily
  }
}
