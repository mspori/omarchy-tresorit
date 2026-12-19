import QtQuick
import Quickshell
import qs.Commons
import qs.Ui
import "../../ui"
import "Assert.js" as Assert

// ui/PixelIcon.qml inside a real BarIconButton, the window's device pixel
// ratio, and re-snapping only on moves.
//
// BarIconButton centres a 16 px canvas in a 27 px slot, so its icon loader
// sits at a half pixel (x 5.5). BarIconContent measures the icon's item tree
// and scales it so the measured box is Style.bar.iconSize: art pushed out of
// PixelIcon's box by snapping would be measured too and shrink the icon (it
// lost a column at scale 0.96 before r1).
TestCase {
  id: root

  timeout: 15000

  // 12 x 12, a two-pixel frame with a cross: 12 rows fill the bar's 12 px
  // icon at DPR 1, and ink touches every edge of the box.
  property var art: [
    "############",
    "############",
    "##...##...##",
    "##...##...##",
    "##...##...##",
    "############",
    "############",
    "##...##...##",
    "##...##...##",
    "##...##...##",
    "############",
    "############"
  ]

  function inkCount(bitmap) {
    var n = 0
    for (var y = 0; y < bitmap.length; y++)
      for (var x = 0; x < bitmap[y].length; x++) if (bitmap[y][x] === "#") n++
    return n
  }

  // A full-height art for the given ratio: as many rows as fill 12 px at one
  // device pixel each (15 at 1.25, 18 at 1.5).
  function fullArt(rows) {
    var out = []
    for (var y = 0; y < rows; y++) out.push(Array(rows + 1).join("#"))
    return out
  }

  property Item barIcon: null
  property var barBitmap: art
  property real barRatio: 0  // 0: the default (the window's)

  Item {
    id: slot
    x: 20
    y: 20
    width: button.width
    height: button.height

    BarIconButton {
      id: button
      bar: null
      height: 24
      iconComponent: Component {
        PixelIcon {
          id: icon
          bitmap: root.barBitmap
          color: "#ff0000"
          Component.onCompleted: {
            if (root.barRatio > 0) icon.devicePixelRatio = root.barRatio
            root.barIcon = icon
          }
        }
      }
    }
  }

  // The Loader BarIconContent puts the icon in, found from the icon.
  function loaderOf(icon) {
    var p = icon.parent
    Assert.ok(p instanceof Loader, "icon's parent is BarIconContent's Loader")
    return p
  }

  function reloadIcon(bitmap, ratio, done, then) {
    root.barIcon = null
    root.barBitmap = bitmap
    root.barRatio = ratio
    var c = button.iconComponent
    button.iconComponent = null
    button.iconComponent = c
    waitFor(function () { return root.barIcon !== null }, done, then)
  }

  function test_bar_button_scale_is_one_and_every_ink_pixel_drawn(done) {
    waitFor(function () { return root.barIcon !== null && button.width > 0 }, done, function () {
      var icon = root.barIcon
      var loader = loaderOf(icon)
      var origin = icon.mapToItem(null, 0, 0)
      Assert.ok(Math.abs(origin.x - Math.round(origin.x)) > 0.25,
        "the icon sits between pixels in the bar button (x " + origin.x + "), the case under test")
      Assert.equal(loader.scale, 1, "BarIconContent scales the icon by 1")
      Assert.equal(button.componentSourceBounds.width, Style.bar.iconSize, "measured width is the box")
      Assert.equal(button.componentSourceBounds.height, Style.bar.iconSize, "measured height is the box")
      var b = icon.sourceBounds
      Assert.ok(b.x >= 0 && b.y >= 0 && b.x + b.width <= icon.width && b.y + b.height <= icon.height,
        "art stays inside the box: " + JSON.stringify([b.x, b.y, b.width, b.height]))
      Assert.equal(icon.paintedHeight, 12)

      button.grabToImage(guard(done, function (result) {
        reader.width = button.width
        reader.height = button.height
        reader.loadImage(result.url)
        waitFor(function () { return reader.available && reader.isImageLoaded(result.url) }, done, function () {
          var ctx = reader.getContext("2d")
          ctx.clearRect(0, 0, reader.width, reader.height)
          ctx.drawImage(result.url, 0, 0)
          var img = ctx.getImageData(0, 0, reader.width, reader.height)
          var red = 0, blended = 0
          for (var i = 0; i < img.data.length; i += 4) {
            var r = img.data[i], g = img.data[i + 1], bl = img.data[i + 2], a = img.data[i + 3]
            if (r === 255 && g === 0 && bl === 0 && a === 255) red++
            else if (r > 0 && g === 0 && bl === 0) blended++
          }
          Assert.equal(red, root.inkCount(root.art), "every ink pixel is drawn, once")
          Assert.equal(blended, 0, "no partly covered ink pixels")
          done()
        })
      }))
    })
  }

  // At fractional ratios, art that fills the box can't be snapped without
  // leaving it; it must stay inside so the measured box (and scale) hold.
  // The offscreen window renders at 1, so this checks the geometry the shell
  // measures, with the ratio set on the icon.
  function test_bar_button_full_art_at_fractional_ratios(done) {
    var cases = [[1.25, 15], [1.5, 18], [5 / 3, 20], [2, 24]]
    var next = function (i) {
      if (i >= cases.length) { done(); return }
      var ratio = cases[i][0], rows = cases[i][1]
      reloadIcon(fullArt(rows), ratio, done, function () {
        var icon = root.barIcon
        var label = "ratio " + ratio + ", " + rows + " rows"
        Assert.equal(icon.devicePixelRatio, ratio, label)
        Assert.equal(icon.devicePixelSize, 1, label + ": one device pixel per art pixel")
        Assert.ok(Math.abs(icon.paintedHeight - 12) < 1e-9, label + ": fills the box")
        var b = icon.sourceBounds
        Assert.ok(b.x >= -1e-9 && b.y >= -1e-9 && b.x + b.width <= icon.width + 1e-9 && b.y + b.height <= icon.height + 1e-9,
          label + ": art inside the box " + JSON.stringify([b.x, b.y, b.width, b.height]))
        Assert.ok(Math.abs(loaderOf(icon).scale - 1) < 1e-9, label + ": loader scale is 1, got " + loaderOf(icon).scale)
        Assert.equal(button.componentSourceBounds.width, Style.bar.iconSize, label + ": measured width")
        next(i + 1)
      })
    }
    next(0)
  }

  function test_default_ratio_is_the_windows(done) {
    reloadIcon(root.art, 0, done, function () {
      var icon = root.barIcon
      var win = icon.QsWindow.window
      Assert.ok(win, "the test window is a Quickshell window")
      Assert.ok(win.devicePixelRatio > 0, "window reports a ratio")
      Assert.equal(icon.devicePixelRatio, win.devicePixelRatio, "default ratio is the window's")

      // No window: falls back to the screen's ratio, then 1; never 0 or NaN.
      var loose = looseIcon.createObject(null, { bitmap: root.art })
      Assert.ok(loose.devicePixelRatio > 0 && isFinite(loose.devicePixelRatio),
        "a windowless icon still has a usable ratio: " + loose.devicePixelRatio)
      // Put in the window, it follows the window's.
      loose.parent = slot
      Assert.equal(loose.devicePixelRatio, win.devicePixelRatio, "follows the window once it has one")
      loose.destroy()
      done()
    })
  }

  Component {
    id: looseIcon
    PixelIcon {}
  }

  // Ancestors several levels up, to move.
  Item {
    id: outer
    x: 100
    y: 100
    width: 50
    height: 50
    Item {
      id: middle
      x: 3
      y: 3
      width: 40
      height: 40
      PixelIcon {
        id: deep
        // 5 x 3 at 2 px is 10 px wide: room in the 12 px box to snap.
        bitmap: ["#####", "#...#", "#####"]
        iconSize: 12
      }
    }
  }

  // Something animating in the same window, so frames keep rendering.
  Rectangle {
    id: spinner
    x: 300
    y: 300
    width: 10
    height: 10
    color: "#00ff00"
    NumberAnimation on rotation { id: spin; from: 0; to: 360; duration: 400; loops: Animation.Infinite; running: false }
  }

  function test_resnaps_on_moves_not_on_frames(done) {
    waitFor(function () { return deep.sceneX === 103 }, done, function () {
      var before = deep.resnapCount
      spin.running = true
      delay(400, done, function () {
        spin.running = false
        Assert.equal(deep.resnapCount, before, "no origin reads while other things animate")

        // A grandparent moving to a half pixel re-snaps the icon (before
        // the next frame; the move is handled later in the same turn).
        outer.x = 100.5
        waitFor(function () { return deep.sceneX === 103.5 }, done, function () {
          var art = deep.sceneX + deep.sourceBounds.x
          Assert.ok(Math.abs(art - Math.round(art)) < 1e-9, "art back on the grid: " + art)
          Assert.ok(deep.resnapCount > before, "the move was read")
          var reads = deep.resnapCount
          // A burst of moves is read once.
          for (var i = 1; i <= 5; i++) outer.y = 100 + i
          waitFor(function () { return deep.sceneY === 108 }, done, function () {
            Assert.equal(deep.resnapCount, reads + 1, "five moves, one read")

            // Reparenting watches the new ancestors and drops the old ones.
            deep.parent = outer
            outer.x = 101
            waitFor(function () { return deep.sceneX === 101 }, done, function () {
              var count = deep.resnapCount
              middle.x = 60
              delay(100, done, function () {
                Assert.equal(deep.resnapCount, count, "old ancestors are unwatched")
                Assert.equal(deep.sceneX, 101)
                done()
              })
            })
          })
        })
      })
    })
  }

  Canvas {
    id: reader
    width: 1
    height: 1
  }
}
