//! The face the screen's text is set in, as a `draw.Face`: Spleen 8x16 (vendor/spleen/), a
//! monospaced bitmap face of the printable characters of U+0020 to U+00FF (the ASCII
//! characters and Latin-1's, accented letters among them), each 8 pixels across and 16
//! tall, 12 above the baseline and 4 below it. A file's name, a desktop's or a track's reads
//! as itself in it but for a character past U+00FF, which is the box, as anything the face
//! lacks is (`draw.text`).
//!
//! Here are the face's measures (where each glyph is in the face's page and how the pen
//! moves) and the page itself, which a display is given once, both made at compile time
//! from the vendored file.
const std = @import("std");
const draw = @import("zlktr_core").draw;
const Glyph = draw.text.Glyph;

/// The face's file, as vendored: Glyph Bitmap Distribution Format, a glyph its code point,
/// its box and its rows of pixels in hexadecimal.
const bdf = @embedFile("spleen");

/// The most drawings the file may hold: the first 256 code points, which is what a face
/// holds.
const most = 256;

/// What the file says: every glyph's code point and rows, and the box they all share.
const Font = struct {
    /// The glyphs' shared box: its width and height, and its corner's place from the pen on
    /// the baseline.
    w: u8 = 0,
    h: u8 = 0,
    x: i8 = 0,
    y: i8 = 0,
    ascent: u8 = 0,
    descent: u8 = 0,
    count: usize = 0,
    points: [most]u8 = undefined,
    /// A glyph's rows from the top, a row a byte with the left pixel the highest bit.
    rows: [most][16]u8 = undefined,
};

const font: Font = parse: {
    @setEvalBranchQuota(4_000_000);
    var f: Font = .{};
    var row: usize = 0;
    var in_bitmap = false;
    var lines = std.mem.tokenizeScalar(u8, bdf, '\n');
    while (lines.next()) |l| {
        var words = std.mem.tokenizeScalar(u8, l, ' ');
        const key = words.next() orelse continue;
        if (in_bitmap) {
            if (std.mem.eql(u8, key, "ENDCHAR")) {
                std.debug.assert(row == f.h);
                in_bitmap = false;
                f.count += 1;
            } else {
                f.rows[f.count][row] = std.fmt.parseInt(u8, key, 16) catch unreachable;
                row += 1;
            }
            continue;
        }
        const eql = struct {
            fn is(a: []const u8, b: []const u8) bool {
                return std.mem.eql(u8, a, b);
            }
        }.is;
        if (eql(key, "FONTBOUNDINGBOX")) {
            f.w = number(u8, words.next());
            f.h = number(u8, words.next());
            f.x = number(i8, words.next());
            f.y = number(i8, words.next());
            // a row is a byte, and a glyph is at most a line's rows
            std.debug.assert(f.w <= 8 and f.h <= 16);
        } else if (eql(key, "FONT_ASCENT")) {
            f.ascent = number(u8, words.next());
        } else if (eql(key, "FONT_DESCENT")) {
            f.descent = number(u8, words.next());
        } else if (eql(key, "ENCODING")) {
            f.points[f.count] = number(u8, words.next());
        } else if (eql(key, "DWIDTH")) {
            // a monospaced face: every glyph moves the pen its box's width
            std.debug.assert(number(u8, words.next()) == f.w);
        } else if (eql(key, "BBX")) {
            // and every glyph's box is the face's
            std.debug.assert(number(u8, words.next()) == f.w and number(u8, words.next()) == f.h);
            std.debug.assert(number(i8, words.next()) == f.x and number(i8, words.next()) == f.y);
        } else if (eql(key, "BITMAP")) {
            in_bitmap = true;
            row = 0;
        }
    }
    // the glyphs' box is the line: from the ascent's top to the descent's foot
    std.debug.assert(f.h == f.ascent + f.descent and f.y == -@as(i8, f.descent));
    break :parse f;
};

fn number(comptime T: type, word: ?[]const u8) T {
    return std.fmt.parseInt(T, word.?, 10) catch unreachable;
}

/// A cell of the page: a glyph's box with a pixel's margin all round, so no glyph touches
/// its neighbour.
const margin = 1;
const cell_w = font.w + 2 * margin;
const cell_h = font.h + 2 * margin;
/// Cells across the page.
const across = 25;

/// The face's drawings: the file's glyphs in its order, then the box.
const drawings = font.count + 1;
const box_drawing = drawings - 1;

/// The page's size: every drawing in its cell, `across` a row.
const page_w = across * cell_w;
const page_h = ((drawings + across - 1) / across) * cell_h;

/// The box: what is drawn for a character the face lacks. An outline as tall as a capital,
/// across the glyph less a pixel each side.
const box_rows: [16]u8 = made: {
    var rows: [16]u8 = @splat(0);
    rows[2] = 0x7E;
    for (3..11) |r| rows[r] = 0x42;
    rows[11] = 0x7E;
    break :made rows;
};

fn rowsOf(n: usize) [16]u8 {
    return if (n == box_drawing) box_rows else font.rows[n];
}

/// The page's pixels: each drawing in its cell, a pixel all covered or not.
const coverage: [page_w * page_h]u8 = made: {
    @setEvalBranchQuota(1_000_000);
    var out: [page_w * page_h]u8 = @splat(0);
    for (0..drawings) |n| {
        const x0 = (n % across) * cell_w + margin;
        const y0 = (n / across) * cell_h + margin;
        for (rowsOf(n)[0..font.h], 0..) |row, y| {
            for (0..font.w) |x| {
                if ((row >> (7 - x)) & 1 != 0) out[(y0 + y) * page_w + x0 + x] = 255;
            }
        }
    }
    break :made out;
};

/// The face's page, as a display is given it.
pub const page: draw.text.Page = .{ .width = page_w, .height = page_h, .coverage = &coverage };

/// The glyph of a drawing: its box, sitting at the pen with its foot the descent below the
/// baseline, the pen moving its width on. A drawing of no pixels (a space) is a glyph of no
/// size, which moves the pen and draws nothing.
fn glyph(n: usize) Glyph {
    const empty = std.mem.allEqual(u8, &rowsOf(n), 0);
    return .{
        .x = @intCast((n % across) * cell_w + margin),
        .y = @intCast((n / across) * cell_h + margin),
        .w = if (empty) 0 else font.w,
        .h = if (empty) 0 else font.h,
        .left = font.x,
        .top = @intCast(@as(i16, font.h) + font.y),
        .advance = font.w,
    };
}

/// The code point the box is kept at: a control, which no run ever draws as itself.
const box_at = 0x7F;

pub const face: draw.Face = made: {
    @setEvalBranchQuota(100_000);
    var f: draw.Face = .{ .ascent = font.ascent, .descent = font.descent, .box = box_at, .glyphs = @splat(.none) };
    for (font.points[0..font.count], 0..) |point, n| {
        std.debug.assert(point != box_at);
        f.glyphs[point] = glyph(n);
    }
    f.glyphs[box_at] = glyph(box_drawing);
    break :made f;
};

/// A line's height, and a glyph's width: every glyph of this face moves the pen the same.
pub const line = font.ascent + font.descent;
pub const advance = font.w;

const testing = std.testing;

test "every printable character of U+0020 to U+00FF has a glyph, inside the page, each in a cell of its own" {
    var cells: std.StaticBitSet(page_w / cell_w * (page_h / cell_h)) = .empty;
    for (0..256) |c| {
        const g = face.glyphs[c];
        const printable = (c >= 0x20 and c <= 0x7E) or c >= 0xA0;
        try testing.expectEqual(printable or c == box_at, g.advance != 0);
        if (g.advance == 0) continue;
        try testing.expect(g.x + font.w <= page_w and g.y + font.h <= page_h);
        const cell = g.y / cell_h * across + g.x / cell_w;
        try testing.expect(!cells.isSet(cell));
        cells.set(cell);
    }
    try testing.expectEqual(@as(usize, drawings), cells.count());
}

test "a glyph is the line's height at the pen, a width on from the last; a space draws nothing" {
    var out: [draw.text.run_most]draw.text.Placed = undefined;
    const run = draw.text.place(&face, "A g", std.math.maxInt(u16), &out);
    try testing.expectEqual(draw.text.Run{ .count = 2, .advance = 3 * advance }, run);
    try testing.expectEqual(draw.text.Placed{ .dx = 0, .dy = 0, .glyph = 'A' }, out[0]);
    try testing.expectEqual(draw.text.Placed{ .dx = 2 * advance, .dy = 0, .glyph = 'g' }, out[1]);
    try testing.expectEqual(@as(u8, line), face.ascent + face.descent);
    try testing.expectEqual(@as(u8, 16), line);
    try testing.expectEqual(@as(u8, 8), advance);
}

test "small letters and accented ones are their own; past U+00FF and what is not UTF-8 is the box" {
    try testing.expect(!std.meta.eql(face.glyphs['D'], face.glyphs['d']));
    var out: [draw.text.run_most]draw.text.Placed = undefined;
    // an underscore, a bracket and an apostrophe, as a file's name has them
    try testing.expectEqual(@as(u16, 3), draw.text.place(&face, "_('", std.math.maxInt(u16), &out).count);
    for (out[0..3], "_('") |p, c| try testing.expectEqual(@as(u16, c), p.glyph);
    // "café" in UTF-8: the é is U+00E9's own glyph
    _ = draw.text.place(&face, "caf\xc3\xa9", std.math.maxInt(u16), &out);
    try testing.expectEqual(@as(u16, 0xE9), out[3].glyph);
    // a euro sign is past the face, and a lone continuation byte is not UTF-8
    try testing.expectEqual(@as(u16, 2), draw.text.place(&face, "\xe2\x82\xac\x80", std.math.maxInt(u16), &out).count);
    for (out[0..2]) |p| try testing.expectEqual(@as(u16, box_at), p.glyph);
}

/// The page's pixel at `x`, `y` of a glyph's rectangle: covered or not.
fn covered(g: Glyph, x: usize, y: usize) bool {
    return page.coverage[(g.y + y) * page.width + g.x + x] != 0;
}

test "the page holds each drawing as the file draws it: a minus's row, a bar's stem, a g's tail, the box's edge" {
    // a minus is row 7 of sixteen, pixels 1 to 6
    const minus = face.glyphs['-'];
    try testing.expect(covered(minus, 1, 7) and covered(minus, 6, 7) and !covered(minus, 0, 7) and !covered(minus, 3, 6));
    // a bar is columns 3 and 4, rows 1 to 12
    const bar = face.glyphs['|'];
    try testing.expect(covered(bar, 3, 1) and covered(bar, 4, 12) and !covered(bar, 3, 0) and !covered(bar, 2, 6));
    // a g's tail goes below the baseline, into the descent's rows
    const g = face.glyphs['g'];
    try testing.expect(covered(g, 6, 13) and covered(g, 0, 14) and !covered(g, 0, 15));
    // the box is its outline: its corners and edges, and nothing inside
    const box = face.glyphs[face.box];
    try testing.expect(covered(box, 1, 2) and covered(box, 6, 11) and covered(box, 1, 7) and !covered(box, 4, 6));
    // a cell's margin is never covered
    try testing.expect(page.coverage[(bar.y - 1) * page.width + bar.x] == 0 and page.coverage[bar.y * page.width + bar.x - 1] == 0);
}
