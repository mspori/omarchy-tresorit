const assert = require("node:assert/strict")
const Pixel = require("../../ui/Pixel.js")
const Icons = require("../../ui/icons.js")

const logos = [
  // [name, bitmap, width, height, outline thickness on the vertical sides]
  ["LOGO_SMALL", Icons.LOGO_SMALL, 11, 12, 2],
  ["LOGO_LARGE", Icons.LOGO_LARGE, 23, 24, 3],
]

function ink(bitmap, x, y) {
  return bitmap[y][x] === "#"
}

for (const [name, bitmap, width, height, thickness] of logos) {
  // Rectangular, only allowed characters, the declared size.
  assert.ok(Array.isArray(bitmap), name + " is an array")
  for (const [y, row] of bitmap.entries()) {
    assert.equal(typeof row, "string", name + " row " + y + " is a string")
    assert.match(row, /^[.#ox]*$/, name + " row " + y + " uses only . # o x")
    assert.equal(row.length, width, name + " row " + y + " is " + width + " wide")
  }
  assert.equal(bitmap.length, height, name + " has " + height + " rows")
  const v = Pixel.validate(bitmap)
  assert.deepEqual(v, { ok: true, width: width, height: height, error: "" }, name + " passes Pixel.validate")

  // One colour: the logo is drawn in the primary colour only; overlays add the rest.
  assert.ok(bitmap.every((row) => /^[.#]*$/.test(row)), name + " uses only . and #")

  // It fills its box: ink touches every edge.
  assert.ok(bitmap[0].includes("#"), name + " touches the top")
  assert.ok(bitmap[height - 1].includes("#"), name + " touches the bottom")
  assert.ok(bitmap.some((row) => row[0] === "#"), name + " touches the left")
  assert.ok(bitmap.some((row) => row[width - 1] === "#"), name + " touches the right")

  // Hexagon outline, roughly symmetric: each column's topmost and bottommost
  // ink mirror each other left/right and top/bottom (the diagonal bar is
  // inside the outline, so it doesn't change these).
  const top = [], bottom = []
  for (let x = 0; x < width; x++) {
    let t = -1, b = -1
    for (let y = 0; y < height; y++) if (ink(bitmap, x, y)) { if (t < 0) t = y; b = y }
    assert.ok(t >= 0, name + " column " + x + " has ink")
    top.push(t)
    bottom.push(b)
  }
  for (let x = 0; x < width; x++) {
    assert.equal(top[x], top[width - 1 - x], name + " column " + x + " top mirrors left/right")
    assert.equal(bottom[x], height - 1 - top[x], name + " column " + x + " bottom mirrors top")
  }
  // Pointy top: the outline rises towards the middle column.
  const mid = Math.floor(width / 2)
  for (let x = 1; x <= mid; x++) assert.ok(top[x] <= top[x - 1], name + " top rises to the apex at column " + x)
  assert.equal(top[mid], 0, name + " apex is in the middle")

  // Each row's outer extent mirrors left/right.
  for (let y = 0; y < height; y++) {
    const row = bitmap[y]
    assert.equal(row.indexOf("#"), width - 1 - row.lastIndexOf("#"), name + " row " + y + " outer extent is symmetric")
  }

  // Vertical sides have the declared thickness at mid-height, below the bar.
  const sideRow = Math.floor(height * 0.66)
  assert.equal(bitmap[sideRow].slice(0, thickness + 1), "#".repeat(thickness) + ".", name + " left side thickness")
  assert.equal(bitmap[sideRow].slice(width - thickness - 1), "." + "#".repeat(thickness), name + " right side thickness")

  // The diagonal bar is the ink that breaks the left/right symmetry. It
  // starts at the left side at about half height and rises to the right,
  // reaching past the middle, all in the upper part of the logo.
  const bar = []
  for (let y = 0; y < height; y++)
    for (let x = 0; x < width; x++)
      if (ink(bitmap, x, y) && !ink(bitmap, width - 1 - x, y)) bar.push([x, y])
  assert.ok(bar.length >= width / 2, name + " has a diagonal bar (" + bar.length + " pixels)")
  const minX = Math.min(...bar.map(([x]) => x)), maxX = Math.max(...bar.map(([x]) => x))
  assert.ok(minX <= thickness + 1, name + " bar starts at the left side (column " + minX + ")")
  assert.ok(maxX > width / 2, name + " bar reaches past the middle (column " + maxX + ")")
  const rowAt = (x) => bar.filter(([bx]) => bx === x).map(([, y]) => y)
  const leftRows = rowAt(minX), rightRows = rowAt(maxX)
  assert.ok(Math.min(...rightRows) < Math.min(...leftRows), name + " bar rises to the right")
  const leftRow = Math.max(...leftRows)
  assert.ok(leftRow >= Math.floor(height * 0.4) && leftRow <= Math.ceil(height * 0.55),
            name + " bar leaves the left side near half height (row " + leftRow + ")")
  assert.ok(bar.every(([, y]) => y < height * 0.6), name + " bar stays in the upper part")

  // The bottom-right 5 x 5 corner, where overlays go, holds only outline:
  // it mirrors the bottom-left corner.
  for (let y = height - 5; y < height; y++) {
    const row = bitmap[y]
    const right = row.slice(width - 5)
    const left = row.slice(0, 5).split("").reverse().join("")
    assert.equal(right, left, name + " row " + y + " bottom-right corner is outline only")
  }
}

// Outline weight in the bar (T64). Next to the bar's Nerd Font glyphs
// (Bluetooth, microphone and volume strokes are about 1.7, 2.1, 2.5 and 3.4
// device pixels at ratios 1, 1.25, 1.5 and 2) the 1-pixel outline barely
// showed. Pinned in device pixels at the bar's 12 px icon size, the way
// PixelIcon sizes it:
// - the vertical sides, an axis-aligned stroke, are at least 2 device pixels;
// - the 30° edges are 2:1 stairs: their stroke across the edge is the mean
//   ink per column times cos(atan(1/2)); at least 1.25 device pixels (a
//   1-pixel stair is 0.89).
function slopeThickness(bitmap) {
  const height = bitmap.length, width = bitmap[0].length
  // Columns between the side columns, upper and lower edges: the ink run
  // that starts at the column's topmost (and ends at its bottommost) pixel.
  let side = 0
  while (bitmap[Math.floor(height / 2)][side] === "#") side++
  const runs = []
  for (let x = side; x < width - side; x++) {
    let t = 0
    while (!ink(bitmap, x, t)) t++
    let n = 0
    while (ink(bitmap, x, t + n)) n++
    runs.push(n)
    let b = height - 1
    while (!ink(bitmap, x, b)) b--
    let m = 0
    while (ink(bitmap, x, b - m)) m++
    runs.push(m)
  }
  const mean = runs.reduce((a, r) => a + r, 0) / runs.length
  return { side: side, across: mean * Math.cos(Math.atan(0.5)) }
}
{
  const barIconSize = 12
  const logo = Icons.LOGO_SMALL
  const w = slopeThickness(logo)
  assert.equal(w.side, 2, "LOGO_SMALL sides are 2 art pixels")
  for (const dpr of [1, 1.25, 1.5, 2]) {
    const dp = Pixel.devicePixelSize(barIconSize, barIconSize, logo[0].length, logo.length, dpr)
    assert.ok(dp >= 1, "ratio " + dpr + ": at least one device pixel per art pixel")
    assert.ok(w.side * dp >= 2, "ratio " + dpr + ": sides are " + w.side * dp + " device pixels, want at least 2")
    assert.ok(w.across * dp >= 1.25,
              "ratio " + dpr + ": slopes are " + (w.across * dp).toFixed(2) + " device pixels across, want at least 1.25")
  }
  // The hero logo keeps the same proportions: its lines, relative to its
  // height, are no lighter than the bar logo's.
  const large = slopeThickness(Icons.LOGO_LARGE)
  assert.ok(large.side / Icons.LOGO_LARGE.length >= 0.12, "LOGO_LARGE sides are at least 12 % of its height")
  assert.ok(large.across / Icons.LOGO_LARGE.length >= w.across / logo.length * 0.9,
            "LOGO_LARGE slopes are about as heavy, for its size, as LOGO_SMALL's")
}

// State overlays.
const expectedOverlays = [
  // [size, logo, gap, scale]
  ["small", Icons.LOGO_SMALL, 1, 1],
  ["large", Icons.LOGO_LARGE, 2, 2],
]
const glyphNames = ["syncing1", "syncing2", "paused", "signedOut", "attention", "missing"]
assert.deepEqual(Object.keys(Icons.GLYPHS).sort(), glyphNames.slice().sort(), "one glyph per overlay")
for (const name of glyphNames) {
  const glyph = Icons.GLYPHS[name]
  assert.equal(glyph.length, Icons.GLYPH_SIZE, name + " glyph height")
  for (const row of glyph) assert.match(row, /^[.#]{5}$/, name + " glyph row " + JSON.stringify(row))
  // The glyph uses its whole box, so every overlay clears the same corner.
  assert.ok(glyph[0].includes("#") && glyph[4].includes("#"), name + " glyph fills its height")
  assert.ok(glyph.some((r) => r[0] === "#") || name === "attention" || name === "missing",
            name + " glyph reaches the left")
}
assert.notDeepEqual(Icons.GLYPHS.syncing1, Icons.GLYPHS.syncing2, "the syncing frames differ")
assert.deepEqual(Icons.GLYPHS.syncing2, Icons.GLYPHS.syncing1.map((r) => r.split("").reverse().join("")),
                 "the second syncing frame mirrors the first")

for (const [size, logo, gap, scale] of expectedOverlays) {
  const side = Icons.GLYPH_SIZE * scale + gap
  const logoW = logo[0].length, logoH = logo.length
  for (const name of glyphNames) {
    const o = Icons.OVERLAYS[size][name]
    const label = size + " " + name
    const v = Pixel.validate(o)
    assert.deepEqual(v, { ok: true, width: side, height: side, error: "" }, label + " is " + side + " x " + side)
    // It fits the logo's outline-only corner: the corner checked above is 5 x 5
    // for both logos; the large overlay is bigger, so check its area holds
    // no bar ink either (the bar's pixels break left/right symmetry).
    assert.ok(side <= logoW && side <= logoH, label + " fits the logo")
    for (let y = logoH - side; y < logoH; y++)
      for (let x = logoW - side; x < logoW; x++)
        assert.ok(!ink(logo, x, y) || ink(logo, logoW - 1 - x, y), label + " area has no bar ink at " + x + "," + y)
    // Only ink and knockout: the whole box is cleared, the glyph drawn in it.
    assert.ok(o.every((r) => /^[#x]+$/.test(r)), label + " uses only # and x")
    // The gap: the top `gap` rows and left `gap` columns are all knockout.
    for (let i = 0; i < gap; i++) {
      assert.equal(o[i], "x".repeat(side), label + " gap row " + i)
      assert.ok(o.every((r) => r[i] === "x"), label + " gap column " + i)
    }
    // The rest is the glyph, each pixel scale x scale.
    const glyph = Icons.GLYPHS[name]
    for (let y = 0; y < side - gap; y++)
      for (let x = 0; x < side - gap; x++)
        assert.equal(o[y + gap][x + gap] === "#", glyph[Math.floor(y / scale)][Math.floor(x / scale)] === "#",
                     label + " pixel " + x + "," + y)
    // Composed onto the logo: the gap ring has no logo ink touching the glyph.
    const grid = Pixel.compose(logo, o)
    for (let y = logoH - side; y < logoH; y++)
      for (let x = logoW - side; x < logoW; x++) {
        const inGlyph = y >= logoH - side + gap && x >= logoW - side + gap
        if (!inGlyph) assert.equal(grid[y][x], Pixel.TRANSPARENT, label + " gap is clear at " + x + "," + y)
      }
    // The logo still shows outside the overlay.
    let kept = 0
    for (let y = 0; y < logoH; y++) for (let x = 0; x < logoW; x++)
      if (grid[y][x] !== Pixel.TRANSPARENT && (y < logoH - side || x < logoW - side)) kept++
    const total = logo.join("").split("").filter((c) => c === "#").length
    assert.ok(kept >= 0.7 * total, label + " keeps most of the logo (" + kept + " of " + total + ")")
  }
}

// Status mapping (contracts §11).
assert.deepEqual(Icons.STATUSES, ["idle", "syncing", "paused", "signedOut", "attention", "missing"])
const colours = { idle: "foreground", syncing: "foreground", paused: "dim", signedOut: "dim", attention: "urgent", missing: "dim" }
for (const status of Icons.STATUSES) {
  assert.equal(Icons.normaliseStatus(status), status)
  assert.equal(Icons.colourRole(status), colours[status], status + " colour")
}
for (const bad of ["", "unknown", "Syncing", undefined, null, 3, "hasOwnProperty", "constructor"]) {
  assert.equal(Icons.normaliseStatus(bad), "idle", JSON.stringify(bad) + " is shown as idle")
  assert.equal(Icons.colourRole(bad), "foreground")
  assert.deepEqual(Icons.overlayFor(bad, "small", 0), [], JSON.stringify(bad) + " has no overlay")
}
for (const size of ["small", "large"]) {
  assert.deepEqual(Icons.overlayFor("idle", size, 0), [], "idle has no overlay")
  assert.equal(Icons.overlayFor("syncing", size, 0), Icons.OVERLAYS[size].syncing1)
  assert.equal(Icons.overlayFor("syncing", size, 1), Icons.OVERLAYS[size].syncing2)
  for (const s of ["paused", "signedOut", "attention", "missing"]) {
    assert.equal(Icons.overlayFor(s, size, 0), Icons.OVERLAYS[size][s])
    assert.equal(Icons.overlayFor(s, size, 1), Icons.OVERLAYS[size][s], s + " has one frame")
  }
}
assert.equal(Icons.logo("small"), Icons.LOGO_SMALL)
assert.equal(Icons.logo("large"), Icons.LOGO_LARGE)
assert.equal(Icons.logo("huge"), Icons.LOGO_SMALL, "an unknown size is small")
assert.equal(Icons.overlayFor("paused", "huge", 0), Icons.OVERLAYS.small.paused)
assert.deepEqual(Icons.overlay([], 1, 1), [], "an empty glyph is no overlay")

console.log("test_icons.js: ok")
