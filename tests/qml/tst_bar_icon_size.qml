import QtQuick
import qs.Commons
import "../../ui"
import "../../ui/Pixel.js" as Pixel
import "../../tools/preview"
import "Assert.js" as Assert

// The bar logo's drawn pixels, hosted as the shell's bar hosts it (T66).
//
// The bar's sizes follow the user's font size: Style.bar.iconSize is 12 only
// at the default `base-size = 12`; at 11 it is 11, and so on. Art with a fixed
// 12 rows overflowed an 11 px box, so BarIconContent scaled it by 11/12 and
// a row went missing, and at ratio 2 it fell from 2 to 1 device pixel per
// art pixel: half size. So this runs the real BarButton at font sizes 10 to
// 14 (icon boxes of 10 to 14 px), at fractional origins and at every ratio,
// and compares every pixel with the art.
//
// The offscreen window has ratio 1. Other ratios are set on the icon, and the
// scene is grabbed at that many times its size. The software renderer rounds
// rectangles to whole logical pixels, so pixels are only compared where one
// art pixel is one logical pixel (ratios 1, 2 and 3 in these boxes); at the
// fractional ratios this checks the sizes the bar measures, and
// tests/js/test_icons.js checks which device pixels are covered.
TestCase {
  id: root

  timeout: 25000

  readonly property var ratios: [1, 1.25, 1.5, 1.75, 2, 3]
  readonly property var origins: [0, 0.25, 0.5, 0.75]

  FakeService { id: fake }

  QtObject {
    id: fakeBar
    property color barForeground: "#ff0000"
    property color urgent: "#ff0000"
    property bool vertical: false
    property int barSize: Style.bar.sizeHorizontal
    property string fontFamily: ""
    property bool foregroundAnimationEnabled: true
    function showTooltip(target, text) {}
    function hideTooltip(target) {}
  }

  // Multiples of 4, so the grab has whole pixels at the quarter ratios. It
  // is at 0,0: the grab's grid is then the window's.
  Rectangle {
    id: stage
    width: 48
    height: 48
    color: "#ffffff"
    Item {
      id: slot
      width: button.width
      height: button.height
      BarButton {
        id: button
        bar: fakeBar
        service: fake
        height: Style.bar.sizeHorizontal
      }
    }
  }

  // The header's logo, sized as ui/StatusHero.qml sizes it.
  Rectangle {
    id: heroStage
    y: 100
    width: 80
    height: 80
    color: "#ffffff"
    TresoritIcon {
      id: hero
      size: "large"
      iconSize: Style.font.display
      foreground: "#ff0000"
    }
  }

  Canvas {
    id: reader
    width: 1
    height: 1
  }

  function cleanup() {
    Style.fontBaseSize = 12
    fake.phase = "idle"
  }

  function iconOf(item) {
    var kids = item.children || []
    for (var i = 0; i < kids.length; i++) {
      if (kids[i].shownStatus !== undefined && kids[i].bitmap !== undefined) return kids[i]
      var found = iconOf(kids[i])
      if (found) return found
    }
    return null
  }

  // Compares the red pixels of a grab with the icon's art: "" or what is
  // wrong. Ink is found by its bounding box, so this doesn't depend on which
  // way a half pixel rounds, but every art pixel must be a whole block of
  // devicePixelSize x devicePixelSize pixels.
  function compare(img, icon) {
    var x0 = 1e9, y0 = 1e9, x1 = -1, y1 = -1
    var red = function (x, y) {
      var k = (y * img.width + x) * 4
      return img.data[k] === 255 && img.data[k + 1] === 0 && img.data[k + 2] === 0
    }
    for (var y = 0; y < img.height; y++)
      for (var x = 0; x < img.width; x++) {
        var k = (y * img.width + x) * 4
        if (img.data[k + 1] === 255) continue
        if (!red(x, y)) return "blurred pixel at " + x + "," + y
        x0 = Math.min(x0, x); x1 = Math.max(x1, x)
        y0 = Math.min(y0, y); y1 = Math.max(y1, y)
      }
    var grid = Pixel.compose(icon.bitmap, icon.overlay)
    var dp = icon.devicePixelSize
    var size = (x1 - x0 + 1) + " x " + (y1 - y0 + 1)
    var want = grid[0].length * dp + " x " + grid.length * dp
    if (size !== want) return "drew " + size + " device px, the art is " + want
    for (var gy = 0; gy < grid.length * dp; gy++)
      for (var gx = 0; gx < grid[0].length * dp; gx++)
        if (red(x0 + gx, y0 + gy) !== (grid[Math.floor(gy / dp)][Math.floor(gx / dp)] !== Pixel.TRANSPARENT))
          return "wrong pixel at " + gx + "," + gy
    return ""
  }

  function grab(item, ratio, done, then) {
    var w = item.width * ratio, h = item.height * ratio
    item.grabToImage(guard(done, function (result) {
      reader.width = w
      reader.height = h
      reader.loadImage(result.url)
      waitFor(function () { return reader.available && reader.isImageLoaded(result.url) }, done, function () {
        var ctx = reader.getContext("2d")
        ctx.clearRect(0, 0, w, h)
        ctx.drawImage(result.url, 0, 0)
        var img = ctx.getImageData(0, 0, w, h)
        reader.unloadImage(result.url)
        then(img)
      })
    }), Qt.size(w, h))
  }

  // Sets the shell's font size; the bar's tokens follow. The shell applies
  // its theme's (12) once, shortly after it starts, so set it until it holds.
  property bool themeSettled: false
  function setFontSize(size, done, then) {
    var set = function () {
      root.themeSettled = true
      Style.fontBaseSize = size
      // One turn for the icon to read its new origin.
      delay(0, done, then)
    }
    if (root.themeSettled) set()
    else delay(300, done, set)
  }

  // Runs step(case, next) for every case, then fails with all the problems.
  function runCases(cases, problems, done, step) {
    var next = function (i) {
      if (i >= cases.length) {
        Assert.equal(problems.length, 0, problems.length + " of " + cases.length + " wrong: " + problems.join("; "))
        done()
        return
      }
      step(cases[i], function () { next(i + 1) })
    }
    next(0)
  }

  function checkHeight(icon, box) {
    var fill = icon.paintedHeight / box
    if (fill < 0.8 - 1e-9) return "only " + Math.round(fill * 100) + " % of the box"
    if (fill > 1 + 1e-9) return "taller than the box"
    return ""
  }

  function test_bar_button_draws_the_whole_logo(done) {
    var cases = []
    for (var base = 10; base <= 14; base++)
      for (var r = 0; r < ratios.length; r++)
        for (var o = 0; o < origins.length; o++) cases.push([base, ratios[r], origins[o]])
    var problems = []
    var icon = iconOf(button)
    runCases(cases, problems, done, function (c, next) {
      icon.devicePixelRatio = c[1]
      slot.x = 4 + c[2]
      slot.y = 4 + c[2]
      setFontSize(c[0], done, function () {
        var label = "box " + Style.bar.iconSize + " ratio " + c[1] + " origin " + c[2] + ": "
        // The bar divides its icon size by the measured size, so an exact fit
        // can come out a hair off 1; far too little to move a pixel.
        if (Math.abs(icon.parent.scale - 1) > 1e-4) problems.push(label + "the bar scales it by " + icon.parent.scale.toFixed(3))
        var height = checkHeight(icon, Style.bar.iconSize)
        if (height) problems.push(label + height)
        if (c[1] !== Math.round(c[1])) { next(); return }
        Assert.equal(icon.devicePixelSize, c[1], label + "one logical pixel per art pixel")
        grab(stage, c[1], done, function (img) {
          var wrong = compare(img, icon)
          if (wrong) problems.push(label + wrong)
          Assert.equal(Style.bar.iconSize, c[0], label + "the font size held")
          next()
        })
      })
    })
  }

  // Every status at the user's font size that showed the fault, and at the
  // default one: the overlays sit on whichever logo was picked.
  function test_every_status_is_whole(done) {
    var phases = ["idle", "syncing", "stopped", "signedOut", "error", "notInstalled"]
    var cases = []
    for (var i = 0; i < phases.length; i++)
      for (var base = 11; base <= 12; base++)
        for (var ratio = 1; ratio <= 2; ratio++) cases.push([phases[i], base, ratio])
    var problems = []
    var icon = iconOf(button)
    icon.color = "#ff0000"  // not the dimmed shade, so compare() finds it
    slot.x = 4.5
    slot.y = 4.5
    runCases(cases, problems, done, function (c, next) {
      fake.phase = c[0]
      icon.devicePixelRatio = c[2]
      setFontSize(c[1], done, function () {
        var label = c[0] + " box " + c[1] + " ratio " + c[2] + ": "
        if (icon.bitmap.length !== c[1]) problems.push(label + icon.bitmap.length + " rows")
        if (icon.devicePixelSize !== c[2]) problems.push(label + icon.devicePixelSize + " device px per art px")
        grab(stage, c[2], done, function (img) {
          var wrong = compare(img, icon)
          if (wrong) problems.push(label + wrong)
          next()
        })
      })
    })
  }

  // The header's box follows the font size too: 24 px, or 22 at 11.
  function test_header_logo_fills_its_box(done) {
    var problems = []
    runCases([[11, 1], [11, 2], [12, 1], [12, 2]], problems, done, function (c, next) {
      hero.devicePixelRatio = c[1]
      setFontSize(c[0], done, function () {
        var label = "font size " + c[0] + " ratio " + c[1] + ": "
        if (hero.paintedHeight !== Style.font.display)
          problems.push(label + hero.paintedHeight + " px in a box of " + Style.font.display)
        grab(heroStage, c[1], done, function (img) {
          var wrong = compare(img, hero)
          if (wrong) problems.push(label + wrong)
          next()
        })
      })
    })
  }
}
