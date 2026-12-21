import QtQuick

// Base type for QML tests run by tools/run-qml-test.sh.
//
// Every function whose name starts with `test_` is a test, run in declaration
// order (or set `tests` to an explicit list of function names). A test that
// takes one argument is async: it gets a `done` callback and passes when
// `done()` is called, fails on `done(error)`, and fails if neither happens
// within `timeout` ms. A test that takes no arguments passes unless it throws.
//
// Every async path must go through the helpers below: `delay(ms, done, fn)`
// for "later", `waitFor(predicate, done, then)` for "once X is true", and
// `guard(done, fn)` around any other callback (signal handlers, your own
// Timers, Promise then/catch callbacks: `p.then(guard(done, function (v) {
// ... done() }))`, since a throw there only rejects the promise and is never
// seen otherwise). An exception in an unguarded callback can't be caught here; the
// runner still fails the file when it sees the uncaught error in the log, but
// it can't attribute it to a test, and if the run has already quit when the
// callback would fire, it never runs at all.
//
// Anything that happens after a test has ended is reported against that test:
// calling done() twice, or an error after done() (in the test body, a guarded
// callback or a delay()). Before finishing, the case waits up to `finishGrace`
// ms for its pending delay() callbacks, so they can't be skipped by quitting.
//
// Hooks you may override: initTestCase(), init(), cleanup(), cleanupTestCase().
//
// Output protocol, one line each:
//   QMLTEST START <name>
//   QMLTEST PASS <name>
//   QMLTEST FAIL <name>: <message>
//   QMLTEST DONE
Item {
  id: testCase

  // Explicit test order: function names. Empty = every test_* function.
  property var tests: []
  // Per-test timeout for async tests, in ms.
  property int timeout: 5000
  // How long to wait at the end for pending delay() callbacks, in ms.
  property int finishGrace: 2000

  readonly property alias passed: internal.passed
  readonly property alias failed: internal.failed
  signal finished()

  function initTestCase() {}
  function init() {}
  function cleanup() {}
  function cleanupTestCase() {}

  // Wraps a callback so that an exception inside it fails the test that
  // `done` belongs to (or is reported as a late error once it has ended).
  function guard(done, fn) {
    return function () {
      try {
        return fn.apply(this, arguments)
      } catch (e) {
        done(e)
      }
    }
  }

  // Calls fn (guarded) after `ms` milliseconds. It runs even if the test has
  // already ended, so errors in it are still reported.
  function delay(ms, done, fn) {
    var t = timerComponent.createObject(testCase, { interval: Math.max(0, ms), repeat: false })
    internal.pendingDelays++
    t.triggered.connect(function () {
      internal.pendingDelays--
      t.destroy()
      guard(done, fn)()
    })
    t.start()
  }

  // Polls `predicate` every 20 ms; once it is true calls `then` (guarded),
  // or done() when `then` is omitted. Polling stops when the test ends.
  // The test's timeout still applies.
  function waitFor(predicate, done, then) {
    var token = internal.token
    internal.waitingFor = true
    var t = timerComponent.createObject(testCase, { interval: 20, repeat: true })
    var check = function () {
      if (token !== internal.token) {
        t.destroy()
        return
      }
      var ready = false
      try {
        ready = predicate()
      } catch (e) {
        t.destroy()
        done(e)
        return
      }
      if (!ready)
        return
      t.destroy()
      internal.waitingFor = false
      if (then)
        guard(done, then)()
      else
        done()
    }
    t.triggered.connect(check)
    t.start()
  }

  function run() {
    var names = []
    if (tests && tests.length) {
      names = tests.slice()
    } else {
      for (var key in testCase) {
        if (key.indexOf("test_") === 0 && typeof testCase[key] === "function")
          names.push(key)
      }
    }
    internal.queue = names
    internal.index = -1
    try {
      initTestCase()
    } catch (e) {
      _emit("FAIL initTestCase: " + _describe(e))
      internal.failed++
      _finish()
      return
    }
    Qt.callLater(_next)
  }

  function _describe(error) {
    if (error === undefined || error === null)
      return "failed"
    var text
    if (typeof error === "object" && error.message !== undefined)
      text = String(error.message)
    else
      text = String(error)
    // Point at the first stack frame outside the harness, if there is one.
    if (typeof error === "object" && error.stack) {
      var frames = String(error.stack).split("\n")
      for (var i = 0; i < frames.length; i++) {
        var f = frames[i]
        if (f && f.indexOf("Assert.js") === -1 && f.indexOf("TestCase.qml") === -1) {
          text += " (at " + f.replace(/^[^@]*@/, "").replace(/^.*\//, "") + ")"
          break
        }
      }
    }
    return text.replace(/\s*\n\s*/g, " | ")
  }

  function _emit(line) {
    console.log("QMLTEST " + String(line).replace(/\s*\n\s*/g, " | "))
  }

  function _displayName(name) {
    return name.indexOf("test_") === 0 ? name.substring(5) : name
  }

  function _next() {
    internal.index++
    if (internal.index >= internal.queue.length) {
      _finish()
      return
    }
    var name = internal.queue[internal.index]
    internal.token++
    var token = internal.token
    internal.names[token] = _displayName(name)
    internal.current = name
    internal.settled = false
    internal.waitingFor = false
    _emit("START " + internal.names[token])

    var fn = testCase[name]
    if (typeof fn !== "function") {
      _settle(token, "no test function named " + name)
      return
    }
    try {
      init()
    } catch (e) {
      _settle(token, "init: " + _describe(e))
      return
    }
    if (fn.length > 0) {
      var done = function (error) {
        _settle(token, error === undefined || error === null ? null : _describe(error), true)
      }
      timer.interval = timeout
      timer.restart()
      try {
        fn.call(testCase, done)
      } catch (e) {
        _settle(token, _describe(e))
      }
    } else {
      try {
        fn.call(testCase)
        _settle(token, null)
      } catch (e) {
        _settle(token, _describe(e))
      }
    }
  }

  // `fromDone` marks calls through the test's done callback.
  function _settle(token, error, fromDone) {
    if (token !== internal.token || internal.settled) {
      // The test has already ended: a second done() or an error after done()
      // must not vanish, so report it against that test.
      var name = internal.names[token] || "?"
      internal.failed++
      if (error)
        _emit("FAIL " + name + ": error after the test ended: " + error)
      else if (fromDone)
        _emit("FAIL " + name + ": done() called after the test had already ended (a second done(), or done() after its timeout)")
      else
        _emit("FAIL " + name + ": settled again after the test ended")
      return
    }
    internal.settled = true
    internal.waitingFor = false
    timer.stop()
    try {
      cleanup()
    } catch (e) {
      if (!error)
        error = "cleanup: " + _describe(e)
    }
    var label = internal.names[token]
    if (error) {
      internal.failed++
      _emit("FAIL " + label + ": " + error)
    } else {
      internal.passed++
      _emit("PASS " + label)
    }
    // Stop the finished test's waitFor() polling before the next one starts.
    internal.token++
    Qt.callLater(_next)
  }

  function _finish() {
    if (internal.pendingDelays > 0 && !internal.graceStarted) {
      internal.graceStarted = true
      internal.graceLeft = finishGrace
      graceTimer.start()
      return
    }
    graceTimer.stop()
    if (internal.pendingDelays > 0) {
      internal.failed++
      _emit("FAIL " + _displayName(internal.current) + ": " + internal.pendingDelays
        + " delay() callback(s) still pending " + finishGrace + " ms after the last test")
    }
    try {
      cleanupTestCase()
    } catch (e) {
      internal.failed++
      _emit("FAIL cleanupTestCase: " + _describe(e))
    }
    _emit("DONE")
    finished()
    Qt.callLater(Qt.quit)
  }

  QtObject {
    id: internal
    property var queue: []
    property int index: -1
    property int token: 0
    property var names: ({})
    property string current: ""
    property bool settled: true
    property bool waitingFor: false
    property int pendingDelays: 0
    property bool graceStarted: false
    property int graceLeft: 0
    property int passed: 0
    property int failed: 0
  }

  Timer {
    id: timer
    repeat: false
    onTriggered: testCase._settle(internal.token,
      "timed out after " + testCase.timeout + " ms"
      + (internal.waitingFor ? " in waitFor()" : " (done() was never called)"))
  }

  Timer {
    id: graceTimer
    interval: 20
    repeat: true
    onTriggered: {
      internal.graceLeft -= interval
      if (internal.pendingDelays === 0 || internal.graceLeft <= 0)
        testCase._finish()
    }
  }

  Component {
    id: timerComponent
    Timer {}
  }
}
