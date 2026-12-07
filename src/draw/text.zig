//! Text, as glyphs placed: a run of UTF-8 is turned here into the glyphs to draw and where
//! each goes, so that a list holds placed glyphs and a display never decodes text or reads a
//! metric. A display is given a face's page of glyph bitmaps once, and draws glyph `n` of it
//! where a list says.
//!
//! A face is glyphs by code point, each a rectangle of the face's page with where it sits
//! against the pen and how far the pen moves on, all in whole pixels. One code point, one
//! glyph, found by index with no search; no shaping. A face holds the first 256 code points
//! so far: the faces baked from a font file bring more, a block of 256 at a time.
//!
//! The rules of a run are xzii's assets spec's (docs/components/assets/spec/README.md, "From
//! text to glyphs"): bytes that are not UTF-8 are one missing-glyph box and reading goes on
//! at the next byte; a code point the face has no glyph for is the box; a control draws
//! nothing and takes no width; a line break ends the run; a run that does not fit is cut at
//! a glyph's edge. A run is at most `run_most` glyphs and reads at most four bytes a glyph,
//! so its work has one bound whatever it is given.
//! docs/components/deck/spec/screen.md, "Text".
const std = @import("std");

/// One glyph of a face.
pub const Glyph = struct {
    /// Its rectangle in the face's page. A glyph of no width or height draws nothing, as a
    /// space does, and still moves the pen.
    x: u16,
    y: u16,
    w: u8,
    h: u8,
    /// From the pen to the rectangle's left edge, and from the baseline up to its top edge.
    left: i8,
    top: i8,
    /// How far the pen moves on. 0 says the face has no glyph for the code point.
    advance: u8,

    /// No glyph: the face lacks the code point.
    pub const none: Glyph = .{ .x = 0, .y = 0, .w = 0, .h = 0, .left = 0, .top = 0, .advance = 0 };
};

pub const Face = struct {
    /// Pixels from the baseline up to the top of a line, and from it down to the foot.
    ascent: u8,
    descent: u8,
    /// Which of `glyphs` is drawn for what the face has no glyph for. It has an advance.
    box: u8,
    /// The glyphs of U+0000 to U+00FF, by code point.
    glyphs: [256]Glyph,
};

/// A face's page: every glyph's bitmap, as a display is given it once. A byte a pixel, rows
/// from the top: how much of the ink covers the pixel, none to all.
pub const Page = struct {
    width: u16,
    height: u16,
    coverage: []const u8,
};

/// A glyph placed: which of the face's, and where its rectangle's top left is from the top
/// left of its run.
pub const Placed = extern struct {
    dx: i16,
    dy: i16,
    glyph: u16,
};

comptime {
    std.debug.assert(@sizeOf(Placed) == 6);
}

/// The most glyphs a run places (the assets spec's first value).
pub const run_most = 64;

pub const Run = struct {
    /// Glyphs placed: those that draw something.
    count: u16,
    /// How far the pen moved: the run's width.
    advance: u16,
};

/// Place the run `bytes` from a pen at the left of its line, into `out`: every glyph that
/// fits within `most` pixels, up to `run_most` of them. A glyph's place is from the top
/// left of the run's line, which is the face's ascent above the baseline.
pub fn place(face: *const Face, bytes: []const u8, most: u16, out: *[run_most]Placed) Run {
    return walk(face, bytes, most, out);
}

/// How wide the run `bytes` is: what `place` would say of it with all the width there is.
pub fn measure(face: *const Face, bytes: []const u8) u16 {
    return walk(face, bytes, std.math.maxInt(u16), null).advance;
}

fn walk(face: *const Face, bytes: []const u8, most: u16, out: ?*[run_most]Placed) Run {
    std.debug.assert(face.glyphs[face.box].advance != 0);
    // a code point is four bytes at most, and each byte looked at is a glyph or nothing
    const run = bytes[0..@min(bytes.len, run_most * 4)];
    var count: u16 = 0;
    var pen: u32 = 0;
    var i: usize = 0;
    while (i < run.len) {
        const index: u8 = glyph: {
            const point = decode(run[i..]) orelse {
                i += 1;
                break :glyph face.box;
            };
            i += point.bytes;
            if (point.value == '\n') break;
            if (control(point.value)) continue;
            if (point.value > 0xFF) break :glyph face.box;
            const index: u8 = @intCast(point.value);
            break :glyph if (face.glyphs[index].advance == 0) face.box else index;
        };
        const g = face.glyphs[index];
        if (pen + g.advance > most) break;
        if (g.w != 0 and g.h != 0) {
            if (count == run_most) break;
            if (out) |placed| placed[count] = .{
                .dx = @intCast(@as(i32, @intCast(pen)) + g.left),
                .dy = @as(i16, face.ascent) - g.top,
                .glyph = index,
            };
            count += 1;
        }
        pen += g.advance;
    }
    return .{ .count = count, .advance = @intCast(pen) };
}

/// The code point at the head of `bytes` and how many bytes it is; null when they are not
/// UTF-8 there.
fn decode(bytes: []const u8) ?struct { value: u21, bytes: u3 } {
    const n = std.unicode.utf8ByteSequenceLength(bytes[0]) catch return null;
    if (n > bytes.len) return null;
    const value = std.unicode.utf8Decode(bytes[0..n]) catch return null;
    return .{ .value = value, .bytes = n };
}

/// A control character: it draws nothing and takes no width.
fn control(point: u21) bool {
    return point < 0x20 or (point >= 0x7F and point <= 0x9F);
}

const testing = std.testing;

/// A face made for the tests: lines 16 pixels tall, 12 above the baseline. `A` is 10 by 12
/// a pixel in from the pen; `g` is 8 by 9 and hangs 3 below the baseline; a space moves the
/// pen 6 and draws nothing; `#` is the box. Nothing else has a glyph.
const sample: Face = made: {
    var f: Face = .{ .ascent = 12, .descent = 4, .box = '#', .glyphs = @splat(.none) };
    f.glyphs['A'] = .{ .x = 0, .y = 0, .w = 10, .h = 12, .left = 1, .top = 12, .advance = 12 };
    f.glyphs['g'] = .{ .x = 10, .y = 0, .w = 8, .h = 9, .left = 0, .top = 6, .advance = 9 };
    f.glyphs[' '] = .{ .x = 0, .y = 0, .w = 0, .h = 0, .left = 0, .top = 0, .advance = 6 };
    f.glyphs['#'] = .{ .x = 18, .y = 0, .w = 6, .h = 10, .left = 1, .top = 10, .advance = 8 };
    break :made f;
};

const all = std.math.maxInt(u16);

test "each glyph is placed where the pen is, by its own bearings, and the pen moves on" {
    var out: [run_most]Placed = undefined;
    const run = place(&sample, "AgA", all, &out);
    try testing.expectEqual(Run{ .count = 3, .advance = 12 + 9 + 12 }, run);
    // A: a pixel right of the pen, its top at the line's top
    try testing.expectEqual(Placed{ .dx = 1, .dy = 0, .glyph = 'A' }, out[0]);
    // g: at the pen after A, its top 6 above the baseline, which is 12 down the line
    try testing.expectEqual(Placed{ .dx = 12, .dy = 6, .glyph = 'g' }, out[1]);
    try testing.expectEqual(Placed{ .dx = 12 + 9 + 1, .dy = 0, .glyph = 'A' }, out[2]);
}

test "a space moves the pen and places nothing" {
    var out: [run_most]Placed = undefined;
    const run = place(&sample, "A A", all, &out);
    try testing.expectEqual(Run{ .count = 2, .advance = 12 + 6 + 12 }, run);
    try testing.expectEqual(@as(i16, 12 + 6 + 1), out[1].dx);
}

test "a code point the face has no glyph for is the box, in the first 256 and past them" {
    var out: [run_most]Placed = undefined;
    // B has no glyph; U+00E9 has none; U+4E2D is past what a face holds
    const run = place(&sample, "AB\u{e9}\u{4e2d}", all, &out);
    try testing.expectEqual(Run{ .count = 4, .advance = 12 + 3 * 8 }, run);
    for (out[1..4]) |p| try testing.expectEqual(@as(u16, '#'), p.glyph);
    try testing.expectEqual(@as(i16, 12 + 8 + 1), out[2].dx);
}

test "bytes that are not UTF-8 are one box each, and reading goes on at the next byte" {
    var out: [run_most]Placed = undefined;
    // a byte that begins nothing, then A; a sequence cut short at the run's end
    try testing.expectEqual(Run{ .count = 2, .advance = 8 + 12 }, place(&sample, "\xffA", all, &out));
    try testing.expectEqual(@as(u16, 'A'), out[1].glyph);
    try testing.expectEqual(Run{ .count = 2, .advance = 12 + 8 }, place(&sample, "A\xe4", all, &out));
    // a three-byte beginning whose second byte is not a continuation: a box, then the A it was
    try testing.expectEqual(Run{ .count = 2, .advance = 8 + 12 }, place(&sample, "\xe4A", all, &out));
}

test "a control draws nothing and takes no width, and a line break ends the run" {
    var out: [run_most]Placed = undefined;
    try testing.expectEqual(Run{ .count = 2, .advance = 24 }, place(&sample, "A\t\x7f\u{85}A", all, &out));
    try testing.expectEqual(Run{ .count = 1, .advance = 12 }, place(&sample, "A\nA", all, &out));
}

test "a run that does not fit is cut at a glyph's edge" {
    var out: [run_most]Placed = undefined;
    // three As are 36 wide: 35 holds two, 36 all three, 11 none
    try testing.expectEqual(Run{ .count = 2, .advance = 24 }, place(&sample, "AAA", 35, &out));
    try testing.expectEqual(Run{ .count = 3, .advance = 36 }, place(&sample, "AAA", 36, &out));
    try testing.expectEqual(Run{ .count = 0, .advance = 0 }, place(&sample, "AAA", 11, &out));
}

test "a run is the most glyphs it may be, however long its text" {
    var out: [run_most]Placed = undefined;
    const long: [run_most + 20]u8 = @splat('g');
    try testing.expectEqual(Run{ .count = run_most, .advance = run_most * 9 }, place(&sample, &long, all, &out));
    // and it reads no further than those glyphs could be, however many controls it is given
    const controls: [run_most * 4 + 1]u8 = @as([run_most * 4]u8, @splat('\t')) ++ [1]u8{'A'};
    try testing.expectEqual(Run{ .count = 0, .advance = 0 }, place(&sample, &controls, all, &out));
}

test "a run's width is measured as it would be placed" {
    try testing.expectEqual(@as(u16, 12 + 6 + 9), measure(&sample, "A g"));
    try testing.expectEqual(@as(u16, 0), measure(&sample, ""));
    try testing.expectEqual(@as(u16, 12), measure(&sample, "A\nAAAA"));
}
