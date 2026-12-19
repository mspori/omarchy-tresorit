// Tests for tools/lint-i18n.js, on in-memory fixtures.
"use strict";

var assert = require("assert");
var path = require("path");
var L = require(path.join(__dirname, "..", "..", "tools", "lint-i18n.js"));

function catalog(obj) {
  return JSON.stringify(obj, null, 2);
}

function run(input) {
  return L.lint({
    catalogs: input.catalogs || { "en.json": catalog(input.en || {}) },
    sources: input.sources || {},
    dynamicKeys: input.dynamicKeys || "",
    helperKeys: input.helperKeys || null,
  });
}

function hasError(result, fragment) {
  return result.errors.some(function (e) { return e.indexOf(fragment) >= 0; });
}

var tests = [];
function test(name, fn) { tests.push([name, fn]); }

// --- clean tree --------------------------------------------------------------

test("clean catalog and code pass", function () {
  var r = run({
    en: {
      "hero.title": "Tresorit",
      "phase.syncing": { one: "Syncing %1 file", other: "Syncing %1 files" },
    },
    sources: {
      "Panel.qml": 'Text { text: strings.t("hero.title") }\n' +
        'Text { text: root.strings.tn("phase.syncing", n).arg(n) }\n',
    },
  });
  assert.deepStrictEqual(r.errors, []);
  assert.deepStrictEqual(r.warnings, []);
});

// --- missing / unused keys -------------------------------------------------

test("key used in code but missing from en.json", function () {
  var r = run({
    en: { "hero.title": "Tresorit" },
    sources: { "ui/Hero.qml": 'Text {\n  text: strings.t("hero.title")\n  t2: strings.t("hero.missing")\n}' },
  });
  assert.ok(hasError(r, 'ui/Hero.qml:3: key "hero.missing" is missing from en.json'), r.errors.join("\n"));
  assert.strictEqual(r.errors.length, 1);
});

test("unused key is reported", function () {
  var r = run({ en: { "hero.title": "Tresorit", "tabs.old": "Old" }, sources: { "a.qml": 'strings.t("hero.title")' } });
  assert.ok(hasError(r, "en.json: tabs.old: not used"), r.errors.join("\n"));
  assert.strictEqual(r.errors.length, 1);
});

test("dynamic-keys allowlist covers exact keys and prefix wildcards", function () {
  var r = run({
    en: { "phase.idle": "Up to date", "phase.stopped": "Paused", "hero.title": "Tresorit" },
    dynamicKeys: "# comment\nphase.*\n\nhero.title  # seeded\n",
  });
  assert.deepStrictEqual(r.errors, []);
});

test("stale allowlist lines are warnings, not errors", function () {
  var r = run({
    en: { "hero.title": "Tresorit" },
    sources: { "a.qml": 'strings.t("hero.title")' },
    dynamicKeys: "hero.title\nnothing.*\n",
  });
  assert.deepStrictEqual(r.errors, []);
  assert.strictEqual(r.warnings.length, 2);
  assert.ok(r.warnings[0].indexOf("now used as a literal key") >= 0);
  assert.ok(r.warnings[1].indexOf("matches no key") >= 0);
});

test("runtime-built key needs an allowlist prefix", function () {
  var en = { "phase.idle": "Up to date" };
  var src = { "a.qml": 'text: strings.t("phase." + service.phase)\nx: strings.t(`tooltip.${s}`)' };
  var r = run({ en: en, sources: src });
  assert.ok(hasError(r, 'a.qml:1: key built at runtime from "phase."'), r.errors.join("\n"));
  assert.ok(hasError(r, 'a.qml:2: key built at runtime from "tooltip."'), r.errors.join("\n"));
  r = run({ en: en, sources: src, dynamicKeys: "phase.*\ntooltip.*" });
  assert.deepStrictEqual(r.errors, []);
});

test("helper message keys must exist and count as used", function () {
  var r = run({
    en: { "error.cli.notLoggedIn": "You're signed out" },
    helperKeys: ["error.cli.notLoggedIn", "error.plugin.timeout"],
  });
  assert.ok(hasError(r, 'helper.py --list-message-keys: key "error.plugin.timeout" is missing'), r.errors.join("\n"));
  assert.strictEqual(r.errors.length, 1);
});

// --- scanning ----------------------------------------------------------------

test("scanner finds call styles and skips comments and Omarchy's catalog", function () {
  var src = [
    '// strings.t("in.lineComment")',
    '/* strings.t("in.blockComment") */',
    'var a = t("bare.t"), b = tn("bare.tn", 2), c = tr(\'bare.tr\'), d = qsTr("bare.qsTr")',
    'Commons.I18n.t("omarchy.key")',
    'split("x"); format("y")',
    'url: "https://example.com"; strings.t( "after.url" , "fallback")',
    'function t(key) { return key }',
  ].join("\n");
  var found = L.extractKeys(src, "f.js").uses.map(function (u) { return u.key + ":" + u.kind + ":" + u.line; });
  assert.deepStrictEqual(found, [
    "bare.t:t:3", "bare.tn:tn:3", "bare.tr:t:3", "bare.qsTr:t:3", "after.url:t:6",
  ]);
});

test("t() on a plural and tn() on a plain string are errors", function () {
  var r = run({
    en: { "a.plain": "Plain", "a.plural": { one: "%1 x", other: "%1 xs" } },
    sources: { "a.qml": 'strings.tn("a.plain", 1)\nstrings.t("a.plural")' },
  });
  assert.ok(hasError(r, "a.qml:1: tn() on \"a.plain\""), r.errors.join("\n"));
  assert.ok(hasError(r, "a.qml:2: t() on plural entry \"a.plural\""), r.errors.join("\n"));
});

// --- catalog shape ---------------------------------------------------------

test("invalid JSON and non-object catalogs", function () {
  assert.ok(hasError(run({ catalogs: { "en.json": "{ nope" } }), "en.json: invalid JSON"));
  assert.ok(hasError(run({ catalogs: { "en.json": "[]" } }), "en.json: must be a JSON object"));
  assert.ok(hasError(run({ catalogs: {} }), "i18n/en.json is missing"));
});

test("duplicate keys, empty values and nesting", function () {
  var r = run({
    catalogs: { "en.json": '{ "a.b": "One", "a.b": "Two", "a.empty": "  ", "a.nested": { "x": { "y": "z" } }, "a.list": ["x"] }' },
    dynamicKeys: "a.*",
  });
  assert.ok(hasError(r, 'duplicate key "a.b"'), r.errors.join("\n"));
  assert.ok(hasError(r, "a.empty: empty string"));
  assert.ok(hasError(r, 'a.nested: unknown plural form "x"'));
  assert.ok(hasError(r, "a.list: value must be a string or a plural object"));
});

test("bad plurals: missing other, missing one in en, empty form, unknown form", function () {
  var r = run({
    en: {
      "p.noOther": { one: "%1 file" },
      "p.noOne": { other: "%1 files" },
      "p.emptyForm": { one: "", other: "%1 files" },
      "p.badForm": { one: "%1 file", other: "%1 files", plural: "%1 files" },
    },
    dynamicKeys: "p.*",
  });
  assert.ok(hasError(r, 'p.noOther: plural entry needs an "other" form'), r.errors.join("\n"));
  assert.ok(hasError(r, 'p.noOne: plural entry in en.json needs a "one" form'));
  assert.ok(hasError(r, "p.emptyForm.one: must be a non-empty string"));
  assert.ok(hasError(r, 'p.badForm: unknown plural form "plural"'));
  assert.strictEqual(r.errors.length, 4, r.errors.join("\n"));
});

test("translations need only other, and may use few/many", function () {
  var r = run({
    catalogs: {
      "en.json": catalog({ "p.files": { one: "%1 file", other: "%1 files" } }),
      "ja.json": catalog({ "p.files": { other: "%1 ファイル" } }),
      "ru.json": catalog({ "p.files": { one: "%1 файл", few: "%1 файла", many: "%1 файлов", other: "%1 файла" } }),
    },
    dynamicKeys: "p.*",
  });
  assert.deepStrictEqual(r.errors, []);
});

// --- placeholders ------------------------------------------------------------

test("placeholder mismatch between plural forms", function () {
  var r = run({ en: { "p.x": { one: "One file", other: "%1 files" } }, dynamicKeys: "p.*" });
  assert.ok(hasError(r, "p.x: placeholders differ between plural forms (one: none, other: %1)"), r.errors.join("\n"));
});

test("placeholders must not have gaps", function () {
  var r = run({ en: { "p.x": "%1 of %3" }, dynamicKeys: "p.*" });
  assert.ok(hasError(r, "p.x: placeholders must run %1…%2 without gaps (found %1 %3)"), r.errors.join("\n"));
});

test("translation placeholders, kind and keys must match en.json", function () {
  var r = run({
    catalogs: {
      "en.json": catalog({ "a.s": "%1 of %2", "a.p": { one: "%1 file", other: "%1 files" } }),
      "de.json": catalog({ "a.s": "%1", "a.p": "Dateien", "a.extra": "Extra" }),
    },
    dynamicKeys: "a.*",
  });
  assert.ok(hasError(r, "de.json: a.s: placeholders %1 don't match en.json (%1 %2)"), r.errors.join("\n"));
  assert.ok(hasError(r, "de.json: a.p: is a plain string but en.json has a plural"));
  assert.ok(hasError(r, "de.json: a.extra: not in en.json"));
});

test("placeholders() collects distinct numbers in order", function () {
  assert.deepStrictEqual(L.placeholders("%2 and %1 and %1"), [1, 2]);
  assert.deepStrictEqual(L.placeholders("none"), []);
});

// --- review r1: calls the scanner used to skip ------------------------------

test("plural(fn, key, count) is checked even under an allowlist wildcard", function () {
  var en = { "time.minutesAgo": { one: "%1 minute ago", other: "%1 minutes ago" } };
  var src = { "Model.js": 'function ago(trn, fmt, n) {\n  return plural(trn, "time.minutesAgoTypo", 3, fmt)\n}' };
  var r = run({ en: en, sources: src, dynamicKeys: "time.*" });
  assert.ok(hasError(r, 'Model.js:2: key "time.minutesAgoTypo" is missing from en.json'), r.errors.join("\n"));
  r = run({ en: en, sources: { "Model.js": 'Model.plural(trn, "time.minutesAgo", n, fmt)' } });
  assert.deepStrictEqual(r.errors, []);
  r = run({ en: { "a.b": "Plain" }, sources: { "Model.js": 'plural(trn, "a.b", n)' } });
  assert.ok(hasError(r, 'tn() on "a.b"'), r.errors.join("\n"));
});

test("every literal value of the key argument is a use (?:, ||, grouping)", function () {
  var r = run({
    en: { "tresor.stopSync": "Stop syncing" },
    sources: { "a.qml": 'tr(s.synced ? "tresor.stopSync" : "tresor.startSyncTypo")\nstrings.t(k || ("action.fallbackTypo"))' },
  });
  assert.ok(hasError(r, 'a.qml:1: key "tresor.startSyncTypo" is missing'), r.errors.join("\n"));
  assert.ok(hasError(r, 'a.qml:2: key "action.fallbackTypo" is missing'), r.errors.join("\n"));
  assert.strictEqual(r.errors.length, 2, r.errors.join("\n"));
});

test("comparisons, nested calls and suffixes in the key argument aren't keys", function () {
  var found = L.extractKeys(
    't(mode == "compact" ? "x.short" : "x.long")\n' +
    't(keyFor("inner"))\n' +
    't(prefix + "suffix")\n' +
    't("x.a" === k ? "x.b" : "x.c")\n' +
    't("x.d".toLowerCase())', "f.js").uses.map(function (u) { return u.key; });
  assert.deepStrictEqual(found, ["x.short", "x.long", "x.b", "x.c"]);
});

test("any receiver counts except Omarchy's I18n", function () {
  var found = L.extractKeys(
    'deps.tr("a.one"); opts.trn("a.two", n); root.strings.t("a.three")\n' +
    'Commons.I18n.t("omarchy.x"); I18n.tr("omarchy.y"); obj . t ("a.four")', "f.js").uses
    .map(function (u) { return u.key + ":" + u.kind; });
  assert.deepStrictEqual(found, ["a.one:t", "a.two:tn", "a.three:t", "a.four:t"]);
});

test("safety net: key-shaped literals anywhere must exist, even under a wildcard", function () {
  var r = run({
    en: { "phase.idle": "Up to date", "tooltip.idle": "Up to date" },
    sources: { "Model.js": 'var PHASE_KEYS = { idle: "phase.idle", stopped: "phase.stoped" }\nvar other = "not.a.namespace"\nvar s = "tooltip.idel"\nvar p = "tooltip." + status' },
    dynamicKeys: "tooltip.*",
  });
  assert.ok(hasError(r, 'Model.js:1: string "phase.stoped" looks like a catalog key but is missing'), r.errors.join("\n"));
  assert.ok(hasError(r, 'Model.js:3: string "tooltip.idel" looks like a catalog key but is missing'), r.errors.join("\n"));
  // phase.idle counts as used; tooltip.idle and the "tooltip." prefix are covered by tooltip.*
  assert.strictEqual(r.errors.length, 2, r.errors.join("\n"));
});

test("safety net: a typo in a key table fails while phase.* is allowlisted", function () {
  var r = run({
    en: { "phase.idle": "Up to date", "phase.stopped": "Paused" },
    sources: { "Model.js": 'var PHASE_KEYS = { idle: "phase.idel", stopped: "phase.stopped" }' },
    dynamicKeys: "phase.*",
  });
  assert.ok(hasError(r, 'Model.js:1: string "phase.idel" looks like a catalog key but is missing'), r.errors.join("\n"));
  assert.strictEqual(r.errors.length, 1, r.errors.join("\n"));
});

test("safety net doesn't double-report a missing key used in a call", function () {
  var r = run({ en: { "a.b": "x" }, sources: { "a.qml": 'strings.t("tresor.nope"); strings.t("a.b")' } });
  assert.strictEqual(r.errors.length, 1, r.errors.join("\n"));
});

test("stale allowlist: exact seeded keys and fully used wildcards warn", function () {
  var r = run({
    en: { "time.justNow": "Just now", "time.daysAgo": { one: "%1 day ago", other: "%1 days ago" }, "phase.idle": "Up" },
    sources: { "M.js": 'strings.t("time.justNow"); strings.tn("time.daysAgo", n); var k = "phase.idle"' },
    dynamicKeys: "time.justNow\ntime.daysAgo\nphase.*\n",
  });
  assert.deepStrictEqual(r.errors, []);
  assert.strictEqual(r.warnings.length, 3, r.warnings.join("\n"));
  assert.ok(r.warnings[2].indexOf("only matches keys the code already uses") >= 0, r.warnings[2]);
});

test("regex literals don't swallow the rest of the line", function () {
  var found = L.extractKeys(
    'var re = /a\\/\\//; t("x.one")\n' +
    'var q = /["\']/g.test(s) && t("x.two")\n' +
    'var d = n / 2; t("x.three") / 4', "f.js").uses.map(function (u) { return u.key; });
  assert.deepStrictEqual(found, ["x.one", "x.two", "x.three"]);
});

test("escapes in keys decode, including \\uXXXX and \\u{…}", function () {
  var found = L.extractKeys('t("hero.\\u0074itle"); t(\'a.\\u{62}\'); t("a.\\x63")', "f.js").uses
    .map(function (u) { return u.key; });
  assert.deepStrictEqual(found, ["hero.title", "a.b", "a.c"]);
});

test("%L1 counts as a placeholder", function () {
  assert.deepStrictEqual(L.placeholders("%L1 of %2"), [1, 2]);
  var r = run({ en: { "p.x": { one: "%L1 file", other: "%L1 files" }, "p.y": "%L2 only" }, dynamicKeys: "p.*" });
  assert.ok(hasError(r, "p.y: placeholders must run %1…%1 without gaps (found %2)"), r.errors.join("\n"));
  assert.strictEqual(r.errors.length, 1, r.errors.join("\n"));
  r = run({ en: { "p.x": { one: "One file", other: "%L1 files" } }, dynamicKeys: "p.*" });
  assert.ok(hasError(r, "placeholders differ between plural forms"), r.errors.join("\n"));
});

// --- helper.py ---------------------------------------------------------------

function withHelper(script, fn) {
  var fs = require("fs");
  var os = require("os");
  var dir = fs.mkdtempSync(path.join(os.tmpdir(), "lint-i18n-"));
  try {
    if (script !== null) fs.writeFileSync(path.join(dir, "helper.py"), script);
    fn(dir);
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
}

test("helper: no helper.py means no helper keys", function () {
  withHelper(null, function (dir) {
    assert.strictEqual(L.helperMessageKeys(dir), null);
  });
});

test("helper: package without helper.py fails loudly", function () {
  withHelper(null, function (dir) {
    var fs = require("fs");
    fs.mkdirSync(path.join(dir, "tresorit_helper"));
    fs.writeFileSync(path.join(dir, "tresorit_helper", "main.py"), "");
    assert.throws(function () { L.helperMessageKeys(dir); }, /helper\.py doesn't/);
  });
});

test("helper: stub keys are read, one per line, without a grep for the flag", function () {
  // The flag only appears built from pieces, so a text search wouldn't find it.
  var stub = 'import sys\nassert sys.argv[1:] == ["--list-" + "message-keys"], sys.argv\n' +
    'print("error.cli.notLoggedIn")\nprint()\nprint("  error.plugin.timeout  ")\n';
  withHelper(stub, function (dir) {
    assert.deepStrictEqual(L.helperMessageKeys(dir), ["error.cli.notLoggedIn", "error.plugin.timeout"]);
  });
});

test("helper: crash, non-zero exit and timeout fail loudly", function () {
  withHelper('raise SystemExit("unknown option")\n', function (dir) {
    assert.throws(function () { L.helperMessageKeys(dir); }, /failed \(exit 1\):\nunknown option/);
  });
  withHelper('import sys\nsys.exit(2)\n', function (dir) {
    assert.throws(function () { L.helperMessageKeys(dir); }, /failed \(exit 2\)/);
  });
  withHelper('raise RuntimeError("boom")\n', function (dir) {
    assert.throws(function () { L.helperMessageKeys(dir); }, /RuntimeError: boom/);
  });
  withHelper('import time\ntime.sleep(10)\n', function (dir) {
    assert.throws(function () { L.helperMessageKeys(dir, { timeout: 300 }); }, /timed out after 300 ms/);
  });
});

// --- the real tree -----------------------------------------------------------

test("shipped en.json is a valid catalog", function () {
  var fs = require("fs");
  var text = fs.readFileSync(path.join(__dirname, "..", "..", "i18n", "en.json"), "utf8");
  var r = L.checkCatalog("en.json", text, "en");
  assert.deepStrictEqual(r.problems, []);
});

var failed = 0;
tests.forEach(function (t) {
  try {
    t[1]();
  } catch (e) {
    failed++;
    console.error("FAIL " + t[0] + "\n  " + (e && e.stack ? e.stack.split("\n").slice(0, 3).join("\n  ") : e));
  }
});
if (failed) {
  console.error(failed + " of " + tests.length + " tests failed");
  process.exit(1);
}
console.log(tests.length + " tests passed");
