//! A track deck's block: the frames its track holds in the arena, made the deck's block by
//! the sinc engine at the deck's step. One call, which holds nothing: everything it reads
//! is an argument and everything it found is what it returns, for the deck's thread to
//! keep and to publish.
//!
//! A hot path. Its work a block has a bound made of counts: a run of the arena's frames for
//! each of the block's two spans, each no longer than `span_frames`; then the sinc engine's
//! kernel at each of the block's places. The block's walk is made once. It allocates
//! nothing, waits for nothing and makes no system call. Its working memory is its own
//! stack: two spans of `f32` frames and the block's 128 places, 19 KiB at the deck's
//! numbers, whatever the step.
const std = @import("std");
const config = @import("../config.zig");
const sinc = @import("zlktr_core").sinc;
const read = @import("../arena/read.zig");
const Loaded = @import("../arena/arena.zig").Loaded;

const Position = sinc.position.Position;
const Step = sinc.position.Step;
const Loop = sinc.position.Loop;
/// The resampler at the shape both programs play with (`zlktr_core.constants.sinc`).
const resample = sinc.Resampler(sinc.shape.shared);

/// The frames of a block.
pub const block_frames = config.audio.block_frames;

/// The most frames one of a block's two spans holds.
pub const span_frames = resample.spanFrames(block_frames);

/// The size of step below which a deck is still: its block is silence, and its position
/// moves all the same.
pub const still: u64 = @as(u64, @intCast(sinc.position.unit)) / config.deck.still_below;

/// What a block was, for the deck's thread.
pub const Made = struct {
    /// Where the next block starts.
    at: Position,
    /// Output frames made from the set; fewer than a block when an end of the track was
    /// reached, and the rest is silence.
    made: u32,
    /// The position ran off an end of the track.
    ended: bool,
    /// A step asked for was greater than the greatest, and was held at the greatest.
    held: bool,
    /// Both the block's steps were below `still`: the block is silence, by rule and not
    /// for want of audio. Its going true and false between blocks is a cut to silence and
    /// from it: for the caller to count.
    still: bool,
    /// The block moved the position onto a whole frame before it began (`begins`): for the
    /// caller to count.
    moved: bool = false,
    /// The block read the track on both sides of its loop's seam: it went round it, or its
    /// kernel reached across it. Where a loop whose ends are not at zero crossings can click:
    /// for the caller to count.
    seam: bool = false,
    /// Frames the block asked of the arena that were not resident: they were read as
    /// silence.
    missing: u32,
};

/// Where a block begins: the position given; or, for a deck that is back at exactly its
/// own speed forwards and staying there, with its position between two frames, the nearest
/// whole frame to it (half a frame goes up). From a whole frame at that step the block is
/// the track's frames as they are and stays on whole frames; left between two, every frame
/// after would be filtered. The one place a position is moved that nothing asked to move:
/// by half a frame at most, 11 microseconds.
fn begins(at: Position, from: Step, to: Step) Position {
    if (from != sinc.position.unit or to != from or at.part == 0 or std.meta.eql(at, Position.before_start)) return at;
    return .{ .frame = at.frame +| @intFromBool(at.part >= 1 << 31) };
}

/// Make `out`, a deck's block, from the track whose audio is the load `of` in `arena`, none
/// for a deck with nothing to play: a track `frames` long, walked from `at`, round `loop` if
/// one is held, at a step that moves in a straight line from `from`, the step the deck's
/// last block ended at, to `to`, the step this one ends at. The same step twice is a step
/// that does not move: a deck at a steady speed, and the first block after a cue, a jump, a
/// load or a start, which begin at their speed with no line up to it. A loop is of the
/// track: it has a frame and ends no later than the track does. That is the deck's to keep
/// (its state makes no other loop) and is asserted here.
pub fn make(comptime A: type, arena: *A, out: *[block_frames][2]f32, of: ?Loaded, at: Position, from: Step, to: Step, loop: ?Loop, frames: u32) Made {
    // the deck's promise of a loop: a defect of its state if it is broken, said here and
    // not walked round
    if (loop) |l| std.debug.assert(l.in < l.out and l.out <= frames);
    // a track is no longer than the longest the arena holds: a run never asks past it
    const longest = @as(u64, A.max_track_pages) * read.pageFrames(A);
    const track: u32 = @intCast(@min(frames, longest));
    const first = resample.held(from);
    const last = resample.held(to);
    const start = begins(at, first, last);
    var made: Made = .{
        .at = start,
        .made = 0,
        .ended = false,
        .held = first != from or last != to,
        .still = @abs(first) < still and @abs(last) < still,
        .moved = !std.meta.eql(start, at),
        .missing = 0,
    };

    // the block's walk, made once: where each frame is read, what that takes of the track,
    // and where the deck is after it
    var places: [block_frames]u64 = undefined;
    const walked = resample.walk(&places, start, first, last, loop, track);
    made.at = walked.at;
    made.made = walked.made;
    made.ended = walked.ended;
    made.seam = walked.spans.after.count != 0;
    const load = of orelse {
        @memset(out, .{ 0, 0 });
        return made;
    };
    if (made.still) {
        // nothing to hear: the position has moved and nothing is read
        @memset(out, .{ 0, 0 });
        return made;
    }

    // the track's frames for each span, read straight from the arena
    var runs: [2][span_frames][2]f32 = undefined;
    const before = runs[0][0..@min(walked.spans.before.count, span_frames)];
    const after = runs[1][0..@min(walked.spans.after.count, span_frames)];
    made.missing += read.run(A, arena, load, walked.spans.before.first, before);
    made.missing += read.run(A, arena, load, walked.spans.after.first, after);
    resample.fill(out, .{ .before = before, .after = after }, &places, walked);
    return made;
}

const testing = std.testing;
const Arena = @import("../arena/arena.zig").Arena;
const sample = @import("../arena/sample.zig");
const unit = sinc.position.unit;

/// An arena of 64 pages of 256 frames, for two lanes: a track of up to 16,384 frames.
const Small = Arena(.{ .pages = 64, .page_bytes = 256 * sample.frame_bytes, .lanes = 2, .max_track_pages = 64, .filling = 2 });
const page_frames = 256;
var memory: [Small.memory_bytes]u8 = undefined;

const track_frames = 4096;

/// A track as a file's loader hands it over: noise at 24-bit scale, a seed a track.
fn noise(seed: u64) [track_frames][2]i32 {
    @setEvalBranchQuota(100 * track_frames);
    var prng = std.Random.DefaultPrng.init(seed);
    const r = prng.random();
    var track: [track_frames][2]i32 = undefined;
    for (&track) |*f| f.* = .{ r.intRangeAtMost(i32, -8_388_608, 8_388_607), r.intRangeAtMost(i32, -8_388_608, 8_388_607) };
    return track;
}

/// What the loader does for pages `first` up to `end` of a lane's track.
fn place(a: *Small, lane: u8, track: []const [2]i32, first: u32, end: u32) void {
    _ = a.reserve(lane, a.held(lane).held + (end - first));
    var page = first;
    while (page < end) : (page += 1) {
        const ticket = a.take(lane, page).fresh;
        sample.store(a.bytes(ticket).?, track[page * page_frames ..][0..page_frames]);
        std.debug.assert(a.publish(ticket) == .done);
    }
}

/// A track as a deck reads it out of the arena: each sample over full scale.
fn floats(track: []const [2]i32) [track_frames][2]f32 {
    var out: [track_frames][2]f32 = undefined;
    for (&out, track) |*o, t| o.* = .{ @as(f32, @floatFromInt(t[0])) * sample.scale, @as(f32, @floatFromInt(t[1])) * sample.scale };
    return out;
}

/// The block the sinc engine makes of a whole track held as floats: what `make` is held to.
fn straight(out: *[block_frames][2]f32, track: *const [track_frames][2]f32, at: Position, step: Step, loop: ?Loop) resample.Walked {
    return moving(out, track, at, step, step, loop);
}

/// The same for a step that moves: the walk, and the block filled from a source that holds
/// the whole track for both spans.
fn moving(out: *[block_frames][2]f32, track: *const [track_frames][2]f32, at: Position, from: Step, to: Step, loop: ?Loop) resample.Walked {
    var places: [block_frames]u64 = undefined;
    var walked = resample.walk(&places, at, from, to, loop, track_frames);
    const all: sinc.reach.Span = .{ .first = 0, .count = track_frames };
    walked.spans = .{ .before = all, .after = all };
    resample.fill(out, .{ .before = track, .after = track }, &places, walked);
    return walked;
}

/// A block at a step that does not move.
fn steady(a: *Small, out: *[block_frames][2]f32, of: ?Loaded, at: Position, step: Step, loop: ?Loop, frames: u32) Made {
    return make(Small, a, out, of, at, step, step, loop, frames);
}

fn stepOf(x: f64) Step {
    return @intFromFloat(@round(x * @as(f64, @floatFromInt(unit))));
}

test "a block says when it read the track on both sides of its loop's seam: round it, at its own speed or another; not before the loop, nor with no loop" {
    var a: Small = undefined;
    a.init(&memory);
    var out: [block_frames][2]f32 = undefined;
    const loop: Loop = .{ .in = 1000, .out = 1100 };
    // from 1050 at its own speed: 50 frames to the end, then on from the start
    try testing.expect(steady(&a, &out, null, .{ .frame = 1050 }, unit, loop, track_frames).seam);
    // and between frames at another speed
    try testing.expect(steady(&a, &out, null, .{ .frame = 1050, .part = 1 << 31 }, unit + 1, loop, track_frames).seam);
    // well before the loop, and with no loop
    try testing.expect(!steady(&a, &out, null, .{ .frame = 100 }, unit, loop, track_frames).seam);
    try testing.expect(!steady(&a, &out, null, .{ .frame = 1050 }, unit, null, track_frames).seam);
}

test "a block's working memory is two spans; a deck is still below a thousandth of its speed" {
    try testing.expectEqual(128, block_frames);
    try testing.expectEqual(1144, span_frames);
    try testing.expectEqual(18_304, 2 * span_frames * @sizeOf([2]f32));
    try testing.expectEqual(@as(u64, 1 << 22), still);
}

test "one stem at a level of 1 is the sinc engine's block of the track: any step, either way, round a loop" {
    var a: Small = undefined;
    a.init(&memory);
    const file = noise(1);
    place(&a, 0, &file, 0, 16);
    const track = floats(&file);
    const of = a.loaded(0);
    const loop: Loop = .{ .in = 1500, .out = 1900 };
    for ([_]f64{ 1, -1, 0.37, 1.5, -2.5, 8, -8 }) |speed| {
        for ([_]?Loop{ null, loop, .{ .in = 1700, .out = 1730 } }) |l| {
            for ([_]Position{ .{ .frame = 1800 }, .{ .frame = 1650, .part = 0x8000_0001 }, .{ .frame = 3 }, .{ .frame = 4090 } }) |at| {
                var out: [block_frames][2]f32 = undefined;
                var want: [block_frames][2]f32 = undefined;
                const made = steady(&a, &out, of, at, stepOf(speed), l, track_frames);
                // at its own speed forwards the deck begins on the nearest whole frame
                const result = straight(&want, &track, begins(at, stepOf(speed), stepOf(speed)), stepOf(speed), l);
                try testing.expectEqualSlices([2]f32, &want, &out);
                const moved = !std.meta.eql(begins(at, stepOf(speed), stepOf(speed)), at);
                try testing.expectEqual(Made{ .at = result.at, .made = result.made, .ended = result.ended, .held = false, .still = false, .moved = moved, .seam = made.seam, .missing = 0 }, made);
            }
        }
    }
}

test "at a speed of 1 from a whole frame the block is the track's frames, and reads none beside them" {
    var a: Small = undefined;
    a.init(&memory);
    const file = noise(2);
    // only the second page of the track is resident: frames 256 to 511
    place(&a, 0, &file, 1, 2);
    const track = floats(&file);
    const of = a.loaded(0);
    var out: [block_frames][2]f32 = undefined;
    // from that page's first frame, a block of its own frames: nothing is asked of the page before
    var made = steady(&a, &out, of, .{ .frame = 256 }, unit, null, track_frames);
    try testing.expectEqualSlices([2]f32, track[256..][0..block_frames], &out);
    try testing.expectEqual(Made{ .at = .{ .frame = 256 + block_frames }, .made = block_frames, .ended = false, .held = false, .still = false, .missing = 0 }, made);
    // in reverse from its last frame, the same
    made = steady(&a, &out, of, .{ .frame = 511 }, -unit, null, track_frames);
    for (out, 0..) |frame, i| try testing.expectEqual(track[511 - i], frame);
    try testing.expectEqual(@as(u32, 0), made.missing);
    // between two frames, at any other step, the kernel reaches sixteen frames back, fifteen of them in the page that is not there
    made = steady(&a, &out, of, .{ .frame = 256, .part = 1 }, unit - 1, null, track_frames);
    try testing.expectEqual(@as(u32, 15), made.missing);
}

test "audio that is not resident is silence and counted; the position moves all the same" {
    var a: Small = undefined;
    a.init(&memory);
    const file = noise(5);
    // everything of the track but its page of frames 2048 to 2303
    place(&a, 0, &file, 0, 8);
    place(&a, 0, &file, 9, 16);
    var track = floats(&file);
    for (track[2048..2304]) |*f| f.* = .{ 0, 0 };
    const of = a.loaded(0);
    var out: [block_frames][2]f32 = undefined;
    var want: [block_frames][2]f32 = undefined;
    // a block wholly over the missing page: 128 places at a speed of 1.5 and the reach of 24 either side
    const at: Position = .{ .frame = 2080, .part = 9 };
    const made = steady(&a, &out, of, at, stepOf(1.5), null, track_frames);
    const result = straight(&want, &track, at, stepOf(1.5), null);
    try testing.expectEqualSlices([2]f32, &want, &out);
    try testing.expectEqual(result.at, made.at);
    var places: [block_frames]u64 = undefined;
    const asked = resample.walk(&places, at, stepOf(1.5), stepOf(1.5), null, track_frames).spans.before;
    // every frame asked lies in the missing page
    try testing.expect(asked.first >= 2048 and asked.first + asked.count <= 2304);
    try testing.expectEqual(asked.count, made.missing);
    // nothing of the track resident at all: silence, every frame asked counted
    a.release(0);
    const none = steady(&a, &out, of, at, stepOf(1.5), null, track_frames);
    for (out) |frame| try testing.expectEqual([2]f32{ 0, 0 }, frame);
    try testing.expectEqual(asked.count, none.missing);
    try testing.expectEqual(result.at, none.at);
    // the lane loaded with another track: the deck's load is over, and nothing of the new track is heard
    place(&a, 0, &file, 0, 16);
    const over = steady(&a, &out, of, at, stepOf(1.5), null, track_frames);
    for (out) |frame| try testing.expectEqual([2]f32{ 0, 0 }, frame);
    try testing.expectEqual(asked.count, over.missing);
}

test "back at exactly its own speed forwards between two frames, a deck begins on the nearest whole frame and plays the track's frames" {
    var a: Small = undefined;
    a.init(&memory);
    const file = noise(9);
    // only the second page of the track is resident: frames 256 to 511
    place(&a, 0, &file, 1, 2);
    const track = floats(&file);
    const of = a.loaded(0);
    var out: [block_frames][2]f32 = undefined;
    // under half a frame past frame 300: frame 300, and the block is the frames themselves, nothing else read
    var made = steady(&a, &out, of, .{ .frame = 300, .part = 0x7fff_ffff }, unit, null, track_frames);
    try testing.expectEqualSlices([2]f32, track[300..][0..block_frames], &out);
    try testing.expectEqual(Made{ .at = .{ .frame = 300 + block_frames }, .made = block_frames, .ended = false, .held = false, .still = false, .moved = true, .missing = 0 }, made);
    // half a frame or more: the frame above
    made = steady(&a, &out, of, .{ .frame = 300, .part = 0x8000_0000 }, unit, null, track_frames);
    try testing.expectEqualSlices([2]f32, track[301..][0..block_frames], &out);
    try testing.expectEqual(Position{ .frame = 301 + block_frames }, made.at);
    // in reverse, and at any other step, the position is left as it is
    try testing.expectEqual(Position{ .frame = 400, .part = 5 }, begins(.{ .frame = 400, .part = 5 }, -unit, -unit));
    try testing.expectEqual(Position{ .frame = 400, .part = 5 }, begins(.{ .frame = 400, .part = 5 }, unit + 1, unit + 1));
    made = steady(&a, &out, of, .{ .frame = 450, .part = 5 }, -unit, null, track_frames);
    try testing.expectEqual(Position{ .frame = 450 - block_frames, .part = 5 }, made.at);
    // a deck at rest before the track's first frame is not between two frames: it begins on the first
    try testing.expectEqual(Position.before_start, begins(Position.before_start, unit, unit));
    // with nothing to play, the position is moved the same: it is the deck's, not the sound's
    made = steady(&a, &out, null, .{ .frame = 300, .part = 9 }, unit, null, track_frames);
    try testing.expectEqual(Position{ .frame = 300 + block_frames }, made.at);
}

test "a deck slower than the still step makes silence and its position still moves; at a step of 0 it stays" {
    var a: Small = undefined;
    a.init(&memory);
    const file = noise(7);
    place(&a, 0, &file, 0, 16);
    const of = a.loaded(0);
    var out: [block_frames][2]f32 = undefined;
    const at: Position = .{ .frame = 1000 };
    // just under the step: silence, by rule, and the block's travel taken
    const slow: Step = @as(Step, @intCast(still)) - 1;
    var made = steady(&a, &out, of, at, slow, null, track_frames);
    for (out) |frame| try testing.expectEqual([2]f32{ 0, 0 }, frame);
    try testing.expectEqual(Made{ .at = Position.of(at.fixed() + block_frames * @as(u64, @intCast(slow))), .made = block_frames, .ended = false, .held = false, .still = true, .missing = 0 }, made);
    made = steady(&a, &out, of, at, -slow, null, track_frames);
    try testing.expectEqual(Position.of(at.fixed() - block_frames * @as(u64, @intCast(slow))), made.at);
    try testing.expect(made.still);
    // at the step itself the deck sounds: slow speeds are wanted
    made = steady(&a, &out, of, at, @intCast(still), null, track_frames);
    try testing.expect(!made.still);
    var heard = false;
    for (out) |frame| heard = heard or frame[0] != 0;
    try testing.expect(heard);
    // a step of 0: silence, and where it was
    made = steady(&a, &out, of, at, 0, null, track_frames);
    for (out) |frame| try testing.expectEqual([2]f32{ 0, 0 }, frame);
    try testing.expectEqual(Made{ .at = at, .made = block_frames, .ended = false, .held = false, .still = true, .missing = 0 }, made);
}

test "a step past the greatest is held and said; an end of the track ends the block; a set longer than the arena's longest track is cut to it" {
    var a: Small = undefined;
    a.init(&memory);
    const file = noise(8);
    place(&a, 0, &file, 0, 16);
    const track = floats(&file);
    const of = a.loaded(0);
    var out: [block_frames][2]f32 = undefined;
    var want: [block_frames][2]f32 = undefined;
    // held
    const made = steady(&a, &out, of, .{ .frame = 500 }, 20 * unit, null, track_frames);
    _ = straight(&want, &track, .{ .frame = 500 }, 8 * unit, null);
    try testing.expectEqualSlices([2]f32, &want, &out);
    try testing.expect(made.held);
    // the end of the track: 26 frames, then silence, and it is said
    const end = steady(&a, &out, of, .{ .frame = track_frames - 26 }, unit, null, track_frames);
    try testing.expectEqual(Made{ .at = .{ .frame = track_frames }, .made = 26, .ended = true, .held = false, .still = false, .missing = 0 }, end);
    for (out[26..]) |frame| try testing.expectEqual([2]f32{ 0, 0 }, frame);
    // a length past what the arena holds (64 pages of 256 frames): the walk ends at the arena's, and nothing is asked past it
    const longest = 64 * page_frames;
    const long = steady(&a, &out, of, .{ .frame = longest - 4 }, unit, null, std.math.maxInt(u32));
    try testing.expectEqual(@as(u32, 4), long.made);
    try testing.expect(long.ended);
    try testing.expectEqual(Position{ .frame = longest }, long.at);
}

test "a step that moves inside the block: the sinc engine's block at the same two steps, a spin down to rest and up from it, a turn of the hand" {
    var a: Small = undefined;
    a.init(&memory);
    const file = noise(10);
    place(&a, 0, &file, 0, 16);
    const track = floats(&file);
    const of = a.loaded(0);
    const moves = [_][2]f64{ .{ 1, 0 }, .{ 0, 1 }, .{ 1, 1.06 }, .{ 0.5, -0.5 }, .{ -1, 1 }, .{ 8, 2 }, .{ 1, 20 } };
    for (moves) |move| {
        for ([_]?Loop{ null, .{ .in = 1990, .out = 2010 }, .{ .in = 1000, .out = 2040 } }) |loop| {
            const at: Position = .{ .frame = 2000, .part = 0x9000_0000 };
            var out: [block_frames][2]f32 = undefined;
            var want: [block_frames][2]f32 = undefined;
            const made = make(Small, &a, &out, of, at, stepOf(move[0]), stepOf(move[1]), loop, track_frames);
            const result = moving(&want, &track, at, stepOf(move[0]), stepOf(move[1]), loop);
            try testing.expectEqualSlices([2]f32, &want, &out);
            try testing.expectEqual(Made{ .at = result.at, .made = result.made, .ended = result.ended, .held = move[1] > 8, .still = false, .seam = made.seam, .missing = 0 }, made);
        }
    }
    // a deck coming to rest is heard to the end of its line: only a block whose two steps are both below the still step is silent
    var out: [block_frames][2]f32 = undefined;
    const slowing = make(Small, &a, &out, of, .{ .frame = 2000 }, stepOf(0.5), 0, null, track_frames);
    try testing.expect(!slowing.still);
    const rested = make(Small, &a, &out, of, slowing.at, 0, 0, null, track_frames);
    try testing.expect(rested.still);
    try testing.expectEqual(slowing.at, rested.at);
    for (out) |frame| try testing.expectEqual([2]f32{ 0, 0 }, frame);
    // a step that is moving is not moved onto a whole frame, though it begins at exactly 1
    const leaving = make(Small, &a, &out, of, .{ .frame = 2000, .part = 7 }, unit, unit + 1000, null, track_frames);
    try testing.expect(!leaving.moved);
}
