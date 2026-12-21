// Pure pixel-art maths for ui/PixelIcon.qml, shared with the node tests.
//
// A bitmap is an array of equal-length strings, one per row:
//   "."  transparent
//   "#"  primary colour
//   "o"  secondary colour
//   "x"  knockout: transparent, and in an overlay it also clears the base
//        pixel under it (so an overlay keeps a gap around its shape)
// An overlay is a second bitmap anchored to the base's bottom-right corner.
// Its "." pixels leave the base as it is.

var TRANSPARENT = 0
var PRIMARY = 1
var SECONDARY = 2
var KNOCKOUT = 3

var CELL = { ".": TRANSPARENT, "#": PRIMARY, "o": SECONDARY, "x": KNOCKOUT }

// The largest bitmap accepted, in art pixels each way. Larger input is a
// mistake (a bar icon is 12 px) and would create thousands of items.
var MAX_SIZE = 64

// Checks a bitmap. Returns { ok, width, height, error }. An empty or missing
// bitmap is valid and has size 0 x 0 (nothing to draw, nothing to warn about).
// Width and columns count characters (code points), so an emoji is reported
// whole and counts once.
function validate(bitmap) {
  if (bitmap === undefined || bitmap === null) return { ok: true, width: 0, height: 0, error: "" }
  if (!Array.isArray(bitmap) && !(typeof bitmap === "object" && typeof bitmap.length === "number"))
    return bad("bitmap is not an array of strings")
  var height = bitmap.length
  if (height === 0) return { ok: true, width: 0, height: 0, error: "" }
  if (height > MAX_SIZE) return bad("bitmap has " + height + " rows, more than the " + MAX_SIZE + " allowed")
  var width = -1
  for (var y = 0; y < height; y++) {
    var row = bitmap[y]
    if (typeof row !== "string") return bad("row " + y + " is not a string")
    // Characters first, so an emoji is named rather than reported as a
    // ragged row (it is two UTF-16 units).
    var column = 0
    for (var i = 0; i < row.length; column++) {
      var code = row.codePointAt(i)
      var ch = String.fromCodePoint(code)
      if (!CELL.hasOwnProperty(ch))
        return bad("unknown character " + JSON.stringify(ch) + " at row " + y + ", column " + column)
      i += ch.length
    }
    if (width < 0) width = column
    else if (column !== width)
      return bad("ragged bitmap: row " + y + " has " + column + " pixels, row 0 has " + width)
    if (width > MAX_SIZE) return bad("bitmap is " + width + " pixels wide, more than the " + MAX_SIZE + " allowed")
  }
  if (width === 0) return { ok: true, width: 0, height: 0, error: "" }
  return { ok: true, width: width, height: height, error: "" }
}

function bad(error) {
  return { ok: false, width: 0, height: 0, error: error }
}

function positive(value) {
  return typeof value === "number" && isFinite(value) && value > 0
}

// Checks a size property (iconSize, maxWidth): "" when it is a positive
// finite number, else the problem.
function checkSize(name, value) {
  return positive(value) ? "" : name + " must be a positive number, got " + String(value)
}

// The whole device pixels in iconSize logical px at the given ratio, for
// picking art that fits; 0 for an iconSize that isn't a positive finite number.
function deviceHeight(iconSize, dpr) {
  if (!positive(iconSize)) return 0
  // The epsilon absorbs float noise such as 12 * 1.1666... = 13.999999.
  return Math.floor(iconSize * (positive(dpr) ? dpr : 1) + 1e-6)
}

// Device pixels per art pixel: the largest integer that fits artHeight art
// pixels into iconSize logical px (and artWidth into maxWidth logical px) at
// the given device pixel ratio. Never below 1: art bigger than the box still
// draws, one device pixel per art pixel, rather than vanishing.
//
// Returns 0 (draw nothing) for no art or an iconSize that isn't a positive
// finite number. A maxWidth that isn't one means no width limit.
function devicePixelSize(iconSize, maxWidth, artWidth, artHeight, dpr) {
  if (!(artWidth > 0) || !(artHeight > 0) || !positive(iconSize)) return 0
  var ratio = positive(dpr) ? dpr : 1
  // The epsilon absorbs float noise such as 12 * 1.1666... = 13.999999.
  var eps = 1e-6
  var fit = Math.floor(iconSize * ratio / artHeight + eps)
  if (positive(maxWidth)) fit = Math.min(fit, Math.floor(maxWidth * ratio / artWidth + eps))
  return Math.max(1, fit)
}

// Moves a logical coordinate, local to an item whose top-left sits at
// sceneOrigin (logical px in the window), so it lands on a device pixel.
function snap(local, sceneOrigin, dpr) {
  var ratio = positive(dpr) ? dpr : 1
  var origin = sceneOrigin || 0
  return Math.round((origin + local) * ratio) / ratio - origin
}

// Places art of `painted` logical px, centred in a box of `box` logical px
// whose left edge is at `origin` in the window. It snaps to the device grid
// only where that keeps the art inside the box: a bar button measures the box
// and scales it to fit, so art poking out of it would shrink the whole icon.
// It takes whichever neighbouring device pixel (below or above) stays inside
// and is nearer. When neither does (the art fills the box and the box sits
// between device pixels) the art stays centred: every edge then has the same
// fractional offset, so unsmoothed rectangles still rasterise to whole,
// equal pixels, just as the box itself would.
function place(painted, box, origin, dpr) {
  var ratio = positive(dpr) ? dpr : 1
  var org = origin || 0
  var centred = (box - painted) / 2
  var eps = 1e-6
  if (painted > box + eps) return snap(centred, org, ratio)
  var device = (org + centred) * ratio
  var down = Math.floor(device + eps)
  var up = Math.ceil(device - eps)
  var best = null
  var candidates = Math.round(device) === up ? [up, down] : [down, up]
  for (var i = 0; i < candidates.length; i++) {
    var local = candidates[i] / ratio - org
    if (local >= -eps && local + painted <= box + eps) { best = local; break }
  }
  return best === null ? centred : best
}

// Where and how large the art draws inside a box of boxWidth x boxHeight
// logical px. Returns { devicePixel, pixel, paintedWidth, paintedHeight, x, y }:
// pixel is one art pixel in logical px; x, y are the art's top-left, centred in
// the box and snapped to the device grid where it fits (see place()).
function layout(opts) {
  var dpr = positive(opts.dpr) ? opts.dpr : 1
  var dp = devicePixelSize(opts.iconSize, opts.maxWidth, opts.artWidth, opts.artHeight, dpr)
  if (dp === 0) return { devicePixel: 0, pixel: 0, paintedWidth: 0, paintedHeight: 0, x: 0, y: 0 }
  var pixel = dp / dpr
  var paintedWidth = opts.artWidth * pixel
  var paintedHeight = opts.artHeight * pixel
  var x = place(paintedWidth, opts.boxWidth, opts.sceneX, dpr)
  var y = place(paintedHeight, opts.boxHeight, opts.sceneY, dpr)
  return { devicePixel: dp, pixel: pixel, paintedWidth: paintedWidth, paintedHeight: paintedHeight, x: x, y: y }
}

// Combines a base and an optional overlay (both already valid) into rows of
// cell codes: TRANSPARENT, PRIMARY or SECONDARY. The overlay is anchored to
// the base's bottom-right; any part of it outside the base is cut off.
function compose(bitmap, overlay) {
  var height = bitmap ? bitmap.length : 0
  var width = height > 0 ? bitmap[0].length : 0
  var grid = []
  for (var y = 0; y < height; y++) {
    var row = []
    for (var x = 0; x < width; x++) {
      var c = CELL[bitmap[y][x]]
      row.push(c === KNOCKOUT ? TRANSPARENT : c)
    }
    grid.push(row)
  }
  var oh = overlay ? overlay.length : 0
  var ow = oh > 0 ? overlay[0].length : 0
  for (var oy = 0; oy < oh; oy++) {
    var gy = height - oh + oy
    if (gy < 0) continue
    for (var ox = 0; ox < ow; ox++) {
      var gx = width - ow + ox
      if (gx < 0) continue
      var o = CELL[overlay[oy][ox]]
      if (o === TRANSPARENT) continue
      grid[gy][gx] = o === KNOCKOUT ? TRANSPARENT : o
    }
  }
  return grid
}

// Merges each row's neighbouring pixels of one colour into runs, so a row of
// the logo is a few rectangles rather than one per pixel. Returns
// [{ x, y, w, kind }] in art pixels, kind PRIMARY or SECONDARY.
function runs(grid) {
  var out = []
  for (var y = 0; y < grid.length; y++) {
    var row = grid[y]
    var x = 0
    while (x < row.length) {
      var kind = row[x]
      var start = x
      while (x < row.length && row[x] === kind) x++
      if (kind !== TRANSPARENT) out.push({ x: start, y: y, w: x - start, kind: kind })
    }
  }
  return out
}

if (typeof module !== "undefined") {
  module.exports = {
    TRANSPARENT: TRANSPARENT,
    PRIMARY: PRIMARY,
    SECONDARY: SECONDARY,
    MAX_SIZE: MAX_SIZE,
    validate: validate,
    checkSize: checkSize,
    place: place,
    deviceHeight: deviceHeight,
    devicePixelSize: devicePixelSize,
    snap: snap,
    layout: layout,
    compose: compose,
    runs: runs
  }
}
