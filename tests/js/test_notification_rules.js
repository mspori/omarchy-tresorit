// Node tests for ui/NotificationRules.js: node tests/js/test_notification_rules.js
const assert = require("assert")
const path = require("path")
const fs = require("fs")
const vm = require("vm")
const R = require(path.join(__dirname, "..", "..", "ui", "NotificationRules.js"))
const EN = require(path.join(__dirname, "..", "..", "i18n", "en.json"))

// The notification daemon's own body renderer (Omarchy shell), loaded into a
// sandbox with its QML-only ".pragma"/".import" lines dropped. null when the
// shell isn't installed.
function loadMarkup() {
  const dirs = []
  if (process.env.OMARCHY_PATH) dirs.push(path.join(process.env.OMARCHY_PATH, "shell", "plugins", "notifications"))
  dirs.push("/usr/share/omarchy/shell/plugins/notifications")
  for (const dir of dirs) {
    const markup = path.join(dir, "Markup.js")
    const security = path.join(dir, "Security.js")
    if (!fs.existsSync(markup) || !fs.existsSync(security)) continue
    const strip = function (file) {
      return fs.readFileSync(file, "utf8").replace(/^\.(pragma|import)\b.*$/gm, "")
    }
    const sec = vm.createContext({})
    vm.runInContext(strip(security), sec, { filename: security })
    const ctx = vm.createContext({ Security: sec })
    vm.runInContext(strip(markup), ctx, { filename: markup })
    return ctx
  }
  return null
}
const MARKUP = loadMarkup()

function snap(fields) {
  const s = { ok: true, installed: true, running: true, authenticated: true, restrictionState: "",
              tresors: [{ id: "Documents", synced: true, transfer: { status: "idle", filesLeft: 0, errors: 0 } }],
              totals: { errors: 0 } }
  for (const k in fields) s[k] = fields[k]
  return s
}

// Feeds snapshots in order; returns the event names fired per step.
function run(snaps, ctxs) {
  let memory = null
  return snaps.map(function (s, i) {
    const r = R.evaluate(memory, s, (ctxs && ctxs[i]) || { enabled: true })
    memory = r.memory
    return r.events.map(function (e) { return e.event })
  })
}

const tests = {
  first_snapshot_is_silent() {
    assert.deepStrictEqual(run([snap({ totals: { errors: 3 }, restrictionState: "Restricted" })]), [[]])
    assert.deepStrictEqual(run([snap({ authenticated: false })]), [[]])
  },
  errors_zero_to_some() {
    const r = run([snap(), snap({ totals: { errors: 2 } })])
    assert.deepStrictEqual(r, [[], ["syncErrors"]])
    const ev = R.evaluate(R.evaluate(null, snap(), {}).memory, snap({ totals: { errors: 2 } }), {}).events[0]
    assert.strictEqual(ev.count, 2)
  },
  errors_once_until_reset() {
    const r = run([snap(), snap({ totals: { errors: 2 } }), snap({ totals: { errors: 5 } }),
                   snap(), snap({ totals: { errors: 1 } })])
    assert.deepStrictEqual(r, [[], ["syncErrors"], [], [], ["syncErrors"]])
  },
  pause_resume_does_not_renotify() {
    const r = run([snap(), snap({ totals: { errors: 2 } }), snap({ running: false, totals: { errors: 0 } }),
                   snap({ totals: { errors: 2 } })])
    assert.deepStrictEqual(r, [[], ["syncErrors"], [], []])
  },
  restriction_becomes_non_normal() {
    const r = run([snap({ restrictionState: "Normal" }), snap({ restrictionState: "Expired" }),
                   snap({ restrictionState: "Locked" }), snap({ restrictionState: "" }),
                   snap({ restrictionState: "Locked" })])
    assert.deepStrictEqual(r, [[], ["restricted"], [], [], ["restricted"]])
  },
  signed_out_unexpectedly() {
    assert.deepStrictEqual(run([snap(), snap({ authenticated: false })]), [[], ["signedOut"]])
  },
  stopped_daemon_is_not_signed_out() {
    assert.deepStrictEqual(run([snap(), snap({ running: false, authenticated: false })]), [[], []])
  },
  signed_out_by_user_is_silent() {
    const r = run([snap(), snap({ authenticated: false }), snap(), snap({ authenticated: false })],
                  [{ enabled: true }, { enabled: true, userCaused: { signedOut: true } }, { enabled: true }, { enabled: true }])
    assert.deepStrictEqual(r, [[], [], [], ["signedOut"]])
  },
  setting_off_suppresses_and_does_not_fire_later() {
    const off = { enabled: false }
    const r = run([snap(), snap({ totals: { errors: 2 } }), snap({ totals: { errors: 2 } })],
                  [off, off, { enabled: true }])
    assert.deepStrictEqual(r, [[], [], []])
  },
  errors_hidden_keep_memory() {
    const e2 = snap({ totals: { errors: 2 } })
    const hidden = [
      snap({ ok: false }),
      snap({ tresors: [] }),
      snap({ tresors: [{ id: "Documents", synced: true, transfer: { status: "unknown", filesLeft: 0, errors: 0 } }] })
    ]
    hidden.forEach(function (h, i) {
      assert.deepStrictEqual(run([snap(), e2, h, e2]), [[], ["syncErrors"], [], []], "hidden case " + i)
    })
    // An unsynced tresor without transfers doesn't hide anything.
    const unsyncedOnly = snap({ tresors: [{ id: "Photos", synced: false, transfer: { status: "", filesLeft: 0, errors: 0 } }] })
    assert.deepStrictEqual(run([snap(), e2, unsyncedOnly, e2]), [[], ["syncErrors"], [], ["syncErrors"]])
    // Errors that do show are known even when rows are missing.
    assert.deepStrictEqual(run([snap(), snap({ ok: false, totals: { errors: 1 } })]), [[], ["syncErrors"]])
  },
  account_change_resets_errors() {
    const a = function (f) { const s = snap(f); s.accountKey = "A"; return s }
    const b = function (f) { const s = snap(f); s.accountKey = "B"; return s }
    const out = function (f) { return snap({ authenticated: false, accountKey: "" }) }
    // A's "already notified" doesn't hide B's errors: they notify at the switch.
    assert.deepStrictEqual(run([a(), a({ totals: { errors: 2 } }), out(), b({ totals: { errors: 3 } }),
                                b({ totals: { errors: 4 } })]),
      [[], ["syncErrors"], ["signedOut"], ["syncErrors"], []])
    // The first account after start is still seeded silently.
    assert.deepStrictEqual(run([out(), b({ totals: { errors: 3 } })]), [[], []])
    // B without errors after A had them: B's first errors notify.
    assert.deepStrictEqual(run([a(), a({ totals: { errors: 2 } }), b(), b({ totals: { errors: 1 } })]),
      [[], ["syncErrors"], [], ["syncErrors"]])
    // Signing out and back in to the same account keeps the memory.
    assert.deepStrictEqual(run([a(), a({ totals: { errors: 2 } }), out(), a({ totals: { errors: 2 } })]),
      [[], ["syncErrors"], ["signedOut"], []])
  },
  account_change_resets_restriction() {
    const a = function (f) { const s = snap(f); s.accountKey = "A"; return s }
    const b = function (f) { const s = snap(f); s.accountKey = "B"; return s }
    const out = function () { return snap({ authenticated: false, accountKey: "" }) }
    // A's restriction was notified; B's restriction is news at the switch.
    assert.deepStrictEqual(run([a(), a({ restrictionState: "Locked" }), out(), b({ restrictionState: "Expired" }),
                                b({ restrictionState: "Expired" })]),
      [[], ["restricted"], ["signedOut"], ["restricted"], []])
    // Same account back: still the same restriction, no repeat.
    assert.deepStrictEqual(run([a(), a({ restrictionState: "Locked" }), out(), a({ restrictionState: "Locked" })]),
      [[], ["restricted"], ["signedOut"], []])
    // First account after start: seeded silently.
    assert.deepStrictEqual(run([out(), b({ restrictionState: "Locked" })]), [[], []])
    // Signed-out memory is kept across the switch: B signing out after A did
    // still notifies once (it went true → false → true through B signing in).
    assert.deepStrictEqual(run([a(), out(), b(), out()]), [[], ["signedOut"], [], ["signedOut"]])
  },
  untrusted_text_has_no_markup() {
    assert.strictEqual(R.cleanText("<b>x</b> & <a href=\"https://e.x\">y</a>"),
      "\u2039b\u203Ax\u2039/b\u203A \uFF06 \u2039a href=\"https:\u2060//e.x\"\u203Ay\u2039/a\u203A")
    assert.strictEqual(R.cleanText("&amp;lt;"), "\uFF06amp;lt;")
    assert.strictEqual(R.cleanText("HTTPS://e.x ftp://f"), "HTTPS:\u2060//e.x ftp:\u2060//f")
    assert.strictEqual(R.cleanText("x".repeat(198) + "<<<"), "x".repeat(198) + "\u2039…")
  },
  daemon_renders_no_tag_or_link() {
    if (!MARKUP) {
      console.log("SKIP daemon_renders_no_tag_or_link: Omarchy notifications Markup.js not found")
      return
    }
    const tr = function (k) { return typeof EN[k] === "string" ? EN[k] : k }
    const bodies = ["<b>x</b>", "<a href=\"https://e.x\">click</a>", "&lt;b&gt;bold&lt;/b&gt;", "&amp;lt;",
                    "https://evil.example/x?a=1&b=2", "mailto:a@b.c",
                    "&amp;lt;a href=&amp;quot;https://e.x&amp;quot;&amp;gt;y&amp;lt;/a&amp;gt;",
                    "www.example.com", "http://x.y",
                    "Locked <i>now</i> &amp; see http://x.y or www.example.com/a?b=1&c=2 &lt;u&gt;u&lt;/u&gt; mailto:a@b.c"]
    for (const text of bodies) {
      const body = R.buildArgv({ event: "restricted", text: text }, tr, tr)[6]
      for (const shown of [MARKUP.render(body), MARKUP.oneLine(body)]) {
        assert.ok(!/<[a-z\/]/i.test(shown), "no tag for " + JSON.stringify(text) + ": " + shown)
        assert.ok(!/<a[\s>]/i.test(shown), "no link for " + JSON.stringify(text) + ": " + shown)
      }
    }
    // The check itself works: the same text unprotected does render markup.
    assert.ok(/<b>/.test(MARKUP.render("&lt;b&gt;bold&lt;/b&gt;")))
    assert.ok(/<a href/.test(MARKUP.render("https://evil.example/x")))
  },
  fill_is_literal() {
    for (const t of ["$`", "$&", "$'", "$1", "$$"])
      assert.strictEqual(R.fill("Says: %1", t), "Says: " + t)
    const tr = function (k) { return k === "notify.restrictedBody" ? "Says: %1" : "H" }
    assert.strictEqual(R.buildArgv({ event: "restricted", text: "$`" }, tr, tr)[6], "Says: $`")
  },
  body_never_reads_as_option() {
    const bare = function (k) { return k === "notify.restrictedBody" ? "%1" : "H" }
    for (const t of ["-u", "--exec", "-p", "--urgency=low", "--image=/x", "--glyph=x", "-"]) {
      const argv = R.buildArgv({ event: "restricted", text: t }, bare, bare)
      assert.strictEqual(argv[6], R.WORD_JOINER + t, t)
    }
    assert.strictEqual(R.buildArgv({ event: "restricted", text: "a -u" }, bare, bare)[6], "a -u")
    const dashHead = function (k) { return k === "notify.signedOut" ? "-p" : "B" }
    assert.strictEqual(R.buildArgv({ event: "signedOut" }, dashHead, dashHead)[3], R.WORD_JOINER + "-p")
  },
  argv_for_each_event() {
    const cat = { "notify.syncErrorsBody": "B1", "notify.restricted": "H2", "notify.restrictedBody": "Says: %1",
                  "notify.signedOut": "H3", "notify.signedOutBody": "B3" }
    const tr = function (k) { return cat[k] }
    const trn = function (k, n) { return n === 1 ? "%1 file" : "%1 files" }
    const open = ["--exec", "omarchy-shell", "io.github.mspori.tresorit", "open"]
    assert.deepStrictEqual(R.buildArgv({ event: "syncErrors", count: 3 }, tr, trn, String),
      ["omarchy-notification-send", "-g", R.GLYPHS.syncErrors, "3 files", "B1"].concat(open))
    assert.deepStrictEqual(R.buildArgv({ event: "restricted", text: "--exec\nrm -rf" }, tr, trn),
      ["omarchy-notification-send", "-g", R.GLYPHS.restricted, "-u", "critical", "H2", "Says: --exec rm -rf"].concat(open))
    assert.deepStrictEqual(R.buildArgv({ event: "signedOut" }, tr, trn),
      ["omarchy-notification-send", "-g", R.GLYPHS.signedOut, "H3", "B3"].concat(open))
  }
}

let failed = 0
for (const name in tests) {
  try { tests[name]() } catch (e) { failed++; console.error("FAIL " + name + ": " + e.message) }
}
if (failed) process.exit(1)
console.log("notification rules: " + Object.keys(tests).length + " tests passed")
