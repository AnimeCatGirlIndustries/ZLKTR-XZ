//! Which frames of its track a block reads: the frames under the kernel at every place of
//! the block's walk. A walk goes from frame to neighbouring frame except where it goes
//! round a held loop's seam, and a step that moves in a line turns round once at most; so
//! the places of a block lie in two stretches of the track at most, and a block reads one
//! span, or two. Neither is longer than a block's travel and the kernel's reach on both
//! sides, whatever the loop and however the step moves.
//!
//! Pure. The block's walk is made once, here: the place of each of its frames is kept, and
//! the spans are the frames under the kernel at those places. What reads the track reads at
//! the places kept, so every place read is under a span that was named.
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
    /// The stretch of the track the walk begins in: all that is read, when the walk does
    /// not go round a seam.
    before: Span = .{},
    /// The other stretch, when there is one.
    after: Span = .{},

    /// Which of the two holds every frame under a kernel laid at frame `frame` of a track
    /// of `frames`, reading `below` frames at and below it and `above` above: `before`
    /// when it does, else `after`.
    pub fn of(self: Spans, frame: u32, below: u32, above: u32, frames: u32) Span {
        const first = (@as(u64, frame) + 1) -| below;
        const last = @min(@as(u64, frame) + above, @as(u64, frames) -| 1);
        const b = self.before;
        return if (first >= b.first and last < @as(u64, b.first) + b.count) b else self.after;
    }
};

/// The lowest and the highest frame a walk was at, in one stretch.
const Hull = struct {
    low: u32 = std.math.maxInt(u32),
    high: u32 = 0,
    any: bool = false,

    fn add(self: *Hull, frame: u32) void {
        self.low = @min(self.low, frame);
        self.high = @max(self.high, frame);
        self.any = true;
    }

    /// How far a frame is from the stretch: nothing, inside it.
    fn away(self: Hull, frame: u32) u32 {
        if (!self.any) return std.math.maxInt(u32);
        if (frame < self.low) return self.low - frame;
        if (frame > self.high) return frame - self.high;
        return 0;
    }

    /// The frames under a kernel laid at any of those places, that the track holds: the
    /// kernel reads `below` frames at and below a place's frame and `above` above it.
    fn span(self: Hull, below: u32, above: u32, frames: u32) Span {
        if (!self.any) return .{};
        const first = (@as(u64, self.low) + 1) -| below;
        const last = @min(@as(u64, self.high) + above, @as(u64, frames) - 1);
        if (last < first) return .{};
        return .{ .first = @intCast(first), .count = @intCast(last - first + 1) };
    }
};

/// A block's walk, made: what `walk` found.
pub const Walked = struct {
    /// The frames the block reads.
    spans: Spans,
    /// Where the next block starts; where the position rests, when `ended`.
    at: Position,
    /// The places made: fewer than were asked for when an end of the track was reached.
    made: u32,
    /// The walk ran off an end of the track.
    ended: bool,
};

/// Make a block's walk, once: `places[k]` is where output frame k is read (as
/// `Position.fixed`), for a block of `places.len` frames of a track of `frames`, walked
/// from `at` at a step that moves from `from` to `to`, round `loop` if one is held. The
/// spans are for a kernel that reads `below` frames at and below a place's frame and
/// `above` above it (round frame n: n - below + 1 to n + above).
pub fn walk(places: []u64, at: Position, from: Step, to: Step, below: u32, above: u32, loop: ?Loop, frames: u32) Walked {
    var going = position.Walk.begin(at, position.heading(from, to), loop, frames);
    var ramp = position.Ramp.of(from, to, places.len);
    var stretch: [2]Hull = .{ .{}, .{} };
    var in: u1 = 0;
    var made: u32 = 0;
    while (made < places.len and !going.ended) : (made += 1) {
        places[made] = going.at;
        const frame: u32 = @intCast(going.at >> 32);
        // round a seam the walk lands away from where it was: in the stretch it is
        // nearer, or the second when that has not been begun and it is not in the first
        if (going.wrapped) in = if (stretch[0].away(frame) <= stretch[1].away(frame) and (stretch[1].any or stretch[0].away(frame) == 0)) 0 else 1;
        stretch[in].add(frame);
        going.advance(ramp.next());
    }
    return .{
        .spans = .{ .before = stretch[0].span(below, above, frames), .after = stretch[1].span(below, above, frames) },
        .at = Position.of(going.at),
        .made = made,
        .ended = going.ended,
    };
}

const testing = std.testing;
const unit = position.unit;

/// The spans of a block's walk, for a block of up to 128 frames.
fn spans(at: Position, from: Step, to: Step, below: u32, above: u32, loop: ?Loop, frames: u32, out_frames: u32) Spans {
    var places: [128]u64 = undefined;
    return walk(places[0..out_frames], at, from, to, below, above, loop, frames).spans;
}

test "a block with no seam to cross reads one span: its travel and the reach on both sides" {
    // as recorded, 128 frames from frame 1000 under a kernel reaching 16: frames 985 to 1143
    try testing.expectEqual(Spans{ .before = .{ .first = 985, .count = 159 } }, spans(.{ .frame = 1000 }, unit, unit, 16, 16, null, 100_000, 128));
    // in reverse the same frames lie the other way
    try testing.expectEqual(Spans{ .before = .{ .first = 1000 - 127 - 15, .count = 159 } }, spans(.{ .frame = 1000 }, -unit, -unit, 16, 16, null, 100_000, 128));
    // at a step of 8 under a kernel reaching 64
    try testing.expectEqual(Spans{ .before = .{ .first = 1000 - 63, .count = 127 * 8 + 128 } }, spans(.{ .frame = 1000 }, 8 * unit, 8 * unit, 64, 64, null, 100_000, 128));
    // standing still: the reach alone
    try testing.expectEqual(Spans{ .before = .{ .first = 985, .count = 32 } }, spans(.{ .frame = 1000 }, 0, 0, 16, 16, null, 100_000, 128));
    // a held loop whose end the block does not reach changes nothing
    try testing.expectEqual(Spans{ .before = .{ .first = 985, .count = 159 } }, spans(.{ .frame = 1000 }, unit, unit, 16, 16, .{ .in = 500, .out = 2000 }, 100_000, 128));
}

test "a span is cut to the track, and a block past the track's end reads nothing" {
    try testing.expectEqual(Spans{ .before = .{ .first = 0, .count = 3 + 127 + 16 + 1 } }, spans(.{ .frame = 3 }, unit, unit, 16, 16, null, 100_000, 128));
    try testing.expectEqual(Spans{ .before = .{ .first = 985, .count = 20 } }, spans(.{ .frame = 1000 }, unit, unit, 16, 16, null, 1005, 128));
    try testing.expectEqual(Spans{ .before = .{ .first = 0, .count = 3 + 16 + 1 } }, spans(.{ .frame = 3 }, -unit, -unit, 16, 16, null, 100_000, 128));
    try testing.expectEqual(Spans{}, spans(.{ .frame = 1005 }, unit, unit, 16, 16, null, 1005, 128));
    try testing.expectEqual(Spans{}, spans(.{ .frame = 0 }, unit, unit, 16, 16, null, 0, 128));
    try testing.expectEqual(Spans{}, spans(.{ .frame = 0 }, unit, unit, 16, 16, null, 1005, 0));
}

test "a block that crosses a held loop's seam reads two spans: up to the seam, and on from the loop's other end" {
    const loop: Loop = .{ .in = 10_000, .out = 20_000 };
    // forwards, 28 frames short of the end: frames up to the end and the reach past it, then from the start
    try testing.expectEqual(Spans{
        .before = .{ .first = 20_000 - 28 - 15, .count = 15 + 28 + 16 },
        .after = .{ .first = 10_000 - 15, .count = 15 + 100 + 16 },
    }, spans(.{ .frame = 20_000 - 28 }, unit, unit, 16, 16, loop, 100_000, 128));
    // in reverse, 27 frames above the start
    try testing.expectEqual(Spans{
        .before = .{ .first = 10_000 - 15, .count = 15 + 28 + 16 },
        .after = .{ .first = 20_000 - 100 - 15, .count = 15 + 100 + 16 },
    }, spans(.{ .frame = 10_000 + 27 }, -unit, -unit, 16, 16, loop, 100_000, 128));
}

test "a loop shorter than the block's travel: what is read before the walk first goes round, and the loop's frames it is at from then on" {
    const loop: Loop = .{ .in = 5000, .out = 5040 };
    // forwards by 8 from 5010: 5010 to 5034; then round, from 5002 to 5034, again and again: the second stretch
    try testing.expectEqual(Spans{
        .before = .{ .first = 5010 - 63, .count = 63 + 25 + 64 },
        .after = .{ .first = 5002 - 63, .count = 63 + 33 + 64 },
    }, spans(.{ .frame = 5010 }, 8 * unit, 8 * unit, 64, 64, loop, 100_000, 128));
    // in reverse: 5010 and 5002; then round, from 5034 down to 5002
    try testing.expectEqual(Spans{
        .before = .{ .first = 5002 - 63, .count = 63 + 9 + 64 },
        .after = .{ .first = 5002 - 63, .count = 63 + 33 + 64 },
    }, spans(.{ .frame = 5010 }, -8 * unit, -8 * unit, 64, 64, loop, 100_000, 128));
    // a position that begins past the loop's end is inside it before anything is read
    try testing.expectEqual(Spans{ .before = .{ .first = 5001 - 15, .count = 15 + 4 + 16 } }, spans(.{ .frame = 5041 }, unit, unit, 16, 16, loop, 100_000, 4));
}

test "a step that moves inside the block: the walk's own frames, however it turns" {
    // from a step of 2 down to nothing over eight frames: 100, 102, 103.75, 105.25, 106.5, 107.5, 108.25, 108.75
    try testing.expectEqual(Spans{ .before = .{ .first = 100 - 15, .count = 15 + 9 + 16 } }, spans(.{ .frame = 100 }, 2 * unit, 0, 16, 16, null, 100_000, 8));
    // forwards then back: from 1 to -1 over eight frames it goes up 2.5 frames and returns
    try testing.expectEqual(Spans{ .before = .{ .first = 100 - 15, .count = 15 + 3 + 16 } }, spans(.{ .frame = 100 }, unit, -unit, 16, 16, null, 100_000, 8));
    // a hand that turns round on a long loop's seam: across its end, and back across it. Two spans, each by the seam
    const loop: Loop = .{ .in = 10_000, .out = 20_000 };
    const turned = spans(.{ .frame = 19_998 }, unit, -unit, 16, 16, loop, 100_000, 8);
    try testing.expect(turned.before.first >= 19_998 - 15 and turned.before.first + turned.before.count <= 20_000 + 16);
    try testing.expect(turned.after.first == 10_000 - 15 and turned.after.count <= 15 + 2 + 16);
    // standing still, about to move: one place
    try testing.expectEqual(Spans{ .before = .{ .first = 100 - 15, .count = 32 } }, spans(.{ .frame = 100 }, 0, 0, 16, 16, null, 100_000, 8));
}

test "a block past an end reads nothing further off, and from the nearest frame the other way" {
    // past the last frame, in reverse: from the last frame down
    try testing.expectEqual(Spans{ .before = .{ .first = 1005 - 4 - 15, .count = 15 + 4 } }, spans(.{ .frame = 1005 }, -unit, -unit, 16, 16, null, 1005, 4));
    try testing.expectEqual(Spans{}, spans(.{ .frame = 1005 }, unit, unit, 16, 16, null, 1005, 4));
    // before the first frame, forwards: from the first frame up
    try testing.expectEqual(Spans{ .before = .{ .first = 0, .count = 4 + 16 } }, spans(Position.before_start, unit, unit, 16, 16, null, 1005, 4));
    try testing.expectEqual(Spans{}, spans(Position.before_start, -unit, -unit, 16, 16, null, 1005, 4));
}

test "a seam at the top of 32 bits of frames: the frames after it are all named" {
    // found in review: the block's travel carried past what the number holds, and the span after the seam was cut short
    const frames = std.math.maxInt(u32);
    const loop: Loop = .{ .in = frames - 2000, .out = frames };
    const s = spans(.{ .frame = frames - 10 }, unit, unit, 16, 16, loop, frames, 128);
    // ten places before the seam, cut to the track; then 118 places from the loop's start
    try testing.expectEqual(Span{ .first = frames - 10 - 15, .count = 15 + 10 }, s.before);
    try testing.expectEqual(Span{ .first = frames - 2000 - 15, .count = 15 + 118 + 16 }, s.after);
    // steps no block is made at, as far as a number holds: places of the loop, and no fault
    for ([_]Step{ std.math.maxInt(i64), std.math.minInt(i64) }) |far| {
        const wide = spans(.{ .frame = frames - 10 }, far, far, 16, 16, loop, frames, 128);
        for ([_]Span{ wide.before, wide.after }) |side| {
            try testing.expect(side.first >= frames - 2000 - 15);
            try testing.expect(@as(u64, side.first) + side.count <= frames);
        }
    }
}

test "a walk is made once: the place of each frame, how many were made, and where the next block starts" {
    var places: [6]u64 = undefined;
    // forwards by a frame and a half from frame 100
    var w = walk(&places, .{ .frame = 100 }, unit + unit / 2, unit + unit / 2, 16, 16, null, 1000);
    try testing.expectEqual(@as(u32, 6), w.made);
    try testing.expectEqual(Position{ .frame = 109 }, w.at);
    for (places, 0..) |place, k| try testing.expectEqual((Position{ .frame = 100 }).fixed() + k * @as(u64, @intCast(unit + unit / 2)), place);
    // round a loop: 102, 103, then 100 again
    w = walk(&places, .{ .frame = 102 }, unit, unit, 16, 16, .{ .in = 100, .out = 104 }, 1000);
    try testing.expectEqual([6]u64{ 102 << 32, 103 << 32, 100 << 32, 101 << 32, 102 << 32, 103 << 32 }, places);
    // off the end of the track: three places made, and it is said
    w = walk(&places, .{ .frame = 997 }, unit, unit, 16, 16, null, 1000);
    try testing.expectEqual(Walked{ .spans = .{ .before = .{ .first = 997 - 15, .count = 15 + 3 } }, .at = .{ .frame = 1000 }, .made = 3, .ended = true }, w);
}

test "a walk that begins outside a held loop and turns round reads within a block's travel: it does not jump into the loop mid-block" {
    // found in review, each a walk that read three stretches when a turn outside a loop jumped into it, one span then
    // running the loop's length: 2,126 frames against the 1,144 a caller keeps
    var places: [128]u64 = undefined;
    const most = 127 * 8 + 64 + 64;
    // past the loop's end heading back, the hand turning forwards to the greatest step
    var w = walk(&places, .{ .frame = 4990 }, -unit, 8 * unit, 64, 64, .{ .in = 1000, .out = 3000 }, 30_000);
    try testing.expectEqual(Span{}, w.spans.after);
    try testing.expect(w.spans.before.first >= 4990 - 127 - 63 and w.spans.before.count <= most);
    // before the loop's start at the greatest step forwards, turning to the greatest back
    w = walk(&places, .{ .frame = 7557 }, 8 * unit, -8 * unit, 64, 64, .{ .in = 10_000, .out = 11_143 }, 30_000);
    try testing.expect(w.spans.before.count <= most and w.spans.after.count <= most);
    // the smallest: four frames, a kernel of two, a loop of eight, from past its end slowly back and then forwards at 2
    const small = walk(places[0..4], .{ .frame = 15 }, -@divTrunc(unit, 5), 2 * unit, 1, 1, .{ .in = 0, .out = 8 }, 40);
    try testing.expect(small.spans.before.count <= 3 * 2 + 2 and small.spans.after.count <= 3 * 2 + 2);
}

test "every place of a walk is under one of its two spans, and neither span is longer than the block's travel and the reach: steps that move, loops of every length, walks begun outside them" {
    var prng = std.Random.DefaultPrng.init(12);
    const r = prng.random();
    const frames: u32 = 200_000;
    const speeds = [_]Step{ 8 * unit, -8 * unit, 4 * unit + 77, -3 * unit, unit, -unit, @divTrunc(unit, 5), -@divTrunc(unit, 3), 0 };
    var places: [128]u64 = undefined;
    for (0..4000) |case| {
        const from = speeds[r.uintLessThan(usize, speeds.len)];
        const to = if (case % 2 == 0) from else speeds[r.uintLessThan(usize, speeds.len)];
        // a loop short against a block's travel, about as long, or long
        const in = 50_000 + r.uintLessThan(u32, 1000);
        const length: u32 = switch (case % 3) {
            0 => 1 + r.uintLessThan(u32, 200),
            1 => 800 + r.uintLessThan(u32, 1600),
            else => 20_000 + r.uintLessThan(u32, 20_000),
        };
        const loop: Loop = .{ .in = in, .out = in + length };
        // a place by one of the loop's ends, inside it or outside, within two blocks' travel
        const by: u32 = if (case % 4 < 2) loop.in else loop.out;
        const at: Position = .{ .frame = by - 2100 + r.uintLessThan(u32, 4200), .part = r.int(u32) };
        // the kernel's reach for the faster of the two steps, as the resampler lays it
        const fastest: u32 = @intCast(@max(@abs(from), @abs(to)) >> 32);
        const reach: u32 = 16 * std.math.clamp(fastest + 1, 1, 4);
        const w = walk(&places, at, from, to, reach, reach, if (case % 7 == 6) null else loop, frames);
        const most = 127 * (fastest + 1) + 2 * reach;
        try testing.expect(w.spans.before.count <= most);
        try testing.expect(w.spans.after.count <= most);
        for (places[0..w.made]) |place| {
            const frame: u32 = @intCast(place >> 32);
            const span = w.spans.of(frame, reach, reach, frames);
            try testing.expect(frame + 1 - reach >= span.first);
            try testing.expect(frame + reach < span.first + span.count);
        }
    }
}
