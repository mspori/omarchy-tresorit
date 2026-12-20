// Pixel-art bitmaps for ui/PixelIcon.qml, in the format Pixel.js describes
// ("." transparent, "#" primary, "o" secondary, "x" knockout).
//
// The logo is an unofficial, one-colour homage to the Tresorit mark: a
// pointy-top hexagon outline with a diagonal bar that leaves the left side
// at about half height and rises, parallel to the upper-left edge, until it
// meets the upper-right edge. Edges are clean 2:1 pixel stairs (the 30° of a
// hexagon). The bottom-right 5 x 5 corner holds only outline, so a state
// overlay can sit there with a knockout gap and the logo still reads.

// Bar size: 12 rows, to fill Style.bar.iconSize (12 px) with whole device
// pixels. Heavier than "1-pixel lines" so it holds its own next to the bar's
// Nerd Font glyphs (T64): the vertical sides are 2 pixels wide, and the 30°
// edges and the bar are stairs of overlapping 3-pixel runs, so every column
// of a slope holds one or two pixels. Full 2-pixel slopes fill the inside at
// this size and the hexagon reads as a blob.
var LOGO_SMALL = [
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
]

// Hero size: about double, 3-pixel lines (3 rows on the slopes and the bar,
// 3 columns on the sides), so its weight matches the bar logo's (T64).
var LOGO_LARGE = [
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
]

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

function logo(size) {
  return normaliseSize(size) === "large" ? LOGO_LARGE : LOGO_SMALL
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
    logo: logo,
    colourRole: colourRole,
    overlayFor: overlayFor,
  }
}
