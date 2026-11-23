//! The face the screen's text is set in until fonts are baked: xzii's stand-in (its
//! deck/gfx/font.zig and the cells its painter laid out, display/Painter.zig:41-73), as a
//! `draw.Face`. It has a space, the digits, the capitals and the marks numbers are written
//! with (. + - %): five by seven drawings, each drawn twice its size in a cell 12 wide and 16
//! tall with a pixel's margin. A small letter is its capital. What it lacks is the box.
//!
//! Here are the face's measures: where each glyph is in the face's page and how the pen
//! moves. The page's pixels come with the display that is given them.
const std = @import("std");
const draw = @import("draw");
const Glyph = draw.text.Glyph;

/// A cell of the page: a glyph's ten by fourteen pixels with a pixel's margin all round.
const cell_w = 12;
const cell_h = 16;
const margin = 1;
/// Cells across the page.
const across = 16;

/// The face's drawings, in the page's order: a space, the digits, the capitals, the four
/// marks, then the box.
const drawings = 1 + 10 + 26 + 4 + 1;
const box_drawing = drawings - 1;

/// The page: every drawing in its cell, `across` a row.
pub const page = struct {
    pub const width = across * cell_w;
    pub const height = ((drawings + across - 1) / across) * cell_h;
};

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
    var cells: std.StaticBitSet(page.width / cell_w * (page.height / cell_h)) = .empty;
    for (face.glyphs, 0..) |g, c| {
        if (g.advance == 0 or g.w == 0) continue;
        try testing.expect(g.x + g.w <= page.width and g.y + g.h <= page.height);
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
