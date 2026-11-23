//! Which frames of its track a block reads: the frames under the kernel at every place of
//! the block's walk. One span; or two when a held loop's seam is crossed: the frames read
//! before the first crossing, and the frames read after it. A block that crosses a seam
//! more than once has a loop shorter than its travel, and then the loop with the kernel's
//! reach round it is the second span. So neither is ever longer than a block's travel and
//! the reach on both sides. Pure, and worked in closed form: nothing here walks the block.
const std = @import("std");
const position = @import("position.zig");

const Position = position.Position;
const Step = position.Step;
const Loop = position.Loop;

/// A run of a track's frames: `count` of them from `first`. An empty one names nothing.
pub const Span = struct {
    first: u32 = 0,
    count: u32 = 0,
};

pub const Spans = struct {
    /// What is read until a held loop's seam is first crossed: all of it, when none is.
    before: Span = .{},
    /// What is read from the first crossing on.
    after: Span = .{},
};

/// The frames under a kernel that reaches `reach` frames either side, laid at any place
/// from frame `low` to frame `high`, that the track holds.
fn span(low: u64, high: u64, reach: u32, frames: u32) Span {
    const first = (low + 1) -| reach;
    const last = @min(high + reach, @as(u64, frames) - 1);
    if (last < first) return .{};
    return .{ .first = @intCast(first), .count = @intCast(last - first + 1) };
}

/// The spans a block of `out_frames` reads from a track of `frames`, walked from `at` by
/// `step`, round `loop` if one is held, under a kernel that reaches `reach` frames either
/// side of a place (the frames it reads round frame n are n - reach + 1 to n + reach).
pub fn spans(at: Position, step: Step, reach: u32, loop: ?Loop, frames: u32, out_frames: u32) Spans {
    if (frames == 0 or out_frames == 0) return .{};
    const held: ?Loop = if (loop) |l| (if (l.out > l.in and step != 0) l else null) else null;
    const from = if (held) |l| position.wrapped(at.fixed(), step, l) else at.fixed();
    const here = from >> 32;
    if (here >= frames) return .{};
    // how far the last output frame's place is from the first's
    const travel = std.math.mul(u64, out_frames - 1, @abs(step)) catch std.math.maxInt(u64);
    if (step >= 0) {
        const last = from +| travel;
        const l = held orelse return .{ .before = span(here, last >> 32, reach, frames) };
        const high = @as(u64, l.out) << 32;
        if (last < high) return .{ .before = span(here, last >> 32, reach, frames) };
        const over = last - high;
        const low = @as(u64, l.in) << 32;
        return .{
            .before = span(here, l.out - 1, reach, frames),
            .after = span(l.in, if (over < high - low) (low + over) >> 32 else l.out - 1, reach, frames),
        };
    }
    const l = held orelse return .{ .before = span((from -| travel) >> 32, here, reach, frames) };
    const low = @as(u64, l.in) << 32;
    if (from - low >= travel) return .{ .before = span((from - travel) >> 32, here, reach, frames) };
    const under = travel - (from - low);
    const high = @as(u64, l.out) << 32;
    return .{
        .before = span(l.in, here, reach, frames),
        .after = span(if (under <= high - low) (high - under) >> 32 else l.in, l.out - 1, reach, frames),
    };
}

const testing = std.testing;
const unit = position.unit;

test "a block with no seam to cross reads one span: its travel and the reach on both sides" {
    // as recorded, 128 frames from frame 1000 under a kernel reaching 16: frames 985 to 1143
    try testing.expectEqual(Spans{ .before = .{ .first = 985, .count = 159 } }, spans(.{ .frame = 1000 }, unit, 16, null, 100_000, 128));
    // in reverse the same frames lie the other way
    try testing.expectEqual(Spans{ .before = .{ .first = 1000 - 127 - 15, .count = 159 } }, spans(.{ .frame = 1000 }, -unit, 16, null, 100_000, 128));
    // at a step of 8 under a kernel reaching 64
    try testing.expectEqual(Spans{ .before = .{ .first = 1000 - 63, .count = 127 * 8 + 128 } }, spans(.{ .frame = 1000 }, 8 * unit, 64, null, 100_000, 128));
    // standing still: the reach alone
    try testing.expectEqual(Spans{ .before = .{ .first = 985, .count = 32 } }, spans(.{ .frame = 1000 }, 0, 16, null, 100_000, 128));
    // a held loop whose end the block does not reach changes nothing
    try testing.expectEqual(Spans{ .before = .{ .first = 985, .count = 159 } }, spans(.{ .frame = 1000 }, unit, 16, .{ .in = 500, .out = 2000 }, 100_000, 128));
}

test "a span is cut to the track, and a block past the track's end reads nothing" {
    try testing.expectEqual(Spans{ .before = .{ .first = 0, .count = 3 + 127 + 16 + 1 } }, spans(.{ .frame = 3 }, unit, 16, null, 100_000, 128));
    try testing.expectEqual(Spans{ .before = .{ .first = 985, .count = 20 } }, spans(.{ .frame = 1000 }, unit, 16, null, 1005, 128));
    try testing.expectEqual(Spans{ .before = .{ .first = 0, .count = 3 + 16 + 1 } }, spans(.{ .frame = 3 }, -unit, 16, null, 100_000, 128));
    try testing.expectEqual(Spans{}, spans(.{ .frame = 1005 }, unit, 16, null, 1005, 128));
    try testing.expectEqual(Spans{}, spans(.{ .frame = 0 }, unit, 16, null, 0, 128));
    try testing.expectEqual(Spans{}, spans(.{ .frame = 0 }, unit, 16, null, 1005, 0));
}

test "a block that crosses a held loop's seam reads two spans: up to the seam, and on from the loop's other end" {
    const loop: Loop = .{ .in = 10_000, .out = 20_000 };
    // forwards, 28 frames short of the end: frames up to the end and the reach past it, then from the start
    try testing.expectEqual(Spans{
        .before = .{ .first = 20_000 - 28 - 15, .count = 15 + 28 + 16 },
        .after = .{ .first = 10_000 - 15, .count = 15 + 100 + 16 },
    }, spans(.{ .frame = 20_000 - 28 }, unit, 16, loop, 100_000, 128));
    // in reverse, 27 frames above the start
    try testing.expectEqual(Spans{
        .before = .{ .first = 10_000 - 15, .count = 15 + 28 + 16 },
        .after = .{ .first = 20_000 - 100 - 15, .count = 15 + 100 + 16 },
    }, spans(.{ .frame = 10_000 + 27 }, -unit, 16, loop, 100_000, 128));
}

test "a loop shorter than the block's travel is one span after the first crossing: the loop and the reach round it" {
    const loop: Loop = .{ .in = 5000, .out = 5040 };
    const after: Span = .{ .first = 5000 - 63, .count = 63 + 40 + 64 };
    const forwards = spans(.{ .frame = 5010 }, 8 * unit, 64, loop, 100_000, 128);
    try testing.expectEqual(after, forwards.after);
    try testing.expectEqual(Span{ .first = 5010 - 63, .count = 63 + 30 + 64 }, forwards.before);
    const backwards = spans(.{ .frame = 5010 }, -8 * unit, 64, loop, 100_000, 128);
    try testing.expectEqual(after, backwards.after);
    try testing.expectEqual(Span{ .first = 5000 - 63, .count = 63 + 11 + 64 }, backwards.before);
    // a position that begins past the loop's end is inside it before anything is read
    try testing.expectEqual(Spans{ .before = .{ .first = 5001 - 15, .count = 15 + 4 + 16 } }, spans(.{ .frame = 5041 }, unit, 16, loop, 100_000, 4));
}
