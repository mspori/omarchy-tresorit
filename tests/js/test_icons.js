const assert = require("node:assert/strict")
const Pixel = require("../../ui/Pixel.js")
const Icons = require("../../ui/icons.js")

const logos = [
  // [name, bitmap, width, height, outline thickness on the vertical sides]
  ["LOGO_SMALL", Icons.LOGO_SMALL, 11, 12, 1],
  ["LOGO_LARGE", Icons.LOGO_LARGE, 23, 24, 2],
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

console.log("test_icons.js: ok")
