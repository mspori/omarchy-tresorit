pragma ComponentBehavior: Bound
import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "../Model.js" as Model

// The setup slot of ui/PanelContent.qml (section "setup"): shown while
// Tresorit isn't installed, can't be reached, is paused or is signed out. It
// says what's wrong in plain words and offers the one button that fixes it
// (two for signing in: email or SSO).
//
//   notInstalled  Get Tresorit for Linux   opens the download page
//   stopped       (none)                   the hero's switch resumes, so the
//                                          card only says so; the cursor
//                                          lands on that switch
//   signedOut     Sign in with email/SSO   service.signIn("email"|"sso"),
//                                          which starts the daemon if needed
//   unavailable   Try again                service.refresh()
//                 + Start Tresorit first   service.startDaemon(), when no
//                   tresorit-daemon process runs (service.daemonProcess
//                   === false): never a dead end
//
// The buttons are the parts of one cursor item ("setup"), in reading order,
// so Left/Right moves between them and Enter (or Space) presses the focused
// one. The slot interface is PanelContent's (see its header comment).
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

  readonly property string downloadUrl: "https://tresorit.com/download/linux"
  // Opens the download page. A property so tests can watch it instead of
  // launching a browser.
  property var openExternally: function(url) { return Qt.openUrlExternally(url) }

  // Each button is {part, label}; part is the cursor part and what press()
  // does. A phase PanelContent doesn't send here reads like unavailable, as
  // it does in the hero.
  readonly property var buttons: {
    var s = root.strings
    if (!s) return []
    if (phase === "notInstalled") return [{ part: "install", label: s.t("setup.install") }]
    if (phase === "stopped") return []
    if (phase === "signedOut") return [
      { part: "email", label: s.t("setup.signInEmail") },
      { part: "sso", label: s.t("setup.signInSso") }
    ]
    if (notRunning) return [
      { part: "start", label: s.t("setup.start") },
      { part: "retry", label: s.t("setup.retry") }
    ]
    return [{ part: "retry", label: s.t("setup.retry") }]
  }

  // Can't reach Tresorit and no daemon process runs: starting it is the way
  // out. Unknown (null) or a running process (starting, hung) only retries.
  readonly property bool notRunning: phase !== "notInstalled" && phase !== "stopped"
    && phase !== "signedOut" && !!service && service.daemonProcess === false

  readonly property string title: !strings ? ""
    : phase === "notInstalled" ? strings.t("setup.notInstalledTitle")
    : phase === "stopped" ? strings.t("setup.stoppedTitle")
    : phase === "signedOut" ? strings.t("setup.signedOutTitle")
    : strings.t("setup.unavailableTitle")

  // Under the title: why, or what the button will do. Unreachable shows the
  // error itself, translated (its message only, never its detail).
  readonly property string body: {
    if (!strings) return ""
    if (phase === "notInstalled") return strings.t("setup.notInstalledBody")
    // Resuming already (the hero's switch is on): "turn on the switch" would
    // ask for what is happening.
    if (phase === "stopped") return service && service.pendingAction === "starting"
      ? strings.t("setup.startingBody") : strings.t("setup.stoppedBody")
    if (phase === "signedOut") return strings.t("setup.signedOutBody")
    // Nothing runs: the error ("didn't answer…") would contradict the way out.
    if (notRunning) return strings.t("setup.notRunningBody")
    var error = service ? service.lastError : null
    if (error) return Model.errorText(error, Model.lookups(strings.t, strings.tn, Commons.I18n.formatNumber))
    return strings.t("setup.unavailableBody")
  }

  // The small print under the buttons.
  readonly property string hint: !strings ? ""
    : phase === "notInstalled" ? strings.t("setup.notInstalledHint")
    : phase === "signedOut" ? strings.t("setup.signInHint")
    : ""

  // Starting, signing in or another action is under way: a second press
  // would only queue the same thing again. Trying again and the download
  // page stay available.
  readonly property bool waiting: !!service && (!!service.busy || String(service.pendingAction || "") !== "")
    && (phase === "signedOut" || notRunning)

  function canPress(part) {
    return part === "install" || part === "retry" || !root.waiting
  }

  readonly property var cursorItems: buttons.length > 0
    ? [{ id: "setup", parts: buttons.map(function(b) { return b.part }) }]
    : []

  function press(part) {
    if (part === "install") {
      root.openExternally(root.downloadUrl)
      return
    }
    if (!root.service || !root.canPress(part)) return
    if (part === "start") root.service.startDaemon()
    else if (part === "email") root.service.signIn("email")
    else if (part === "sso") root.service.signIn("sso")
    else if (part === "retry") root.service.refresh()
  }

  // Enter or Space on a button (PanelContent).
  function activate(target, how) {
    if (target && target.section === "setup") press(target.part)
  }

  implicitHeight: column.implicitHeight

  Column {
    id: column
    width: parent.width
    spacing: Style.space(10)

    Column {
      width: parent.width
      spacing: Style.space(2)

      PlainText {
        width: parent.width
        text: root.title
        color: root.foreground
        font.family: root.fontFamily
        font.pixelSize: Style.font.body
        font.bold: true
        wrapMode: Text.Wrap
        // Wraps to as many lines as it needs, never cut off with "…".
        elide: Text.ElideNone
      }

      PlainText {
        width: parent.width
        visible: text !== ""
        objectName: "setupBody"
        text: root.body
        color: root.dim
        font.family: root.fontFamily
        font.pixelSize: Style.font.bodySmall
        // Wraps to as many lines as it needs (the paused card's body was cut
        // off with "…" at narrow widths), never elided.
        wrapMode: Text.Wrap
        elide: Text.ElideNone
      }
    }

    // Wraps when a translation makes the two sign-in buttons too wide.
    Flow {
      width: parent.width
      visible: root.buttons.length > 0
      spacing: Style.space(8)

      Repeater {
        model: root.buttons

        Button {
          id: button
          required property var modelData
          text: modelData.label
          bordered: true
          foreground: root.foreground
          fontFamily: root.fontFamily
          hasCursor: !!root.cursor && root.cursor.section === "setup" && root.cursor.part === modelData.part
          enabled: root.canPress(modelData.part)
          opacity: enabled ? 1 : 0.5
          onHovered: function(on) { if (on && root.host) root.host.pointAt("setup", "setup", button.modelData.part) }
          onClicked: root.press(button.modelData.part)
        }
      }
    }

    PlainText {
      width: parent.width
      visible: text !== ""
      text: root.hint
      color: root.dim
      font.family: root.fontFamily
      font.pixelSize: Style.font.caption
      wrapMode: Text.Wrap
    }
  }
}
