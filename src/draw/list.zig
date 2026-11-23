//! The list: what is to be drawn in one frame, as commands in the order they are drawn. The
//! application fills it and a display draws it; nothing else passes between the two.
//!
//! Its store is inside it and its size is fixed when the type is made, so a list takes no
//! memory after it exists and borrows nothing that must outlive a frame. Adding to it writes
//! at most two commands and cannot fail or wait: a command that does not fit is dropped and
//! counted. The count is how a frame over its budget shows; the application's worst frame is
//! held to the list's size when the program is built, so on the deck it reads 0.
//! docs/components/deck/notes/ui-plan.md, The list.
const std = @import("std");
const cmd = @import("cmd.zig");
const Cmd = cmd.Cmd;
const Ink = cmd.Ink;
const Rect = cmd.Rect;

pub const Spec = struct {
    /// The most commands a frame holds.
    commands: u16,
};

pub fn List(comptime spec: Spec) type {
    return struct {
        const Self = @This();

        /// The most commands a frame holds.
        pub const commands = spec.commands;

        store: [spec.commands]Cmd = undefined,
        len: u16 = 0,
        /// Commands that did not fit since the last `reset`.
        dropped: u32 = 0,

        /// A list with nothing in it.
        pub const empty: Self = .{};

        /// Start a new frame.
        pub fn reset(self: *Self) void {
            self.len = 0;
            self.dropped = 0;
        }

        /// The frame so far, in the order it is drawn.
        pub fn items(self: *const Self) []const Cmd {
            return self.store[0..self.len];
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
    var list: List(.{ .commands = 4 }) = .empty;
    list.fill(.{ .x = -3, .y = 7, .w = 100, .h = 2 }, 5, 200);
    list.fill(some, 9, cmd.whole);
    const got = list.items();
    try testing.expectEqual(@as(usize, 2), got.len);
    try testing.expectEqual(Cmd{ .op = .fill, .ink = 5, .cover = 200, .source = 0, .rect = .{ .x = -3, .y = 7, .w = 100, .h = 2 }, .arg = 0 }, got[0]);
    try testing.expectEqual(@as(Ink, 9), got[1].ink);
}

test "a command over the list's size is dropped and counted, and a new frame starts from nothing" {
    var list: List(.{ .commands = 2 }) = .empty;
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
    var list: List(.{ .commands = 4 }) = .empty;
    list.fill(.{ .x = 0, .y = 0, .w = 0, .h = 8 }, 1, cmd.whole);
    list.fill(.{ .x = 0, .y = 0, .w = 8, .h = 0 }, 1, cmd.whole);
    list.fill(some, 1, 0);
    try testing.expectEqual(@as(usize, 0), list.items().len);
    try testing.expectEqual(@as(u32, 0), list.dropped);
}

test "two lists filled alike are the same bytes" {
    var a: List(.{ .commands = 4 }) = .empty;
    var b: List(.{ .commands = 4 }) = .empty;
    for ([_]*List(.{ .commands = 4 }){ &a, &b }) |list| {
        list.fill(some, 3, 77);
        list.line(0, 800, 300 * 256 + 64, 4, cmd.whole);
    }
    try testing.expectEqualSlices(u8, std.mem.sliceAsBytes(a.items()), std.mem.sliceAsBytes(b.items()));
    try testing.expectEqual(@as(usize, 3 * 16), std.mem.sliceAsBytes(a.items()).len);
}

test "a line on a row is that row alone, at the whole of its cover" {
    var list: List(.{ .commands = 4 }) = .empty;
    list.line(16, 256, 300 * 256, 7, 180);
    const got = list.items();
    try testing.expectEqual(@as(usize, 1), got.len);
    try testing.expectEqual(Rect{ .x = 16, .y = 300, .w = 256, .h = 1 }, got[0].rect);
    try testing.expectEqual(@as(u8, 180), got[0].cover);
    try testing.expectEqual(@as(Ink, 7), got[0].ink);
}

test "a line between two rows is both, in the parts it covers, which come to the whole" {
    var list: List(.{ .commands = 4 }) = .empty;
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
    var list: List(.{ .commands = 4 }) = .empty;
    // half a row above the top: half in row -1, which is off the picture, and half in row 0
    list.line(0, 100, -128, 1, cmd.whole);
    const got = list.items();
    try testing.expectEqual(@as(usize, 2), got.len);
    try testing.expectEqual(@as(i16, -1), got[0].rect.y);
    try testing.expectEqual(@as(i16, 0), got[1].rect.y);
    try testing.expectEqual(@as(u32, cmd.whole), @as(u32, got[0].cover) + got[1].cover);
}

test "a line too far off to be a row of the picture is nothing" {
    var list: List(.{ .commands = 4 }) = .empty;
    list.line(0, 100, std.math.maxInt(i32), 1, cmd.whole);
    list.line(0, 100, std.math.minInt(i32), 1, cmd.whole);
    try testing.expectEqual(@as(usize, 0), list.items().len);
}
