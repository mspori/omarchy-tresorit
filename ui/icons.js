// Pixel-art bitmaps for ui/PixelIcon.qml, in the format Pixel.js describes
// ("." transparent, "#" primary, "o" secondary, "x" knockout).
//
// The logo is an unofficial, one-colour homage to the Tresorit mark: a
// pointy-top hexagon outline with a diagonal bar that leaves the left side
// at about half height and rises, parallel to the upper-left edge, until it
// meets the upper-right edge. Edges are clean 2:1 pixel stairs (the 30° of a
// hexagon). The bottom-right 5 x 5 corner holds only outline, so a state
// overlay (T26) can sit there with a knockout gap and the logo still reads.

// Bar size: 12 rows, to fill Style.bar.iconSize (12 px) with whole device
// pixels. 1-pixel lines.
var LOGO_SMALL = [
  ".....#.....",
  "...##.##...",
  ".##....###.",
  "#....##...#",
  "#..##.....#",
  "###.......#",
  "#.........#",
  "#.........#",
  "#.........#",
  ".##.....##.",
  "...##.##...",
  ".....#.....",
]

// Hero size: about double, 2-pixel lines.
var LOGO_LARGE = [
  "..........###..........",
  "........#######........",
  "......####...####......",
  "....####.......####....",
  "..####..........#####..",
  "####..........####.####",
  "##..........####.....##",
  "##........####.......##",
  "##......####.........##",
  "##....####...........##",
  "##..####.............##",
  "######...............##",
  "####.................##",
  "##...................##",
  "##...................##",
  "##...................##",
  "##...................##",
  "##...................##",
  "####...............####",
  "..####...........####..",
  "....####.......####....",
  "......####...####......",
  "........#######........",
  "..........###..........",
]

if (typeof module !== "undefined") {
  module.exports = {
    LOGO_SMALL: LOGO_SMALL,
    LOGO_LARGE: LOGO_LARGE,
  }
}
