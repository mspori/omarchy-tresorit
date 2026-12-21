// Pixel-art bitmaps for ui/PixelIcon.qml, in the format Pixel.js describes
// ("." transparent, "#" primary, "o" secondary, "x" knockout).
//
// The logo is an unofficial, one-colour homage to the Tresorit mark: a
// pointy-top hexagon outline with a diagonal bar that leaves the left side
// at about half height and rises, parallel to the upper-left edge, until it
// meets the upper-right edge. Edges are clean 2:1 pixel stairs (the 30° of a
// hexagon). The bottom-right 5 x 5 corner holds only outline, so a state
// overlay can sit there with a knockout gap and the logo still reads.

// Each logo comes in several heights, one bitmap per row count, smallest
// first; logoFor() picks the one that fills the box best at a whole number of
// device pixels per art pixel. One height isn't enough: the shell scales
// its bar and font sizes with the user's font size (Style.bar.iconSize is 12
// only at the default font size, 11 at `base-size = 11`), and a 12-row logo in
// an 11 px box is either cut or, at ratio 2, half size (T66).
//
// small, for the bar: every height from 10 to 16 rows. From 10 device pixels
// up, one of them times a whole number fills at least 80 % of the box.
// Heavier than "1-pixel lines" so it holds its own next to the bar's
// Nerd Font glyphs (T64): the vertical sides are 2 pixels wide, and the 30°
// edges and the bar are stairs of overlapping 3-pixel runs, so every column
// of a slope holds one or two pixels. Full 2-pixel slopes fill the inside at
// this size and the hexagon reads as a blob.
//
// large, for the hero: about double, 3-pixel lines (3 rows on the slopes and
// the bar, 3 columns on the sides), so its weight matches the bar logo's
// (T64). Its box is Style.font.display: 24 px at the default font size, 22 at
// `base-size = 11`.
var LOGOS = {
  small: [[
    "...###...",
    ".###.###.",
    "##...####",
    "##.###.##",
    "###....##",
    "##.....##",
    "##.....##",
    "##.....##",
    ".###.###.",
    "...###...",
  ], [
    "....###....",
    "..###.###..",
    "###....####",
    "##...###.##",
    "##.###...##",
    "####.....##",
    "##.......##",
    "##.......##",
    "###.....###",
    "..###.###..",
    "....###....",
  ], [
    "....###....",
    "..###.###..",
    "###....####",
    "##...###.##",
    "##.###...##",
    "####.....##",
    "##.......##",
    "##.......##",
    "##.......##",
    "###.....###",
    "..###.###..",
    "....###....",
  ], [
    "....###....",
    "..###.###..",
    "###....####",
    "##...###.##",
    "##.###...##",
    "####.....##",
    "##.......##",
    "##.......##",
    "##.......##",
    "##.......##",
    "###.....###",
    "..###.###..",
    "....###....",
  ], [
    "....####....",
    "..###..###..",
    "###....#####",
    "##...###..##",
    "##.###....##",
    "####......##",
    "##........##",
    "##........##",
    "##........##",
    "##........##",
    "##........##",
    "###......###",
    "..###..###..",
    "....####....",
  ], [
    ".....###.....",
    "...###.###...",
    ".###.....###.",
    "##.....###.##",
    "##...###...##",
    "##.###.....##",
    "####.......##",
    "##.........##",
    "##.........##",
    "##.........##",
    "##.........##",
    "##.........##",
    ".###.....###.",
    "...###.###...",
    ".....###.....",
  ], [
    ".....####.....",
    "...###..###...",
    ".###.....####.",
    "##.....###..##",
    "##...###....##",
    "##.###......##",
    "####........##",
    "##..........##",
    "##..........##",
    "##..........##",
    "##..........##",
    "##..........##",
    "##..........##",
    ".###......###.",
    "...###..###...",
    ".....####.....",
  ]],
  large: [[
    ".........###.........",
    ".......#######.......",
    ".....###########.....",
    "...######...######...",
    ".######.......######.",
    "#####.......#########",
    "###.......######..###",
    "###.....######....###",
    "###...######......###",
    "###.######........###",
    "########..........###",
    "######............###",
    "####..............###",
    "###...............###",
    "###...............###",
    "###...............###",
    "#####...........#####",
    ".######.......######.",
    "...######...######...",
    ".....###########.....",
    ".......#######.......",
    ".........###.........",
  ], [
    "..........###..........",
    "........#######........",
    "......###########......",
    "....######...######....",
    "..######.......######..",
    "######........#########",
    "####........######.####",
    "###.......######....###",
    "###.....######......###",
    "###...######........###",
    "###.######..........###",
    "########............###",
    "######..............###",
    "####................###",
    "###.................###",
    "###.................###",
    "###.................###",
    "####...............####",
    "######...........######",
    "..######.......######..",
    "....######...######....",
    "......###########......",
    "........#######........",
    "..........###..........",
  ]],
}

// The logos at the default font size.
var LOGO_SMALL = LOGOS.small[2]
var LOGO_LARGE = LOGOS.large[1]

// State overlays (T26). Each glyph is 5 x 5, drawn with "#" on ".". It
// sits in the logo's bottom-right corner; overlay() turns it into a
// PixelIcon overlay that also clears the logo under the glyph's whole box
// and a gap above and left of it, so logo lines never touch the glyph.
// Small overlays are the glyph with a 1-pixel gap (6 x 6); large ones are the
// glyph at double size with a 2-pixel gap (12 x 12).
var GLYPH_SIZE = 5

var GLYPHS = {
  // An up and a down arrow, each with one barb so their long shafts fit
  // side by side; they swap sides between the two frames.
  syncing1: [
    ".#...",
    "##.#.",
    ".#.#.",
    ".#.##",
    "...#.",
  ],
  syncing2: [
    "...#.",
    ".#.##",
    ".#.#.",
    "##.#.",
    ".#...",
  ],
  // Two bars.
  paused: [
    "##.##",
    "##.##",
    "##.##",
    "##.##",
    "##.##",
  ],
  // A padlock.
  signedOut: [
    ".###.",
    ".#.#.",
    "#####",
    "##.##",
    "#####",
  ],
  attention: [
    "..#..",
    "..#..",
    "..#..",
    ".....",
    "..#..",
  ],
  missing: [
    ".###.",
    "#...#",
    "..##.",
    ".....",
    "..#..",
  ],
}

// Gap and scale per size variant.
var OVERLAY_SIZES = {
  small: { gap: 1, scale: 1 },
  large: { gap: 2, scale: 2 },
}

// A glyph as an overlay: ink stays "#", everything else becomes "x"
// (knockout), scaled up and with `gap` knockout rows on top and columns on
// the left.
function overlay(glyph, gap, scale) {
  if (!glyph || glyph.length === 0 || glyph[0].length === 0) return []
  var rows = []
  for (var y = 0; y < glyph.length; y++) {
    var row = ""
    for (var x = 0; x < glyph[y].length; x++) {
      var cell = glyph[y][x] === "#" ? "#" : "x"
      for (var i = 0; i < scale; i++) row += cell
    }
    for (var j = 0; j < scale; j++) rows.push(row)
  }
  var pad = ""
  for (var k = 0; k < gap; k++) pad += "x"
  var out = []
  var blank = pad + rows[0].replace(/./g, "x")
  for (var g = 0; g < gap; g++) out.push(blank)
  for (var r = 0; r < rows.length; r++) out.push(pad + rows[r])
  return out
}

function buildOverlays(size) {
  var o = OVERLAY_SIZES[size]
  var out = {}
  for (var name in GLYPHS) out[name] = overlay(GLYPHS[name], o.gap, o.scale)
  return out
}

var OVERLAYS = {
  small: buildOverlays("small"),
  large: buildOverlays("large"),
}

// The six bar icon statuses (contracts §11) and the colour role of each:
// "dim" (Qt.darker(foreground, 1.55)), "urgent" or "foreground".
var STATUSES = ["idle", "syncing", "paused", "signedOut", "attention", "missing"]

var STATUS_COLOUR = {
  idle: "foreground",
  syncing: "foreground",
  paused: "dim",
  signedOut: "dim",
  attention: "urgent",
  missing: "dim",
}

// An unknown status (or none) is shown as idle.
function normaliseStatus(status) {
  return STATUS_COLOUR.hasOwnProperty(status) ? status : "idle"
}

function normaliseSize(size) {
  return size === "large" ? "large" : "small"
}

// The logo for a box `available` device pixels high (Pixel.deviceHeight()):
// the one that is tallest when drawn at the largest whole number of device
// pixels per art pixel that fits; of equally tall ones, the one with the
// larger pixels, which keeps the lines' weight. The smallest logo when none
// fits or the height is unknown.
function logoFor(size, available) {
  var family = LOGOS[normaliseSize(size)]
  var best = family[0]
  var bestHeight = 0
  for (var i = 0; i < family.length; i++) {
    var rows = family[i].length
    var height = Math.floor(available / rows) * rows
    if (height > bestHeight) {
      best = family[i]
      bestHeight = height
    }
  }
  return best
}

function colourRole(status) {
  return STATUS_COLOUR[normaliseStatus(status)]
}

// The overlay for a status, size and animation frame (0 or 1; only syncing
// has two). idle has none.
function overlayFor(status, size, frame) {
  var s = normaliseStatus(status)
  if (s === "idle") return []
  var set = OVERLAYS[normaliseSize(size)]
  if (s === "syncing") return frame === 1 ? set.syncing2 : set.syncing1
  return set[s]
}

if (typeof module !== "undefined") {
  module.exports = {
    LOGOS: LOGOS,
    LOGO_SMALL: LOGO_SMALL,
    LOGO_LARGE: LOGO_LARGE,
    GLYPH_SIZE: GLYPH_SIZE,
    GLYPHS: GLYPHS,
    OVERLAY_SIZES: OVERLAY_SIZES,
    OVERLAYS: OVERLAYS,
    STATUSES: STATUSES,
    overlay: overlay,
    normaliseStatus: normaliseStatus,
    normaliseSize: normaliseSize,
    logoFor: logoFor,
    colourRole: colourRole,
    overlayFor: overlayFor,
  }
}
