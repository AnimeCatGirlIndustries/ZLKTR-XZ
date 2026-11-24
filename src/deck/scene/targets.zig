//! The brake and start overlay's places and times: where each deck's panel is and where each
//! of its parts is on it, and how far the panel has popped out of its deck at a time. The
//! scene draws from it and the controller hit-tests a touch against it, so a target is where
//! it is drawn and the panel's size is worked out once (docs/components/deck/notes/ui-plan.md,
//! "The seam, agreed"). Pure data and arithmetic: nothing of drawing is imported, so the
//! controller depends on this and not on the scene.
//!
//! Places are in the panel's pixels from its top left, which is what the scene draws in and
//! what a touch's point is (`links.touch.Point`).
const std = @import("std");
const board = @import("board");
const config = @import("../config.zig");

const screen = config.screen;

/// A rectangle of the screen.
pub const Box = struct {
    x: i16,
    y: i16,
    w: u16,
    h: u16,

    /// Whether the pixel at x, y is in it.
    pub fn holds(self: Box, x: i32, y: i32) bool {
        return x >= self.x and x < @as(i32, self.x) + self.w and y >= self.y and y < @as(i32, self.y) + self.h;
    }
};

/// The parts of a panel. BRAKE and START, side by side, which the knob sets and a touch does
/// nothing to; the time presets, two by two, the fourth place empty; the beat fractions, two
/// by two; BEAT and the lock.
pub const Part = enum { brake, start, immediate, turntable, power, eighth, quarter, half, one, beat, lock };

/// The parts a touch acts on.
pub const touched = [_]Part{ .immediate, .turntable, .power, .eighth, .quarter, .half, .one, .beat, .lock };

const parts = std.enums.values(Part).len;

/// Where a part is on the panel: its row, and its column of two.
fn place(part: Part) struct { row: u16, column: u16 } {
    return switch (part) {
        .brake => .{ .row = 0, .column = 0 },
        .start => .{ .row = 0, .column = 1 },
        .immediate => .{ .row = 1, .column = 0 },
        .turntable => .{ .row = 1, .column = 1 },
        .power => .{ .row = 2, .column = 0 },
        .eighth => .{ .row = 3, .column = 0 },
        .quarter => .{ .row = 3, .column = 1 },
        .half => .{ .row = 4, .column = 0 },
        .one => .{ .row = 4, .column = 1 },
        .beat => .{ .row = 5, .column = 0 },
        .lock => .{ .row = 5, .column = 1 },
    };
}

/// The panel: six rows of two cells, the space round and between them.
const rows = 6;
const width = screen.overlay_width;
const height = rows * screen.overlay_row + (rows + 1) * screen.overlay_pad;
const cell_w = (width - 3 * screen.overlay_pad) / 2;

comptime {
    // inside the deck's half, and above the playhead's line, which stays in sight
    std.debug.assert(width <= (config.panel.width - 2 * screen.flank_width) / board.decks);
    std.debug.assert(screen.overlay_top + height <= screen.header_height + screen.playhead_row);
}

/// A deck's panel when whole: against the deck's outer edge, the left deck's on its left.
pub fn panel(deck: board.Deck) Box {
    return .{
        .x = switch (deck) {
            .left => screen.flank_width,
            .right => config.panel.width - screen.flank_width - width,
        },
        .y = screen.overlay_top,
        .w = width,
        .h = height,
    };
}

/// A part of a deck's panel when whole.
pub fn box(deck: board.Deck, part: Part) Box {
    const p = panel(deck);
    const at = place(part);
    return .{
        .x = p.x + @as(i16, @intCast(screen.overlay_pad + at.column * (cell_w + screen.overlay_pad))),
        .y = p.y + @as(i16, @intCast(screen.overlay_pad + at.row * (screen.overlay_row + screen.overlay_pad))),
        .w = cell_w,
        .h = screen.overlay_row,
    };
}

/// The part a touch at x, y on a whole panel is on, of those a touch acts on: none off them.
pub fn hit(deck: board.Deck, x: i32, y: i32) ?Part {
    for (touched) |part| {
        if (box(deck, part).holds(x, y)) return part;
    }
    return null;
}

/// The block on a deck's flank, the column down its side of the main screen, that shows its
/// brake and start and opens its panel: level with the panel's top, two rows tall.
pub fn opener(deck: board.Deck) Box {
    return .{
        .x = switch (deck) {
            .left => screen.overlay_pad,
            .right => config.panel.width - screen.flank_width + screen.overlay_pad,
        },
        .y = screen.overlay_top,
        .w = screen.flank_width - 2 * screen.overlay_pad,
        .h = 2 * screen.overlay_row + screen.overlay_pad,
    };
}

/// How long the panel stays after its last adjustment, and how long a pop takes.
pub const hide_ns: u64 = config.control.overlay_hide_ms * std.time.ns_per_ms;
pub const pop_ns: u64 = config.control.overlay_pop_ms * std.time.ns_per_ms;

/// A deck's overlay in time: when it last began to grow, and when it was last adjusted (a
/// knob's turn, or a touch on the whole panel). Monotonic nanoseconds. The controller holds
/// it and moves it (`adjust`); the scene reads how far it has grown. That it hides is not
/// held: it shrinks from `adjusted_ns + hide_ns`.
pub const Times = struct {
    shown_ns: u64 = 0,
    /// 0 is never adjusted: the panel is gone, whatever the clock says.
    adjusted_ns: u64 = 0,

    /// How far the panel has grown at `t_ns`: 0 is gone, `pop_ns` whole. It grows from
    /// `shown_ns` and shrinks from `adjusted_ns + hide_ns`, a pop's time each way, and is
    /// the less of the two.
    pub fn grown(self: Times, t_ns: u64) u64 {
        if (self.adjusted_ns == 0) return 0;
        const in = @min(t_ns -| self.shown_ns, pop_ns);
        const gone = self.adjusted_ns + hide_ns + pop_ns;
        const out = @min(gone -| t_ns, pop_ns);
        return @min(in, out);
    }

    /// Whether the panel is whole at `t_ns`: its targets are live then and only then.
    pub fn whole(self: Times, t_ns: u64) bool {
        return self.grown(t_ns) == pop_ns;
    }

    /// The times after an adjustment at `t_ns`. One that comes once the shrink has begun
    /// starts a grow from where the panel is: from nothing if it had gone.
    pub fn adjust(self: Times, t_ns: u64) Times {
        const shrinking = self.adjusted_ns == 0 or t_ns >= self.adjusted_ns + hide_ns;
        return .{
            .shown_ns = if (shrinking) t_ns - self.grown(t_ns) else self.shown_ns,
            .adjusted_ns = @max(t_ns, self.adjusted_ns),
        };
    }
};

const testing = std.testing;

test "each deck's panel is against its outer edge, under its band, clear of the playhead's line" {
    try testing.expectEqual(Box{ .x = 120, .y = 60, .w = 264, .h = 296 }, panel(.left));
    try testing.expectEqual(Box{ .x = 800 - 120 - 264, .y = 60, .w = 264, .h = 296 }, panel(.right));
    try testing.expect(@as(i32, panel(.left).y) + panel(.left).h < 56 + 304);
}

test "a panel's six rows of two: BRAKE and START, the presets, the fractions, BEAT and the lock; each in the panel and none overlapping" {
    try testing.expectEqual(Box{ .x = 128, .y = 68, .w = 120, .h = 40 }, box(.left, .brake));
    try testing.expectEqual(Box{ .x = 256, .y = 68, .w = 120, .h = 40 }, box(.left, .start));
    try testing.expectEqual(Box{ .x = 128, .y = 116, .w = 120, .h = 40 }, box(.left, .immediate));
    try testing.expectEqual(Box{ .x = 256, .y = 116, .w = 120, .h = 40 }, box(.left, .turntable));
    try testing.expectEqual(Box{ .x = 128, .y = 164, .w = 120, .h = 40 }, box(.left, .power));
    try testing.expectEqual(Box{ .x = 128, .y = 212, .w = 120, .h = 40 }, box(.left, .eighth));
    try testing.expectEqual(Box{ .x = 256, .y = 212, .w = 120, .h = 40 }, box(.left, .quarter));
    try testing.expectEqual(Box{ .x = 128, .y = 260, .w = 120, .h = 40 }, box(.left, .half));
    try testing.expectEqual(Box{ .x = 256, .y = 260, .w = 120, .h = 40 }, box(.left, .one));
    try testing.expectEqual(Box{ .x = 128, .y = 308, .w = 120, .h = 40 }, box(.left, .beat));
    try testing.expectEqual(Box{ .x = 256, .y = 308, .w = 120, .h = 40 }, box(.left, .lock));
    for (std.enums.values(board.Deck)) |deck| {
        const p = panel(deck);
        for (std.enums.values(Part)) |a| {
            const b = box(deck, a);
            try testing.expect(b.x >= p.x and b.y >= p.y);
            try testing.expect(@as(i32, b.x) + b.w <= @as(i32, p.x) + p.w and @as(i32, b.y) + b.h <= @as(i32, p.y) + p.h);
            for (std.enums.values(Part)) |c| {
                if (a == c) continue;
                const d = box(deck, c);
                const apart = @as(i32, b.x) + b.w <= d.x or @as(i32, d.x) + d.w <= b.x or @as(i32, b.y) + b.h <= d.y or @as(i32, d.y) + d.h <= b.y;
                try testing.expect(apart);
            }
        }
    }
}

test "the right deck's parts are the left's, moved with its panel" {
    const by: i16 = panel(.right).x - panel(.left).x;
    for (std.enums.values(Part)) |part| {
        var moved = box(.left, part);
        moved.x += by;
        try testing.expectEqual(moved, box(.right, part));
    }
}

test "a touch is on the part it falls in, of those a touch acts on; on BRAKE or START, the space, the empty place or another deck's panel it is on none" {
    try testing.expectEqual(@as(?Part, .lock), hit(.left, 256, 308));
    try testing.expectEqual(@as(?Part, .lock), hit(.left, 256 + 119, 308 + 39));
    try testing.expectEqual(@as(?Part, .beat), hit(.left, 200, 320));
    try testing.expectEqual(@as(?Part, .eighth), hit(.left, 200, 230));
    try testing.expectEqual(@as(?Part, .one), hit(.right, 300 + 296, 280));
    try testing.expectEqual(@as(?Part, .power), hit(.right, 200 + 296, 180));
    // BRAKE and START: the knob sets them, a touch does not
    try testing.expectEqual(@as(?Part, null), hit(.left, 200, 80));
    try testing.expectEqual(@as(?Part, null), hit(.left, 300, 80));
    // the time bank's fourth place, the space between two cells, past the lock's edge
    try testing.expectEqual(@as(?Part, null), hit(.left, 300, 180));
    try testing.expectEqual(@as(?Part, null), hit(.left, 252, 230));
    try testing.expectEqual(@as(?Part, null), hit(.left, 256 + 120, 320));
    // the left deck's lock is not the right deck's
    try testing.expectEqual(@as(?Part, null), hit(.right, 300, 320));
}

test "each deck's flank block is in its column, level with its panel, beside the edge the panel pops from" {
    try testing.expectEqual(Box{ .x = 8, .y = 60, .w = 104, .h = 88 }, opener(.left));
    try testing.expectEqual(Box{ .x = 688, .y = 60, .w = 104, .h = 88 }, opener(.right));
    try testing.expect(@as(i32, opener(.left).x) + opener(.left).w < panel(.left).x);
    try testing.expect(opener(.right).x > @as(i32, panel(.right).x) + panel(.right).w);
}

const ms = std.time.ns_per_ms;
/// A time well past the clock's start.
const t0: u64 = 100 * std.time.ns_per_s;

test "never adjusted, the panel is gone whatever the clock" {
    const never: Times = .{};
    try testing.expectEqual(@as(u64, 0), never.grown(0));
    try testing.expectEqual(@as(u64, 0), never.grown(1 * std.time.ns_per_s));
    try testing.expectEqual(@as(u64, 0), never.grown(t0));
}

test "adjusted once: it grows over a pop, stays whole until the hide, then shrinks over a pop and is gone" {
    const once = (Times{}).adjust(t0);
    try testing.expectEqual(Times{ .shown_ns = t0, .adjusted_ns = t0 }, once);
    try testing.expectEqual(@as(u64, 0), once.grown(t0));
    try testing.expectEqual(@as(u64, 50 * ms), once.grown(t0 + 50 * ms));
    try testing.expect(!once.whole(t0 + 149 * ms));
    try testing.expect(once.whole(t0 + 150 * ms));
    try testing.expect(once.whole(t0 + 1_500 * ms));
    try testing.expectEqual(@as(u64, 100 * ms), once.grown(t0 + 1_550 * ms));
    try testing.expectEqual(@as(u64, 0), once.grown(t0 + 1_650 * ms));
    try testing.expectEqual(@as(u64, 0), once.grown(t0 + 60_000 * ms));
}

test "adjusted while up, it stays: still growing, or whole, it keeps when it was shown" {
    const once = (Times{}).adjust(t0);
    const growing = once.adjust(t0 + 100 * ms);
    try testing.expectEqual(Times{ .shown_ns = t0, .adjusted_ns = t0 + 100 * ms }, growing);
    try testing.expect(growing.whole(t0 + 150 * ms));
    const later = growing.adjust(t0 + 1_000 * ms);
    try testing.expectEqual(t0, later.shown_ns);
    try testing.expect(later.whole(t0 + 2_500 * ms));
    try testing.expect(!later.whole(t0 + 2_501 * ms));
}

test "adjusted on its way in, it grows back from where it is; adjusted once gone, from nothing" {
    const once = (Times{}).adjust(t0);
    // 100 ms into the shrink it is 50 ms grown; it goes on from there, whole 100 ms later
    const caught = once.adjust(t0 + 1_600 * ms);
    try testing.expectEqual(@as(u64, 50 * ms), caught.grown(t0 + 1_600 * ms));
    try testing.expectEqual(@as(u64, 90 * ms), caught.grown(t0 + 1_640 * ms));
    try testing.expect(caught.whole(t0 + 1_700 * ms));
    // at the hide itself the shrink has begun, and it is still whole: no jump
    const at_hide = once.adjust(t0 + 1_500 * ms);
    try testing.expect(at_hide.whole(t0 + 1_500 * ms));
    // gone, it starts from nothing
    const again = once.adjust(t0 + 10_000 * ms);
    try testing.expectEqual(Times{ .shown_ns = t0 + 10_000 * ms, .adjusted_ns = t0 + 10_000 * ms }, again);
    try testing.expectEqual(@as(u64, 0), again.grown(t0 + 10_000 * ms));
}
