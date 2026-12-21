import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons as Commons
import "../Model.js" as Model

// The system folder chooser for a custom sync folder (contracts §14),
// non-visual. pick(row, syncRoot) runs
//
//   zenity --file-selection --directory --title=<Choose the folder for NAME's files>
//          --filename=<start>/
//
// as an argument list, never through a shell. The start folder is the one
// the tresor syncs to, else its remembered folder while usable, else the
// sync root, else $HOME (Model.pickerStartFolder). Zenity needs the keyboard,
// so the host closes the panel before pick() and reopens it after one of the
// signals below (see PanelContent.requestPicker / restoreFocus).
//
//   picked(tresorId, path)     exit 0 with an absolute path on stdout
//   cancelled(tresorId)        exit 1 (Cancel, Esc, window closed): silent
//   failed(tresorId, detail)   anything else: another exit code (5 is
//                              Zenity's timeout), no usable path, or the
//                              command couldn't start; detail is stderr or
//                              "exit N", for logs only
//
// Exactly one of them follows each pick() that returned true. One picker
// runs at a time: pick() while one is open returns false and does nothing.
Item {
  id: root

  visible: false

  // A Commons.Translations, for the window title.
  property var strings: null
  // The program and any leading arguments. Tests point it at a fake script;
  // the Zenity arguments are appended.
  property var program: ["zenity"]
  property string home: Quickshell.env("HOME") || ""

  readonly property bool running: _tresorId !== ""
  // The last command run, for tests.
  readonly property var lastCommand: _command

  signal picked(string tresorId, string path)
  signal cancelled(string tresorId)
  signal failed(string tresorId, string detail)

  property string _tresorId: ""
  property var _command: []
  property var _exitCode: null
  property bool _stdoutDone: false
  property bool _stderrDone: false

  function title(name) {
    var template = strings ? strings.t("tresor.pickerTitle") : ""
    if (typeof template !== "string" || template === "" || template === "tresor.pickerTitle")
      template = "Choose the folder for %1's files"
    return template.arg(String(name || ""))
  }

  // row: a §4 tresor row (id, name, synced, syncPath, linkedPath,
  // linkedPathUsable). Returns whether the chooser started.
  function pick(row, syncRoot) {
    if (running || !row || String(row.id || "") === "") return false
    var start = Model.pickerStartFolder(row, syncRoot, home)
    // A QML list arrives as a list wrapper, not a JS array.
    var command = (typeof program === "string" ? [program] : Array.prototype.slice.call(program || [])).map(String)
    if (command.length === 0) return false
    command = command.concat(["--file-selection", "--directory", "--title=" + title(row.name)])
    if (start !== "") command.push("--filename=" + start)
    _command = command
    _exitCode = null
    _stdoutDone = false
    _stderrDone = false
    _tresorId = String(row.id)
    process.command = command
    process.running = true
    return true
  }

  // The chooser's output is complete once it has exited and both streams
  // have ended; they arrive in no fixed order.
  function _finishIfDone() {
    if (_tresorId === "" || _exitCode === null || !_stdoutDone || !_stderrDone) return
    var id = _tresorId
    var code = _exitCode
    var out = String(stdoutCollector.text || "")
    var err = String(stderrCollector.text || "").trim()
    _tresorId = ""
    _exitCode = null
    if (code === 1) {
      cancelled(id)
      return
    }
    // Zenity ends the path with one newline; a folder name may hold others.
    var path = out.replace(/\r?\n$/, "")
    // U+FFFD means the name wasn't valid UTF-8: passing it on would create a
    // wrongly named folder. "//" would strip down to an empty path, which the
    // service reads as "use the default folder".
    var clean = path.replace(/\/+$/, "")
    if (clean === "" && path.charAt(0) === "/") clean = path === "/" ? "/" : ""
    if (code === 0 && clean !== "" && clean.charAt(0) === "/" && clean.indexOf("\n") < 0 && clean.indexOf("\uFFFD") < 0) {
      picked(id, clean)
      return
    }
    failed(id, err !== "" ? err : code === 0 ? "no folder in the output" : "exit " + code)
  }

  Process {
    id: process
    running: false
    command: []
    stdout: StdioCollector {
      id: stdoutCollector
      waitForEnd: true
      onStreamFinished: {
        root._stdoutDone = true
        root._finishIfDone()
      }
    }
    stderr: StdioCollector {
      id: stderrCollector
      waitForEnd: true
      onStreamFinished: {
        root._stderrDone = true
        root._finishIfDone()
      }
    }
    onExited: function(exitCode) {
      root._exitCode = exitCode
      root._finishIfDone()
    }
    // A command that can't start never exits and has no streams.
    onRunningChanged: if (!running && root._tresorId !== "") startCheck.restart()
  }

  // Streams can end a little after the exit; give them a moment, then treat
  // what is missing as ended (also covers a command that never started).
  Timer {
    id: startCheck
    interval: 500
    onTriggered: {
      if (root._tresorId === "" || process.running) return
      if (root._exitCode === null) root._exitCode = -1
      root._stdoutDone = true
      root._stderrDone = true
      root._finishIfDone()
    }
  }
}
