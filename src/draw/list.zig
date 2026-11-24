//! The list: what is to be drawn in one frame, as commands in the order they are drawn. The
//! application fills it and a display draws it; nothing else passes between the two.
//!
//! Its store is inside it and its size is fixed when the type is made, so a list takes no
//! memory after it exists and borrows nothing that must outlive a frame: a text's glyphs are
//! placed into the list's own store, and its bytes are not kept. Adding to it writes at most
//! two commands or one run of glyphs and cannot fail or wait: what does not fit is dropped
//! and counted. The count is how a frame over its budget shows; the application's worst frame is
//! held to the list's size when the program is built, so on the deck it reads 0.
//! docs/components/deck/notes/ui-plan.md, The list.
const std = @import("std");
const cmd = @import("cmd.zig");
const text_ = @import("text.zig");
const wave_ = @import("wave.zig");
const Cmd = cmd.Cmd;
const Ink = cmd.Ink;
const Rect = cmd.Rect;

pub const Spec = struct {
    /// The most commands a frame holds.
    commands: u16,
    /// The most placed glyphs a frame holds, over all its runs.
    glyphs: u16,
};

pub fn List(comptime spec: Spec) type {
    return struct {
        const Self = @This();

        /// The most commands a frame holds.
        pub const commands = spec.commands;

        /// The most placed glyphs a frame holds.
        pub const glyphs = spec.glyphs;

        store: [spec.commands]Cmd = undefined,
        len: u16 = 0,
        glyph_store: [spec.glyphs]text_.Placed = undefined,
        glyph_len: u16 = 0,
        /// Commands that did not fit since the last `reset`: a fill for want of a command's
        /// room, a run of glyphs for want of a command's or of its glyphs'.
        dropped: u32 = 0,

        /// A list with nothing in it.
        pub const empty: Self = .{};

        /// Start a new frame.
        pub fn reset(self: *Self) void {
            self.len = 0;
            self.glyph_len = 0;
            self.dropped = 0;
        }

        /// The frame so far, in the order it is drawn.
        pub fn items(self: *const Self) []const Cmd {
            return self.store[0..self.len];
        }

        /// The frame's placed glyphs: a `glyphs` command's run is `count` of them from `first`.
        pub fn placed(self: *const Self) []const text_.Placed {
            return self.glyph_store[0..self.glyph_len];
        }

        /// The run `bytes` in `face`, in `ink` at `cover`: its line's top left at `x`, `y`,
        /// as much of it as fits within `most` pixels (text.zig says what a run is). A run
        /// with nothing to draw is not kept; one whose glyphs do not all fit the list is
        /// dropped whole.
        pub fn text(self: *Self, face: *const text_.Face, x: i16, y: i16, bytes: []const u8, most: u16, ink: Ink, cover: u8) void {
            if (cover == 0) return;
            var run_store: [text_.run_most]text_.Placed = undefined;
            const run = text_.place(face, bytes, most, &run_store);
            if (run.count == 0) return;
            if (self.len == spec.commands or spec.glyphs - self.glyph_len < run.count) {
                self.dropped +|= 1;
                return;
            }
            const first = self.glyph_len;
            @memcpy(self.glyph_store[first..][0..run.count], run_store[0..run.count]);
            self.glyph_len += run.count;
            self.push(.{
                .op = .glyphs,
                .ink = ink,
                .cover = cover,
                .source = 0,
                .rect = .{ .x = x, .y = y, .w = run.advance, .h = @as(u16, face.ascent) + face.descent },
                .arg = Cmd.ofRun(.{ .first = first, .count = run.count }),
            });
        }

        /// The whole track of the frame's waveform `source` down `rect`, in `ink` at `cover`.
        /// One that would draw nothing (no width, no height or no cover) is not kept.
        pub fn wave(self: *Self, rect: Rect, source: u8, ink: Ink, cover: u8) void {
            if (rect.w == 0 or rect.h == 0 or cover == 0) return;
            self.push(.{ .op = .wave_whole, .ink = ink, .cover = cover, .source = source, .rect = rect, .arg = 0 });
        }

        /// The frame's waveform `source` scrolling down `rect`, time running `way`, the place
        /// in the track at its top edge `place` (256ths of a row; `wave.top` works it from a
        /// playhead), in `ink` at `cover`. One that would draw nothing is not kept.
        pub fn scroll(self: *Self, rect: Rect, source: u8, place: i32, way: wave_.Way, ink: Ink, cover: u8) void {
            if (rect.w == 0 or rect.h == 0 or cover == 0) return;
            const op: cmd.Op = switch (way) {
                .up => .wave_up,
                .down => .wave_down,
            };
            self.push(.{ .op = op, .ink = ink, .cover = cover, .source = source, .rect = rect, .arg = @bitCast(place) });
        }

        /// A rectangle in `ink` at `cover`. One that would draw nothing (no width, no
        /// height or no cover) is not kept.
        pub fn fill(self: *Self, rect: Rect, ink: Ink, cover: u8) void {
            if (rect.w == 0 or rect.h == 0 or cover == 0) return;
            self.push(.{ .op = .fill, .ink = ink, .cover = cover, .source = 0, .rect = rect, .arg = 0 });
        }

        /// A line one row tall across `x` to `x + w`, its top edge at `top`: rows from the
        /// picture's top, in 256ths of a row, so it may lie between two rows. It is the
        /// two rows it lies over, each filled in the part of it the line covers: the two
        /// parts come to the whole of `cover`, and a line that sits on a row is that row
        /// alone. So a line moves smoothly with what scrolls under it, a 256th of a row at
        /// a time, and looks the same on every display.
        pub fn line(self: *Self, x: i16, w: u16, top: i32, ink: Ink, cover: u8) void {
            const row = std.math.cast(i16, @divFloor(top, 256)) orelse return;
            const into: u32 = @intCast(@mod(top, 256));
            // the part of the line in the row below, of 255, to the nearest
            const below: u8 = @intCast((into * cmd.whole + 128) / 256);
            self.fill(.{ .x = x, .y = row, .w = w, .h = 1 }, ink, cmd.under(cover, cmd.whole - below));
            if (row == std.math.maxInt(i16)) return;
            self.fill(.{ .x = x, .y = row + 1, .w = w, .h = 1 }, ink, cmd.under(cover, below));
        }

        fn push(self: *Self, c: Cmd) void {
            if (self.len == spec.commands) {
                self.dropped +|= 1;
                return;
            }
            self.store[self.len] = c;
            self.len += 1;
        }
    };
}

const testing = std.testing;

/// A rectangle with nothing special about it, for the tests that are not about one.
const some: Rect = .{ .x = 10, .y = 20, .w = 30, .h = 40 };

test "commands are kept in the order they were added, each as it was given" {
    var list: List(.{ .commands = 4, .glyphs = 8 }) = .empty;
    list.fill(.{ .x = -3, .y = 7, .w = 100, .h = 2 }, 5, 200);
    list.fill(some, 9, cmd.whole);
    const got = list.items();
    try testing.expectEqual(@as(usize, 2), got.len);
    try testing.expectEqual(Cmd{ .op = .fill, .ink = 5, .cover = 200, .source = 0, .rect = .{ .x = -3, .y = 7, .w = 100, .h = 2 }, .arg = 0 }, got[0]);
    try testing.expectEqual(@as(Ink, 9), got[1].ink);
}

test "a command over the list's size is dropped and counted, and a new frame starts from nothing" {
    var list: List(.{ .commands = 2, .glyphs = 8 }) = .empty;
    for (0..5) |ink| list.fill(some, @intCast(ink), cmd.whole);
    try testing.expectEqual(@as(usize, 2), list.items().len);
    try testing.expectEqual(@as(u32, 3), list.dropped);
    // the two that fitted are the first two
    try testing.expectEqual(@as(Ink, 1), list.items()[1].ink);
    list.reset();
    try testing.expectEqual(@as(usize, 0), list.items().len);
    try testing.expectEqual(@as(u32, 0), list.dropped);
}

test "a fill that would draw nothing is not kept" {
    var list: List(.{ .commands = 4, .glyphs = 8 }) = .empty;
    list.fill(.{ .x = 0, .y = 0, .w = 0, .h = 8 }, 1, cmd.whole);
    list.fill(.{ .x = 0, .y = 0, .w = 8, .h = 0 }, 1, cmd.whole);
    list.fill(some, 1, 0);
    try testing.expectEqual(@as(usize, 0), list.items().len);
    try testing.expectEqual(@as(u32, 0), list.dropped);
}

test "two lists filled alike are the same list" {
    var a: List(.{ .commands = 4, .glyphs = 8 }) = .empty;
    var b: List(.{ .commands = 4, .glyphs = 8 }) = .empty;
    for ([_]*List(.{ .commands = 4, .glyphs = 8 }){ &a, &b }) |list| {
        list.fill(some, 3, 77);
        list.line(0, 800, 300 * 256 + 64, 4, cmd.whole);
    }
    try testing.expectEqual(@as(usize, 3), a.items().len);
    try testing.expectEqualSlices(Cmd, a.items(), b.items());
}

test "a line on a row is that row alone, at the whole of its cover" {
    var list: List(.{ .commands = 4, .glyphs = 8 }) = .empty;
    list.line(16, 256, 300 * 256, 7, 180);
    const got = list.items();
    try testing.expectEqual(@as(usize, 1), got.len);
    try testing.expectEqual(Rect{ .x = 16, .y = 300, .w = 256, .h = 1 }, got[0].rect);
    try testing.expectEqual(@as(u8, 180), got[0].cover);
    try testing.expectEqual(@as(Ink, 7), got[0].ink);
}

test "a line between two rows is both, in the parts it covers, which come to the whole" {
    var list: List(.{ .commands = 4, .glyphs = 8 }) = .empty;
    // a quarter of the way from row 300 to row 301: three quarters in 300, a quarter in 301
    list.line(0, 100, 300 * 256 + 64, 1, cmd.whole);
    const got = list.items();
    try testing.expectEqual(@as(usize, 2), got.len);
    try testing.expectEqual(@as(i16, 300), got[0].rect.y);
    try testing.expectEqual(@as(i16, 301), got[1].rect.y);
    try testing.expectEqual(@as(u8, 191), got[0].cover);
    try testing.expectEqual(@as(u8, 64), got[1].cover);
    // at every place between two rows the two parts are the whole, so a line is as bright
    // wherever it lies
    for (0..256) |into| {
        list.reset();
        list.line(0, 100, 300 * 256 + @as(i32, @intCast(into)), 1, cmd.whole);
        var sum: u32 = 0;
        for (list.items()) |c| sum += c.cover;
        try testing.expectEqual(@as(u32, cmd.whole), sum);
    }
}

test "a line above the picture's top is the rows it lies over, counted downwards from it" {
    var list: List(.{ .commands = 4, .glyphs = 8 }) = .empty;
    // half a row above the top: half in row -1, which is off the picture, and half in row 0
    list.line(0, 100, -128, 1, cmd.whole);
    const got = list.items();
    try testing.expectEqual(@as(usize, 2), got.len);
    try testing.expectEqual(@as(i16, -1), got[0].rect.y);
    try testing.expectEqual(@as(i16, 0), got[1].rect.y);
    try testing.expectEqual(@as(u32, cmd.whole), @as(u32, got[0].cover) + got[1].cover);
}

test "a line too far off to be a row of the picture is nothing" {
    var list: List(.{ .commands = 4, .glyphs = 8 }) = .empty;
    list.line(0, 100, std.math.maxInt(i32), 1, cmd.whole);
    list.line(0, 100, std.math.minInt(i32), 1, cmd.whole);
    try testing.expectEqual(@as(usize, 0), list.items().len);
}

/// A face made for the tests: lines 16 pixels tall, 12 above the baseline; `A` is 10 by 12 a
/// pixel in from the pen and moves it 12; a space moves it 6 and draws nothing; `#` is the box.
const sample: text_.Face = made: {
    var f: text_.Face = .{ .ascent = 12, .descent = 4, .box = '#', .glyphs = @splat(.none) };
    f.glyphs['A'] = .{ .x = 0, .y = 0, .w = 10, .h = 12, .left = 1, .top = 12, .advance = 12 };
    f.glyphs[' '] = .{ .x = 0, .y = 0, .w = 0, .h = 0, .left = 0, .top = 0, .advance = 6 };
    f.glyphs['#'] = .{ .x = 18, .y = 0, .w = 6, .h = 10, .left = 1, .top = 10, .advance = 8 };
    break :made f;
};

const all = std.math.maxInt(u16);

test "a text is one command over its line, its glyphs placed in the list's own store" {
    var list: List(.{ .commands = 4, .glyphs = 8 }) = .empty;
    list.text(&sample, 100, 200, "A A", all, 6, 250);
    list.text(&sample, 0, 0, "AAA", all, 7, cmd.whole);
    const got = list.items();
    try testing.expectEqual(@as(usize, 2), got.len);
    // the line's box: from the pen's start, as wide as the pen moved, as tall as the face's line
    try testing.expectEqual(Cmd{ .op = .glyphs, .ink = 6, .cover = 250, .source = 0, .rect = .{ .x = 100, .y = 200, .w = 30, .h = 16 }, .arg = Cmd.ofRun(.{ .first = 0, .count = 2 }) }, got[0]);
    // the second run's glyphs follow the first's
    try testing.expectEqual(Cmd.Run{ .first = 2, .count = 3 }, got[1].run());
    try testing.expectEqual(@as(usize, 5), list.placed().len);
    try testing.expectEqual(text_.Placed{ .dx = 12 + 6 + 1, .dy = 0, .glyph = 'A' }, list.placed()[1]);
}

test "a text is cut to the width it is given" {
    var list: List(.{ .commands = 4, .glyphs = 8 }) = .empty;
    list.text(&sample, 0, 0, "AAAA", 30, 1, cmd.whole);
    try testing.expectEqual(@as(u16, 2), list.items()[0].run().count);
    try testing.expectEqual(@as(u16, 24), list.items()[0].rect.w);
}

test "a text with nothing to draw is not kept" {
    var list: List(.{ .commands = 4, .glyphs = 8 }) = .empty;
    list.text(&sample, 0, 0, "", all, 1, cmd.whole);
    list.text(&sample, 0, 0, "   ", all, 1, cmd.whole);
    list.text(&sample, 0, 0, "A", all, 1, 0);
    try testing.expectEqual(@as(usize, 0), list.items().len);
    try testing.expectEqual(@as(usize, 0), list.placed().len);
    try testing.expectEqual(@as(u32, 0), list.dropped);
}

test "a text whose glyphs do not all fit is dropped whole and counted, and what was there stays" {
    var list: List(.{ .commands = 4, .glyphs = 8 }) = .empty;
    list.text(&sample, 0, 0, "AAAAAA", all, 1, cmd.whole);
    // six of eight are taken: three more do not fit, two do
    list.text(&sample, 0, 0, "AAA", all, 1, cmd.whole);
    try testing.expectEqual(@as(u32, 1), list.dropped);
    try testing.expectEqual(@as(usize, 1), list.items().len);
    try testing.expectEqual(@as(usize, 6), list.placed().len);
    list.text(&sample, 0, 0, "AA", all, 1, cmd.whole);
    try testing.expectEqual(@as(usize, 2), list.items().len);
    try testing.expectEqual(@as(usize, 8), list.placed().len);
    // a new frame has every glyph's room again
    list.reset();
    try testing.expectEqual(@as(usize, 0), list.placed().len);
    list.text(&sample, 0, 0, "AAAAAAAA", all, 1, cmd.whole);
    try testing.expectEqual(@as(usize, 8), list.placed().len);
}

test "a text with no command's room left is dropped, and takes no glyphs' room" {
    var list: List(.{ .commands = 2, .glyphs = 8 }) = .empty;
    list.fill(some, 1, cmd.whole);
    list.fill(some, 1, cmd.whole);
    list.text(&sample, 0, 0, "A", all, 1, cmd.whole);
    try testing.expectEqual(@as(u32, 1), list.dropped);
    try testing.expectEqual(@as(usize, 0), list.placed().len);
}

test "a waveform is one command over its rectangle, naming its source" {
    var list: List(.{ .commands = 4, .glyphs = 8 }) = .empty;
    list.wave(.{ .x = 660, .y = 56, .w = 20, .h = 424 }, 1, 3, cmd.whole);
    list.wave(.{ .x = 0, .y = 0, .w = 0, .h = 424 }, 0, 3, cmd.whole);
    try testing.expectEqualSlices(Cmd, &.{.{ .op = .wave_whole, .ink = 3, .cover = cmd.whole, .source = 1, .rect = .{ .x = 660, .y = 56, .w = 20, .h = 424 }, .arg = 0 }}, list.items());
}

test "a scrolling waveform is one command over its rectangle, its way its kind and its place its argument" {
    var list: List(.{ .commands = 4, .glyphs = 8 }) = .empty;
    list.scroll(.{ .x = 142, .y = 56, .w = 256, .h = 424 }, 2, -300, .up, 5, cmd.whole);
    list.scroll(.{ .x = 142, .y = 56, .w = 256, .h = 424 }, 3, 1_000, .down, 5, cmd.whole);
    const got = list.items();
    try testing.expectEqual(cmd.Op.wave_up, got[0].op);
    try testing.expectEqual(@as(i32, -300), got[0].place());
    try testing.expectEqual(@as(u8, 2), got[0].source);
    try testing.expectEqual(cmd.Op.wave_down, got[1].op);
    try testing.expectEqual(@as(i32, 1_000), got[1].place());
}
