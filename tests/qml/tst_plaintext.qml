import QtQuick
import Quickshell
import Quickshell.Io
import "../../ui"
import "Assert.js" as Assert

// ui/PlainText.qml must render plain text whatever an instance does to
// textFormat: declared, bound or assigned later. Markup must show literally
// and never load resources: an <img> that Qt lays out as rich text logs
// "Cannot open: <url>" when the image is missing, so the log must not have it.
//
// Known gap (Qt 6.12): assigning a rich format to a PlainText that is already
// complete makes QQuickText::setTextFormat lay the text out as rich, and try
// to load its images, before textFormatChanged reaches the guard. The guard
// then snaps it back, so what is drawn is plain, but the load was attempted.
// tools/lint-text.py rejects such assignments in plugin code. Those cases use
// images named "late-*"; test_late_assignment_known_gap pins the behaviour so
// this test fails once it changes and the gap can be closed here.
TestCase {
  id: root

  tests: [
    "test_declared",
    "test_bound",
    "test_bound_source_changes",
    "test_assigned_later",
    "test_created_with_rich_format",
    "test_no_image_load_attempted",
    "test_late_assignment_known_gap",
    "test_log_check_sees_image_loads"
  ]

  // Each case points at its own missing image, so a "Cannot open" line in
  // the log names the case that tried to load it.
  function markup(name) {
    return "<img src='file:///nonexistent-" + name + ".png'><b>bold</b> &amp; <i>x</i>"
  }

  property int boundFormat: Text.RichText

  property var formats: [
    { name: "rich", value: Text.RichText },
    { name: "styled", value: Text.StyledText },
    { name: "auto", value: Text.AutoText },
    { name: "markdown", value: Text.MarkdownText }
  ]

  Column {
    PlainText {
      id: declared
      textFormat: Text.RichText
      text: root.markup("declared")
    }

    PlainText {
      id: bound
      textFormat: root.boundFormat
      text: root.markup("bound")
    }

    PlainText {
      id: assigned
      text: root.markup("assigned")
    }

    Item {
      id: dynamicHost
      width: 800
      height: 40
    }

    // The reference: what the same characters look like as plain text.
    Text {
      id: reference
      textFormat: Text.PlainText
      font: declared.font
    }
  }

  Component {
    id: plainTextComponent
    PlainText {}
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

  // The image names ("declared", "late-rich", ...) from "Cannot open" lines,
  // each once, in order of first appearance.
  function imageLoads() {
    var names = []
    var re = /Cannot open: file:\/\/\/nonexistent-([A-Za-z0-9-]+)\.png/
    var lines = readLog().split("\n")
    for (var i = 0; i < lines.length; i++) {
      var m = re.exec(lines[i])
      if (m && names.indexOf(m[1]) === -1)
        names.push(m[1])
      else if (!m && lines[i].indexOf("Cannot open") !== -1)
        names.push("unrecognised: " + lines[i].trim())
    }
    return names
  }

  // The element is plain and shows `text` exactly as a PlainText Text would.
  function assertShowsLiterally(item, label) {
    Assert.equal(item.textFormat, Text.PlainText, label + ": textFormat")
    reference.text = item.text
    Assert.equal(item.lineCount, 1, label + ": lineCount")
    Assert.equal(item.implicitWidth, reference.implicitWidth, label + ": implicitWidth of the literal text")
    Assert.equal(item.implicitHeight, reference.implicitHeight, label + ": implicitHeight of the literal text")
  }

  function test_declared() {
    assertShowsLiterally(declared, "declared RichText")
  }

  function test_bound() {
    assertShowsLiterally(bound, "bound to RichText")
  }

  // The guard's assignment replaces the binding, so a later change of the
  // source can't bring rich text back.
  function test_bound_source_changes() {
    for (var i = 0; i < formats.length; i++) {
      root.boundFormat = formats[i].value
      assertShowsLiterally(bound, "bound source changed to " + formats[i].name)
    }
  }

  function test_assigned_later() {
    for (var i = 0; i < formats.length; i++) {
      assigned.text = root.markup("late-" + formats[i].name)
      assigned.textFormat = formats[i].value
      assertShowsLiterally(assigned, "assigned " + formats[i].name)
    }
  }

  function test_created_with_rich_format() {
    var item = plainTextComponent.createObject(dynamicHost, {
      textFormat: Text.RichText,
      text: root.markup("created")
    })
    Assert.ok(item, "created a PlainText")
    assertShowsLiterally(item, "created with RichText")
    item.text = root.markup("late-created")
    item.textFormat = Text.RichText
    assertShowsLiterally(item, "created, then assigned RichText")
  }

  // Wait a few frames so every case has been laid out and painted, then look
  // for image loads in the log. Only the known late-assignment gap may show.
  function test_no_image_load_attempted(done) {
    delay(150, done, function () {
      var unexpected = imageLoads().filter(function (name) {
        return name.indexOf("late-") !== 0
      })
      Assert.deepEqual(unexpected, [], "PlainText tried to load an image (\"Cannot open\" in the log)")
      done()
    })
  }

  // The known gap above, pinned. If this fails because nothing leaks any
  // more, PlainText closes the gap: drop the "late-" exception from
  // test_no_image_load_attempted and this test.
  function test_late_assignment_known_gap() {
    var late = imageLoads().filter(function (name) {
      return name.indexOf("late-") === 0
    })
    Assert.ok(late.indexOf("late-rich") !== -1,
      "assigning RichText to a complete PlainText no longer tries the image: the known gap is closed, tighten this test (late loads: "
      + JSON.stringify(late) + ")")
  }

  // Positive control: rich text with a missing image does log "Cannot open",
  // so the checks above can't pass just because Qt stopped logging it. This
  // leaves one expected "Cannot open: ...nonexistent-control.png" warning in
  // the log the runner prints.
  function test_log_check_sees_image_loads(done) {
    var control = Qt.createQmlObject(
      "import QtQuick; Text { textFormat: Text.RichText }", dynamicHost, "control")
    control.text = root.markup("control")
    Assert.ok(control.implicitWidth >= 0)
    waitFor(function () {
      return imageLoads().indexOf("control") !== -1
    }, done, function () {
      control.destroy()
      done()
    })
  }
}
