import QtQuick
import qs.Commons
import qs.Commons as Commons
import "../../ui"
import "../../ui/icons.js" as Icons
import "Assert.js" as Assert

// ui/TresoritIcon.qml: status → bitmap, overlay and colour; the syncing
// timer runs only while syncing and visible; it is static when animations are
// off; the PixelIcon size properties and the accessible name pass through.
//
// "Animations off" is tested the real way, by setting Style.reduceMotion (the
// flag `omarchy toggle animations` drives; Style.duration(ms) returns 0 while
// it is set) and restoring it afterwards. frameInterval, which is bound to
// Style.duration(500), can also be overridden per icon; the faster tests set
// it to 60 ms so they don't wait for real 500 ms frames.
TestCase {
  id: root

  timeout: 10000

  Item {
    id: host
    width: 100
    height: 100
  }

  Component {
    id: iconComponent
    TresoritIcon {}
  }

  function make(props) {
    var icon = iconComponent.createObject(host, props || {})
    Assert.ok(icon, "TresoritIcon created")
    return icon
  }

  function sameColour(a, b, message) {
    Assert.ok(Qt.colorEqual(a, b), message + ": got " + a + ", expected " + b)
  }

  function cleanup() {
    Style.reduceMotion = false
    host.visible = true
  }

  function test_status_bitmap_and_colour_mapping() {
    var fg = "#e6e6e6"
    var urgent = "#ff3355"
    var dim = Qt.darker(fg, 1.55)
    var expected = {
      idle: fg, syncing: fg, paused: dim, signedOut: dim, attention: urgent, missing: dim
    }
    var sizes = ["small", "large"]
    for (var i = 0; i < sizes.length; i++) {
      var size = sizes[i]
      var icon = make({ size: size, iconSize: size === "large" ? 24 : 12, foreground: fg, urgent: urgent, frameInterval: 0 })
      Assert.deepEqual(icon.bitmap, size === "large" ? Icons.LOGO_LARGE : Icons.LOGO_SMALL, size + " logo")
      for (var j = 0; j < Icons.STATUSES.length; j++) {
        var status = Icons.STATUSES[j]
        icon.status = status
        var label = size + " " + status
        Assert.equal(icon.shownStatus, status, label)
        Assert.ok(icon.valid, label + " is valid (" + icon.problem + ")")
        var overlay = status === "idle" ? [] : Icons.OVERLAYS[size][status === "syncing" ? "syncing1" : status]
        Assert.deepEqual(icon.overlay, overlay, label + " overlay")
        sameColour(icon.color, expected[status], label + " colour")
        // Logo and overlay share the one colour: nothing is secondary.
        for (var r = 0; r < icon.runs.length; r++)
          Assert.equal(icon.runs[r].kind, 1, label + " run " + r + " is primary")
      }
      icon.destroy()
    }
  }

  function test_logo_height_follows_box_and_ratio() {
    var icon = make({ iconSize: 11, devicePixelRatio: 1 })
    Assert.equal(icon.bitmap.length, 11, "11 px box: 11 rows")
    Assert.equal(icon.devicePixelSize, 1)
    // The bar moving to a screen with another scale.
    icon.devicePixelRatio = 2
    Assert.equal(icon.bitmap.length, 11, "ratio 2: still 11 rows")
    Assert.equal(icon.devicePixelSize, 2, "at 2 device pixels each")
    icon.devicePixelRatio = 1.5
    Assert.equal(icon.bitmap.length, 16, "ratio 1.5: 16 rows")
    Assert.equal(icon.devicePixelSize, 1)
    icon.size = "large"
    icon.iconSize = 22
    icon.devicePixelRatio = 2
    Assert.equal(icon.bitmap.length, 22, "large, 22 px box")
    Assert.equal(icon.devicePixelSize, 2)
    icon.destroy()
  }

  function test_unknown_status_and_size() {
    var icon = make({ status: "exploded", size: "huge", frameInterval: 0 })
    Assert.equal(icon.shownStatus, "idle", "unknown status shows as idle")
    Assert.deepEqual(icon.overlay, [], "no overlay")
    Assert.deepEqual(icon.bitmap, Icons.LOGO_SMALL, "unknown size is small")
    sameColour(icon.color, icon.foreground, "foreground")
    icon.status = ""
    Assert.equal(icon.shownStatus, "idle", "empty status shows as idle")
    icon.destroy()
  }

  function test_default_colours_follow_theme() {
    var icon = make({ status: "paused", frameInterval: 0 })
    sameColour(icon.foreground, Commons.Color.foreground, "default foreground")
    sameColour(icon.urgent, Commons.Color.urgent, "default urgent")
    sameColour(icon.color, Qt.darker(Commons.Color.foreground, 1.55), "dim from the theme")
    icon.foreground = "#00ff00"
    sameColour(icon.color, Qt.darker("#00ff00", 1.55), "dim follows foreground")
    icon.status = "attention"
    sameColour(icon.color, Commons.Color.urgent, "attention is urgent")
    // The drawn rectangles carry it.
    var drawn = 0
    for (var i = 0; i < icon.children.length; i++) {
      var c = icon.children[i]
      if (c instanceof Rectangle && c.visible && c.width > 0 && c.color.a > 0) {
        sameColour(c.color, Commons.Color.urgent, "rectangle " + i)
        drawn++
      }
    }
    Assert.ok(drawn > 0, "something drew")
    icon.destroy()
  }

  function test_frame_interval_is_style_duration() {
    var icon = make()
    Assert.equal(icon.frameInterval, Style.duration(500), "bound to Style.duration(500)")
    Assert.equal(icon.frameInterval, 500, "500 ms with animations on")
    Style.reduceMotion = true
    Assert.equal(icon.frameInterval, 0, "0 with animations off")
    Style.reduceMotion = false
    Assert.equal(icon.frameInterval, 500, "back on")
    icon.destroy()
  }

  function test_timer_runs_only_while_syncing(done) {
    var icon = make({ frameInterval: 60 })
    for (var i = 0; i < Icons.STATUSES.length; i++) {
      icon.status = Icons.STATUSES[i]
      Assert.equal(icon.animating, Icons.STATUSES[i] === "syncing", Icons.STATUSES[i] + " animating")
    }
    icon.status = "syncing"
    var seen = []
    var watch = function () { seen.push(icon.frame) }
    icon.frameChanged.connect(watch)
    waitFor(function () { return seen.length >= 3 }, done, function () {
      Assert.deepEqual(seen.slice(0, 3), [1, 0, 1], "frames alternate")
      Assert.deepEqual(icon.overlay, Icons.OVERLAYS.small.syncing2, "frame 1 is the second arrows")
      // Another status stops it and goes back to the first frame.
      icon.status = "idle"
      Assert.equal(icon.animating, false, "stopped for idle")
      Assert.equal(icon.frame, 0, "back to the first frame")
      icon.status = "syncing"
      Assert.equal(icon.animating, true, "running again")
      // Hidden (here through the parent) stops it too.
      host.visible = false
      Assert.equal(icon.animating, false, "stopped while hidden")
      Assert.equal(icon.frame, 0, "first frame while hidden")
      var count = seen.length
      delay(300, done, function () {
        Assert.equal(seen.length, count, "no frames while hidden")
        Assert.equal(icon.frame, 0, "still the first frame")
        host.visible = true
        Assert.equal(icon.animating, true, "visible again: running")
        icon.frameChanged.disconnect(watch)
        icon.destroy()
        done()
      })
    })
  }

  function test_static_when_animations_off(done) {
    Style.reduceMotion = true
    var icon = make({ status: "syncing", size: "large" })
    Assert.equal(Style.duration(500), 0, "Style.duration is 0")
    Assert.equal(icon.animating, false, "no timer")
    Assert.deepEqual(icon.overlay, Icons.OVERLAYS.large.syncing1, "first frame shows")
    var changes = 0
    var watch = function () { changes++ }
    icon.overlayChanged.connect(watch)
    delay(1200, done, function () {
      Assert.equal(changes, 0, "the overlay never changed")
      Assert.equal(icon.frame, 0, "still the first frame")
      // Turning animations on mid-frame starts it; off again resets.
      Style.reduceMotion = false
      Assert.equal(icon.animating, true, "animations on: running")
      icon.frame = 1
      Style.reduceMotion = true
      Assert.equal(icon.animating, false, "animations off: stopped")
      Assert.equal(icon.frame, 0, "and back to the first frame")
      icon.overlayChanged.disconnect(watch)
      icon.destroy()
      done()
    })
  }

  function test_painted_size_and_accessible_name() {
    var icon = make({ status: "paused", iconSize: 12, devicePixelRatio: 1, statusLabel: "Tresorit: paused" })
    Assert.equal(icon.paintedHeight, 12, "small logo fills 12 px")
    Assert.equal(icon.paintedWidth, 11, "11 wide")
    Assert.equal(icon.devicePixelSize, 1)
    Assert.deepEqual([icon.sourceBounds.width, icon.sourceBounds.height], [11, 12], "sourceBounds")
    Assert.equal(icon.Accessible.name, "Tresorit: paused", "accessible name from statusLabel")
    Assert.equal(icon.Accessible.role, Accessible.Graphic, "graphic role")
    icon.statusLabel = "Tresorit: up to date"
    Assert.equal(icon.Accessible.name, "Tresorit: up to date", "follows statusLabel")
    icon.size = "large"
    icon.iconSize = 48
    Assert.equal(icon.devicePixelSize, 2, "large logo at 48 px: 2 px per art px")
    Assert.equal(icon.paintedWidth, 46)
    Assert.equal(icon.paintedHeight, 48)
    icon.destroy()
  }
}
