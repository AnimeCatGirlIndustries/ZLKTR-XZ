//! The face the screen's text is set in until fonts are baked: xzii's stand-in (its
//! deck/gfx/font.zig and the cells its painter laid out, display/Painter.zig:41-73), as a
//! `draw.Face`. It has a space, the digits, the capitals and the marks numbers are written
//! with (. + - % /): five by seven drawings, each drawn twice its size in a cell 12 wide and 16
//! tall with a pixel's margin. A small letter is its capital. What it lacks is the box.
//!
//! Here are the face's measures (where each glyph is in the face's page and how the pen
//! moves) and the page itself, which a display is given once.
const std = @import("std");
const draw = @import("draw");
const Glyph = draw.text.Glyph;

/// A cell of the page: a glyph's ten by fourteen pixels with a pixel's margin all round.
const cell_w = 12;
const cell_h = 16;
const margin = 1;
/// Cells across the page.
const across = 16;

/// The face's drawings, in the page's order: a space, the digits, the capitals, the five
/// marks, then the box.
const drawings = 1 + 10 + 26 + 5 + 1;
const box_drawing = drawings - 1;

/// The page's size: every drawing in its cell, `across` a row.
const page_w = across * cell_w;
const page_h = ((drawings + across - 1) / across) * cell_h;

/// The drawings: five by seven, a row five bits with the left pixel the highest (xzii
/// deck/gfx/font.zig, and the box, which is new).
const drawn = [drawings][7]u5{
    .{ 0, 0, 0, 0, 0, 0, 0 },
    .{ 0b01110, 0b10001, 0b10011, 0b10101, 0b11001, 0b10001, 0b01110 },
    .{ 0b00100, 0b01100, 0b00100, 0b00100, 0b00100, 0b00100, 0b01110 },
    .{ 0b01110, 0b10001, 0b00001, 0b00010, 0b00100, 0b01000, 0b11111 },
    .{ 0b11110, 0b00001, 0b00001, 0b01110, 0b00001, 0b00001, 0b11110 },
    .{ 0b00010, 0b00110, 0b01010, 0b10010, 0b11111, 0b00010, 0b00010 },
    .{ 0b11111, 0b10000, 0b11110, 0b00001, 0b00001, 0b10001, 0b01110 },
    .{ 0b00110, 0b01000, 0b10000, 0b11110, 0b10001, 0b10001, 0b01110 },
    .{ 0b11111, 0b00001, 0b00010, 0b00100, 0b01000, 0b01000, 0b01000 },
    .{ 0b01110, 0b10001, 0b10001, 0b01110, 0b10001, 0b10001, 0b01110 },
    .{ 0b01110, 0b10001, 0b10001, 0b01111, 0b00001, 0b00010, 0b01100 },
    .{ 0b01110, 0b10001, 0b10001, 0b11111, 0b10001, 0b10001, 0b10001 },
    .{ 0b11110, 0b10001, 0b10001, 0b11110, 0b10001, 0b10001, 0b11110 },
    .{ 0b01110, 0b10001, 0b10000, 0b10000, 0b10000, 0b10001, 0b01110 },
    .{ 0b11110, 0b10001, 0b10001, 0b10001, 0b10001, 0b10001, 0b11110 },
    .{ 0b11111, 0b10000, 0b10000, 0b11110, 0b10000, 0b10000, 0b11111 },
    .{ 0b11111, 0b10000, 0b10000, 0b11110, 0b10000, 0b10000, 0b10000 },
    .{ 0b01110, 0b10001, 0b10000, 0b10111, 0b10001, 0b10001, 0b01111 },
    .{ 0b10001, 0b10001, 0b10001, 0b11111, 0b10001, 0b10001, 0b10001 },
    .{ 0b01110, 0b00100, 0b00100, 0b00100, 0b00100, 0b00100, 0b01110 },
    .{ 0b00111, 0b00010, 0b00010, 0b00010, 0b00010, 0b10010, 0b01100 },
    .{ 0b10001, 0b10010, 0b10100, 0b11000, 0b10100, 0b10010, 0b10001 },
    .{ 0b10000, 0b10000, 0b10000, 0b10000, 0b10000, 0b10000, 0b11111 },
    .{ 0b10001, 0b11011, 0b10101, 0b10101, 0b10001, 0b10001, 0b10001 },
    .{ 0b10001, 0b11001, 0b10101, 0b10011, 0b10001, 0b10001, 0b10001 },
    .{ 0b01110, 0b10001, 0b10001, 0b10001, 0b10001, 0b10001, 0b01110 },
    .{ 0b11110, 0b10001, 0b10001, 0b11110, 0b10000, 0b10000, 0b10000 },
    .{ 0b01110, 0b10001, 0b10001, 0b10001, 0b10101, 0b10010, 0b01101 },
    .{ 0b11110, 0b10001, 0b10001, 0b11110, 0b10100, 0b10010, 0b10001 },
    .{ 0b01111, 0b10000, 0b10000, 0b01110, 0b00001, 0b00001, 0b11110 },
    .{ 0b11111, 0b00100, 0b00100, 0b00100, 0b00100, 0b00100, 0b00100 },
    .{ 0b10001, 0b10001, 0b10001, 0b10001, 0b10001, 0b10001, 0b01110 },
    .{ 0b10001, 0b10001, 0b10001, 0b10001, 0b10001, 0b01010, 0b00100 },
    .{ 0b10001, 0b10001, 0b10001, 0b10101, 0b10101, 0b11011, 0b10001 },
    .{ 0b10001, 0b10001, 0b01010, 0b00100, 0b01010, 0b10001, 0b10001 },
    .{ 0b10001, 0b10001, 0b01010, 0b00100, 0b00100, 0b00100, 0b00100 },
    .{ 0b11111, 0b00001, 0b00010, 0b00100, 0b01000, 0b10000, 0b11111 },
    .{ 0, 0, 0, 0, 0, 0b01100, 0b01100 },
    .{ 0, 0b00100, 0b00100, 0b11111, 0b00100, 0b00100, 0 },
    .{ 0, 0, 0, 0b11111, 0, 0, 0 },
    .{ 0b11000, 0b11001, 0b00010, 0b00100, 0b01000, 0b10011, 0b00011 },
    // a slash, for the beat fractions (new)
    .{ 0b00001, 0b00001, 0b00010, 0b00100, 0b01000, 0b10000, 0b10000 },
    // the box: what is drawn for a character the face lacks
    .{ 0b11111, 0b10001, 0b10001, 0b10001, 0b10001, 0b10001, 0b11111 },
};

/// The page's pixels: each drawing twice its size in its cell, a pixel all covered or not.
const coverage: [page_w * page_h]u8 = made: {
    @setEvalBranchQuota(100_000);
    var out: [page_w * page_h]u8 = @splat(0);
    for (drawn, 0..) |rows, n| {
        const x0 = (n % across) * cell_w + margin;
        const y0 = (n / across) * cell_h + margin;
        for (rows, 0..) |row, y| {
            for (0..5) |x| {
                if ((row >> (4 - x)) & 1 == 0) continue;
                for (0..2) |dy| {
                    for (0..2) |dx| out[(y0 + 2 * y + dy) * page_w + x0 + 2 * x + dx] = 255;
                }
            }
        }
    }
    break :made out;
};

/// The face's page, as a display is given it.
pub const page: draw.text.Page = .{ .width = page_w, .height = page_h, .coverage = &coverage };

/// `bytes` as the face can draw them, written into `out` as far as it holds: a character the
/// face lacks becomes a minus, so a name from elsewhere (a desktop's, as it announces it)
/// reads as itself where it can and never as boxes.
pub fn fold(bytes: []const u8, out: []u8) []const u8 {
    const n = @min(bytes.len, out.len);
    for (bytes[0..n], out[0..n]) |c, *o| o.* = if (drawing(c) != null) c else '-';
    return out[0..n];
}

/// Which drawing a character is; null for one the face lacks.
fn drawing(c: u8) ?u8 {
    return switch (c) {
        ' ' => 0,
        '0'...'9' => 1 + (c - '0'),
        'A'...'Z' => 11 + (c - 'A'),
        'a'...'z' => 11 + (c - 'a'),
        '.' => 37,
        '+' => 38,
        '-' => 39,
        '%' => 40,
        '/' => 41,
        else => null,
    };
}

/// The glyph of a drawing: its cell less the margin, sitting a pixel right of the pen with
/// its foot on the baseline, the pen moving a cell on.
fn glyph(n: u8) Glyph {
    return .{
        .x = @as(u16, n % across) * cell_w + margin,
        .y = @as(u16, n / across) * cell_h + margin,
        .w = cell_w - 2 * margin,
        .h = cell_h - 2 * margin,
        .left = margin,
        .top = cell_h - 2 * margin,
        .advance = cell_w,
    };
}

/// The code point the box is kept at: a control, which no run ever draws as itself.
const box_at = 0x7F;

/// A line is a cell tall: the baseline a pixel above its foot, since nothing in the face
/// hangs below it.
pub const face: draw.Face = made: {
    var f: draw.Face = .{ .ascent = cell_h - margin, .descent = margin, .box = box_at, .glyphs = @splat(.none) };
    for (0..256) |c| {
        if (drawing(@intCast(c))) |n| f.glyphs[c] = glyph(n);
    }
    // a space is a cell of nothing: the pen moves and nothing is drawn
    f.glyphs[' '].w = 0;
    f.glyphs[' '].h = 0;
    f.glyphs[box_at] = glyph(box_drawing);
    break :made f;
};

/// A line's height, and a glyph's width: every glyph of this face moves the pen the same.
pub const line = cell_h;
pub const advance = cell_w;

const testing = std.testing;

test "every glyph is inside the page, and no two drawings share a cell" {
    var cells: std.StaticBitSet(page_w / cell_w * (page_h / cell_h)) = .empty;
    for (face.glyphs, 0..) |g, c| {
        if (g.advance == 0 or g.w == 0) continue;
        try testing.expect(g.x + g.w <= page_w and g.y + g.h <= page_h);
        const cell = g.y / cell_h * across + g.x / cell_w;
        // a small letter is its capital, and nothing else is drawn twice
        const again = c >= 'a' and c <= 'z';
        try testing.expectEqual(again, cells.isSet(cell));
        cells.set(cell);
    }
    // every drawing but the space has a cell
    try testing.expectEqual(@as(usize, drawings - 1), cells.count());
}

test "a glyph fills its line less a pixel's margin, a cell on from the last" {
    var out: [draw.text.run_most]draw.text.Placed = undefined;
    const run = draw.text.place(&face, "A1", std.math.maxInt(u16), &out);
    try testing.expectEqual(draw.text.Run{ .count = 2, .advance = 2 * advance }, run);
    try testing.expectEqual(draw.text.Placed{ .dx = margin, .dy = margin, .glyph = 'A' }, out[0]);
    try testing.expectEqual(draw.text.Placed{ .dx = advance + margin, .dy = margin, .glyph = '1' }, out[1]);
    try testing.expectEqual(@as(u8, line), face.ascent + face.descent);
}

test "a small letter is its capital's glyph, and what the face lacks is the box" {
    try testing.expectEqual(face.glyphs['D'], face.glyphs['d']);
    var out: [draw.text.run_most]draw.text.Placed = undefined;
    // an underscore and a bracket have no drawing; the space between them is a space
    const run = draw.text.place(&face, "_ (", std.math.maxInt(u16), &out);
    try testing.expectEqual(draw.text.Run{ .count = 2, .advance = 3 * advance }, run);
    for (out[0..2]) |p| try testing.expectEqual(@as(u16, box_at), p.glyph);
}

/// The page's pixel at `x`, `y` of a glyph's rectangle: covered or not.
fn covered(g: Glyph, x: usize, y: usize) bool {
    return page.coverage[(g.y + y) * page.width + g.x + x] != 0;
}

test "the page holds each drawing twice its size: a one's stem, a minus across the middle, a slash, the box's edge" {
    // the stem of a 1 is its middle column: pixels 4 and 5 of ten, all the way down
    const one = face.glyphs['1'];
    try testing.expect(covered(one, 4, 6) and covered(one, 5, 7) and !covered(one, 0, 6) and !covered(one, 9, 6));
    // a minus is one row of the seven, the fourth: rows 6 and 7 of fourteen, edge to edge
    const minus = face.glyphs['-'];
    try testing.expect(covered(minus, 0, 6) and covered(minus, 9, 7) and !covered(minus, 4, 5) and !covered(minus, 4, 8));
    // a slash runs from the foot on the left to the top on the right
    const slash = face.glyphs['/'];
    try testing.expect(covered(slash, 0, 13) and covered(slash, 9, 0) and !covered(slash, 0, 0) and !covered(slash, 9, 13));
    // the box is its outline: its corners and edges, and nothing inside
    const box = face.glyphs[face.box];
    try testing.expect(covered(box, 0, 0) and covered(box, 9, 13) and covered(box, 0, 7) and !covered(box, 4, 6));
    // a cell's margin is never covered, so no glyph touches its neighbour
    try testing.expect(page.coverage[(one.y - 1) * page.width + one.x] == 0 and page.coverage[one.y * page.width + one.x - 1] == 0);
}

test "a name folded to the face: what it can draw kept, small letters among it, anything else a minus" {
    var out: [32]u8 = undefined;
    try testing.expectEqualStrings("Studio Mac-2", fold("Studio Mac-2", &out));
    try testing.expectEqualStrings("lee-s laptop", fold("lee's laptop", &out));
    try testing.expectEqualStrings("caf--", fold("caf\xc3\xa9", &out));
    var short: [4]u8 = undefined;
    try testing.expectEqualStrings("DESK", fold("DESKTOP", &short));
}
