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
/// A span holds every frame that is read; it may hold a few that are not, and `after` may
/// be named for a seam the walk ends before reaching.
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

/// The frames under a kernel laid at any place from frame `low` to frame `high`, that the
/// track holds: the kernel reads `below` frames at and below a place's frame and `above`
/// above it.
fn span(low: u64, high: u64, below: u32, above: u32, frames: u32) Span {
    const first = (low + 1) -| below;
    const last = @min(high + above, @as(u64, frames) - 1);
    if (last < first) return .{};
    return .{ .first = @intCast(first), .count = @intCast(last - first + 1) };
}

/// The spans a block of `out_frames` reads from a track of `frames`, walked from `at` by
/// `step`, round `loop` if one is held, under a kernel that reads `below` frames at and
/// below a place's frame and `above` above it (round frame n: n - below + 1 to n + above).
pub fn spans(at: Position, step: Step, below: u32, above: u32, loop: ?Loop, frames: u32, out_frames: u32) Spans {
    if (out_frames == 0) return .{};
    const from = position.entered(at, step, loop, frames) orelse return .{};
    const here = from >> 32;
    const held: ?Loop = if (loop) |l| (if (l.out > l.in and step != 0) l else null) else null;
    // how far the last output frame's place is from the first's; `far` when that is more
    // than a number holds, which is further than any loop is long
    const product, const overflow = @mulWithOverflow(@as(u64, out_frames - 1), @abs(step));
    const far = overflow != 0;
    const travel = if (far) std.math.maxInt(u64) else product;
    if (step >= 0) {
        const l = held orelse return .{ .before = span(here, (from +| travel) >> 32, below, above, frames) };
        const low = @as(u64, l.in) << 32;
        const high = @as(u64, l.out) << 32;
        // the loop's end is ahead of where the walk begins: this far
        const ahead = high - from;
        if (!far and travel < ahead) return .{ .before = span(here, (from + travel) >> 32, below, above, frames) };
        const over = if (far) travel else travel - ahead;
        return .{
            .before = span(here, l.out - 1, below, above, frames),
            .after = span(l.in, if (over < high - low) (low + over) >> 32 else l.out - 1, below, above, frames),
        };
    }
    const l = held orelse return .{ .before = span((from -| travel) >> 32, here, below, above, frames) };
    const low = @as(u64, l.in) << 32;
    const high = @as(u64, l.out) << 32;
    if (!far and from - low >= travel) return .{ .before = span((from - travel) >> 32, here, below, above, frames) };
    const under = if (far) travel else travel - (from - low);
    return .{
        .before = span(l.in, here, below, above, frames),
        .after = span(if (under <= high - low) (high - under) >> 32 else l.in, l.out - 1, below, above, frames),
    };
}

const testing = std.testing;
const unit = position.unit;

test "a block with no seam to cross reads one span: its travel and the reach on both sides" {
    // as recorded, 128 frames from frame 1000 under a kernel reaching 16: frames 985 to 1143
    try testing.expectEqual(Spans{ .before = .{ .first = 985, .count = 159 } }, spans(.{ .frame = 1000 }, unit, 16, 16, null, 100_000, 128));
    // in reverse the same frames lie the other way
    try testing.expectEqual(Spans{ .before = .{ .first = 1000 - 127 - 15, .count = 159 } }, spans(.{ .frame = 1000 }, -unit, 16, 16, null, 100_000, 128));
    // at a step of 8 under a kernel reaching 64
    try testing.expectEqual(Spans{ .before = .{ .first = 1000 - 63, .count = 127 * 8 + 128 } }, spans(.{ .frame = 1000 }, 8 * unit, 64, 64, null, 100_000, 128));
    // standing still: the reach alone
    try testing.expectEqual(Spans{ .before = .{ .first = 985, .count = 32 } }, spans(.{ .frame = 1000 }, 0, 16, 16, null, 100_000, 128));
    // a held loop whose end the block does not reach changes nothing
    try testing.expectEqual(Spans{ .before = .{ .first = 985, .count = 159 } }, spans(.{ .frame = 1000 }, unit, 16, 16, .{ .in = 500, .out = 2000 }, 100_000, 128));
}

test "a span is cut to the track, and a block past the track's end reads nothing" {
    try testing.expectEqual(Spans{ .before = .{ .first = 0, .count = 3 + 127 + 16 + 1 } }, spans(.{ .frame = 3 }, unit, 16, 16, null, 100_000, 128));
    try testing.expectEqual(Spans{ .before = .{ .first = 985, .count = 20 } }, spans(.{ .frame = 1000 }, unit, 16, 16, null, 1005, 128));
    try testing.expectEqual(Spans{ .before = .{ .first = 0, .count = 3 + 16 + 1 } }, spans(.{ .frame = 3 }, -unit, 16, 16, null, 100_000, 128));
    try testing.expectEqual(Spans{}, spans(.{ .frame = 1005 }, unit, 16, 16, null, 1005, 128));
    try testing.expectEqual(Spans{}, spans(.{ .frame = 0 }, unit, 16, 16, null, 0, 128));
    try testing.expectEqual(Spans{}, spans(.{ .frame = 0 }, unit, 16, 16, null, 1005, 0));
}

test "a block that crosses a held loop's seam reads two spans: up to the seam, and on from the loop's other end" {
    const loop: Loop = .{ .in = 10_000, .out = 20_000 };
    // forwards, 28 frames short of the end: frames up to the end and the reach past it, then from the start
    try testing.expectEqual(Spans{
        .before = .{ .first = 20_000 - 28 - 15, .count = 15 + 28 + 16 },
        .after = .{ .first = 10_000 - 15, .count = 15 + 100 + 16 },
    }, spans(.{ .frame = 20_000 - 28 }, unit, 16, 16, loop, 100_000, 128));
    // in reverse, 27 frames above the start
    try testing.expectEqual(Spans{
        .before = .{ .first = 10_000 - 15, .count = 15 + 28 + 16 },
        .after = .{ .first = 20_000 - 100 - 15, .count = 15 + 100 + 16 },
    }, spans(.{ .frame = 10_000 + 27 }, -unit, 16, 16, loop, 100_000, 128));
}

test "a loop shorter than the block's travel is one span after the first crossing: the loop and the reach round it" {
    const loop: Loop = .{ .in = 5000, .out = 5040 };
    const after: Span = .{ .first = 5000 - 63, .count = 63 + 40 + 64 };
    const forwards = spans(.{ .frame = 5010 }, 8 * unit, 64, 64, loop, 100_000, 128);
    try testing.expectEqual(after, forwards.after);
    try testing.expectEqual(Span{ .first = 5010 - 63, .count = 63 + 30 + 64 }, forwards.before);
    const backwards = spans(.{ .frame = 5010 }, -8 * unit, 64, 64, loop, 100_000, 128);
    try testing.expectEqual(after, backwards.after);
    try testing.expectEqual(Span{ .first = 5000 - 63, .count = 63 + 11 + 64 }, backwards.before);
    // a position that begins past the loop's end is inside it before anything is read
    try testing.expectEqual(Spans{ .before = .{ .first = 5001 - 15, .count = 15 + 4 + 16 } }, spans(.{ .frame = 5041 }, unit, 16, 16, loop, 100_000, 4));
}

test "a block past an end reads nothing further off, and from the nearest frame the other way" {
    // past the last frame, in reverse: from the last frame down
    try testing.expectEqual(Spans{ .before = .{ .first = 1005 - 4 - 15, .count = 15 + 4 } }, spans(.{ .frame = 1005 }, -unit, 16, 16, null, 1005, 4));
    try testing.expectEqual(Spans{}, spans(.{ .frame = 1005 }, unit, 16, 16, null, 1005, 4));
    // before the first frame, forwards: from the first frame up
    try testing.expectEqual(Spans{ .before = .{ .first = 0, .count = 4 + 16 } }, spans(Position.before_start, unit, 16, 16, null, 1005, 4));
    try testing.expectEqual(Spans{}, spans(Position.before_start, -unit, 16, 16, null, 1005, 4));
}

test "a seam at the top of 32 bits of frames: the frames after it are all named" {
    // found in review: the block's travel carried past what the number holds, and the span after the seam was cut short
    const frames = std.math.maxInt(u32);
    const loop: Loop = .{ .in = frames - 2000, .out = frames };
    const s = spans(.{ .frame = frames - 10 }, unit, 16, 16, loop, frames, 128);
    // ten places before the seam, cut to the track; then 118 places from the loop's start
    try testing.expectEqual(Span{ .first = frames - 10 - 15, .count = 15 + 10 }, s.before);
    try testing.expectEqual(Span{ .first = frames - 2000 - 15, .count = 15 + 118 + 16 }, s.after);
    // a step no block is made at, further than any number holds: the whole loop, and no fault
    const far = spans(.{ .frame = frames - 10 }, std.math.maxInt(i64), 16, 16, loop, frames, 128);
    try testing.expectEqual(Span{ .first = frames - 2000 - 15, .count = 15 + 2000 }, far.after);
    const back = spans(.{ .frame = frames - 10 }, std.math.minInt(i64), 16, 16, loop, frames, 128);
    try testing.expectEqual(Span{ .first = frames - 2000 - 15, .count = 15 + 2000 }, back.after);
}
