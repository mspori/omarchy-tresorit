import QtQuick
import qs.Commons
import qs.Commons as Commons
import "Pixel.js" as Pixel
import "icons.js" as Icons

// The pixel Tresorit logo with a small overlay for the sync status, in the
// bottom-right corner (contracts §11):
//
//   TresoritIcon {
//     status: "syncing"          // idle, syncing, paused, signedOut, attention, missing
//     statusLabel: strings.t(…)  // the caller's translated text, for screen readers
//   }
//
// size "small" (the default, for the bar) or "large" (for the hero) picks the
// family of bitmaps; the height within it follows iconSize and the ratio, so
// the logo fills its box with whole device pixels whatever the shell's font
// size (see LOGOS in icons.js). An unknown status shows as idle (no overlay).
// Colour: foreground for idle and syncing; Qt.darker(foreground, 1.55) for
// paused, signedOut and missing; urgent for attention. Logo and overlay share
// it. The overlay clears the logo under it with a gap, so they never touch.
//
// Syncing alternates two arrow frames every frameInterval ms (500, through
// Style.duration). The timer runs only while syncing and visible; with
// animations off (Style.duration(…) === 0) the first frame shows and nothing
// moves.
//
// This is a PixelIcon, so iconSize, paintedWidth/Height, sourceBounds and the
// rest are its own; a BarIconButton can host it as its iconComponent.
PixelIcon {
  id: root

  property string status: "idle"
  property string size: "small"
  property color foreground: Commons.Color.foreground
  property color urgent: Commons.Color.urgent
  // Spoken name, e.g. "Tresorit: syncing 3 files"; translated by the caller.
  property string statusLabel: ""
  // ms per syncing frame; 0 means static. Bound to Style.duration so it
  // follows `omarchy toggle animations`.
  property int frameInterval: Style.duration(500)

  readonly property string shownStatus: Icons.normaliseStatus(status)
  readonly property string colourRole: Icons.colourRole(status)
  readonly property color dim: Qt.darker(foreground, 1.55)
  // 0 or 1: the syncing frame on screen.
  property int frame: 0
  readonly property bool animating: frameTimer.running

  bitmap: Icons.logoFor(size, Pixel.deviceHeight(iconSize, devicePixelRatio))
  overlay: Icons.overlayFor(shownStatus, size, frame)
  color: colourRole === "urgent" ? urgent : (colourRole === "dim" ? dim : foreground)

  Accessible.role: Accessible.Graphic
  Accessible.name: statusLabel

  Timer {
    id: frameTimer
    interval: Math.max(1, root.frameInterval)
    repeat: true
    running: root.shownStatus === "syncing" && root.visible && root.frameInterval > 0
    onTriggered: root.frame = 1 - root.frame
    // Stopping (other status, hidden, animations off) goes back to the first frame.
    onRunningChanged: if (!running) root.frame = 0
  }
}
