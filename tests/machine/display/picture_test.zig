//! What a display must make of each thing a list can ask for, shown by the picture: the
//! emulator's machine scans out what the 3D core's stand-in drew, the test runner takes it,
//! and each case states the pixels it must hold. The pixels are worked from the list by
//! rule, here; nothing draws the frame a second way.
//!
//! The cases are of the contract, not of this display: a list made in the test, with a
//! face and colours made in the test, and what any display must then show. They state only
//! what is whole: an ink at the whole of its cover, a glyph's pixel covered or not. A part
//! of a cover is blended by the core's own rounding, which these cases do not yet state.
//!
//! How a case and the runner keep in step: the runner acts on what a test asks in the
//! order it was asked. A case asks for the picture and its pixels and then for a touch on
//! the panel; when the touch arrives, the picture has been taken, and the case may draw
//! again. No case waits for a length of time. And a frame is looked at only once it has
//! been drawn and shown twice, since the event of one flip can come a refresh early.
//!
//! The runner also reads what the 3D core's stand-in refused, at the run's end, and fails
//! the run unless it refused nothing: a refused draw is not done, and might leave these
//! pixels as they were.
const std = @import("std");
const os = @import("os");
const deck = @import("deck");
const draw = @import("draw");
const far = @import("far");

const linux = std.os.linux;
const testing = std.testing;
const Display = deck.display.xdj_xz.Display;
const Colour = deck.core.units.Colour;
const Step = @import("step.zig");

/// The inks of these cases: black, red, green, white.
const black: draw.Ink = 0;
const red: draw.Ink = 1;
const green: draw.Ink = 2;
const white: draw.Ink = 3;
const colours = [_]Colour{ .rgb(0, 0, 0), .rgb(255, 0, 0), .rgb(0, 255, 0), .rgb(255, 255, 255) };
const rgb = [_]u24{ 0x000000, 0xFF0000, 0x00FF00, 0xFFFFFF };

/// A face of two glyphs, four pixels square, side by side in a page of 16 by 16. `L` is
/// its left column and its bottom row; `B` is every pixel. A line is four pixels, all above
/// the baseline; the pen moves six.
const page_w = 16;
const page_h = 16;
const coverage: [page_w * page_h]u8 = made: {
    var out: [page_w * page_h]u8 = @splat(0);
    for (0..4) |y| {
        out[y * page_w + 0] = 255;
        for (0..4) |x| {
            if (y == 3) out[y * page_w + x] = 255;
            out[y * page_w + 4 + x] = 255;
        }
    }
    break :made out;
};
const face: draw.Face = made: {
    var f: draw.Face = .{ .ascent = 4, .descent = 0, .box = 'B', .glyphs = @splat(.none) };
    f.glyphs['L'] = .{ .x = 0, .y = 0, .w = 4, .h = 4, .left = 0, .top = 4, .advance = 6 };
    f.glyphs['B'] = .{ .x = 4, .y = 0, .w = 4, .h = 4, .left = 0, .top = 4, .advance = 6 };
    break :made f;
};
const page: draw.text.Page = .{ .width = page_w, .height = page_h, .coverage = &coverage };

const List = draw.List(.{ .commands = 16, .glyphs = 16 });
const whole = draw.cmd.whole;
const screen: draw.Rect = .{ .x = 0, .y = 0, .w = deck.config.panel.width, .h = deck.config.panel.height };

/// The display's next frame shown, waited for.
fn awaitShown(display: *Display) !void {
    var fds = [1]linux.pollfd{.{ .fd = display.fd(), .events = linux.POLL.IN, .revents = 0 }};
    const until = os.sys.monotonicNs() + 2 * std.time.ns_per_s;
    while (os.sys.monotonicNs() < until) {
        if (os.sys.failed(linux.poll(&fds, 1, 100))) continue;
        if (fds[0].revents & linux.POLL.IN != 0 and display.shown() != null) return;
    }
    return error.FrameNotShown;
}

/// Draw `list` until it is on the panel, and have its picture taken. It is drawn and shown
/// twice: a flip's event can come a refresh before the panel has taken the buffer (the
/// display's card says how), so one event does not say the frame is what is scanned out;
/// the second flip's does, whichever frame's end the first answered.
fn pictureOf(display: *Display, list: *const List, waves: []const draw.wave.Source) !void {
    for (0..2) |_| {
        try testing.expectEqual(draw.display.Drawn.queued, try display.draw(list, waves));
        try awaitShown(display);
    }
    far.picture();
}

test "a picture of each thing a list asks for holds what the list says" {
    var step = try Step.open();
    defer step.close();
    var display = try Display.open(&face, page, &colours);
    defer display.close();
    var list: List = .empty;

    // the first frame, shown with the mode set: the whole screen in one ink
    list.fill(screen, red, whole);
    try display.show(&list, &.{});
    far.picture();
    for ([_][2]u16{ .{ 0, 0 }, .{ 799, 0 }, .{ 0, 479 }, .{ 799, 479 }, .{ 400, 240 } }) |at| far.pixel(at[0], at[1], rgb[red]);
    try step.caughtUp();

    // a fill is its rectangle and nothing outside it: every corner, and the pixel past each
    list.reset();
    list.fill(screen, black, whole);
    list.fill(.{ .x = 100, .y = 50, .w = 200, .h = 100 }, green, whole);
    try pictureOf(&display, &list, &.{});
    for ([_][2]u16{ .{ 100, 50 }, .{ 299, 50 }, .{ 100, 149 }, .{ 299, 149 }, .{ 200, 100 } }) |at| far.pixel(at[0], at[1], rgb[green]);
    for ([_][2]u16{ .{ 99, 50 }, .{ 100, 49 }, .{ 300, 50 }, .{ 299, 49 }, .{ 99, 149 }, .{ 100, 150 }, .{ 300, 149 }, .{ 299, 150 } }) |at| far.pixel(at[0], at[1], rgb[black]);
    try step.caughtUp();

    // commands are drawn in the list's order: what comes later lies over what came before,
    // whatever their inks, and a fill off the picture's edge is the part that is on it
    list.reset();
    list.fill(screen, black, whole);
    list.fill(.{ .x = 100, .y = 100, .w = 100, .h = 100 }, red, whole);
    list.fill(.{ .x = 150, .y = 150, .w = 100, .h = 100 }, green, whole);
    list.fill(.{ .x = 180, .y = 180, .w = 10, .h = 10 }, red, whole);
    list.fill(.{ .x = -50, .y = 400, .w = 100, .h = 200 }, white, whole);
    try pictureOf(&display, &list, &.{});
    far.pixel(125, 125, rgb[red]);
    far.pixel(175, 175, rgb[green]);
    far.pixel(185, 185, rgb[red]);
    far.pixel(225, 225, rgb[green]);
    far.pixel(0, 400, rgb[white]);
    far.pixel(49, 479, rgb[white]);
    far.pixel(50, 479, rgb[black]);
    far.pixel(0, 399, rgb[black]);
    try step.caughtUp();

    // a glyph is its own bitmap at its place, in the command's ink: a covered pixel the
    // ink, an uncovered one what was there. `L` at 200, 300 and `B` six pixels on
    list.reset();
    list.fill(screen, black, whole);
    list.text(&face, 200, 300, "LB", 800, white, whole);
    try pictureOf(&display, &list, &.{});
    // L: its left column and its bottom row, and nothing else of its four by four
    for ([_][2]u16{ .{ 200, 300 }, .{ 200, 301 }, .{ 200, 302 }, .{ 200, 303 }, .{ 201, 303 }, .{ 203, 303 } }) |at| far.pixel(at[0], at[1], rgb[white]);
    for ([_][2]u16{ .{ 201, 300 }, .{ 203, 300 }, .{ 201, 302 }, .{ 203, 302 } }) |at| far.pixel(at[0], at[1], rgb[black]);
    // between the two, and round them: untouched
    for ([_][2]u16{ .{ 204, 300 }, .{ 205, 303 }, .{ 199, 300 }, .{ 200, 299 }, .{ 200, 304 }, .{ 210, 300 }, .{ 206, 304 } }) |at| far.pixel(at[0], at[1], rgb[black]);
    // B: every pixel of its four by four, from 206
    for ([_][2]u16{ .{ 206, 300 }, .{ 209, 300 }, .{ 206, 303 }, .{ 209, 303 }, .{ 207, 301 } }) |at| far.pixel(at[0], at[1], rgb[white]);
    try step.caughtUp();

    // a line on a row is that row alone, across its width
    list.reset();
    list.fill(screen, black, whole);
    list.line(120, 560, 360 * 256, green, whole);
    try pictureOf(&display, &list, &.{});
    for ([_][2]u16{ .{ 120, 360 }, .{ 679, 360 }, .{ 400, 360 } }) |at| far.pixel(at[0], at[1], rgb[green]);
    for ([_][2]u16{ .{ 119, 360 }, .{ 680, 360 }, .{ 400, 359 }, .{ 400, 361 } }) |at| far.pixel(at[0], at[1], rgb[black]);
    try step.caughtUp();

    // a part of a cover. What it leaves is the core's own rounding, as the emulator's session
    // gave it from its model, fitted to the unit on xzii's probe cases: the shaded source
    // is the ink's byte and the cover, and the blend is (s * a + d * (255 - a) + 127) / 255
    // a channel, in whole numbers. These pixels are that formula's, not measured on the unit.
    list.reset();
    list.fill(screen, black, whole);
    // a line a quarter of the way from row 300 to row 301: three quarters of its cover in
    // 300 (191), a quarter in 301 (64), in green over black
    list.line(120, 560, 300 * 256 + 64, green, whole);
    // red at half its cover over white: red stays whole, green and blue halve
    list.fill(.{ .x = 100, .y = 400, .w = 50, .h = 50 }, white, whole);
    list.fill(.{ .x = 100, .y = 400, .w = 50, .h = 50 }, red, 128);
    try pictureOf(&display, &list, &.{});
    // (255 * 191 + 127) / 255 = 191; (255 * 64 + 127) / 255 = 64
    far.pixel(400, 300, 0x00BF00);
    far.pixel(400, 301, 0x004000);
    far.pixel(400, 299, rgb[black]);
    far.pixel(400, 302, rgb[black]);
    // red: (255 * 128 + 255 * 127 + 127) / 255 = 255; green and blue: (255 * 127 + 127) / 255 = 127
    far.pixel(125, 425, 0xFF7F7F);
    far.pixel(149, 449, 0xFF7F7F);
    far.pixel(150, 449, rgb[black]);
    try step.caughtUp();

    // a whole track down a strip of 20 by 8, a column a row: each row's bar as wide as its
    // peak about the strip's middle, at its cover; the rows past those made, a faint band
    list.reset();
    list.fill(screen, black, whole);
    list.wave(.{ .x = 300, .y = 100, .w = 20, .h = 8 }, 0, white, whole);
    const columns = [8]draw.wave.Column{
        column(255, 255), // a full bar, the whole cover
        column(0, 255), // silence: nothing
        column(128, 255), // half: six pixels each way of the ten
        column(255, 0), // nothing in the high band: the read rows' least cover, 160
        column(255, 255),
        column(255, 255),
        column(255, 255), // not made yet: the faint band
        column(255, 255),
    };
    try pictureOf(&display, &list, &.{.{ .whole = .{ .filled = 6, .columns = &columns } }});
    // row 0: the strip's width and not a pixel past it
    for ([_]u16{ 300, 309, 310, 319 }) |x| far.pixel(x, 100, rgb[white]);
    far.pixel(299, 100, rgb[black]);
    far.pixel(320, 100, rgb[black]);
    // row 1: nothing
    for ([_]u16{ 300, 309, 310, 319 }) |x| far.pixel(x, 101, rgb[black]);
    // row 2: 304 to 315 lit, 303 and 316 not
    far.pixel(303, 102, rgb[black]);
    far.pixel(304, 102, rgb[white]);
    far.pixel(315, 102, rgb[white]);
    far.pixel(316, 102, rgb[black]);
    // row 3: white at a cover of 160 over black. By the core's rounding as the emulator's
    // session gave it (its model, fitted to the unit on xzii's probe cases): the shaded
    // source 255 at alpha 160, blended (255 * 160 + 0 * 95 + 127) / 255 = 160, 0xA0
    far.pixel(300, 103, 0xA0A0A0);
    far.pixel(319, 103, 0xA0A0A0);
    // rows 6 and 7: the band at 48: (255 * 48 + 127) / 255 = 48, 0x30, the whole width
    far.pixel(300, 106, 0x303030);
    far.pixel(319, 107, 0x303030);
    // under the strip, untouched
    far.pixel(310, 108, rgb[black]);
    try step.caughtUp();

    // a track's rows scrolling down a strip of 20 by 8, time running up: the playhead's row,
    // row 4, on the strip's row 104, so row 8 is at its top and row 1 at its foot. Of a
    // window of 16 rows from the track's start, rows 0 to 8 are made but row 4
    list.reset();
    list.fill(screen, black, whole);
    const rows = [16]draw.wave.Column{
        column(255, 255), column(255, 255), // rows 0 and 1: full bars
        column(0, 255), // row 2: silence
        column(255, 255), // row 3
        column(255, 255), // row 4: not made
        column(255, 255), column(255, 255), column(255, 255), column(255, 255), // rows 5 to 8
        column(0, 0),     column(0, 0),     column(0, 0),     column(0, 0),
        column(0, 0),     column(0, 0),     column(0, 0),
    };
    const made = [1]usize{0b1_1110_1111};
    list.scroll(.{ .x = 500, .y = 100, .w = 20, .h = 8 }, 1, draw.wave.top(4 * draw.wave.one, 100, 104, .up), .up, white, whole);
    try pictureOf(&display, &list, &.{ .{ .whole = .none }, .{ .window = .{ .key = 1, .first = 0, .columns = &rows, .made = &made } } });
    // rows 8 down to 5, from the top: full bars
    for ([_]u16{ 100, 101, 102, 103 }) |y| {
        far.pixel(500, y, rgb[white]);
        far.pixel(519, y, rgb[white]);
    }
    // row 4, on the playhead's row, not made: the faint band
    far.pixel(500, 104, 0x303030);
    far.pixel(519, 104, 0x303030);
    // row 3: a bar; row 2: silence; row 1: a bar
    far.pixel(510, 105, rgb[white]);
    far.pixel(510, 106, rgb[black]);
    far.pixel(509, 106, rgb[black]);
    far.pixel(510, 107, rgb[white]);
    // and nothing past the strip
    far.pixel(499, 104, rgb[black]);
    far.pixel(520, 100, rgb[black]);
    far.pixel(510, 108, rgb[black]);
    try step.caughtUp();

    // the same strip as the playhead moves across the end of the display's ring of rows
    // (it keeps the track's row r at its texel row r modulo 512): rows from 500 alternate a
    // full bar (even) and silence (odd), all made. Two frames: the playhead's row 505 at the
    // strip's foot, so rows 512 down to 505 in sight, 512 at texel row 0; then three rows on,
    // 515 down to 508, of which only the three new were written
    list.reset();
    list.fill(screen, black, whole);
    var striped: [32]draw.wave.Column = undefined;
    for (&striped, 0..) |*c, i| c.* = column(if ((500 + i) % 2 == 0) 255 else 0, 255);
    const all_made: [32 / @bitSizeOf(usize)]usize = @splat(std.math.maxInt(usize));
    const ring_window: draw.wave.Source = .{ .window = .{ .key = 2, .first = 500, .columns = &striped, .made = &all_made } };
    for ([_]u32{ 505, 508 }) |foot| {
        list.reset();
        list.fill(screen, black, whole);
        list.scroll(.{ .x = 500, .y = 200, .w = 20, .h = 8 }, 1, draw.wave.top(@intCast(foot * draw.wave.one), 200, 207, .up), .up, white, whole);
        try pictureOf(&display, &list, &.{ .{ .whole = .none }, ring_window });
        // the strip's row k shows the track's row foot + 7 - k: a bar when that is even
        for (0..8) |k| {
            const row = foot + 7 - @as(u32, @intCast(k));
            far.pixel(510, @intCast(200 + k), if (row % 2 == 0) rgb[white] else rgb[black]);
        }
        try step.caughtUp();
    }
}

/// A waveform's column with this peak and this much in its high band.
fn column(peak: u8, high: u8) draw.wave.Column {
    return .{ .peak = peak, .low = 0, .mid = 0, .high = high };
}
