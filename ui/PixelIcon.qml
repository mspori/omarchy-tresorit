pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Window
import Quickshell
import qs.Commons
import qs.Commons as Commons
import "Pixel.js" as Pixel

// Draws pixel art crisply in theme colours.
//
//   PixelIcon {
//     iconSize: Style.bar.iconSize
//     bitmap: ["..##..", ".#..#.", "######"]
//     overlay: ["xx", "x#"]
//   }
//
// Characters: "." transparent, "#" color, "o" secondaryColor, "x" knockout
// (in an overlay it clears the base pixel under it). The overlay is anchored
// to the base's bottom-right corner. A ragged bitmap, an unknown character,
// art over 64 x 64, or an iconSize/maxWidth that isn't a positive finite
// number renders nothing and warns once.
//
// One art pixel is the largest whole number of device pixels that fits the
// art's height into iconSize (and its width into maxWidth). The art is
// centred in the item and snapped to the device pixel grid where it stays
// inside the item (see place() in Pixel.js), so edges stay sharp at any scale
// factor. The ratio is the window's: on Wayland at a fractional scale the
// screen's ratio is a whole number, the window's is the real one.
//
// In a bar button, use it as the iconComponent with the default iconSize and
// size: BarIconContent scales its content so the measured box is
// Style.bar.iconSize, and this item's box is exactly that, so the scale is 1
// and nothing resamples the pixels. The art never leaves that box, so the box
// is what BarIconContent measures. That only holds for art no taller (or
// wider) than the device pixels in Style.bar.iconSize, which follows the
// user's font size (12 by default, 11 at `base-size = 11`): larger art
// overflows the box and the bar scales it down, dropping rows. So bar art
// needs a bitmap for every such size; see LOGOS in icons.js. sourceBounds is
// the art's own rectangle inside the item (BarIconContent works out its own
// from the item tree).
//
// Drawn with Rectangles, one per horizontal run of one colour, from a pool
// that only grows: a colour change only updates colours, and switching
// between animation frames reuses the same items. See the T24 report for the
// measurements against a Canvas.
Item {
  id: root

  property var bitmap: []
  property var overlay: []
  property color color: Commons.Color.foreground
  property color secondaryColor: Commons.Color.accent
  // Target height in logical px; the art is never taller than this unless
  // even one device pixel per art pixel is too big.
  property real iconSize: Style.bar.iconSize
  // Widest the art may be, in logical px. Defaults to a square box.
  property real maxWidth: iconSize
  // The window's ratio, falling back to the screen's, then 1. Quickshell
  // windows report the fractional scale; Screen.devicePixelRatio doesn't.
  property real devicePixelRatio: firstRatio(root.QsWindow.window, root.Window.window, Screen.devicePixelRatio)

  // The painted art, in logical px, and where it sits in this item.
  readonly property real paintedWidth: valid ? geometry.paintedWidth : 0
  readonly property real paintedHeight: valid ? geometry.paintedHeight : 0
  readonly property rect sourceBounds: valid && geometry.devicePixel > 0
    ? Qt.rect(geometry.x, geometry.y, geometry.paintedWidth, geometry.paintedHeight)
    : Qt.rect(0, 0, 0, 0)
  // Device pixels per art pixel (0 when there is nothing to draw).
  readonly property int devicePixelSize: valid ? geometry.devicePixel : 0
  readonly property bool valid: problem === ""
  readonly property int runCount: valid ? runs.length : 0

  implicitWidth: sizeProblem === "" ? maxWidth : 0
  implicitHeight: sizeProblem === "" ? iconSize : 0

  readonly property var baseCheck: Pixel.validate(bitmap)
  readonly property var overlayCheck: Pixel.validate(overlay)
  readonly property string sizeProblem: Pixel.checkSize("iconSize", iconSize) || Pixel.checkSize("maxWidth", maxWidth)
  readonly property var runs: valid ? Pixel.runs(Pixel.compose(bitmap, overlay)) : []

  // The item's top-left in window coordinates, for snapping.
  property real sceneX: 0
  property real sceneY: 0

  readonly property var geometry: Pixel.layout({
    iconSize: iconSize,
    maxWidth: maxWidth,
    artWidth: baseCheck.width,
    artHeight: baseCheck.height,
    dpr: devicePixelRatio,
    boxWidth: width,
    boxHeight: height,
    sceneX: sceneX,
    sceneY: sceneY
  })

  property string lastWarning: ""
  readonly property string problem: !baseCheck.ok ? "bitmap: " + baseCheck.error
    : (!overlayCheck.ok ? "overlay: " + overlayCheck.error : sizeProblem)
  onProblemChanged: warnOnce()

  function warnOnce() {
    if (problem !== "" && problem !== lastWarning) console.warn("PixelIcon: " + problem + "; drawing nothing")
    lastWarning = problem
  }

  // Grows to the most runs any frame has needed, so frames reuse items.
  property int poolSize: 0
  onRunCountChanged: if (runCount > poolSize) poolSize = runCount

  function positive(value) {
    return typeof value === "number" && isFinite(value) && value > 0
  }

  // The first usable ratio: the Quickshell window's, the QQuickWindow's, the
  // screen's, else 1. Both windows are read through `var` (and the binding
  // above depends on them), so a window that appears or changes scale later
  // updates the ratio.
  function firstRatio(qsWindow, quickWindow, screenRatio) {
    const candidates = [qsWindow ? qsWindow.devicePixelRatio : 0, quickWindow ? quickWindow.devicePixelRatio : 0, screenRatio]
    for (let i = 0; i < candidates.length; i++)
      if (positive(candidates[i])) return candidates[i]
    return 1
  }

  // How often the origin was read; for tests that check it isn't per frame.
  property int resnapCount: 0

  function resnap() {
    if (!root.Window.window || !root.visible) return
    resnapCount++
    var p = root.mapToItem(null, 0, 0)
    if (p.x !== sceneX) sceneX = p.x
    if (p.y !== sceneY) sceneY = p.y
  }

  // An ancestor can move without telling us (BarIconContent centres its
  // loader after measuring), so watch every ancestor's position and
  // parent. Only moves re-read the origin; idle frames cost nothing.
  //
  // Moves are handled later in the same event-loop turn, before the next
  // frame: BarIconContent positions its loader from bounds that include
  // this item's art, so re-snapping inside that evaluation would re-enter it
  // (a binding loop). callLater also coalesces a burst of moves into one
  // read.
  function scheduleResnap() {
    Qt.callLater(root.resnap)
  }
  property var watched: []

  function unwatchAncestors() {
    for (let i = 0; i < watched.length; i++) {
      const item = watched[i]
      try {
        item.xChanged.disconnect(scheduleResnap)
        item.yChanged.disconnect(scheduleResnap)
        item.parentChanged.disconnect(rewatch)
      } catch (e) {
        // Already destroyed: its signals went with it.
      }
    }
    watched = []
  }

  function watchAncestors() {
    unwatchAncestors()
    const list = []
    for (let item = root.parent; item; item = item.parent) {
      item.xChanged.connect(scheduleResnap)
      item.yChanged.connect(scheduleResnap)
      item.parentChanged.connect(rewatch)
      list.push(item)
    }
    watched = list
  }

  function rewatch() {
    watchAncestors()
    scheduleResnap()
  }

  Component.onCompleted: {
    if (runCount > poolSize) poolSize = runCount
    warnOnce()
    rewatch()
  }
  Component.onDestruction: unwatchAncestors()
  onParentChanged: rewatch()
  onXChanged: scheduleResnap()
  onYChanged: scheduleResnap()
  onVisibleChanged: scheduleResnap()

  // Moving to another window (or the window appearing) changes the origin.
  Connections {
    target: root.Window
    function onWindowChanged() { root.scheduleResnap() }
  }

  // BarIconContent measures a plain Item by the union of its children. This
  // empty box makes that the whole item, not just the art, so a bar button
  // scales the icon by exactly 1 and the art keeps its own centring and
  // snapping. A transparent Rectangle draws nothing.
  Rectangle {
    anchors.fill: parent
    color: "transparent"
  }

  Repeater {
    model: root.poolSize
    delegate: Rectangle {
      required property int index
      readonly property var run: index < root.runs.length ? root.runs[index] : null
      visible: run !== null
      antialiasing: false
      x: run ? root.geometry.x + run.x * root.geometry.pixel : 0
      y: run ? root.geometry.y + run.y * root.geometry.pixel : 0
      width: run ? run.w * root.geometry.pixel : 0
      height: root.geometry.pixel
      readonly property bool secondary: run !== null && run.kind === Pixel.SECONDARY
      color: secondary ? root.secondaryColor : root.color
    }
  }
}
