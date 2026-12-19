import QtQuick
import Quickshell
import Quickshell.Io
import "../../ui"
import "../../ui/Pixel.js" as Pixel
import "Assert.js" as Assert

// ui/PixelIcon.qml: pixel size for several sizes and device pixel ratios,
// painted size properties, snapping to the device grid, invalid input
// warnings, item reuse, and a grabbed image with hard pixel edges.
TestCase {
  id: root

  timeout: 10000

  // Six by six: a frame with a secondary centre.
  property var square: [
    "######",
    "#....#",
    "#.oo.#",
    "#.oo.#",
    "#....#",
    "######"
  ]

  // A half-pixel origin, like BarIconButton's centred canvas in a 27 px slot.
  Item {
    id: host
    x: 5.5
    y: 3.25
    width: 200
    height: 200
  }

  // A whole-pixel origin for the grab: grabToImage renders the item at its own
  // origin, so art snapped half a pixel right of it would be clipped.
  Item {
    id: wholeHost
    x: 40
    y: 40
    width: 20
    height: 20
  }

  Component {
    id: iconComponent
    PixelIcon {}
  }

  FileView {
    id: logFile
    blockLoading: true
  }

  function readLog() {
    var path = Quickshell.env("QMLTEST_LOG")
    Assert.ok(path, "QMLTEST_LOG is set by tools/run-qml-test.sh")
    logFile.path = path
    logFile.reload()
    return String(logFile.text())
  }

  function countLines(text, needle) {
    var n = 0
    var lines = text.split("\n")
    for (var i = 0; i < lines.length; i++) if (lines[i].indexOf(needle) !== -1) n++
    return n
  }

  function make(props) {
    var icon = iconComponent.createObject(host, props)
    Assert.ok(icon, "PixelIcon created")
    return icon
  }

  function rects(icon) {
    var out = []
    for (var i = 0; i < icon.children.length; i++) {
      var c = icon.children[i]
      if (c instanceof Rectangle && c.visible && c.width > 0 && c.width < icon.width + 1 && c.color.a > 0) out.push(c)
    }
    return out
  }

  function test_pixel_size_for_sizes_and_ratios() {
    var cases = [
      // iconSize, dpr, expected device px per art px (6 x 6 art)
      [12, 1, 2],
      [12, 1.25, 2],
      [12, 1.5, 3],
      [12, 2, 4],
      [16, 1, 2],
      [18, 1, 3],
      [10, 1, 1],
      [4, 1, 1]
    ]
    for (var i = 0; i < cases.length; i++) {
      var c = cases[i]
      var icon = make({ bitmap: root.square, iconSize: c[0], devicePixelRatio: c[1] })
      var label = "iconSize " + c[0] + " dpr " + c[1]
      Assert.equal(icon.devicePixelSize, c[2], label)
      Assert.equal(icon.devicePixelSize, Pixel.devicePixelSize(c[0], c[0], 6, 6, c[1]), label + " matches Pixel.js")
      Assert.ok(Math.abs(icon.paintedHeight - 6 * c[2] / c[1]) < 1e-9, label + " paintedHeight " + icon.paintedHeight)
      Assert.ok(Math.abs(icon.paintedWidth - 6 * c[2] / c[1]) < 1e-9, label + " paintedWidth " + icon.paintedWidth)
      icon.destroy()
    }
  }

  function test_painted_properties_and_box() {
    var icon = make({ bitmap: root.square, iconSize: 12, devicePixelRatio: 1 })
    Assert.equal(icon.width, 12, "box is iconSize wide by default")
    Assert.equal(icon.height, 12, "box is iconSize tall")
    Assert.equal(icon.paintedWidth, 12)
    Assert.equal(icon.paintedHeight, 12)
    var b = icon.sourceBounds
    Assert.deepEqual([b.width, b.height], [12, 12], "sourceBounds size")
    icon.iconSize = 10
    Assert.equal(icon.devicePixelSize, 1, "6 rows at 2 px no longer fit 10 px")
    Assert.equal(icon.paintedHeight, 6)
    Assert.equal(icon.sourceBounds.height, 6)
    icon.destroy()
  }

  function test_wide_art_and_max_width() {
    var wide = ["########", "#......#", "########"]
    var icon = make({ bitmap: wide, iconSize: 12, devicePixelRatio: 1 })
    Assert.equal(icon.devicePixelSize, 1, "8 columns fit 12 px only at 1 px")
    icon.maxWidth = 16
    Assert.equal(icon.devicePixelSize, 2, "a wider box allows 2 px")
    Assert.equal(icon.width, 16, "the box follows maxWidth")
    Assert.equal(icon.paintedWidth, 16)
    Assert.equal(icon.paintedHeight, 6)
    icon.destroy()
  }

  function test_snapped_to_device_grid(done) {
    var dpr = 1.25
    var icon = make({ bitmap: root.square, iconSize: 12, devicePixelRatio: dpr })
    waitFor(function () { return icon.sceneX !== 0 }, done, function () {
      var p = icon.mapToItem(null, 0, 0)
      Assert.equal(icon.sceneX, p.x, "sceneX follows the item")
      var rs = rects(icon)
      Assert.ok(rs.length > 0, "something drew")
      for (var i = 0; i < rs.length; i++) {
        var r = rs[i]
        var edges = [p.x + r.x, p.x + r.x + r.width, p.y + r.y, p.y + r.y + r.height]
        for (var j = 0; j < edges.length; j++) {
          var d = edges[j] * dpr
          Assert.ok(Math.abs(d - Math.round(d)) < 1e-6, "edge " + edges[j] + " is on the device grid")
        }
        Assert.equal(r.antialiasing, false, "no antialiasing")
      }
      // Moving the parent re-snaps on the next frame.
      host.x = 7.3
      waitFor(function () { return Math.abs(icon.sceneX - icon.mapToItem(null, 0, 0).x) < 1e-9 && icon.sceneX > 7 }, done, function () {
        var d = (icon.sceneX + icon.sourceBounds.x) * dpr
        Assert.ok(Math.abs(d - Math.round(d)) < 1e-6, "still on the grid after the parent moved")
        host.x = 5.5
        icon.destroy()
        done()
      })
    })
  }

  function test_overlay_and_runs() {
    var icon = make({ bitmap: root.square, overlay: ["x.", "xo"], iconSize: 12, devicePixelRatio: 1 })
    // Row 4 "#....#" -> overlay knocks out col 4: "#....#" (col 4 already empty);
    // row 5 "######" -> "####.o": runs "####" and "o".
    var last = icon.runs.filter(function (r) { return r.y === 5 })
    Assert.deepEqual(last.map(function (r) { return [r.x, r.w, r.kind] }),
      [[0, 4, Pixel.PRIMARY], [5, 1, Pixel.SECONDARY]], "overlay composed bottom-right")
    icon.destroy()
  }

  function test_colour_change_and_frames_reuse_items() {
    var icon = make({ bitmap: root.square, overlay: ["##", "##"], iconSize: 12, devicePixelRatio: 1 })
    var before = icon.children.length
    var firstRect = rects(icon)[0]
    icon.color = "#ff0000"
    Assert.equal(icon.children.length, before, "colour change keeps the items")
    Assert.ok(rects(icon)[0] === firstRect, "same delegate after a colour change")
    Assert.equal(String(firstRect.color), "#ff0000", "colour applied")
    // The first switch may grow the pool to the larger frame's run count;
    // after that, switching back and forth creates nothing.
    icon.overlay = ["oo", "oo"]
    icon.overlay = ["##", "##"]
    var pool = icon.children.length
    Assert.ok(icon.poolSize >= icon.runCount, "pool covers the current frame")
    for (var i = 0; i < 5; i++) {
      icon.overlay = ["oo", "oo"]
      icon.overlay = ["##", "##"]
    }
    Assert.equal(icon.children.length, pool, "switching frames keeps the items")
    icon.destroy()
  }

  function test_invalid_input_warns_once_and_draws_nothing(done) {
    var icon = make({ bitmap: ["###", "##"], iconSize: 12, devicePixelRatio: 1 })
    Assert.equal(icon.valid, false)
    Assert.equal(icon.paintedWidth, 0)
    Assert.equal(icon.runCount, 0)
    Assert.equal(rects(icon).length, 0, "nothing drawn")
    // Re-evaluating with the same bad input must not warn again.
    icon.iconSize = 16
    icon.color = "#00ff00"
    icon.bitmap = ["###", "##"]

    icon.bitmap = root.square
    Assert.equal(icon.valid, true)
    Assert.ok(rects(icon).length > 0, "draws again once valid")

    icon.overlay = ["?#"]
    Assert.equal(icon.valid, false)
    Assert.equal(rects(icon).length, 0, "bad overlay draws nothing")
    icon.overlay = ["?#"]
    icon.iconSize = 12
    icon.destroy()

    var fresh = make({ bitmap: ["#!"], iconSize: 12, devicePixelRatio: 1 })
    Assert.equal(fresh.valid, false, "invalid from creation")
    fresh.destroy()

    var empty = make({ iconSize: 12, devicePixelRatio: 1 })
    Assert.equal(empty.valid, true, "no bitmap is valid")
    Assert.equal(empty.paintedWidth, 0)
    empty.destroy()

    // The log is written asynchronously: wait for the last warning, then
    // count every one.
    var last = 'PixelIcon: bitmap: unknown character "!"'
    waitFor(function () { return countLines(readLog(), last) > 0 }, done, function () {
      var log = readLog()
      Assert.equal(countLines(log, "PixelIcon: bitmap: ragged bitmap"), 1, "ragged bitmap warned once")
      Assert.equal(countLines(log, 'PixelIcon: overlay: unknown character "?"'), 1, "unknown overlay character warned once")
      Assert.equal(countLines(log, last), 1, "warned at creation")
      done()
    })
  }

  function test_bad_sizes_draw_nothing_and_warn_once(done) {
    var bads = [NaN, Infinity, -Infinity, 0, -4]
    var icon = make({ bitmap: root.square, iconSize: 12, devicePixelRatio: 1 })
    Assert.equal(icon.valid, true)
    for (var i = 0; i < bads.length; i++) {
      icon.iconSize = bads[i]
      var label = "iconSize " + bads[i]
      Assert.equal(icon.valid, false, label + " is invalid")
      Assert.equal(icon.devicePixelSize, 0, label)
      Assert.equal(icon.paintedWidth, 0, label)
      Assert.equal(icon.implicitWidth, 0, label + " implicitWidth")
      Assert.equal(icon.implicitHeight, 0, label + " implicitHeight")
      Assert.equal(rects(icon).length, 0, label + " draws nothing")
      icon.color = "#123456"
      icon.iconSize = bads[i]
    }
    icon.iconSize = 12
    icon.maxWidth = NaN
    Assert.equal(icon.valid, false, "maxWidth NaN is invalid")
    Assert.equal(rects(icon).length, 0, "maxWidth NaN draws nothing")
    icon.maxWidth = 12
    Assert.equal(icon.valid, true, "valid again")
    Assert.ok(rects(icon).length > 0, "draws again")
    icon.destroy()
    var last = "PixelIcon: maxWidth must be a positive number, got NaN"
    waitFor(function () { return countLines(readLog(), last) > 0 }, done, function () {
      var log = readLog()
      var names = ["NaN", "Infinity", "-Infinity", "0", "-4"]
      for (var j = 0; j < names.length; j++)
        Assert.equal(countLines(log, "PixelIcon: iconSize must be a positive number, got " + names[j] + ";"), 1,
          "iconSize " + names[j] + " warned once")
      Assert.equal(countLines(log, last), 1, "maxWidth NaN warned once")
      done()
    })
  }

  function test_art_cap_and_emoji_in_warnings(done) {
    var big = []
    for (var y = 0; y < 65; y++) big.push("#")
    var capped = make({ bitmap: big, iconSize: 12, devicePixelRatio: 1 })
    Assert.equal(capped.valid, false, "65 rows is over the cap")
    Assert.equal(rects(capped).length, 0)
    capped.destroy()

    var square64 = []
    for (y = 0; y < 64; y++) square64.push(Array(65).join("#"))
    var max = make({ bitmap: square64, iconSize: 64, devicePixelRatio: 1 })
    Assert.equal(max.valid, true, "64 x 64 is allowed")
    Assert.equal(max.runCount, 64, "one run per row")
    max.destroy()

    var emoji = make({ bitmap: ["#\u{1F600}#", "###"], iconSize: 12, devicePixelRatio: 1 })
    Assert.equal(emoji.valid, false)
    emoji.destroy()

    var last = 'PixelIcon: bitmap: unknown character "\u{1F600}" at row 0, column 1;'
    waitFor(function () { return countLines(readLog(), last) > 0 }, done, function () {
      var log = readLog()
      Assert.equal(countLines(log, "PixelIcon: bitmap: bitmap has 65 rows, more than the 64 allowed"), 1, "cap warned")
      Assert.equal(countLines(log, last), 1, "emoji named whole, by character column")
      Assert.equal(countLines(log, "ragged bitmap: row 1 has 3 pixels, row 0 has 4"), 0, "not misreported as ragged")
      done()
    })
  }

  // The grabbed image has only the two colours and transparency: no blended
  // edge pixels. The test window's own DPR is used so the grab is 1:1; the
  // reader canvas is the icon's size, which is the grab's at DPR 1 (the
  // offscreen test window).
  Canvas {
    id: reader
    width: 1
    height: 1
  }

  function test_grab_has_hard_edges(done) {
    var dpr = Screen.devicePixelRatio > 0 ? Screen.devicePixelRatio : 1
    var icon = iconComponent.createObject(wholeHost, { bitmap: root.square, iconSize: 12,
      devicePixelRatio: dpr, color: "#ff0000", secondaryColor: "#0000ff" })
    waitFor(function () { return icon.sceneX !== 0 }, done, function () {
      Assert.equal(icon.sourceBounds.x, 0, "no snapping offset at a whole-pixel origin")
      icon.grabToImage(guard(done, function (result) {
        var url = result.url
        reader.width = icon.width
        reader.height = icon.height
        reader.loadImage(url)
        waitFor(function () { return reader.available && reader.isImageLoaded(url) }, done, function () {
          var ctx = reader.getContext("2d")
          ctx.clearRect(0, 0, reader.width, reader.height)
          ctx.drawImage(url, 0, 0)
          var img = ctx.getImageData(0, 0, reader.width, reader.height)
          Assert.ok(img.width > 0, "grab has pixels")
          var seen = {}
          var bad = 0
          for (var i = 0; i < img.data.length; i += 4) {
            var r = img.data[i], g = img.data[i + 1], b = img.data[i + 2], a = img.data[i + 3]
            var key = a === 0 ? "clear" : (r === 255 && g === 0 && b === 0 && a === 255 ? "red"
              : (r === 0 && g === 0 && b === 255 && a === 255 ? "blue" : "other"))
            seen[key] = (seen[key] || 0) + 1
          }
          Assert.equal(seen.other || 0, 0, "no blended pixels: " + JSON.stringify(seen))
          // 6x6 art: 20 frame pixels, 4 centre pixels, at devicePixelSize^2 each.
          var dp = icon.devicePixelSize
          Assert.equal(seen.red, 20 * dp * dp, "frame pixels")
          Assert.equal(seen.blue, 4 * dp * dp, "centre pixels")
          icon.destroy()
          done()
        })
      }))
    })
  }
}
