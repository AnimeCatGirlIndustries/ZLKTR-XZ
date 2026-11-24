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

/// The parts of a panel: the brake's row and the start's, which the knob sets and a touch
/// does nothing to; the mode's two choices; and the lock's toggle.
pub const Part = enum { brake, start, time, sync, lock };

/// The parts a touch acts on.
pub const touched = [_]Part{ .time, .sync, .lock };

const parts = std.enums.values(Part).len;

/// The panel: four rows, the space round and between them.
const rows = 4;
const width = screen.overlay_width;
const height = rows * screen.overlay_row + (rows + 1) * screen.overlay_pad;
/// A row's width, and a mode choice's, two to a row with the space between.
const row_w = width - 2 * screen.overlay_pad;
const choice_w = (row_w - screen.overlay_pad) / 2;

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
    return table[@backingInt(deck)][@backingInt(part)];
}

/// The part a touch at x, y on a whole panel is on, of those a touch acts on: none off them.
pub fn hit(deck: board.Deck, x: i32, y: i32) ?Part {
    for (touched) |part| {
        if (box(deck, part).holds(x, y)) return part;
    }
    return null;
}

const table: [board.decks][parts]Box = blk: {
    var t: [board.decks][parts]Box = undefined;
    for (std.enums.values(board.Deck)) |deck| {
        const p = panel(deck);
        for (std.enums.values(Part)) |part| {
            const row: i16 = switch (part) {
                .brake => 0,
                .start => 1,
                .time, .sync => 2,
                .lock => 3,
            };
            const x: i16 = switch (part) {
                .sync => screen.overlay_pad + choice_w + screen.overlay_pad,
                else => screen.overlay_pad,
            };
            t[@backingInt(deck)][@backingInt(part)] = .{
                .x = p.x + x,
                .y = p.y + screen.overlay_pad + row * (screen.overlay_row + screen.overlay_pad),
                .w = switch (part) {
                    .time, .sync => choice_w,
                    else => row_w,
                },
                .h = screen.overlay_row,
            };
        }
    }
    break :blk t;
};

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
    try testing.expectEqual(Box{ .x = 120, .y = 80, .w = 240, .h = 236 }, panel(.left));
    try testing.expectEqual(Box{ .x = 800 - 120 - 240, .y = 80, .w = 240, .h = 236 }, panel(.right));
    try testing.expect(@as(i32, panel(.left).y) + panel(.left).h < 56 + 304);
}

test "a panel's rows: brake, start, the mode's two choices side by side, the lock; each in the panel and none overlapping" {
    try testing.expectEqual(Box{ .x = 132, .y = 92, .w = 216, .h = 44 }, box(.left, .brake));
    try testing.expectEqual(Box{ .x = 132, .y = 148, .w = 216, .h = 44 }, box(.left, .start));
    try testing.expectEqual(Box{ .x = 132, .y = 204, .w = 102, .h = 44 }, box(.left, .time));
    try testing.expectEqual(Box{ .x = 246, .y = 204, .w = 102, .h = 44 }, box(.left, .sync));
    try testing.expectEqual(Box{ .x = 132, .y = 260, .w = 216, .h = 44 }, box(.left, .lock));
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

test "a touch is on the part it falls in, of the mode's choices and the lock; on a row, the space or another deck's panel it is on none" {
    try testing.expectEqual(@as(?Part, .lock), hit(.left, 132, 260));
    try testing.expectEqual(@as(?Part, .lock), hit(.left, 132 + 215, 260 + 43));
    try testing.expectEqual(@as(?Part, .time), hit(.left, 200, 220));
    try testing.expectEqual(@as(?Part, .sync), hit(.right, 246 + 320, 220));
    // the brake's row: the knob sets it, a touch does not
    try testing.expectEqual(@as(?Part, null), hit(.left, 200, 100));
    // the space between the two choices, and past the lock's edge
    try testing.expectEqual(@as(?Part, null), hit(.left, 240, 220));
    try testing.expectEqual(@as(?Part, null), hit(.left, 132 + 216, 270));
    // the left deck's lock is not the right deck's
    try testing.expectEqual(@as(?Part, null), hit(.right, 200, 270));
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
    try testing.expect(once.whole(t0 + 3_000 * ms));
    try testing.expectEqual(@as(u64, 100 * ms), once.grown(t0 + 3_050 * ms));
    try testing.expectEqual(@as(u64, 0), once.grown(t0 + 3_150 * ms));
    try testing.expectEqual(@as(u64, 0), once.grown(t0 + 60_000 * ms));
}

test "adjusted while up, it stays: still growing, or whole, it keeps when it was shown" {
    const once = (Times{}).adjust(t0);
    const growing = once.adjust(t0 + 100 * ms);
    try testing.expectEqual(Times{ .shown_ns = t0, .adjusted_ns = t0 + 100 * ms }, growing);
    try testing.expect(growing.whole(t0 + 150 * ms));
    const later = growing.adjust(t0 + 2_000 * ms);
    try testing.expectEqual(t0, later.shown_ns);
    try testing.expect(later.whole(t0 + 5_000 * ms));
    try testing.expect(!later.whole(t0 + 5_001 * ms));
}

test "adjusted on its way in, it grows back from where it is; adjusted once gone, from nothing" {
    const once = (Times{}).adjust(t0);
    // 100 ms into the shrink it is 50 ms grown; it goes on from there, whole 100 ms later
    const caught = once.adjust(t0 + 3_100 * ms);
    try testing.expectEqual(@as(u64, 50 * ms), caught.grown(t0 + 3_100 * ms));
    try testing.expectEqual(@as(u64, 90 * ms), caught.grown(t0 + 3_140 * ms));
    try testing.expect(caught.whole(t0 + 3_200 * ms));
    // at the hide itself the shrink has begun, and it is still whole: no jump
    const at_hide = once.adjust(t0 + 3_000 * ms);
    try testing.expect(at_hide.whole(t0 + 3_000 * ms));
    // gone, it starts from nothing
    const again = once.adjust(t0 + 10_000 * ms);
    try testing.expectEqual(Times{ .shown_ns = t0 + 10_000 * ms, .adjusted_ns = t0 + 10_000 * ms }, again);
    try testing.expectEqual(@as(u64, 0), again.grown(t0 + 10_000 * ms));
}
