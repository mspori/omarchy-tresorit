import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import "../../ui/Safe.js" as Safe
import "Assert.js" as Assert

// Safe.plain(x) shown in a Text with the default Text.AutoText must look
// exactly like x shown in a Text with Text.PlainText: same font, same width,
// same wrap and elide settings, pixel for pixel. Each pair is grabbed with
// grabToImage, saved as PNG and compared byte for byte (identical images
// encode identically); layout metrics are compared first for a readable
// message.
//
// Expected differences, listed per input in `differsIn` (the modes where the
// pair must NOT match, so a change in Qt or Safe.js that removes or moves a
// difference fails the test and the exception can be revisited):
//   - a tab renders as a single space in StyledText, not as a tab stop: the
//     exception documented in ui/Safe.js;
//   - under wrapping, the &nbsp; that plain() writes for a space run or a
//     space at a line edge doesn't break and doesn't hang past the right edge
//     like a plain space, so the line can wrap at a different place. This
//     happens only at widths where a wrap lands on such spaces (e.g. a
//     trailing space at width 90, below); the inputs above match at the
//     widths used here. Not yet documented in ui/Safe.js (see the T54 report).
//     The trailing-space case pins it at a width measured from the font, so
//     it holds whatever font the machine resolves (see wrapWidth()).
TestCase {
  id: root

  timeout: 20000

  // The inputs of tests/js/test_safe.js (keep the two lists in step), plus a
  // few extra edge cases. `differsIn` names the modes with an expected
  // difference.
  property var inputs: [
    { text: "<img src=x>" },
    { text: "<b>x</b>" },
    { text: "a < b" },
    { text: "&amp;" },
    { text: "&lt;" },
    { text: "x &amp; <b>" },
    { text: "📁 Photos <3" },
    { text: "שלום <b>עולם</b>" },
    { text: "  lead <b>" },
    { text: "a   b <c>" },
    { text: "line1\n<b>x</b>" },
    { text: "x\r\ny <z>" },
    { text: "a\u2028 lead <b>" },
    { text: "x \u2028y <b>" },
    { text: "a\r\n <b>" },
    { text: "a\rb <c>" },
    { text: "a \r b <c>" },
    { text: "a\u2029b <c>" },
    { text: "\u2028<b>" },
    { text: "Documents" },
    { text: "x & y" },
    { text: "📁 مرحبا" },
    // Extras: Qt's other rich triggers, entities, trailing space, no break.
    { text: "<!DOCTYPE html><p>x</p>" },
    { text: "<?xml version=\"1.0\"?><b>x</b>" },
    { text: "&LT;b&GT; &quot;q&quot; &nbsp;" },
    // Wrapped halfway into its trailing space: PlainText lets the space hang
    // past the edge (one line), the &nbsp; from plain() can't (two lines).
    { text: "trailing <b> ", differsIn: ["wrap"], wrapInTrailingSpace: true },
    { text: "a<br>b <i>longer words that wrap around the narrow width</i>" },
    { text: "a\t<b>", differsIn: ["nowrap", "elide", "wrap"] }
  ]

  // Each mode renders every input pair once.
  property var modes: [
    { name: "nowrap", width: 600, wrapMode: Text.NoWrap, elide: Text.ElideNone },
    { name: "elide", width: 70, wrapMode: Text.NoWrap, elide: Text.ElideRight },
    { name: "wrap", width: 90, wrapMode: Text.Wrap, elide: Text.ElideNone }
  ]

  function expectsDifference(input, mode) {
    return (input.differsIn || []).indexOf(mode.name) !== -1
  }

  function label(input) {
    return JSON.stringify(input.text)
  }

  Item {
    id: stage
    width: 800
    height: 600
  }

  Component {
    id: textComponent
    Text {
      color: "#ffffff"
      font.family: Style.font.family
      font.pixelSize: Style.font.body
    }
  }

  // Measures PlainText widths for widthFor(); never shown.
  Text {
    id: measure
    visible: false
    textFormat: Text.PlainText
    font.family: Style.font.family
    font.pixelSize: Style.font.body
  }

  Process {
    id: compare
    property var callback: null
    property string output: ""
    stdout: StdioCollector { onStreamFinished: compare.output = text }
    onExited: function (exitCode) {
      var cb = compare.callback
      compare.callback = null
      if (cb) cb(exitCode, compare.output)
    }
  }

  // Compares files pairwise with cmp; calls back with the indexes that differ.
  function compareFiles(pairs, done, then) {
    var args = ["sh", "-c",
      "i=0; while [ $# -gt 0 ]; do cmp -s \"$1\" \"$2\" || echo $i; i=$((i + 1)); shift 2; done",
      "sh"]
    for (var i = 0; i < pairs.length; i++)
      args.push(pairs[i][0], pairs[i][1])
    compare.output = ""
    compare.callback = guard(done, function (exitCode, output) {
      Assert.equal(exitCode, 0, "the compare script")
      var differing = output.split("\n").filter(function (s) { return s !== "" })
        .map(function (s) { return parseInt(s, 10) })
      then(differing)
    })
    compare.command = args
    compare.running = true
  }

  function metrics(item) {
    return {
      implicitWidth: item.implicitWidth,
      implicitHeight: item.implicitHeight,
      lineCount: item.lineCount,
      contentWidth: item.contentWidth,
      contentHeight: item.contentHeight
    }
  }

  // The width an input is rendered at in `mode`. For wrapInTrailingSpace
  // inputs in a wrapping mode: halfway into the trailing space, from the
  // PlainText widths of the text with and without it, so it holds for any
  // font. Otherwise the mode's width.
  function widthFor(mode, input) {
    if (!input.wrapInTrailingSpace || mode.wrapMode === Text.NoWrap)
      return mode.width
    Assert.ok(/ $/.test(input.text), label(input) + " ends with a space")
    measure.text = input.text.replace(/ $/, "")
    var without = measure.implicitWidth
    measure.text = input.text
    var withSpace = measure.implicitWidth
    Assert.ok(withSpace > without, label(input) + ": the trailing space has a width ("
      + without + " -> " + withSpace + ")")
    return (without + withSpace) / 2
  }

  function makeText(mode, width, value, format) {
    return textComponent.createObject(stage, {
      width: width,
      wrapMode: mode.wrapMode,
      elide: mode.elide,
      textFormat: format,
      text: value
    })
  }

  // Renders every input in `mode` as plain(x)/AutoText and x/PlainText,
  // grabs both, and checks they match (and that the expected differences
  // still differ).
  function checkMode(mode, done) {
    var dir = Quickshell.env("QMLTEST_TMP")
    Assert.ok(dir, "QMLTEST_TMP")
    var items = []
    var pending = 0
    var failures = []

    for (var i = 0; i < inputs.length; i++) {
      var width = widthFor(mode, inputs[i])
      var auto = makeText(mode, width, Safe.plain(inputs[i].text), Text.AutoText)
      var plain = makeText(mode, width, inputs[i].text, Text.PlainText)
      Assert.equal(auto.textFormat, Text.AutoText)
      items.push([auto, plain])
    }

    function grabbed() {
      pending--
      if (pending > 0)
        return
      var pairs = []
      for (var k = 0; k < items.length; k++)
        pairs.push([dir + "/" + mode.name + "-" + k + "-auto.png", dir + "/" + mode.name + "-" + k + "-plain.png"])
      compareFiles(pairs, done, function (differing) {
        for (var k = 0; k < inputs.length; k++) {
          var input = inputs[k]
          var same = differing.indexOf(k) === -1
          if (expectsDifference(input, mode)) {
            if (same)
              failures.push(label(input) + ": expected a difference in " + mode.name
                + " (see the header), but it renders the same; revisit the exception")
          } else if (!same) {
            var a = metrics(items[k][0])
            var b = metrics(items[k][1])
            failures.push(label(input) + " -> " + JSON.stringify(Safe.plain(input.text))
              + ": pixels differ (AutoText " + JSON.stringify(a) + ", PlainText " + JSON.stringify(b) + ")")
          }
        }
        for (var j = 0; j < items.length; j++) {
          items[j][0].destroy()
          items[j][1].destroy()
        }
        Assert.deepEqual(failures, [], mode.name + ": AutoText plain(x) vs PlainText x")
        done()
      })
    }

    // Let a frame pass so both are laid out in the scene, then grab.
    delay(50, done, function () {
      for (var i = 0; i < items.length; i++) {
        var input = inputs[i]
        var a = metrics(items[i][0])
        var b = metrics(items[i][1])
        if (!expectsDifference(input, mode) && JSON.stringify(a) !== JSON.stringify(b))
          failures.push(label(input) + ": metrics differ (AutoText " + JSON.stringify(a)
            + ", PlainText " + JSON.stringify(b) + ")")
        for (var side = 0; side < 2; side++) {
          var path = dir + "/" + mode.name + "-" + i + "-" + (side === 0 ? "auto" : "plain") + ".png"
          pending++
          var ok = items[i][side].grabToImage(guard(done, (function (p) {
            return function (result) {
              Assert.ok(result.saveToFile(p), "saved " + p)
              grabbed()
            }
          })(path)))
          Assert.ok(ok, "grabToImage started for " + label(input))
        }
      }
    })
  }

  function test_nowrap(done) {
    checkMode(modes[0], done)
  }

  function test_elide(done) {
    checkMode(modes[1], done)
  }

  function test_wrap(done) {
    checkMode(modes[2], done)
  }
}
