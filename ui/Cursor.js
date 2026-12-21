// Keyboard focus model for the panel: pure functions, no QML dependencies.
//
// The panel describes what is on screen as a layout; the cursor is a
// position in it. Every function takes plain objects and returns new ones,
// so the QML side (T37) only stores one position and re-renders.
//
// Layout
//   {
//     rtl: false,                 // optional, see "Right-to-left" below
//     sections: [                 // top to bottom, as drawn
//       { id: "header", items: [
//           { id: "hero", parts: ["main", "switch"] } ] },
//       { id: "tabs", items: [
//           { id: "tabs", parts: ["tresors", "activity"], current: "activity" } ] },
//       { id: "rows", items: [
//           { id: "t1", kind: "tresor", parts: ["main", "change", "switch"] },
//           { id: "t2", kind: "tresor", parts: ["main", "switch"] } ] },
//       { id: "footer", items: [
//           { id: "footer", parts: ["openApp", "signOut", "unlink"] } ] }
//     ]
//   }
//   - Section ids are normally header, setup, tabs, rows, files, footer
//     (SECTIONS below), in that order. Sections with no items, or missing
//     from the layout, are skipped.
//   - One section per list, not per group heading: the SYNCED and AVAILABLE
//     groups are both in "rows", SYNCING NOW and RECENT both in "files".
//     Identity is only looked up within a section, so splitting a list into
//     several sections would lose focus when a tresor moves between groups.
//   - Items are listed top to bottom. Each has an `id` that is stable across
//     data changes (tresor id, file key, ...), so focus follows the item and
//     not its index when the list is rebuilt. Ids should be unique within a
//     section; with duplicates, the one at or nearest the old index wins.
//     Ids are compared as strings. A null entry in `items` is skipped, but
//     keeps its index, so indexes stay those of the QML model.
//   - `parts` are the focusable controls on the item's line, in reading
//     order (left to right in a left-to-right layout). Missing or empty
//     means ["main"].
//   - `current` (optional) is the part to land on when focus arrives at the
//     item's line without a part of its own: the selected tab, for example.
//     Defaults to the first part.
//   - `kind` (optional) is passed through by activate(); it defaults to the
//     section id.
//
// Position
//   { section, index, id, part }
//   section/index locate the item, id is its identity, part is the focused
//   control: one of the item's parts. Positions returned here always have all four;
//   positions handed in may lack id (then index is used) or part.
//   A layout with nothing focusable gives null; every function accepts null
//   for pos and treats it as "no cursor yet".
//
// Navigation
//   - Up/Down (dy) walks the items: the next item, then the first item of
//     the next non-empty section. At the top and bottom it stays put (no
//     wrap-around).
//   - Moving to another line keeps the same part id when the target line has
//     it (switch -> switch down a list of tresors), otherwise lands on the
//     target item's `current` part if that line has it, else on the line's
//     first part.
//   - Left/Right (dx) moves between the parts of the current item and stops
//     at either end.
//
// Right-to-left
//   dx is a visual direction: +1 = towards the right edge of the screen.
//   With layout.rtl true, parts are drawn right to left, so +1 moves back in
//   reading order. Note: Omarchy's PanelKeyCatcher already mirrors
//   Left/Right under LayoutMirroring, so its moveRequested(dx, dy) is a
//   reading-order direction. When feeding it straight in, leave rtl false;
//   set rtl only when passing raw key directions.
//
// Identity (normalize)
//   After a data change, normalize() looks the item up by id in the
//   position's section (a tresor that moved from "available" to "synced"
//   keeps focus). If the id is gone, focus stays at the same index, clamped,
//   i.e. on the item that took its place. If the whole section is gone or
//   empty, focus moves to the nearest section above it that has items
//   (by SECTIONS order), else the nearest below. The setup section is the
//   exception: when it goes (the daemon started, sign-in finished), focus
//   moves down to the content (rows or files), else the nearest section
//   below, else above. A part that no longer exists (an icon or switch
//   hidden) falls back to the item's `current` part, else its first part.

var SECTIONS = ["header", "setup", "tabs", "rows", "files", "footer"]

// Sections drawn inside the panel's scrolling list; scrollTarget() only
// names items in these.
var SCROLLABLE = ["rows", "files"]

// Where focus goes when the setup section disappears.
var CONTENT = ["rows", "files"]

// The layout's non-empty sections as { id, entries: [{ item, at }] }, where
// `at` is the item's index in the layout (null items are left out).
function _sections(layout) {
  var out = []
  var list = layout && layout.sections ? layout.sections : []
  for (var i = 0; i < list.length; i++) {
    var s = list[i]
    if (!s || !s.items) continue
    var entries = []
    for (var j = 0; j < s.items.length; j++) {
      if (s.items[j]) entries.push({ item: s.items[j], at: j })
    }
    if (entries.length > 0) out.push({ id: s.id, entries: entries })
  }
  return out
}

function _sectionIndex(sections, id) {
  for (var i = 0; i < sections.length; i++) {
    if (sections[i].id === id) return i
  }
  return -1
}

function _hasId(id) {
  return id !== undefined && id !== null
}

function _parts(item) {
  return item && item.parts && item.parts.length > 0 ? item.parts : ["main"]
}

function _hasPart(item, part) {
  return _parts(item).indexOf(part) >= 0
}

// The part to land on when arriving at `item` without a part.
function _entry(item) {
  var parts = _parts(item)
  return item && item.current !== undefined && parts.indexOf(item.current) >= 0 ? item.current : parts[0]
}

function _make(section, k, part) {
  var e = section.entries[k]
  return { section: section.id, index: e.at, id: e.item.id, part: part }
}

function _clamp(n, lo, hi) {
  return Math.max(lo, Math.min(hi, n))
}

// Entry position nearest to layout index `index` (ties go to the earlier).
function _nearest(section, index) {
  var best = 0
  for (var k = 1; k < section.entries.length; k++) {
    if (Math.abs(section.entries[k].at - index) < Math.abs(section.entries[best].at - index)) best = k
  }
  return best
}

// Entry position for pos in `section`: by id (the one at pos.index, else the
// nearest match), else by index.
function _find(section, pos) {
  var n = Number(pos.index)
  var index = isFinite(n) ? Math.floor(n) : 0
  if (_hasId(pos.id)) {
    var want = String(pos.id)
    var best = -1
    for (var k = 0; k < section.entries.length; k++) {
      var e = section.entries[k]
      if (!_hasId(e.item.id) || String(e.item.id) !== want) continue
      if (e.at === index) return k
      if (best < 0 || Math.abs(e.at - index) < Math.abs(section.entries[best].at - index)) best = k
    }
    if (best >= 0) return best
  }
  var last = section.entries[section.entries.length - 1].at
  return _nearest(section, _clamp(index, 0, last))
}

// Index of the section to fall back to when section `id` isn't on screen.
function _fallbackSection(sections, id) {
  var order = SECTIONS.indexOf(id)
  if (order < 0 || sections.length === 0) return 0
  var above = -1
  var below = -1
  var content = -1
  for (var i = 0; i < sections.length; i++) {
    var o = SECTIONS.indexOf(sections[i].id)
    if (o < 0) continue
    if (o < order) above = i
    else if (o > order && below < 0) below = i
    if (o > order && content < 0 && CONTENT.indexOf(sections[i].id) >= 0) content = i
  }
  if (id === "setup") {
    if (content >= 0) return content
    if (below >= 0) return below
  }
  if (above >= 0) return above
  if (below >= 0) return below
  return 0
}

function first(layout) {
  var sections = _sections(layout)
  if (sections.length === 0) return null
  return _make(sections[0], 0, _entry(sections[0].entries[0].item))
}

// normalize() with the section list already built: { si, k, part } or null.
function _locate(pos, sections) {
  if (sections.length === 0) return null
  var si = _sectionIndex(sections, pos.section)
  if (si < 0) {
    si = _fallbackSection(sections, pos.section)
    var section = sections[si]
    // Coming from below lands on the last item, from above on the first.
    var fromBelow = SECTIONS.indexOf(section.id) < SECTIONS.indexOf(pos.section)
    var k = fromBelow ? section.entries.length - 1 : 0
    return { si: si, k: k, part: _entry(section.entries[k].item) }
  }
  var kk = _find(sections[si], pos)
  var item = sections[si].entries[kk].item
  var part = _hasPart(item, pos.part) ? pos.part : _entry(item)
  return { si: si, k: kk, part: part }
}

function normalize(pos, layout) {
  var sections = _sections(layout)
  if (sections.length === 0) return null
  if (!pos) return first(layout)
  var at = _locate(pos, sections)
  return _make(sections[at.si], at.k, at.part)
}

// The item after (dy > 0) or before (dy < 0) the position's item:
// { si, k } or null at the ends.
function _step(sections, si, k, dy) {
  var entries = sections[si].entries
  if (dy > 0) {
    if (k + 1 < entries.length) return { si: si, k: k + 1 }
    if (si + 1 < sections.length) return { si: si + 1, k: 0 }
    return null
  }
  if (k > 0) return { si: si, k: k - 1 }
  if (si > 0) return { si: si - 1, k: sections[si - 1].entries.length - 1 }
  return null
}

function move(pos, layout, dx, dy) {
  var sections = _sections(layout)
  if (sections.length === 0) return null
  // No cursor yet: the first key press only shows it.
  if (!pos) return first(layout)

  var at = _locate(pos, sections)
  var si = at.si
  var k = at.k
  var part = at.part

  var vsteps = Math.abs(dy | 0)
  for (var v = 0; v < vsteps; v++) {
    var next = _step(sections, si, k, dy > 0 ? 1 : -1)
    if (!next) break
    var target = sections[next.si].entries[next.k].item
    si = next.si
    k = next.k
    part = _hasPart(target, part) ? part : _entry(target)
  }

  var step = dx | 0
  if (step !== 0) {
    if (layout && layout.rtl) step = -step
    var parts = _parts(sections[si].entries[k].item)
    part = parts[_clamp(parts.indexOf(part) + step, 0, parts.length - 1)]
  }

  return _make(sections[si], k, part)
}

// What activating the focused control means: { kind, section, id, index,
// part }. The panel decides what to do with it (open, enable sync, toggle,
// ...).
function activate(pos, layout) {
  if (!pos) return null
  var sections = _sections(layout)
  var at = _locate(pos, sections)
  if (!at) return null
  var section = sections[at.si]
  var item = section.entries[at.k].item
  var cur = _make(section, at.k, at.part)
  return {
    kind: item.kind || section.id,
    section: cur.section,
    id: cur.id,
    index: cur.index,
    part: cur.part
  }
}

// The item a scrolling list should keep visible: { section, index, id }, or
// null when focus is outside the scrolling list (header, tabs, footer, ...).
// Pass a normalized position.
function scrollTarget(pos) {
  if (!pos || SCROLLABLE.indexOf(pos.section) < 0) return null
  return { section: pos.section, index: pos.index, id: pos.id }
}

if (typeof module !== "undefined") {
  module.exports = {
    SECTIONS: SECTIONS,
    SCROLLABLE: SCROLLABLE,
    first: first,
    normalize: normalize,
    move: move,
    activate: activate,
    scrollTarget: scrollTarget
  }
}
