import QtQuick
import "../.."

// The Service every QML test creates. Tests must never start real desktop
// commands (omarchy-notification-send, uwsm-app, xdg-open, ...), so the
// default launcher doesn't launch: it throws. tools/run-qml-test.sh fails a
// file on any uncaught JS error, so a test that makes the Service launch
// something without passing a `launcher` of its own fails. A test that
// expects launches passes a recording launcher to createObject().
Service {
  launcher: function (argv) {
    throw new Error("unexpected launch in a test (pass a launcher): " + JSON.stringify(argv))
  }
}
