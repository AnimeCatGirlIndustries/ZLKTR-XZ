//! The resampler: a track's frames in, a block out, from a position at a step. It holds no
//! state: what it reads is what it is given and what it changes is what it returns, so the
//! caller owns the position and a block cut into two calls is the same block.
//!
//! A hot path. Its work a block has a bound made of counts: the block's frames; for each,
//! at most twice the kernel's reach of source frames; and no more than two spans of the
//! track, each no longer than `spanFrames` says. It allocates nothing, waits for nothing
//! and makes no call into the kernel. Its memory is the caller's: the block, and the
//! source frames the spans name.
const std = @import("std");
const config = @import("../config.zig");
const kernel = @import("../dsp/kernel.zig");
const position = @import("position.zig");
const reach = @import("reach.zig");

const Position = position.Position;
const Step = position.Step;
const Loop = position.Loop;
const Spans = reach.Spans;

/// The frames a block reads, handed over by whoever holds the track's audio: for each
/// span the walk named, its frames in order. A frame that is not there to hand over (not
/// resident) is handed as silence, and counting it is the caller's.
pub const Source = struct {
    before: []const [2]f32,
    after: []const [2]f32,
};

/// A block's walk, made: what `walk` found, and what `fill` is handed back.
pub const Walked = struct {
    /// The frames the block reads: what `fill`'s source is to hold.
    spans: Spans,
    /// How the kernel is laid for the block.
    stretch: kernel.Stretch,
    /// The track's length.
    frames: u32,
    /// Where the next block starts; where the position rests, when `ended`.
    at: Position,
    /// Output frames that are made from the track. Fewer than asked for when an end of
    /// the track was reached: the rest of the block is silence.
    made: u32,
    /// The position ran off an end of the track, in this block or on its last step: there
    /// is nothing more to play this way.
    ended: bool,
};

comptime {
    std.debug.assert(config.sinc.greatest_step >= config.sinc.narrowing);
}

/// The greatest step, either way.
pub const greatest: Step = @as(Step, config.sinc.greatest_step) << 32;

/// The most frames a span of a block of `out_frames` holds: the room a caller
/// keeps for each of the two.
pub fn spanFrames(comptime out_frames: u32) u32 {
    return (out_frames - 1) * config.sinc.greatest_step + 2 * kernel.reach_max;
}

/// The step a block is made at: `step`, or the greatest that way when it is
/// greater. A caller that counts the blocks so held compares the two.
pub fn held(step: Step) Step {
    return std.math.clamp(step, -greatest, greatest);
}

/// How the kernel is laid for a block: stretched for its step. A walk by one frame either
/// way that begins on a whole frame stays on whole frames (a loop's ends are whole), and
/// there the kernel reads the frame alone: the copy a speed of 1 is, made by the kernel's
/// own zeros and not by a second way.
fn stretchOf(at: Position, from: Step, to: Step, loop: ?Loop, frames: u32) kernel.Stretch {
    if (from == to and @abs(from) == position.unit) {
        if (position.entered(at, from, loop, frames)) |place| {
            if (Position.of(place).part == 0) return .whole;
        }
    }
    // a step that moves: the kernel as narrow as the block's fastest frame needs
    return .of(@max(@abs(from), @abs(to)));
}

/// A block's walk, made once: where each of its frames is read, which frames of the track
/// that takes, and where the walk ends. `places[k]` is frame k's place; the block is
/// `places.len` frames of a track of `frames`, walked from `at`, round `loop` if one is
/// held, at a step that moves in a straight line from `from`, the step the block before
/// ended at, to `to`, the step this one ends at: the same twice for a step that does not
/// move. A block that is to be silence needs nothing more than this.
pub fn walk(places: []u64, at: Position, from: Step, to: Step, loop: ?Loop, frames: u32) Walked {
    const a = held(from);
    const b = held(to);
    const stretch = stretchOf(at, a, b, loop, frames);
    const walked = reach.walk(places, at, a, b, stretch.below, stretch.above, loop, frames);
    return .{ .spans = walked.spans, .stretch = stretch, .frames = frames, .at = walked.at, .made = walked.made, .ended = walked.ended };
}

/// Fill `out`, a block whose walk was made into `places`, from `source`: the frames of
/// the spans that walk named. Each frame is read at its place; what the walk did not make
/// is silence.
pub fn fill(out: [][2]f32, source: Source, places: []const u64, walked: Walked) void {
    const made = @min(walked.made, out.len, places.len);
    for (out[0..made], places[0..made]) |*frame, place| {
        const here = Position.of(place);
        const span = walked.spans.of(here.frame, walked.stretch.below, walked.stretch.above, walked.frames);
        const run = if (span.first == walked.spans.before.first and span.count == walked.spans.before.count) source.before else source.after;
        frame.* = kernel.frame(run, here.frame -% span.first, here.part, walked.stretch);
    }
    @memset(out[made..], .{ 0, 0 });
}

const testing = std.testing;
const window = @import("../dsp/window.zig");
const unit = position.unit;

const block = 128;

fn stepOf(x: f64) Step {
    return @intFromFloat(@round(x * @as(f64, @floatFromInt(unit))));
}

/// What a block was, as the tests hold it.
const Result = struct { at: Position, made: u32, ended: bool };

/// What a caller with the whole track at hand gives `fill`: the spans' frames and nothing
/// else, so a frame read outside them shows as a wrong sample.
fn sourceOf(track: []const [2]f32, s: Spans) Source {
    return .{
        .before = track[s.before.first..][0..s.before.count],
        .after = track[s.after.first..][0..s.after.count],
    };
}

/// One block at a step that does not move: the walk, its spans checked against their
/// bound, and the block filled from them.
fn render(out: [][2]f32, track: []const [2]f32, at: Position, step: Step, loop: ?Loop) !Result {
    return moving(out, track, at, step, step, loop);
}

/// The same for a step that moves from `from` to `to`.
fn moving(out: [][2]f32, track: []const [2]f32, at: Position, from: Step, to: Step, loop: ?Loop) !Result {
    var places: [block]u64 = undefined;
    const w = walk(places[0..out.len], at, from, to, loop, @intCast(track.len));
    try testing.expect(w.spans.before.count <= spanFrames(block));
    try testing.expect(w.spans.after.count <= spanFrames(block));
    fill(out, sourceOf(track, w.spans), places[0..out.len], w);
    return .{ .at = w.at, .made = w.made, .ended = w.ended };
}

/// The spans alone, of a block of `out_frames`.
fn spans(at: Position, from: Step, to: Step, loop: ?Loop, frames: u32, out_frames: u32) Spans {
    var places: [block]u64 = undefined;
    return walk(places[0..out_frames], at, from, to, loop, frames).spans;
}

/// A block filled from a source that holds the whole track for both spans: the kernel may
/// read anything of it.
fn fromAll(out: [][2]f32, track: []const [2]f32, at: Position, from: Step, to: Step, loop: ?Loop) Result {
    var places: [block]u64 = undefined;
    var w = walk(places[0..out.len], at, from, to, loop, @intCast(track.len));
    const all: reach.Span = .{ .first = 0, .count = @intCast(track.len) };
    w.spans = .{ .before = all, .after = all };
    fill(out, .{ .before = track, .after = track }, places[0..out.len], w);
    return .{ .at = w.at, .made = w.made, .ended = w.ended };
}

fn noise(comptime n: usize, seed: u64) [n][2]f32 {
    @setEvalBranchQuota(100 * n);
    var prng = std.Random.DefaultPrng.init(seed);
    const r = prng.random();
    var track: [n][2]f32 = undefined;
    for (&track) |*f| f.* = .{ r.float(f32) * 2 - 1, r.float(f32) * 2 - 1 };
    return track;
}

/// Frame i is (i, -i): a block says which frames it is made of.
fn counting(comptime n: usize) [n][2]f32 {
    var track: [n][2]f32 = undefined;
    for (&track, 0..) |*f, i| f.* = .{ @floatFromInt(i), -@as(f32, @floatFromInt(i)) };
    return track;
}

test "a step of 1 from a whole frame gives the track's frames as they are, forwards and in reverse" {
    const track = noise(1024, 2);
    var out: [block][2]f32 = undefined;
    var r = try render(&out, &track, .{ .frame = 300 }, unit, null);
    try testing.expectEqualSlices([2]f32, track[300..][0..block], &out);
    try testing.expectEqual(Result{ .at = .{ .frame = 300 + block }, .made = block, .ended = false }, r);
    r = try render(&out, &track, .{ .frame = 700 }, -unit, null);
    for (out, 0..) |f, i| try testing.expectEqual(track[700 - i], f);
    try testing.expectEqual(Position{ .frame = 700 - block }, r.at);
}

test "a step of 1 from a whole frame reads the block's own frames and no other, and gives what the whole kernel gives" {
    const track = noise(1024, 9);
    const frames: u32 = track.len;
    // the spans are the block's own frames, not the reach of sixteen either side
    try testing.expectEqual(Spans{ .before = .{ .first = 300, .count = block } }, spans(.{ .frame = 300 }, unit, unit, null, frames, block));
    try testing.expectEqual(Spans{ .before = .{ .first = 700 - (block - 1), .count = block } }, spans(.{ .frame = 700 }, -unit, -unit, null, frames, block));
    // between two frames, and at any other step, the whole reach
    try testing.expectEqual(@as(u32, block + 31), spans(.{ .frame = 300, .part = 1 }, unit, unit, null, frames, block).before.count);
    try testing.expectEqual(@as(u32, 32), spans(.{ .frame = 300 }, unit - 1, unit - 1, null, frames, 1).before.count);
    // the same block from the frames the spans name and from the whole track under the whole kernel
    const loop: Loop = .{ .in = 320, .out = 400 };
    for ([_]Step{ unit, -unit }) |step| {
        var out: [block][2]f32 = undefined;
        const result = try render(&out, &track, .{ .frame = 350 }, step, loop);
        var going = position.Walk.begin(.{ .frame = 350 }, step, loop, frames);
        for (out) |frame| {
            const here = Position.of(going.at);
            try testing.expectEqual(kernel.frame(&track, here.frame, here.part, .of(@abs(step))), frame);
            try testing.expectEqual(track[here.frame], frame);
            going.advance(step);
        }
        try testing.expectEqual(Position.of(going.at), result.at);
    }
}

test "the walk alone, for a block that is to be silence, is the walk of a block that is filled" {
    const track = noise(3000, 10);
    const loop: Loop = .{ .in = 2000, .out = 2200 };
    for ([_]f64{ 1, -1, 0.0004, 2.5, -8 }) |speed| {
        for ([_]?Loop{ null, loop }) |l| {
            for ([_]u32{ 0, 5, 2100, 2990 }) |frame| {
                var out: [block][2]f32 = undefined;
                const at: Position = .{ .frame = frame, .part = 7 };
                const read = try render(&out, &track, at, stepOf(speed), l);
                var places: [block]u64 = undefined;
                const w = walk(&places, at, stepOf(speed), stepOf(speed), l, track.len);
                try testing.expectEqual(read, Result{ .at = w.at, .made = w.made, .ended = w.ended });
            }
        }
    }
}

test "a held loop plays round: the frame after its last is its first, and in reverse the other way" {
    const track = counting(1024);
    var out: [6][2]f32 = undefined;
    const loop: Loop = .{ .in = 100, .out = 104 };
    var r = try render(&out, &track, .{ .frame = 100 }, unit, loop);
    try testing.expectEqual([6]f32{ 100, 101, 102, 103, 100, 101 }, .{ out[0][0], out[1][0], out[2][0], out[3][0], out[4][0], out[5][0] });
    try testing.expectEqual(Position{ .frame = 102 }, r.at);
    r = try render(&out, &track, .{ .frame = 103 }, -unit, loop);
    try testing.expectEqual([6]f32{ 103, 102, 101, 100, 103, 102 }, .{ out[0][0], out[1][0], out[2][0], out[3][0], out[4][0], out[5][0] });
    try testing.expectEqual(Position{ .frame = 101 }, r.at);
    // a loop from the track's first frame
    _ = try render(&out, &track, .{ .frame = 0 }, unit, .{ .in = 0, .out = 3 });
    try testing.expectEqual([5]f32{ 0, 1, 2, 0, 1 }, .{ out[0][0], out[1][0], out[2][0], out[3][0], out[4][0] });
}

test "either end of the track ends the block: what is left of it is silence" {
    const track = counting(20);
    var out: [8][2]f32 = undefined;
    // forwards: frames 15 to 19, then nothing; the position rests past the last frame
    var r = try render(&out, &track, .{ .frame = 15 }, unit, null);
    try testing.expectEqual(Result{ .at = .{ .frame = 20 }, .made = 5, .ended = true }, r);
    try testing.expectEqual([2]f32{ 19, -19 }, out[4]);
    for (out[5..]) |f| try testing.expectEqual([2]f32{ 0, 0 }, f);
    // in reverse: frames 2, 1, 0; the position rests before the first frame
    r = try render(&out, &track, .{ .frame = 2 }, -unit, null);
    try testing.expectEqual(Result{ .at = Position.before_start, .made = 3, .ended = true }, r);
    try testing.expectEqual([2]f32{ 0, 0 }, out[2]);
    for (out[3..]) |f| try testing.expectEqual([2]f32{ 0, 0 }, f);
    // the end reached on the block's last step: every frame made, and it is said
    r = try render(&out, &track, .{ .frame = 12 }, unit, null);
    try testing.expectEqual(Result{ .at = .{ .frame = 20 }, .made = 8, .ended = true }, r);
    r = try render(&out, &track, .{ .frame = 7 }, -unit, null);
    try testing.expectEqual(Result{ .at = Position.before_start, .made = 8, .ended = true }, r);
}

test "at rest past an end, a block further off makes nothing, every time; a block back plays from the nearest frame" {
    const track = counting(20);
    var out: [4][2]f32 = undefined;
    const past: Position = .{ .frame = 20 };
    // past the last frame
    for (0..3) |_| {
        const r = try render(&out, &track, past, unit, null);
        try testing.expectEqual(Result{ .at = past, .made = 0, .ended = true }, r);
        for (out) |f| try testing.expectEqual([2]f32{ 0, 0 }, f);
    }
    var r = try render(&out, &track, past, -unit, null);
    try testing.expectEqual(Result{ .at = .{ .frame = 15 }, .made = 4, .ended = false }, r);
    try testing.expectEqual([4]f32{ 19, 18, 17, 16 }, .{ out[0][0], out[1][0], out[2][0], out[3][0] });
    // before the first frame
    for (0..3) |_| {
        r = try render(&out, &track, Position.before_start, -unit, null);
        try testing.expectEqual(Result{ .at = Position.before_start, .made = 0, .ended = true }, r);
        for (out) |f| try testing.expectEqual([2]f32{ 0, 0 }, f);
    }
    r = try render(&out, &track, Position.before_start, unit, null);
    try testing.expectEqual(Result{ .at = .{ .frame = 4 }, .made = 4, .ended = false }, r);
    try testing.expectEqual([4]f32{ 0, 1, 2, 3 }, .{ out[0][0], out[1][0], out[2][0], out[3][0] });
}

test "a step of 0 stays where it is" {
    const track = counting(64);
    var out: [8][2]f32 = undefined;
    const r = try render(&out, &track, .{ .frame = 30 }, 0, null);
    try testing.expectEqual(Result{ .at = .{ .frame = 30 }, .made = 8, .ended = false }, r);
    for (out) |f| try testing.expectEqual([2]f32{ 30, -30 }, f);
}

test "a step greater than the greatest is held at the greatest" {
    try testing.expectEqual(8 * unit, greatest);
    try testing.expectEqual(8 * unit, held(20 * unit));
    try testing.expectEqual(-8 * unit, held(-20 * unit));
    try testing.expectEqual(3 * unit, held(3 * unit));
    const track = noise(4096, 3);
    var kept: [block][2]f32 = undefined;
    var asked: [block][2]f32 = undefined;
    const a = try render(&kept, &track, .{ .frame = 100 }, 8 * unit, null);
    const b = try render(&asked, &track, .{ .frame = 100 }, 20 * unit, null);
    try testing.expectEqual(a, b);
    try testing.expectEqualSlices([2]f32, &kept, &asked);
    // the room a caller keeps for a span: a block's travel at the greatest step and the reach both sides
    try testing.expectEqual(@as(u32, 127 * 8 + 128), spanFrames(block));
}

test "a block cut into two calls is the same block" {
    const track = noise(4096, 4);
    const loop: Loop = .{ .in = 1000, .out = 1300 };
    for ([_]f64{ 1, 0.37, 1.0884, -2.5, 8 }) |speed| {
        const step = stepOf(speed);
        var whole: [block][2]f32 = undefined;
        var cut: [block][2]f32 = undefined;
        const at: Position = .{ .frame = 1100, .part = 0x4000_0001 };
        const a = try render(&whole, &track, at, step, loop);
        const first = try render(cut[0..50], &track, at, step, loop);
        const b = try render(cut[50..], &track, first.at, step, loop);
        try testing.expectEqual(a, Result{ .at = b.at, .made = first.made + b.made, .ended = b.ended });
        try testing.expectEqualSlices([2]f32, &whole, &cut);
    }
}

/// The kernel by its own formula, with no table: the sinc under its Kaiser window, `x`
/// frames from its centre.
fn formula(x: f64) f64 {
    const half: f64 = @floatFromInt(kernel.half);
    if (x >= half) return 0;
    if (x == 0) return 1;
    const beta = comptime window.kaiserBeta(@floatFromInt(config.sinc.stop_band_db));
    const whole = comptime window.besselI0(beta);
    const u = x / half;
    return @sin(std.math.pi * x) / (std.math.pi * x) * window.besselI0(beta * @sqrt(1 - u * u)) / whole;
}

/// The frame at one place of a track, worked directly: every frame of the track under the
/// stretched kernel, each by the formula. `by` is how far the kernel is stretched.
fn direct(track: []const [2]f32, at: f64, by: f64) [2]f64 {
    var sum: [2]f64 = .{ 0, 0 };
    const reach_frames: i64 = @intFromFloat(@ceil(by * @as(f64, @floatFromInt(kernel.half))) + 1);
    const centre: i64 = @intFromFloat(@floor(at));
    var k = centre - reach_frames;
    while (k <= centre + reach_frames) : (k += 1) {
        if (k < 0 or k >= track.len) continue;
        const h = formula(@abs(@as(f64, @floatFromInt(k)) - at) / by) / by;
        sum[0] += h * track[@intCast(k)][0];
        sum[1] += h * track[@intCast(k)][1];
    }
    return sum;
}

const speeds = [_]f64{ 1, -1, 0.03, 0.5, -0.71, 0.999, 1.0884, 1.5, -2, 2.177, 3.3, 4, -5.5, 8, -8 };

/// A walk's first place, settled: a place past a held loop's far end the way the walk is
/// heading is played from inside the loop, and one outside a track of `frames` is null. The
/// rule as it is written, in whole numbers wide enough to go below nothing.
fn settled(at: i128, step: Step, loop: ?Loop, frames: u32) ?i128 {
    var place = at;
    if (loop) |l| {
        const low = @as(i128, l.in) << 32;
        const high = @as(i128, l.out) << 32;
        if (step > 0 and place >= high) place = low + @mod(place - low, high - low);
        if (step < 0 and place < low) place = high - 1 - @mod(low - place - 1, high - low);
    }
    return if (place < 0 or place >= @as(i128, frames) << 32) null else place;
}

/// The place after `at` by one step: round a held loop's seam when the step reaches it
/// from the loop's side, and not when the walk is already past it.
fn stepped(at: i128, step: Step, loop: ?Loop, frames: u32) ?i128 {
    var place = at + step;
    if (loop) |l| {
        const low = @as(i128, l.in) << 32;
        const high = @as(i128, l.out) << 32;
        if (step > 0 and at < high and place >= high) place = low + @mod(place - low, high - low);
        if (step < 0 and at >= low and place < low) place = high - 1 - @mod(low - place - 1, high - low);
    }
    return if (place < 0 or place >= @as(i128, frames) << 32) null else place;
}

/// Frame `k`'s step of a line from `from` to `to` over `n` frames.
fn lineAt(from: Step, to: Step, k: usize, n: usize) Step {
    return from + @as(Step, @intCast(@divTrunc((@as(i128, to) - from) * @as(i128, @intCast(k)), @as(i128, @intCast(n)))));
}

/// The walk's first place: a position at rest past an end begins on the track's nearest
/// frame when the walk moves back into it.
fn firstPlace(at: Position, step: Step, loop: ?Loop, frames: u32) ?i128 {
    var place: i128 = if (std.meta.eql(at, Position.before_start)) -1 else at.fixed();
    const end = @as(i128, frames) << 32;
    if (step > 0 and place < 0) place = 0;
    if (step < 0 and place >= end) place = end - (1 << 32);
    return settled(place, step, loop, frames);
}

/// No loop; a long one; one shorter than a block's travel; one at the track's start; one
/// at its end.
fn loopOf(r: std.Random, kind: usize, frames: u32) ?Loop {
    return switch (kind % 5) {
        0 => null,
        1 => .{ .in = frames / 8, .out = frames - frames / 8 },
        2 => blk: {
            const in = r.uintLessThan(u32, frames - 100);
            break :blk .{ .in = in, .out = in + 1 + r.uintLessThan(u32, 90) };
        },
        3 => .{ .in = 0, .out = 1 + r.uintLessThan(u32, 500) },
        else => .{ .in = frames - 1 - r.uintLessThan(u32, 500), .out = frames },
    };
}

test "the spans a block names hold every frame it reads: any step, any place, any loop, the track's ends" {
    const track = noise(3000, 5);
    const frames: u32 = track.len;
    var prng = std.Random.DefaultPrng.init(6);
    const r = prng.random();
    for (0..1500) |case| {
        // a step that does not move; and, one case in three, one that moves to another of the speeds, turning round or coming to rest among them
        const step = stepOf(speeds[case % speeds.len]);
        const to = if (case % 3 == 0) stepOf(([_]f64{ 0, 1, -1, 0.3, -4, 8 })[(case / 3) % 6]) else step;
        // a place in the track, on a frame or between two; now and then one past an end
        const loop = loopOf(r, case, frames);
        // a place in the track, on a frame or between two; now and then one past an end,
        // or just outside the held loop, where a hand that turns round is outside it
        const at: Position = switch (case % 23) {
            0 => Position.before_start,
            1 => .{ .frame = frames + r.uintLessThan(u32, 3), .part = r.int(u32) },
            2, 3, 4, 5 => if (loop) |l| .{ .frame = if (case % 2 == 0) @min(l.out + r.uintLessThan(u32, 40), frames - 1) else l.in -| r.uintLessThan(u32, 40), .part = r.int(u32) } else .{ .frame = r.uintLessThan(u32, frames) },
            else => .{ .frame = r.uintLessThan(u32, frames), .part = if (case % 7 == 0) 0 else r.int(u32) },
        };
        // from the spans alone, a frame outside them is silence: the block would differ
        var out: [block][2]f32 = undefined;
        const result = try moving(&out, &track, at, step, to, loop);
        var all: [block][2]f32 = undefined;
        try testing.expectEqual(result, fromAll(&all, &track, at, step, to, loop));
        try testing.expectEqualSlices([2]f32, &all, &out);
        // and the walk is the rule as it is written, each frame at its own step of the line
        var place: ?i128 = firstPlace(at, position.heading(step, to), loop, frames);
        var made: u32 = 0;
        while (made < block and place != null) : (made += 1) {
            const now = lineAt(step, to, made, block);
            place = if (now == 0) place else stepped(place.?, now, loop, frames);
        }
        try testing.expectEqual(made, result.made);
        try testing.expectEqual(place == null, result.ended);
        if (place) |p| try testing.expectEqual(@as(u64, @intCast(p)), result.at.fixed());
    }
}

test "a block is the kernel's own formula at every place of its walk" {
    const track = noise(3000, 7);
    const frames: u32 = track.len;
    var prng = std.Random.DefaultPrng.init(8);
    const r = prng.random();
    var worst: f64 = 0;
    for (0..speeds.len * 5) |case| {
        const speed = speeds[case % speeds.len];
        const step = stepOf(speed);
        const by = std.math.clamp(@abs(speed), 1, 4);
        const at: Position = .{ .frame = r.uintLessThan(u32, frames), .part = r.int(u32) };
        const loop = loopOf(r, case / speeds.len, frames);
        var out: [block / 4][2]f32 = undefined;
        const result = try render(&out, &track, at, step, loop);
        var place: ?i128 = firstPlace(at, step, loop, frames);
        for (out[0..result.made]) |frame| {
            const want = direct(&track, @as(f64, @floatFromInt(place.?)) / @as(f64, @floatFromInt(unit)), by);
            worst = @max(worst, @max(@abs(want[0] - frame[0]), @abs(want[1] - frame[1])));
            place = stepped(place.?, step, loop, frames);
        }
    }
    // noise at full scale under at most 128 taps; the table's line between entries is what differs
    try testing.expect(worst < 1.5e-4);
}

test "a step that moves in a line: each frame is the kernel at its own place, as narrow as the block's fastest frame needs" {
    const track = noise(3000, 11);
    const frames: u32 = track.len;
    var worst: f64 = 0;
    // a spin down to rest and up from it, a bend, a hand turning round, a brake from the greatest step
    const moves = [_][2]f64{ .{ 1, 0 }, .{ 0, 1 }, .{ 1, 1.06 }, .{ 0.5, -0.5 }, .{ -1, 1 }, .{ 8, 2 }, .{ -3, -0.25 } };
    for (moves, 0..) |move, case| {
        const from = stepOf(move[0]);
        const to = stepOf(move[1]);
        const by = std.math.clamp(@max(@abs(move[0]), @abs(move[1])), 1, 4);
        const at: Position = .{ .frame = 700 + 300 * @as(u32, @intCast(case)), .part = 0x9000_0000 };
        var out: [block][2]f32 = undefined;
        const result = try moving(&out, &track, at, from, to, null);
        try testing.expectEqual(@as(u32, block), result.made);
        // each frame's place: the steps before it added, each the line's at its frame
        var place: i128 = at.fixed();
        for (out, 0..) |frame, k| {
            const want = direct(&track, @as(f64, @floatFromInt(place)) / @as(f64, @floatFromInt(unit)), by);
            worst = @max(worst, @max(@abs(want[0] - frame[0]), @abs(want[1] - frame[1])));
            place += lineAt(from, to, k, block);
        }
        try testing.expectEqual(@as(u64, @intCast(place)), result.at.fixed());
    }
    try testing.expect(worst < 1.5e-4);
    _ = frames;
}

/// A tone of `cycles` a source frame at half of full scale, both channels, the right one
/// turned over.
fn tone(comptime n: usize, cycles: f64) [n][2]f32 {
    @setEvalBranchQuota(100 * n);
    var track: [n][2]f32 = undefined;
    for (&track, 0..) |*f, i| {
        const v: f32 = @floatCast(0.5 * @sin(2 * std.math.pi * cycles * @as(f64, @floatFromInt(i))));
        f.* = .{ v, -v };
    }
    return track;
}

const Heard = struct {
    /// The level of the tone at the frequency asked about, in decibels against the source's.
    level_db: f64,
    /// Everything else in the output, in decibels against the source's tone.
    rest_db: f64,
};

/// `blocks` blocks of a track from frame 4000 at a speed, and what is in their left
/// channel at `cycles` an output frame and beside it.
fn heard(track: []const [2]f32, speed: f64, cycles: f64) !Heard {
    const blocks = 16;
    var out: [blocks * block][2]f32 = undefined;
    var at: Position = .{ .frame = 4000, .part = 0x1234_5678 };
    for (0..blocks) |b| at = (try render(out[b * block ..][0..block], track, at, stepOf(speed), null)).at;
    // the best fit of a sine and a cosine at that frequency
    var ss: f64 = 0;
    var cc: f64 = 0;
    var sc: f64 = 0;
    var xs: f64 = 0;
    var xc: f64 = 0;
    for (out, 0..) |f, i| {
        const w = 2 * std.math.pi * cycles * @as(f64, @floatFromInt(i));
        const s = @sin(w);
        const c = @cos(w);
        ss += s * s;
        cc += c * c;
        sc += s * c;
        xs += f[0] * s;
        xc += f[0] * c;
    }
    const det = ss * cc - sc * sc;
    const a = (xs * cc - xc * sc) / det;
    const b = (xc * ss - xs * sc) / det;
    var rest: f64 = 0;
    for (out, 0..) |f, i| {
        const w = 2 * std.math.pi * cycles * @as(f64, @floatFromInt(i));
        const e = f[0] - a * @sin(w) - b * @cos(w);
        rest += e * e;
    }
    const source_rms = 0.5 / @sqrt(2.0);
    return .{
        .level_db = 20 * @log10(@max(@sqrt(a * a + b * b), 1e-12) / 0.5),
        .rest_db = 20 * @log10(@max(@sqrt(rest / @as(f64, @floatFromInt(out.len))), 1e-12) / source_rms),
    };
}

test "a tone comes out at its speed's pitch and its own level, with nothing beside it" {
    // 1 kHz of a 44,100 Hz source
    const low = tone(40_000, 1000.0 / 44100.0);
    for ([_]f64{ 0.5, 0.943, 1, 1.0595, 2, 3.7, -0.8, -1.3 }) |speed| {
        const h = try heard(&low, speed, 1000.0 / 44100.0 * @abs(speed));
        try testing.expect(@abs(h.level_db) < 0.01);
        try testing.expect(h.rest_db < -90);
    }
    // 15 kHz, slowed: the top of the band is whole, and its image is not heard
    const high = tone(40_000, 15000.0 / 44100.0);
    const h = try heard(&high, 0.9, 15000.0 / 44100.0 * 0.9);
    try testing.expect(@abs(h.level_db) < 0.05);
    try testing.expect(h.rest_db < -90);
}

test "a file at another rate, converted at a step of its rate over the output's, keeps its pitch: 1 kHz of a 48,000 Hz source is 1 kHz" {
    const track = tone(40_000, 1000.0 / 48000.0);
    const h = try heard(&track, 48000.0 / 44100.0, 1000.0 / 44100.0);
    try testing.expect(@abs(h.level_db) < 0.01);
    try testing.expect(h.rest_db < -90);
}

test "faster than recorded, what would be above the output's band is taken out and does not fold" {
    // 17.6 kHz at twice the speed would be 35.3 kHz: above half the output's rate, where it would fold to 8.8 kHz
    const track = tone(40_000, 0.4);
    const twice = try heard(&track, 2, 0.2);
    try testing.expect(twice.level_db < -85);
    try testing.expect(twice.rest_db < -90);
    // 8.8 kHz at 3.7 times is 32.6 kHz, which would fold to 11.5 kHz: gone as well
    const mid = tone(40_000, 0.2);
    const faster = try heard(&mid, 3.7, 1 - 0.2 * 3.7);
    try testing.expect(faster.level_db < -85);
    try testing.expect(faster.rest_db < -90);
}
