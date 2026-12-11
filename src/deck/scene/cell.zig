//! A cell's text and mark, as every panel of the screen draws them: a line across a cell's
//! middle, two lines in a cell, the bar along a cell's foot that marks what is chosen, and a
//! target's box as the rectangle a command draws in.
const draw = @import("zlktr_core").draw;
const std = @import("std");

pub fn Of(comptime N: type) type {
    return struct {
        const layout = N.layout;
        const palette = N.palette;
        const face = N.face;
        const targets = N.targets;
        const List = N.screen.List;

        const Rect = draw.Rect;
        const whole = draw.cmd.whole;

        /// A target's box as a command's rectangle.
        pub fn rect(b: targets.Box) Rect {
            return .{ .x = b.x, .y = b.y, .w = b.w, .h = b.h };
        }

        /// Where a line starts for it to sit across the middle of `r`.
        pub fn across(r: Rect, bytes: []const u8) i16 {
            const w = draw.text.measure(&face.face, bytes);
            return r.x + @as(i16, @intCast((r.w -| w) / 2));
        }

        /// A line of text across the middle of `r`, at its own middle height.
        pub fn centred(list: *List, r: Rect, bytes: []const u8, ink: draw.Ink) void {
            centredAt(list, r, r.y + @as(i16, @intCast((r.h - face.line) / 2)), bytes, ink);
        }

        /// A line of text across the middle of `r`, its top at `y`.
        pub fn centredAt(list: *List, r: Rect, y: i16, bytes: []const u8, ink: draw.Ink) void {
            list.text(&face.face, across(r, bytes), y, bytes, r.w, ink, whole);
        }

        /// Two lines of text in a cell, each across its middle: either may be left out.
        pub fn lines(list: *List, r: Rect, top: ?[]const u8, bottom: ?[]const u8, ink: draw.Ink) void {
            const gap: i16 = @intCast((r.h - 2 * face.line) / 2);
            if (top) |t| centredAt(list, r, r.y + gap, t, ink);
            if (bottom) |t| centredAt(list, r, r.y + gap + face.line, t, ink);
        }

        /// The mark on a cell: a bar along its foot, below its text.
        pub fn mark(list: *List, r: Rect) void {
            list.fill(.{ .x = r.x, .y = r.y + @as(i16, @intCast(r.h)) - 2, .w = r.w, .h = 2 }, palette.chosen, whole);
        }

        const testing = std.testing;

        test "a line sits across a cell's middle; two lines share its height; the mark is a bar along its foot" {
            var list: List = .empty;
            const r: Rect = .{ .x = 100, .y = 50, .w = 120, .h = 40 };
            // "AB": two glyphs of 8, so 52 in from each side of 120
            centred(&list, r, "AB", palette.label);
            try testing.expectEqual(Rect{ .x = 152, .y = 62, .w = 16, .h = face.line }, list.items()[0].rect);
            list.reset();
            lines(&list, r, "A", "B", palette.label);
            try testing.expectEqual(@as(i16, 54), list.items()[0].rect.y);
            try testing.expectEqual(@as(i16, 70), list.items()[1].rect.y);
            list.reset();
            lines(&list, r, null, "B", palette.label);
            try testing.expectEqual(@as(usize, 1), list.items().len);
            list.reset();
            mark(&list, r);
            try testing.expectEqual(Rect{ .x = 100, .y = 88, .w = 120, .h = 2 }, list.items()[0].rect);
            try testing.expectEqual(palette.chosen, list.items()[0].ink);
        }

        test "a target's box is the same rectangle" {
            try testing.expectEqual(Rect{ .x = -3, .y = 7, .w = 9, .h = 11 }, rect(.{ .x = -3, .y = 7, .w = 9, .h = 11 }));
        }
    };
}
