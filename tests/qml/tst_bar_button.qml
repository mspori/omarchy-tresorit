import QtQuick
import qs.Commons
import qs.Commons as Commons
import "../../ui"
import "../../tools/preview"
import "../../ui/Pixel.js" as Pixel
import "Assert.js" as Assert

// ui/BarButton.qml: phase → icon status, colour and tooltip (contracts §11);
// the bar's colours with a theme fallback when there is no bar or its
// colours read transparent; the dimmed loading state; the accessible name;
// left/right clicks; the drawn logo for every status, with its 2-pixel
// sides (T64).
TestCase {
  id: root

  timeout: 10000

  Item {
    id: host
    width: 100
    height: 40
  }

  FakeService { id: fake }

  QtObject {
    id: fakeBar
    property color barForeground: "#e6e6e6"
    property color urgent: "#ff3355"
    property bool vertical: false
    property int barSize: Style.bar.sizeHorizontal
    property string fontFamily: ""
    property bool foregroundAnimationEnabled: true
    function showTooltip(target, text) {}
    function hideTooltip(target) {}
  }

  QtObject {
    id: clearBar
    property color barForeground: "transparent"
    property color urgent: "transparent"
    property bool vertical: false
    property int barSize: Style.bar.sizeHorizontal
    property string fontFamily: ""
    property bool foregroundAnimationEnabled: true
    function showTooltip(target, text) {}
    function hideTooltip(target) {}
  }

  Component {
    id: buttonComponent
    BarButton {
      width: 30
      height: 30
    }
  }

  property var created: []

  function make(props) {
    var button = buttonComponent.createObject(host, props || {})
    Assert.ok(button, "BarButton created")
    created.push(button)
    return button
  }

  function cleanup() {
    for (var i = 0; i < created.length; i++) created[i].destroy()
    created = []
    fake.phase = "idle"
  }

  // The TresoritIcon the button's iconComponent made.
  function iconOf(item) {
    var kids = item.children || []
    for (var i = 0; i < kids.length; i++) {
      if (kids[i].shownStatus !== undefined && kids[i].bitmap !== undefined) return kids[i]
      var found = iconOf(kids[i])
      if (found) return found
    }
    return null
  }

  function sameColour(a, b, message) {
    Assert.ok(Qt.colorEqual(a, b), message + ": got " + a + ", expected " + b)
  }

  function test_phase_status_colour_and_tooltip() {
    var fg = fakeBar.barForeground
    var dim = Qt.darker(fg, 1.55)
    var urgent = fakeBar.urgent
    var cases = [
      ["idle", "idle", fg, "Tresorit: up to date"],
      ["syncing", "syncing", fg, "Tresorit: syncing"],
      ["stopped", "paused", dim, "Tresorit: paused"],
      ["signedOut", "signedOut", dim, "Tresorit: signed out"],
      ["unavailable", "attention", urgent, "Tresorit needs attention"],
      ["restricted", "attention", urgent, "Tresorit needs attention"],
      ["error", "attention", urgent, "Tresorit needs attention"],
      ["notInstalled", "missing", dim, "Tresorit isn't installed"]
    ]
    var button = make({ bar: fakeBar, service: fake })
    var icon = iconOf(button)
    Assert.ok(icon, "TresoritIcon is in the button")
    for (var i = 0; i < cases.length; i++) {
      var c = cases[i]
      fake.phase = c[0]
      Assert.equal(button.iconStatus, c[1], c[0] + " status")
      Assert.equal(icon.shownStatus, c[1], c[0] + " icon status")
      sameColour(icon.color, c[2], c[0] + " colour")
      Assert.equal(button.tooltipText, c[3], c[0] + " tooltip")
      Assert.equal(button.Accessible.name, c[3], c[0] + " accessible name")
      Assert.equal(icon.statusLabel, c[3], c[0] + " icon label")
    }
  }

  function test_loading_is_dimmed_without_overlay() {
    fake.phase = ""
    var button = make({ bar: fakeBar, service: fake })
    var icon = iconOf(button)
    Assert.ok(button.loading, "loading")
    Assert.equal(icon.shownStatus, "idle", "no overlay while loading")
    sameColour(icon.color, Qt.darker(fakeBar.barForeground, 1.55), "dimmed like paused")
    Assert.equal(button.tooltipText, "Tresorit", "loading tooltip")
    fake.phase = "idle"
    sameColour(icon.color, fakeBar.barForeground, "full colour once loaded")
  }

  function test_no_service_is_loading() {
    var button = make({ bar: fakeBar })
    Assert.ok(button.loading, "no service counts as loading")
    Assert.equal(button.tooltipText, "Tresorit", "tooltip")
  }

  function test_theme_fallback_without_bar_or_with_transparent_bar() {
    var bars = [null, clearBar]
    for (var i = 0; i < bars.length; i++) {
      var label = bars[i] ? "transparent bar" : "no bar"
      var button = make({ bar: bars[i], service: fake })
      sameColour(button.barForeground, Commons.Color.foreground, label + " foreground")
      sameColour(button.barUrgent, Commons.Color.urgent, label + " urgent")
      fake.phase = "error"
      sameColour(iconOf(button).color, Commons.Color.urgent, label + " attention colour")
      fake.phase = "idle"
      sameColour(iconOf(button).color, Commons.Color.foreground, label + " idle colour")
    }
  }

  function test_clicks() {
    var button = make({ bar: fakeBar, service: fake })
    var log = []
    button.leftClicked.connect(function () { log.push("left") })
    button.rightClicked.connect(function () { log.push("right") })
    button.triggerPress(Qt.LeftButton)
    button.triggerPress(Qt.RightButton)
    button.triggerPress(Qt.MiddleButton)
    Assert.deepEqual(log, ["left", "right"], "left and right map to their signals; middle does nothing")
  }

  // Every status draws all of the composed logo and overlay, in whole
  // pixels, with the logo's sides 2 device pixels wide (T64: the 1-pixel
  // outline barely showed next to the bar's glyphs). The offscreen window
  // renders at ratio 1; the other ratios are pinned in tests/js/test_icons.js.
  function test_drawn_logo_has_two_pixel_sides(done) {
    var phases = [["idle", "idle"], ["syncing", "syncing"], ["stopped", "paused"], ["signedOut", "signedOut"],
                  ["error", "attention"], ["notInstalled", "missing"]]
    var button = make({ bar: fakeBar, service: fake })
    var next = function (i) {
      if (i >= phases.length) { done(); return }
      fake.phase = phases[i][0]
      var label = phases[i][1]
      waitFor(function () { var ic = iconOf(button); return ic && ic.shownStatus === label && ic.devicePixelSize > 0 }, done, function () {
        var icon = iconOf(button)
        Assert.equal(icon.devicePixelSize, 1, label + ": one device pixel per art pixel at ratio 1")
        // Logical px in the button where the art starts.
        var origin = icon.mapToItem(button, icon.sourceBounds.x, icon.sourceBounds.y)
        var grid = Pixel.compose(icon.bitmap, icon.overlay)
        var expected = 0
        for (var y = 0; y < grid.length; y++)
          for (var x = 0; x < grid[y].length; x++) if (grid[y][x] !== Pixel.TRANSPARENT) expected++
        var c = icon.color
        var want = [Math.round(c.r * 255), Math.round(c.g * 255), Math.round(c.b * 255)]
        button.grabToImage(guard(done, function (result) {
          reader.width = button.width
          reader.height = button.height
          reader.loadImage(result.url)
          waitFor(function () { return reader.available && reader.isImageLoaded(result.url) }, done, function () {
            var ctx = reader.getContext("2d")
            ctx.clearRect(0, 0, reader.width, reader.height)
            ctx.drawImage(result.url, 0, 0)
            var img = ctx.getImageData(0, 0, reader.width, reader.height)
            var isInk = function (px, py) {
              var k = (py * img.width + px) * 4
              return img.data[k + 3] === 255 && Math.abs(img.data[k] - want[0]) <= 1
                && Math.abs(img.data[k + 1] - want[1]) <= 1 && Math.abs(img.data[k + 2] - want[2]) <= 1
            }
            var drawn = 0
            for (var py = 0; py < img.height; py++)
              for (var px = 0; px < img.width; px++) if (isInk(px, py)) drawn++
            Assert.equal(drawn, expected, label + ": every ink pixel is drawn, whole")
            // Row 7 of the art, below the bar: 2 ink pixels, then the inside.
            var ox = Math.round(origin.x), oy = Math.round(origin.y) + 7
            Assert.ok(isInk(ox, oy) && isInk(ox + 1, oy) && !isInk(ox + 2, oy),
              label + ": left side is 2 pixels wide at " + ox + "," + oy)
            next(i + 1)
          })
        }))
      })
    }
    next(0)
  }

  Canvas {
    id: reader
    width: 1
    height: 1
  }
}
