//! A place in a track and a speed through it, as whole numbers, and the walk a block makes:
//! from its position, a step an output frame, round a held loop, to either end of the
//! track. Pure. Whole numbers, so a position is exact, a loop wraps exactly, and the same
//! block is the same places on the host and on the deck.
const std = @import("std");

/// A place in a track: a whole frame, and a part of the way to the next in 2^-32 of a
/// frame. 32 bits of frames (zlktr-core's open.md, O33: a deck's hot state holds a track's
/// frames so, and a longer track is refused at the load).
pub const Position = struct {
    frame: u32,
    part: u32 = 0,

    /// Where a walk in reverse rests when it has run off a track's first frame: just
    /// before frame 0. It is a place of no track: a track's frames are counted in 32 bits,
    /// so its last frame is below this one's.
    pub const before_start: Position = .{ .frame = std.math.maxInt(u32), .part = std.math.maxInt(u32) };

    /// As one number: the frame above the part.
    pub fn fixed(self: Position) u64 {
        return @as(u64, self.frame) << 32 | self.part;
    }

    pub fn of(at: u64) Position {
        return .{ .frame = @intCast(at >> 32), .part = @truncate(at) };
    }
};

const before_start = Position.before_start.fixed();

/// Source frames an output frame, in 2^-32 of a frame; its sign is the direction. For a
/// deck it is its speed; for the loader converting a file as it is loaded, the file's rate
/// over the output's.
pub const Step = i64;

/// The step that plays a source as it was recorded: one frame for one.
pub const unit: Step = 1 << 32;

/// A held loop: the frames from `in` up to, not including, `out`. A loop is of its track:
/// it has a frame, and it ends no later than the track does. What is handed as a loop and
/// is not one (`of`) is no loop: a walk is made as with none held.
pub const Loop = struct {
    in: u32,
    out: u32,

    /// The loop a walk through a track of `frames` goes round: `loop`, when it is one of
    /// that track's; none otherwise.
    pub fn of(loop: ?Loop, frames: u32) ?Loop {
        const l = loop orelse return null;
        return if (l.out > l.in and l.out <= frames) l else null;
    }

    fn low(self: Loop) u64 {
        return @as(u64, self.in) << 32;
    }

    fn high(self: Loop) u64 {
        return @as(u64, self.out) << 32;
    }

    /// The place `over` past the loop's end, wrapped into the loop: as far past its start.
    fn past(self: Loop, over: u64) u64 {
        const length = self.high() - self.low();
        return self.low() + (if (over < length) over else over % length);
    }

    /// The place `under` (more than nothing) before the loop's start, wrapped into the
    /// loop: as far before its end.
    fn below(self: Loop, under: u64) u64 {
        const length = self.high() - self.low();
        if (under <= length) return self.high() - under;
        const rest = under % length;
        return if (rest == 0) self.low() else self.high() - rest;
    }
};

/// Where a position that has reached a held loop's far end, the way it is moving, is
/// played from: forwards, one at or past the loop's end is as far past its start; in
/// reverse, one before its start is as far before its end, the place a walk rests at
/// before its track's first frame among them. Any other position is itself.
fn wrapped(at: u64, step: Step, loop: Loop) u64 {
    if (step > 0 and at != before_start and at >= loop.high()) return loop.past(at - loop.high());
    if (step < 0 and at == before_start) return loop.below(loop.low() + 1);
    if (step < 0 and at < loop.low()) return loop.below(loop.low() - at);
    return at;
}

/// The first place a walk reads, or null when there is nothing to read the way it goes.
///
/// A track has two ends and a walk can rest past either: just past its last frame
/// (`frames`, no part), where a walk forwards ends; just before its first
/// (`Position.before_start`), where one in reverse ends. A walk that begins at rest and
/// moves further off makes nothing. One that begins past an end and moves back begins on
/// the track's nearest frame: its first going forwards, its last in reverse. Then a held
/// loop's wrap; and a place that is still outside the track has nothing to read.
pub fn entered(at: Position, step: Step, loop: ?Loop, frames: u32) ?u64 {
    var from = at.fixed();
    if (step > 0 and from == before_start) from = 0;
    if (step < 0 and from != before_start and from >> 32 >= frames) {
        if (frames == 0) return null;
        from = @as(u64, frames - 1) << 32;
    }
    if (Loop.of(loop, frames)) |l| from = wrapped(from, step, l);
    return if (from == before_start or from >> 32 >= frames) null else from;
}

/// The step of each output frame of a block whose step moves in a straight line from the
/// step the block before ended at to the step this one ends at: frame k of `frames` is made
/// at `from + (to - from) * k / frames`, in whole numbers, the division rounded towards
/// `from`. So frame 0 is made at `from`, and the frame after the block's last would be made
/// at `to` exactly: the next block, handed `to`, takes the line up where this one left it.
/// A block whose two steps are the same is made at that step throughout.
pub const Ramp = struct {
    step: Step,
    /// The whole part of the line's rise a frame, and what the division left of it, which
    /// is added up frame by frame and carried into the step when it comes to a whole one.
    by: Step,
    rest: Step,
    carried: Step = 0,
    frames: Step,

    /// The greatest step a line is made between, either way: 2^29 frames a frame, far past
    /// any step a block is made at. A step beyond it is held to it, so that the line's
    /// rise, at most twice it, is a number a step holds and every frame's step is the
    /// formula's.
    pub const greatest: Step = 1 << 61;

    pub fn of(from: Step, to: Step, frames: usize) Ramp {
        const n: Step = @intCast(@max(frames, 1));
        const first = std.math.clamp(from, -greatest, greatest);
        const rise = std.math.clamp(to, -greatest, greatest) - first;
        return .{ .step = first, .by = @divTrunc(rise, n), .rest = @rem(rise, n), .frames = n };
    }

    /// The step of the next output frame. Past the block's own frames the line goes on as
    /// it was going, held to what a step holds.
    pub fn next(self: *Ramp) Step {
        const step = self.step;
        self.step +|= self.by;
        self.carried += self.rest;
        if (self.carried >= self.frames) {
            self.carried -= self.frames;
            self.step +|= 1;
        } else if (self.carried <= -self.frames) {
            self.carried += self.frames;
            self.step -|= 1;
        }
        return step;
    }
};

/// The way a block is going when it begins: its first step's, or its last's when it
/// begins standing still.
pub fn heading(from: Step, to: Step) Step {
    return if (from != 0) from else to;
}

/// A block's walk through its track: the place each output frame is read at.
pub const Walk = struct {
    /// Where the next output frame is read, when `ended` is false; where the walk rests,
    /// when it is true.
    at: u64,
    loop: ?Loop,
    /// The track's length.
    frames: u32,
    /// The last step went round a held loop's seam: the place is not beside the one before.
    wrapped: bool = false,
    /// The walk has run off an end of the track: nothing more is read.
    ended: bool,

    /// A walk from `at`, heading the way `step` goes (`entered`). A position already past
    /// a held loop's far end is played from inside it.
    pub fn begin(at: Position, step: Step, loop: ?Loop, frames: u32) Walk {
        const from = entered(at, step, loop, frames);
        return .{ .at = from orelse at.fixed(), .loop = Loop.of(loop, frames), .frames = frames, .ended = from == null };
    }

    /// On by one output frame, of `step`.
    ///
    /// A held loop's seam is gone round by a step that reaches it from the loop's side: a
    /// step forwards from before the loop's end to or past it, a step back from at or
    /// after its start to before it. A walk that is already past the end going forwards,
    /// or before the start going back (a hand that turned round out there), goes on where
    /// it is: it is the next block that begins inside the loop (`entered`). So a block's
    /// places lie in two stretches of the track at most.
    pub fn advance(self: *Walk, step: Step) void {
        self.wrapped = false;
        if (self.ended or step == 0) return;
        const size = @abs(step);
        const loop = self.loop;
        if (step > 0) {
            // how far ahead the loop's end is, when it is ahead
            const ahead: ?u64 = if (loop) |l| (if (self.at < l.high()) l.high() - self.at else null) else null;
            if (ahead != null and size >= ahead.?) {
                self.at = loop.?.past(size - ahead.?);
                self.wrapped = true;
            } else {
                const sum, const over = @addWithOverflow(self.at, size);
                if (over != 0) return self.end(step);
                self.at = sum;
            }
        } else {
            // how far behind the loop's start is, when the walk is at or after it
            const behind: ?u64 = if (loop) |l| (if (self.at >= l.low()) self.at - l.low() else null) else null;
            if (behind != null and size > behind.?) {
                self.at = loop.?.below(size - behind.?);
                self.wrapped = true;
            } else if (self.at >= size) {
                self.at -= size;
            } else return self.end(step);
        }
        if (self.at >> 32 >= self.frames) self.end(step);
    }

    /// The walk rests past the end it ran off: past the last frame going forwards, before
    /// the first in reverse.
    fn end(self: *Walk, step: Step) void {
        self.at = if (step < 0) before_start else @as(u64, self.frames) << 32;
        self.ended = true;
    }
};

const testing = std.testing;

fn place(frame: u32, part: u32) u64 {
    return (Position{ .frame = frame, .part = part }).fixed();
}

test "a position is a frame and a part, and one number" {
    const p: Position = .{ .frame = 7, .part = 1 << 31 };
    try testing.expectEqual(@as(u64, 7 << 32 | 1 << 31), p.fixed());
    try testing.expectEqual(p, Position.of(p.fixed()));
    const top: Position = .{ .frame = std.math.maxInt(u32), .part = std.math.maxInt(u32) };
    try testing.expectEqual(top, Position.of(top.fixed()));
    try testing.expectEqual(@sizeOf(u64), @sizeOf(Position));
}

test "a position past a held loop's far end is played from inside it" {
    const loop: Loop = .{ .in = 100, .out = 104 };
    // forwards: the loop's end is its start, and what is past it is as far past the start
    try testing.expectEqual(place(100, 0), wrapped(place(104, 0), unit, loop));
    try testing.expectEqual(place(101, 5), wrapped(place(105, 5), unit, loop));
    try testing.expectEqual(place(103, 9), wrapped(place(103, 9), unit, loop));
    // further past than the loop is long
    try testing.expectEqual(place(102, 0), wrapped(place(114, 0), unit, loop));
    // in reverse: before the start is as far before the end
    try testing.expectEqual(place(103, 0), wrapped(place(99, 0), -unit, loop));
    try testing.expectEqual(place(103, 1 << 31), wrapped(place(99, 1 << 31), -unit, loop));
    try testing.expectEqual(place(100, 0), wrapped(place(96, 0), -unit, loop));
    try testing.expectEqual(place(101, 0), wrapped(place(93, 0), -unit, loop));
    // a position the loop's far end is still ahead of is itself, whichever side of the loop it is
    try testing.expectEqual(place(50, 0), wrapped(place(50, 0), unit, loop));
    try testing.expectEqual(place(200, 0), wrapped(place(200, 0), -unit, loop));
    // standing still wraps nothing
    try testing.expectEqual(place(200, 0), wrapped(place(200, 0), 0, loop));
}

test "a walk goes a step a frame, round a held loop, and ends at either end of the track" {
    // forwards, between frames
    var w = Walk.begin(.{ .frame = 10 }, unit + unit / 2, null, 14);
    try testing.expect(!w.ended);
    w.advance(unit + unit / 2);
    try testing.expectEqual(place(11, 1 << 31), w.at);
    w.advance(unit + unit / 2);
    try testing.expectEqual(place(13, 0), w.at);
    w.advance(unit + unit / 2);
    try testing.expect(w.ended);
    try testing.expectEqual(place(14, 0), w.at);
    // in reverse, off the track's first frame
    w = Walk.begin(.{ .frame = 1 }, -unit, null, 14);
    w.advance(-unit);
    try testing.expectEqual(place(0, 0), w.at);
    try testing.expect(!w.ended);
    w.advance(-unit);
    try testing.expect(w.ended);
    try testing.expectEqual(Position.before_start.fixed(), w.at);
    // round a loop, both ways: the frame after its last is its first
    w = Walk.begin(.{ .frame = 102 }, unit, .{ .in = 100, .out = 104 }, 1000);
    w.advance(unit);
    try testing.expect(!w.wrapped);
    w.advance(unit);
    try testing.expectEqual(place(100, 0), w.at);
    try testing.expect(w.wrapped);
    w = Walk.begin(.{ .frame = 1 }, -unit, .{ .in = 0, .out = 4 }, 1000);
    w.advance(-unit);
    w.advance(-unit);
    try testing.expectEqual(place(3, 0), w.at);
    try testing.expect(w.wrapped and !w.ended);
    // a step longer than the track's start is from the loop's: still inside the loop
    w = Walk.begin(.{ .frame = 1 }, -8 * unit, .{ .in = 0, .out = 3 }, 1000);
    w.advance(-8 * unit);
    try testing.expectEqual(place(2, 0), w.at);
    // a position past the loop's end when the walk begins is inside it at once, and that is no crossing
    w = Walk.begin(.{ .frame = 105 }, unit, .{ .in = 100, .out = 104 }, 1000);
    try testing.expectEqual(place(101, 0), w.at);
    try testing.expect(!w.wrapped);
    // one standing still stays
    w = Walk.begin(.{ .frame = 5, .part = 9 }, 0, null, 14);
    w.advance(0);
    try testing.expectEqual(place(5, 9), w.at);
}

test "a walk at the top of what 32 bits of frames hold ends, and does not wrap round" {
    const frames = std.math.maxInt(u32);
    var w = Walk.begin(.{ .frame = frames - 3 }, 8 * unit - 1, null, frames);
    try testing.expect(!w.ended);
    w.advance(8 * unit - 1);
    try testing.expect(w.ended);
    try testing.expectEqual(place(frames, 0), w.at);
}

test "a walk at rest past an end makes nothing further off, and begins on the nearest frame the other way" {
    const end: Position = .{ .frame = 14 };
    // past the last frame: forwards there is nothing, and the position stays; in reverse the last frame is first
    try testing.expectEqual(@as(?u64, null), entered(end, unit, null, 14));
    var w = Walk.begin(end, unit, null, 14);
    try testing.expect(w.ended);
    try testing.expectEqual(end.fixed(), w.at);
    try testing.expectEqual(@as(?u64, place(13, 0)), entered(end, -unit, null, 14));
    try testing.expectEqual(@as(?u64, place(13, 0)), entered(.{ .frame = 900, .part = 5 }, -unit, null, 14));
    // before the first frame: in reverse there is nothing; forwards the first frame is first
    try testing.expectEqual(@as(?u64, null), entered(Position.before_start, -unit, null, 14));
    w = Walk.begin(Position.before_start, -unit, null, 14);
    try testing.expect(w.ended);
    try testing.expectEqual(Position.before_start.fixed(), w.at);
    try testing.expectEqual(@as(?u64, place(0, 0)), entered(Position.before_start, unit, null, 14));
    // the first frame itself is a place like any other: in reverse it is read, and then the walk rests before it
    w = Walk.begin(.{ .frame = 0 }, -unit, null, 14);
    try testing.expect(!w.ended);
    w.advance(-unit);
    try testing.expect(w.ended);
    try testing.expectEqual(Position.before_start.fixed(), w.at);
    // standing still past an end reads nothing; an empty track has nothing either way
    try testing.expectEqual(@as(?u64, null), entered(end, 0, null, 14));
    try testing.expectEqual(@as(?u64, null), entered(Position.before_start, 0, null, 14));
    try testing.expectEqual(@as(?u64, null), entered(.{ .frame = 0 }, -unit, null, 0));
    try testing.expectEqual(@as(?u64, null), entered(.{ .frame = 0 }, unit, null, 0));
    // with a loop held, a place before its start is as far before its end, the rest before the track's start too
    const loop: Loop = .{ .in = 4, .out = 8 };
    try testing.expectEqual(@as(?u64, place(7, std.math.maxInt(u32))), entered(Position.before_start, -unit, loop, 14));
    try testing.expectEqual(@as(?u64, place(6, 0)), entered(end, unit, loop, 14));
}

test "a loop is of its track: one with no frame, or that ends past the track's end, is no loop, and the walk is made as with none" {
    try testing.expectEqual(@as(?Loop, .{ .in = 4, .out = 14 }), Loop.of(.{ .in = 4, .out = 14 }, 14));
    try testing.expectEqual(@as(?Loop, null), Loop.of(.{ .in = 4, .out = 15 }, 14));
    try testing.expectEqual(@as(?Loop, null), Loop.of(.{ .in = 5, .out = 5 }, 14));
    try testing.expectEqual(@as(?Loop, null), Loop.of(.{ .in = 9, .out = 3 }, 14));
    try testing.expectEqual(@as(?Loop, null), Loop.of(null, 14));
    // a walk back from the start of what would be a loop past the track's end goes on back: nothing is gone round
    var w = Walk.begin(.{ .frame = 10 }, -unit, .{ .in = 10, .out = 20 }, 14);
    w.advance(-unit);
    try testing.expect(!w.ended and !w.wrapped);
    try testing.expectEqual(place(9, 0), w.at);
    // found in review: a walk begun before such a loop heading back ended with its position left inside the track.
    // With no loop there, it walks back and rests before the first frame, as any walk does
    try testing.expectEqual(@as(?u64, place(0, 0)), entered(.{ .frame = 0 }, -unit, .{ .in = 1, .out = 2 }, 1));
    w = Walk.begin(.{ .frame = 0 }, -unit, .{ .in = 1, .out = 2 }, 1);
    w.advance(-unit);
    try testing.expect(w.ended);
    try testing.expectEqual(Position.before_start.fixed(), w.at);
    // an empty loop wraps nothing
    try testing.expectEqual(@as(?u64, place(200, 0)), entered(.{ .frame = 200 }, unit, .{ .in = 5, .out = 5 }, 1000));
}

test "a step past what a line is made between is held there, and the line is the formula of what it was held to" {
    // found in review: a rise too great for a step was cut short and the line was then not the formula
    var line = Ramp.of(std.math.minInt(Step), 0, 1);
    try testing.expectEqual(-Ramp.greatest, line.next());
    try testing.expectEqual(@as(Step, 0), line.next());
    line = Ramp.of(std.math.minInt(Step), std.math.maxInt(Step), 4);
    try testing.expectEqual([5]Step{ -Ramp.greatest, -Ramp.greatest / 2, 0, Ramp.greatest / 2, Ramp.greatest }, .{ line.next(), line.next(), line.next(), line.next(), line.next() });
}

test "a loop that ends at the top of 32 bits of frames wraps there, and the track does not end" {
    // found in review: a step that carries the place past what the number holds is past the loop's end, not the track's
    const frames = std.math.maxInt(u32);
    const loop: Loop = .{ .in = frames - 2000, .out = frames };
    var w = Walk.begin(.{ .frame = frames - 1 }, 2 * unit, loop, frames);
    w.advance(2 * unit);
    try testing.expect(!w.ended and w.wrapped);
    try testing.expectEqual(place(frames - 2000 + 1, 0), w.at);
    // and the greatest step from the last place before the top
    w = Walk.begin(.{ .frame = frames - 1, .part = std.math.maxInt(u32) }, 8 * unit, loop, frames);
    w.advance(8 * unit);
    try testing.expect(!w.ended and w.wrapped);
    try testing.expectEqual(place(frames - 2000 + 7, std.math.maxInt(u32)), w.at);
}

test "a step's line: frame 0 at the step the block before ended at, the frame after the last at this block's, each between rounded towards the first" {
    // from 0 to 10 over four frames: 0, 2.5, 5, 7.5, kept as whole numbers towards the start
    var up = Ramp.of(0, 10, 4);
    try testing.expectEqual([5]Step{ 0, 2, 5, 7, 10 }, .{ up.next(), up.next(), up.next(), up.next(), up.next() });
    var down = Ramp.of(0, -10, 4);
    try testing.expectEqual([5]Step{ 0, -2, -5, -7, -10 }, .{ down.next(), down.next(), down.next(), down.next(), down.next() });
    // a block's line ends where the next block's begins, whatever the division leaves: a spin down from 1 to rest over 128
    var line = Ramp.of(unit, 0, 128);
    var last: Step = unit;
    for (0..128) |k| {
        const step = line.next();
        try testing.expectEqual(unit - @divTrunc(unit * @as(Step, @intCast(k)), 128), step);
        try testing.expect(step <= last);
        last = step;
    }
    try testing.expectEqual(@as(Step, 0), line.next());
    // a step that does not move
    var steady = Ramp.of(-3 * unit, -3 * unit, 128);
    for (0..130) |_| try testing.expectEqual(-3 * unit, steady.next());
}

test "a walk outside a held loop that turns round stays outside for the block: only a step from the loop's side goes round its seam" {
    const loop: Loop = .{ .in = 1000, .out = 3000 };
    // past the loop's end, heading back towards it, the hand turns forwards: it goes on forwards out there
    var w = Walk.begin(.{ .frame = 4990 }, -unit, loop, 30_000);
    w.advance(-unit);
    w.advance(8 * unit);
    try testing.expectEqual(place(4997, 0), w.at);
    try testing.expect(!w.wrapped);
    // and the next block, which begins there going forwards, begins inside the loop
    try testing.expectEqual(@as(?u64, place(1000 + 1997, 0)), entered(Position.of(w.at), 8 * unit, loop, 30_000));
    // before the loop's start, heading towards it, the hand turns back: the same
    w = Walk.begin(.{ .frame = 990 }, unit, loop, 30_000);
    w.advance(unit);
    w.advance(-8 * unit);
    try testing.expectEqual(place(983, 0), w.at);
    try testing.expect(!w.wrapped);
    // from the loop's side a step past its end goes round, as it did; and one back before its start
    w = Walk.begin(.{ .frame = 2999 }, unit, loop, 30_000);
    w.advance(unit);
    try testing.expectEqual(place(1000, 0), w.at);
    try testing.expect(w.wrapped);
    w = Walk.begin(.{ .frame = 1000 }, -unit, loop, 30_000);
    w.advance(-unit);
    try testing.expectEqual(place(2999, 0), w.at);
    try testing.expect(w.wrapped);
    // a walk that comes into the loop from past its end by going back is inside it from then on
    w = Walk.begin(.{ .frame = 3001 }, -unit, loop, 30_000);
    w.advance(-unit);
    w.advance(-unit);
    try testing.expectEqual(place(2999, 0), w.at);
    w.advance(2 * unit);
    try testing.expectEqual(place(1001, 0), w.at);
    try testing.expect(w.wrapped);
}

test "at the top of 32 bits of frames a walk outside a loop ends at the track's end and no sum goes past what a number holds" {
    // found in review: the wrap of a walk outside its loop added past 64 bits. Such a walk no longer wraps
    const top = std.math.maxInt(u32);
    var w = Walk.begin(.{ .frame = 0 }, unit, .{ .in = top - 1, .out = top }, top);
    w.advance(-2 * unit);
    try testing.expect(w.ended);
    try testing.expectEqual(Position.before_start.fixed(), w.at);
    w = Walk.begin(.{ .frame = top - 1 }, -unit, .{ .in = 0, .out = 1 }, top);
    w.advance(3 * unit + 5);
    try testing.expect(w.ended);
    try testing.expectEqual(place(top, 0), w.at);
}
