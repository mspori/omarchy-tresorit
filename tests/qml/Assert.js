.pragma library

// Tiny assertions for QML tests run by tools/run-qml-test.sh.
// Each helper throws an Error with a readable message; TestCase.qml catches
// it and reports the test as failed.
//
//   import "Assert.js" as Assert
//   Assert.equal(model.count, 2, "two rows")
//   Assert.ok(service.running)
//   Assert.deepEqual(rows, [{ id: "1" }])

function format(value) {
  if (value === undefined)
    return "undefined"
  if (typeof value === "function")
    return "function " + (value.name || "(anonymous)")
  if (typeof value === "string")
    return JSON.stringify(value)
  try {
    var json = JSON.stringify(value)
    if (json !== undefined)
      return json
  } catch (e) {
    // cyclic or a QObject: fall through
  }
  return String(value)
}

function _fail(message, detail) {
  throw new Error(message ? message + ": " + detail : detail)
}

function fail(message) {
  throw new Error(message || "failed")
}

function ok(value, message) {
  if (!value)
    _fail(message, "expected a truthy value, got " + format(value))
}

function equal(actual, expected, message) {
  if (actual !== expected)
    _fail(message, "expected " + format(expected) + ", got " + format(actual))
}

function notEqual(actual, unexpected, message) {
  if (actual === unexpected)
    _fail(message, "expected anything but " + format(unexpected))
}

function _kind(value) {
  if (value === null)
    return "null"
  if (Array.isArray(value))
    return "array"
  return typeof value
}

// Returns "" when equal, otherwise a description of the first difference.
function _diff(actual, expected, path) {
  var ka = _kind(actual)
  var ke = _kind(expected)
  if (ka !== ke)
    return path + ": expected " + format(expected) + ", got " + format(actual)
  if (ka === "array") {
    if (actual.length !== expected.length)
      return path + ": expected length " + expected.length + ", got " + actual.length
        + " (" + format(actual) + ")"
    for (var i = 0; i < expected.length; i++) {
      var d = _diff(actual[i], expected[i], path + "[" + i + "]")
      if (d)
        return d
    }
    return ""
  }
  if (ka === "object") {
    var keys = {}
    var k
    for (k in expected)
      keys[k] = true
    for (k in actual)
      keys[k] = true
    for (k in keys) {
      if (!(k in actual))
        return path + "." + k + ": missing, expected " + format(expected[k])
      if (!(k in expected))
        return path + "." + k + ": unexpected " + format(actual[k])
      var dk = _diff(actual[k], expected[k], path + "." + k)
      if (dk)
        return dk
    }
    return ""
  }
  if (actual !== expected && !(actual !== actual && expected !== expected))
    return path + ": expected " + format(expected) + ", got " + format(actual)
  return ""
}

function deepEqual(actual, expected, message) {
  var d = _diff(actual, expected, "value")
  if (d)
    _fail(message, d)
}

// Calls fn and expects it to throw. With `pattern` (a string or RegExp), the
// error message must contain/match it. Returns the caught error.
function throws(fn, pattern, message) {
  try {
    fn()
  } catch (e) {
    var text = e && e.message !== undefined ? String(e.message) : String(e)
    if (pattern !== undefined) {
      var matched = pattern instanceof RegExp ? pattern.test(text) : text.indexOf(pattern) !== -1
      if (!matched)
        _fail(message, "expected an error matching " + format(String(pattern)) + ", got " + format(text))
    }
    return e
  }
  _fail(message, "expected an error, but nothing was thrown")
}
