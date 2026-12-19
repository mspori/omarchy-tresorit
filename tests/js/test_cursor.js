const assert = require("node:assert/strict")
const Cursor = require("../../ui/Cursor.js")

const ROW_PARTS = ["main", "actions", "switch"]
const ACTIONS = ["open", "reveal", "change", "default", "forget"]

function tresor(id, extra) {
  return Object.assign({ id: id, kind: "tresor", parts: ROW_PARTS }, extra || {})
}

function panel(rows, opts) {
  opts = opts || {}
  const sections = [
    { id: "header", items: [{ id: "hero", parts: ["main", "switch"] }] },
    { id: "setup", items: opts.setup || [] },
    { id: "tabs", items: [{ id: "tabs", parts: ["tresors", "activity"] }] },
    { id: "rows", items: rows },
    { id: "footer", items: [{ id: "footer", parts: ["account", "drive", "openApp", "signOut"] }] },
  ]
  return { rtl: !!opts.rtl, sections: sections }
}

function at(section, id, part, index) {
  return { section: section, id: id, part: part, index: index }
}

function pick(pos) {
  return pos && [pos.section, pos.id, pos.part]
}

function walk(pos, layout, steps) {
  for (const [dx, dy] of steps) pos = Cursor.move(pos, layout, dx, dy)
  return pos
}

const rows3 = [tresor("a"), tresor("b"), tresor("c")]
const L = panel(rows3)

// --- first / empty layouts --------------------------------------------------
assert.deepEqual(Cursor.first(L), { section: "header", index: 0, id: "hero", part: "main" })
assert.equal(Cursor.first({ sections: [] }), null)
assert.equal(Cursor.first({ sections: [{ id: "rows", items: [] }] }), null)
assert.equal(Cursor.first(null), null)
assert.equal(Cursor.normalize(at("rows", "a", "main", 0), { sections: [] }), null)
assert.equal(Cursor.move(null, { sections: [] }, 0, 1), null)
assert.equal(Cursor.activate(null, L), null)

// Items without parts get a single "main" part.
assert.deepEqual(pick(Cursor.first({ sections: [{ id: "files", items: [{ id: "f1" }] }] })), ["files", "f1", "main"])

// --- first key press shows the cursor without moving -----------------------
assert.deepEqual(Cursor.move(null, L, 0, 1), Cursor.first(L))

// --- Up/Down across sections, empty setup skipped ---------------------------
{
  let p = Cursor.first(L)
  const seen = []
  for (let i = 0; i < 7; i++) {
    seen.push(p.section + ":" + p.id)
    p = Cursor.move(p, L, 0, 1)
  }
  assert.deepEqual(seen, ["header:hero", "tabs:tabs", "rows:a", "rows:b", "rows:c", "footer:footer", "footer:footer"])
  // Back up from the footer to the last row, then to the top, clamped.
  p = Cursor.move(p, L, 0, -1)
  assert.deepEqual(pick(p), ["rows", "c", "main"])
  assert.equal(p.index, 2)
  p = walk(p, L, [[0, -1], [0, -1], [0, -1], [0, -1], [0, -1], [0, -1]])
  assert.deepEqual(pick(p), ["header", "hero", "main"])
}

// Multi-step dy moves several lines at once and stops at the end.
assert.deepEqual(pick(Cursor.move(Cursor.first(L), L, 0, 3)), ["rows", "b", "main"])
assert.deepEqual(pick(Cursor.move(Cursor.first(L), L, 0, 99)), ["footer", "footer", "account"])

// A non-empty setup section is visited between header and tabs.
{
  const S = panel(rows3, { setup: [{ id: "install", parts: ["main"] }, { id: "signin" }] })
  const p = walk(Cursor.first(S), S, [[0, 1], [0, 1], [0, 1]])
  assert.deepEqual(pick(p), ["tabs", "tabs", "tresors"])
  assert.deepEqual(pick(Cursor.move(Cursor.first(S), S, 0, 1)), ["setup", "install", "main"])
}

// Empty rows section: tabs go straight to the footer.
{
  const E = panel([])
  const p = Cursor.move(at("tabs", "tabs", "tresors"), E, 0, 1)
  assert.deepEqual(pick(p), ["footer", "footer", "account"])
}

// --- Left/Right between parts, clamped at both ends --------------------------
{
  let p = at("rows", "b", "main")
  p = Cursor.move(p, L, 1, 0)
  assert.equal(p.part, "actions")
  p = Cursor.move(p, L, 1, 0)
  assert.equal(p.part, "switch")
  p = Cursor.move(p, L, 1, 0)
  assert.equal(p.part, "switch")
  p = Cursor.move(p, L, -1, 0)
  p = Cursor.move(p, L, -1, 0)
  p = Cursor.move(p, L, -1, 0)
  assert.equal(p.part, "main")
  assert.equal(p.id, "b")
}

// Vertical moves keep the part when the target line has it, else take the first.
{
  let p = at("rows", "a", "switch")
  p = Cursor.move(p, L, 0, 1)
  assert.deepEqual(pick(p), ["rows", "b", "switch"])
  p = walk(p, L, [[0, 1], [0, 1]])
  assert.deepEqual(pick(p), ["footer", "footer", "account"])
  p = Cursor.move(at("header", "hero", "switch"), L, 0, 1)
  assert.deepEqual(pick(p), ["tabs", "tabs", "tresors"])
}

// --- RTL: dx is visual, parts are in reading order ---------------------------
{
  const R = panel(rows3, { rtl: true })
  let p = at("rows", "a", "main")
  p = Cursor.move(p, R, -1, 0) // left on screen = forward when mirrored
  assert.equal(p.part, "actions")
  p = Cursor.move(p, R, -1, 0)
  assert.equal(p.part, "switch")
  p = Cursor.move(p, R, 1, 0)
  assert.equal(p.part, "actions")
  p = Cursor.move(p, R, 1, 0)
  p = Cursor.move(p, R, 1, 0)
  assert.equal(p.part, "main")
  // Up/Down are unaffected.
  assert.deepEqual(pick(Cursor.move(at("rows", "a", "switch"), R, 0, 1)), ["rows", "b", "switch"])
}

// --- Expanded row: action strip is a sub-line -------------------------------
{
  const X = panel([tresor("a"), tresor("b", { actions: ACTIONS }), tresor("c")])
  let p = at("rows", "b", "actions")
  p = Cursor.move(p, X, 0, 1)
  assert.deepEqual(pick(p), ["rows", "b", "open"])
  p = Cursor.move(p, X, 1, 0)
  assert.equal(p.part, "reveal")
  p = walk(p, X, [[1, 0], [1, 0], [1, 0], [1, 0], [1, 0]])
  assert.equal(p.part, "forget")
  assert.equal(Cursor.activate(p, X).inActions, true)
  // Down leaves the strip for the next row.
  p = Cursor.move(p, X, 0, 1)
  assert.deepEqual(pick(p), ["rows", "c", "main"])
  // Up from the next row enters the strip, Up again returns to the row line.
  p = Cursor.move(p, X, 0, -1)
  assert.deepEqual(pick(p), ["rows", "b", "open"])
  p = Cursor.move(p, X, 0, -1)
  assert.deepEqual(pick(p), ["rows", "b", "main"])
  p = Cursor.move(p, X, 0, -1)
  assert.deepEqual(pick(p), ["rows", "a", "main"])

  // Expanded last row: Up from the footer lands in the strip.
  const Y = panel([tresor("a"), tresor("b", { actions: ACTIONS })])
  assert.deepEqual(pick(Cursor.move(at("footer", "footer", "account"), Y, 0, -1)), ["rows", "b", "open"])

  // Collapsing while focus is in the strip falls back to the row's first part.
  const collapsed = Cursor.normalize(at("rows", "b", "reveal", 1), L)
  assert.deepEqual(pick(collapsed), ["rows", "b", "main"])
}

// --- Identity across data changes -------------------------------------------
{
  // "c" moves from available (bottom) to synced (top): focus follows it.
  const before = at("rows", "c", "switch", 2)
  const after = panel([tresor("c"), tresor("a"), tresor("b")])
  assert.deepEqual(Cursor.normalize(before, after), { section: "rows", index: 0, id: "c", part: "switch" })

  // The focused row disappears: focus stays at its index (the next row).
  assert.deepEqual(pick(Cursor.normalize(at("rows", "b", "main", 1), panel([tresor("a"), tresor("c")]))),
    ["rows", "c", "main"])
  // The last row disappears: clamp to the new last row.
  const n = Cursor.normalize(at("rows", "c", "main", 2), panel([tresor("a"), tresor("b")]))
  assert.deepEqual(pick(n), ["rows", "b", "main"])
  assert.equal(n.index, 1)

  // move() normalizes first, so it moves from where the item is now.
  assert.deepEqual(pick(Cursor.move(before, after, 0, 1)), ["rows", "a", "switch"])

  // Without an id, index is used and clamped.
  assert.deepEqual(pick(Cursor.normalize({ section: "rows", index: 9 }, L)), ["rows", "c", "main"])
  assert.deepEqual(pick(Cursor.normalize({ section: "rows", index: -3 }, L)), ["rows", "a", "main"])
  assert.deepEqual(pick(Cursor.normalize({ section: "rows", index: "x" }, L)), ["rows", "a", "main"])

  // A missing part falls back to the first part.
  assert.deepEqual(pick(Cursor.normalize(at("header", "hero", "nope"), L)), ["header", "hero", "main"])
}

// --- Section disappears or empties ------------------------------------------
{
  // All rows gone: back to the tabs above.
  assert.deepEqual(pick(Cursor.normalize(at("rows", "a", "main", 0), panel([]))), ["tabs", "tabs", "tresors"])
  // Tab switch: rows replaced by files, focus goes to the tabs.
  const F = {
    sections: [
      { id: "header", items: [{ id: "hero", parts: ["main", "switch"] }] },
      { id: "tabs", items: [{ id: "tabs", parts: ["tresors", "activity"] }] },
      { id: "files", items: [{ id: "f1" }, { id: "f2" }] },
    ],
  }
  assert.deepEqual(pick(Cursor.normalize(at("rows", "a", "switch", 0), F)), ["tabs", "tabs", "tresors"])
  // Signed out: only header and setup remain; footer focus goes up to setup.
  const O = {
    sections: [
      { id: "header", items: [{ id: "hero", parts: ["main", "switch"] }] },
      { id: "setup", items: [{ id: "signin", parts: ["main", "terminal"] }] },
    ],
  }
  assert.deepEqual(pick(Cursor.normalize(at("footer", "footer", "signOut"), O)), ["setup", "signin", "main"])
  // Nothing above: fall to the nearest section below.
  const B = { sections: [{ id: "footer", items: [{ id: "footer", parts: ["drive"] }] }] }
  assert.deepEqual(pick(Cursor.normalize(at("header", "hero", "switch"), B)), ["footer", "footer", "drive"])
  // Falling back from below onto an expanded row lands on its strip's first action.
  const Y = {
    sections: [{ id: "rows", items: [tresor("a"), tresor("b", { actions: ACTIONS })] }],
  }
  assert.deepEqual(pick(Cursor.normalize(at("footer", "footer", "drive"), Y)), ["rows", "b", "open"])
}

// --- activate ---------------------------------------------------------------
assert.deepEqual(Cursor.activate(at("rows", "b", "switch"), L),
  { kind: "tresor", section: "rows", id: "b", index: 1, part: "switch", inActions: false })
assert.deepEqual(Cursor.activate(at("header", "hero", "main"), L),
  { kind: "header", section: "header", id: "hero", index: 0, part: "main", inActions: false })
// After a reorder, activate describes the item at its new place.
assert.deepEqual(Cursor.activate(at("rows", "c", "main", 2), panel([tresor("c"), tresor("a")])).index, 0)

// --- scrollTarget -----------------------------------------------------------
assert.deepEqual(Cursor.scrollTarget(at("rows", "b", "open", 1)), { section: "rows", index: 1, id: "b" })
assert.deepEqual(Cursor.scrollTarget(at("files", "f2", "main", 1)), { section: "files", index: 1, id: "f2" })
assert.equal(Cursor.scrollTarget(at("header", "hero", "main", 0)), null)
assert.equal(Cursor.scrollTarget(at("footer", "footer", "drive", 0)), null)
assert.equal(Cursor.scrollTarget(null), null)

// --- purity: inputs are not mutated -----------------------------------------
{
  const layout = panel([tresor("a"), tresor("b", { actions: ACTIONS })])
  const snapshot = JSON.stringify(layout)
  const pos = at("rows", "b", "main", 1)
  Cursor.move(pos, layout, 1, 1)
  Cursor.normalize(pos, layout)
  Cursor.activate(pos, layout)
  assert.equal(JSON.stringify(layout), snapshot)
  assert.deepEqual(pos, at("rows", "b", "main", 1))
}

// === Review r1 ===============================================================

// 1. Duplicate ids: the item at pos.index keeps focus, else the nearest match.
{
  const D = { sections: [{ id: "files", items: ["x", "k", "y", "k", "z"].map((id) => ({ id: id })) }] }
  let p = { section: "files", id: "y", index: 2, part: "main" }
  const seen = []
  for (let i = 0; i < 4; i++) {
    p = Cursor.move(p, D, 0, 1)
    seen.push(p.index)
  }
  assert.deepEqual(seen, [3, 4, 4, 4])
  // Up from z walks back through both k's.
  p = walk(p, D, [[0, -1]])
  assert.equal(p.index, 3)
  p = walk(p, D, [[0, -1]])
  assert.equal(p.index, 2)
  p = walk(p, D, [[0, -1]])
  assert.equal(p.index, 1)
  // normalize keeps the exact index, else takes the nearest match.
  assert.equal(Cursor.normalize({ section: "files", id: "k", index: 3 }, D).index, 3)
  assert.equal(Cursor.normalize({ section: "files", id: "k", index: 4 }, D).index, 3)
  assert.equal(Cursor.normalize({ section: "files", id: "k", index: 0 }, D).index, 1)
}

// 2. Arriving at the tabs vertically lands on the current tab.
{
  const A = {
    sections: [
      { id: "header", items: [{ id: "hero", parts: ["main", "switch"] }] },
      { id: "tabs", items: [{ id: "tabs", parts: ["tresors", "activity"], current: "activity" }] },
      { id: "files", items: [{ id: "f1" }, { id: "f2" }] },
    ],
  }
  assert.deepEqual(pick(Cursor.move({ section: "files", id: "f1", index: 0, part: "main" }, A, 0, -1)),
    ["tabs", "tabs", "activity"])
  assert.deepEqual(pick(Cursor.move(Cursor.first(A), A, 0, 1)), ["tabs", "tabs", "activity"])
  // Fallback when the files list empties out, and when a part is gone.
  const A2 = { sections: [A.sections[0], A.sections[1], { id: "files", items: [] }] }
  assert.deepEqual(pick(Cursor.normalize({ section: "files", id: "f1", index: 0, part: "main" }, A2)),
    ["tabs", "tabs", "activity"])
  assert.deepEqual(pick(Cursor.normalize({ section: "tabs", id: "tabs", part: "gone" }, A)),
    ["tabs", "tabs", "activity"])
  // Left/Right still reach the other tab; a current not in the line is ignored.
  assert.deepEqual(pick(Cursor.move({ section: "tabs", id: "tabs", part: "activity" }, A, -1, 0)),
    ["tabs", "tabs", "tresors"])
  const A3 = { sections: [{ id: "tabs", items: [{ id: "tabs", parts: ["tresors", "activity"], current: "nope" }] }] }
  assert.equal(Cursor.first(A3).part, "tresors")
}

// 3. SYNCED + AVAILABLE as one rows section: moving between groups keeps focus.
{
  // Before: SYNCED [s1], AVAILABLE [a1, a2]; focus on a2 (index 2).
  // After a2 is synced: SYNCED [s1, a2], AVAILABLE [a1].
  const after = panel([tresor("s1"), tresor("a2"), tresor("a1")])
  const p = Cursor.normalize({ section: "rows", id: "a2", index: 2, part: "switch" }, after)
  assert.deepEqual([p.id, p.index, p.part], ["a2", 1, "switch"])
}

// 4. Null items are skipped but keep their indexes; ids compare as strings.
{
  const N = { sections: [{ id: "rows", items: [null, tresor(1), null, tresor("2")] }, { id: "footer", items: [null] }] }
  let p = Cursor.first(N)
  assert.deepEqual([p.section, p.index, p.id], ["rows", 1, 1])
  p = Cursor.move(p, N, 0, 1)
  assert.deepEqual([p.index, p.id], [3, "2"])
  assert.equal(Cursor.move(p, N, 0, 1).index, 3) // footer has only a null: nothing below
  assert.equal(Cursor.normalize({ section: "rows", id: "1", index: 0 }, N).index, 1)
  assert.equal(Cursor.normalize({ section: "rows", id: 2, index: 0 }, N).index, 3)
  assert.equal(Cursor.normalize({ section: "rows", index: 2 }, N).index, 1) // nearest real item, tie -> earlier
  assert.equal(Cursor.activate({ section: "rows", id: 2 }, N).index, 3)
  assert.equal(Cursor.first({ sections: [{ id: "rows", items: [null] }, null] }), null)
}

// 5. Setup disappears: focus moves down to the content, not up to the header.
{
  const after = panel(rows3)
  assert.deepEqual(pick(Cursor.normalize({ section: "setup", id: "start", index: 0, part: "main" }, after)),
    ["rows", "a", "main"])
  // No content yet: nearest section below (tabs), never the header.
  assert.deepEqual(pick(Cursor.normalize({ section: "setup", id: "start", part: "main" }, panel([]))),
    ["tabs", "tabs", "tresors"])
  // Only the header left: fall back above.
  const H = { sections: [{ id: "header", items: [{ id: "hero" }] }] }
  assert.deepEqual(pick(Cursor.normalize({ section: "setup", id: "start" }, H)), ["header", "hero", "main"])
}
