const assert = require("node:assert/strict")
const Pixel = require("../../ui/Pixel.js")

// devicePixelSize(iconSize, maxWidth, artWidth, artHeight, dpr)
const sizes = [
  // [iconSize, maxWidth, artW, artH, dpr, expected]
  [12, 12, 12, 12, 1, 1],
  [12, 12, 6, 6, 1, 2],
  [12, 12, 10, 10, 1, 1],
  [12, 12, 10, 10, 2, 2],
  [12, 12, 12, 12, 2, 2],
  [12, 12, 12, 12, 1.25, 1],
  [12, 12, 10, 10, 1.25, 1],
  [12, 12, 8, 8, 1.25, 1],
  [12, 12, 7, 7, 1.25, 2],
  [12, 12, 12, 12, 1.5, 1],
  [12, 12, 9, 9, 1.5, 2],
  [12, 12, 12, 12, 1.6666666666666667, 1],
  [12, 12, 10, 10, 3, 3],
  [16, 16, 10, 10, 1, 1],
  [16, 16, 8, 8, 1, 2],
  [24, 24, 10, 10, 2, 4],
  // Width limits it.
  [12, 12, 12, 6, 1, 1],
  [12, 24, 12, 6, 1, 2],
  // No width limit.
  [12, 0, 100, 6, 1, 2],
  // Art bigger than the box still draws at one device pixel.
  [12, 12, 20, 20, 1, 1],
  // Float noise: 12 * 1.1666... is just under 14.
  [12, 12, 7, 7, 7 / 6, 2],
  // Nothing to draw.
  [12, 12, 0, 0, 1, 0],
]
for (const [iconSize, maxWidth, w, h, dpr, expected] of sizes) {
  assert.equal(Pixel.devicePixelSize(iconSize, maxWidth, w, h, dpr), expected,
    `devicePixelSize(${iconSize}, ${maxWidth}, ${w}, ${h}, ${dpr})`)
}
// A bad DPR falls back to 1.
assert.equal(Pixel.devicePixelSize(12, 12, 6, 6, 0), 2)

// deviceHeight: whole device pixels in a box.
for (const [iconSize, dpr, expected] of [[11, 2, 22], [12, 1.25, 15], [12, 7 / 6, 14], [11, 1.25, 13], [11, 0, 11], [NaN, 1, 0], [0, 1, 0]])
  assert.equal(Pixel.deviceHeight(iconSize, dpr), expected, `deviceHeight ${iconSize} at ${dpr}`)

// snap lands scene coordinates on the device grid.
for (const dpr of [1, 1.25, 1.5, 2, 3]) {
  for (const origin of [0, 5.5, 2.3, 11.25]) {
    for (const local of [0, 0.5, 1.2, 3.75]) {
      const s = Pixel.snap(local, origin, dpr)
      const device = (origin + s) * dpr
      assert.ok(Math.abs(device - Math.round(device)) < 1e-9, `snap(${local}, ${origin}, ${dpr})`)
      assert.ok(Math.abs(s - local) <= 0.5 / dpr + 1e-9, `snap moves at most half a device pixel`)
    }
  }
}

// layout centres in the box and keeps every edge on the device grid.
{
  const l = Pixel.layout({ iconSize: 12, maxWidth: 12, artWidth: 10, artHeight: 10, dpr: 1,
    boxWidth: 12, boxHeight: 12, sceneX: 0, sceneY: 0 })
  assert.deepEqual(l, { devicePixel: 1, pixel: 1, paintedWidth: 10, paintedHeight: 10, x: 1, y: 1 })
}
{
  // Odd spare space at DPR 1: rounds to a whole pixel.
  const l = Pixel.layout({ iconSize: 12, maxWidth: 12, artWidth: 11, artHeight: 11, dpr: 1,
    boxWidth: 12, boxHeight: 12, sceneX: 0, sceneY: 0 })
  assert.equal(l.x, 1) // 0.5 rounds up
  assert.equal(l.paintedWidth, 11)
}
{
  // The bar centres its canvas at a half pixel. Art that fills the box can't
  // move onto the grid without leaving the box (which a bar button would
  // measure and shrink), so it stays centred, at x 0.
  const l = Pixel.layout({ iconSize: 12, maxWidth: 12, artWidth: 12, artHeight: 12, dpr: 1,
    boxWidth: 12, boxHeight: 12, sceneX: 7.5, sceneY: 3 })
  assert.equal(l.x, 0)
  assert.equal(l.y, 0)
}
{
  // Smaller art at a half-pixel origin does snap, inside the box.
  const l = Pixel.layout({ iconSize: 12, maxWidth: 12, artWidth: 10, artHeight: 10, dpr: 1,
    boxWidth: 12, boxHeight: 12, sceneX: 7.5, sceneY: 0 })
  assert.equal(l.x, 1.5)
  assert.ok(l.x >= 0 && l.x + l.paintedWidth <= 12)
}

// place(): snapped art always stays inside the box when it fits, and lands
// on the grid whenever there is room to move it there.
for (const dpr of [1, 1.25, 1.5, 5 / 3, 2, 3]) {
  for (const origin of [0, 5.5, 7.5, 2.3, 11.25, 13.875]) {
    for (const box of [12, 16]) {
      for (let devicePainted = 1; devicePainted <= Math.floor(box * dpr + 1e-9); devicePainted++) {
        const painted = devicePainted / dpr
        const x = Pixel.place(painted, box, origin, dpr)
        const where = `place(${painted}, ${box}, ${origin}, ${dpr})`
        assert.ok(x >= -1e-9 && x + painted <= box + 1e-9, `${where} = ${x} stays inside the box`)
        const device = (origin + x) * dpr
        const onGrid = Math.abs(device - Math.round(device)) < 1e-6
        // There's room to reach the grid unless the art fills the box to
        // within a device pixel of the box's own offset from the grid.
        const lo = origin * dpr, hi = (origin + box - painted) * dpr
        const reachable = Math.floor(hi + 1e-9) >= Math.ceil(lo - 1e-9)
        if (reachable) assert.ok(onGrid, `${where} = ${x} is on the device grid`)
        else assert.ok(Math.abs(x - (box - painted) / 2) < 1e-9, `${where} stays centred`)
      }
    }
  }
}
// Art bigger than the box just snaps.
assert.equal(Pixel.place(14, 12, 7.5, 1), -0.5) // centred at -1, 6.5 rounds to 7
{
  const dpr = 1.25
  const l = Pixel.layout({ iconSize: 12, maxWidth: 12, artWidth: 7, artHeight: 7, dpr,
    boxWidth: 12, boxHeight: 12, sceneX: 3.3, sceneY: 0 })
  assert.equal(l.devicePixel, 2)
  assert.equal(l.pixel, 1.6)
  for (let i = 0; i <= 7; i++) {
    const edge = (3.3 + l.x + i * l.pixel) * dpr
    assert.ok(Math.abs(edge - Math.round(edge)) < 1e-9, `edge ${i} on the device grid`)
  }
}
assert.equal(Pixel.layout({ iconSize: 12, maxWidth: 12, artWidth: 0, artHeight: 0, dpr: 1,
  boxWidth: 12, boxHeight: 12, sceneX: 0, sceneY: 0 }).paintedWidth, 0)

// validate
assert.deepEqual(Pixel.validate(["#.", ".o"]), { ok: true, width: 2, height: 2, error: "" })
assert.equal(Pixel.validate([]).ok, true)
assert.equal(Pixel.validate(undefined).ok, true)
assert.equal(Pixel.validate(null).ok, true)
assert.match(Pixel.validate(["##", "#"]).error, /ragged/)
assert.equal(Pixel.validate(["##", "#"]).ok, false)
assert.match(Pixel.validate(["#?"]).error, /unknown character "\?"/)
assert.equal(Pixel.validate("##").ok, false)
assert.equal(Pixel.validate([1, 2]).ok, false)
assert.equal(Pixel.validate(["x."]).ok, true)
// Non-BMP characters are reported whole, by character column, not as ragged.
assert.equal(Pixel.validate(["#\u{1F600}#", "###"]).error, 'unknown character "\u{1F600}" at row 0, column 1')
assert.equal(Pixel.validate(["###", "#\u{1F4C1}"]).error, 'unknown character "\u{1F4C1}" at row 1, column 1')
// Size cap.
assert.equal(Pixel.validate(Array(64).fill("#".repeat(64))).ok, true, "64 x 64 is allowed")
assert.match(Pixel.validate(Array(65).fill("#")).error, /65 rows, more than the 64 allowed/)
assert.match(Pixel.validate(["#".repeat(65)]).error, /65 pixels wide, more than the 64 allowed/)

// checkSize and the size guards.
assert.equal(Pixel.checkSize("iconSize", 12), "")
for (const bad of [NaN, Infinity, -Infinity, 0, -3, "12", undefined, null]) {
  assert.match(Pixel.checkSize("iconSize", bad), /^iconSize must be a positive number, got /, String(bad))
  assert.equal(Pixel.devicePixelSize(bad, 12, 6, 6, 1), 0, `devicePixelSize with iconSize ${bad}`)
  // A bad maxWidth means no width limit; a bad ratio means 1.
  assert.equal(Pixel.devicePixelSize(12, bad, 6, 6, 1), 2, `devicePixelSize with maxWidth ${bad}`)
  assert.equal(Pixel.devicePixelSize(12, 12, 6, 6, bad), 2, `devicePixelSize with dpr ${bad}`)
}
assert.equal(Pixel.layout({ iconSize: NaN, maxWidth: 12, artWidth: 6, artHeight: 6, dpr: 1,
  boxWidth: 12, boxHeight: 12, sceneX: 0, sceneY: 0 }).devicePixel, 0)

// compose: overlay anchored bottom-right; "." keeps the base, "x" clears it.
{
  const T = Pixel.TRANSPARENT, P = Pixel.PRIMARY, S = Pixel.SECONDARY
  const grid = Pixel.compose(
    ["####",
     "####",
     "####"],
    ["x.",
     "xo"])
  assert.deepEqual(grid, [
    [P, P, P, P],
    [P, P, T, P],
    [P, P, T, S],
  ])
  // Overlay larger than the base is cut off.
  assert.deepEqual(Pixel.compose(["#"], ["o.", ".o"]), [[S]])
  // A knockout in the base is just transparent.
  assert.deepEqual(Pixel.compose(["x#"], []), [[T, P]])
}

// runs merge same-colour neighbours per row.
assert.deepEqual(Pixel.runs(Pixel.compose(["##o.#", "....."], [])), [
  { x: 0, y: 0, w: 2, kind: Pixel.PRIMARY },
  { x: 2, y: 0, w: 1, kind: Pixel.SECONDARY },
  { x: 4, y: 0, w: 1, kind: Pixel.PRIMARY },
])

console.log("test_pixel.js: ok")
