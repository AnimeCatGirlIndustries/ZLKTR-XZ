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

    /// As one number: the frame above the part.
    pub fn fixed(self: Position) u64 {
        return @as(u64, self.frame) << 32 | self.part;
    }

    pub fn of(at: u64) Position {
        return .{ .frame = @intCast(at >> 32), .part = @truncate(at) };
    }
};

/// Source frames an output frame, in 2^-32 of a frame; its sign is the direction. It is
/// the deck's speed times the file's rate over the output's.
pub const Step = i64;

/// The step that plays a source as it was recorded: one frame for one.
pub const unit: Step = 1 << 32;

/// A held loop: the frames from `in` up to, not including, `out`.
pub const Loop = struct {
    in: u32,
    out: u32,

    fn low(self: Loop) u64 {
        return @as(u64, self.in) << 32;
    }

    fn high(self: Loop) u64 {
        return @as(u64, self.out) << 32;
    }
};

/// Where a position that has reached a held loop's far end, the way it is moving, is
/// played from: forwards, one at or past the loop's end is as far past its start; in
/// reverse, one before its start is as far before its end. Any other position is itself.
/// An empty loop wraps nothing.
pub fn wrapped(at: u64, step: Step, loop: Loop) u64 {
    if (loop.out <= loop.in) return at;
    const length = loop.high() - loop.low();
    if (step > 0 and at >= loop.high()) {
        const over = at - loop.high();
        return loop.low() + (if (over < length) over else over % length);
    }
    if (step < 0 and at < loop.low()) return below(loop.low() - at, loop);
    return at;
}

/// The position `under` (more than nothing) before a loop's start, wrapped into the loop.
fn below(under: u64, loop: Loop) u64 {
    const length = loop.high() - loop.low();
    if (under <= length) return loop.high() - under;
    const rest = under % length;
    return if (rest == 0) loop.low() else loop.high() - rest;
}

/// A block's walk through its track: the place each output frame is read at.
pub const Walk = struct {
    /// Where the next output frame is read, when `ended` is false.
    at: u64,
    step: Step,
    loop: ?Loop,
    /// The track's length.
    frames: u32,
    /// The held loop's seam has been crossed in this walk.
    crossed: bool = false,
    /// The walk has run off an end of the track: nothing more is read.
    ended: bool,

    /// A walk from `at`. A position already past a held loop's far end is played from
    /// inside it, which is not a crossing of this walk's.
    pub fn begin(at: Position, step: Step, loop: ?Loop, frames: u32) Walk {
        const from = if (loop) |l| wrapped(at.fixed(), step, l) else at.fixed();
        return .{ .at = from, .step = step, .loop = loop, .frames = frames, .ended = from >> 32 >= frames };
    }

    /// On by one output frame.
    pub fn advance(self: *Walk) void {
        if (self.ended or self.step == 0) return;
        const size = @abs(self.step);
        const loop: ?Loop = if (self.loop) |l| (if (l.out > l.in) l else null) else null;
        if (self.step > 0) {
            const sum, const over = @addWithOverflow(self.at, size);
            if (over != 0) return self.end(@as(u64, self.frames) << 32);
            self.at = sum;
            if (loop) |l| if (sum >= l.high()) {
                self.at = wrapped(sum, self.step, l);
                self.crossed = true;
            };
        } else if (self.at >= size) {
            self.at -= size;
            if (loop) |l| if (self.at < l.low()) {
                self.at = below(l.low() - self.at, l);
                self.crossed = true;
            };
        } else if (loop) |l| {
            // before the track's first frame, which is before the loop's start
            self.at = below((size - self.at) +| l.low(), l);
            self.crossed = true;
        } else return self.end(0);
        if (self.at >> 32 >= self.frames) self.end(@as(u64, self.frames) << 32);
    }

    fn end(self: *Walk, at: u64) void {
        self.at = at;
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
    // standing still wraps nothing, and neither does an empty loop
    try testing.expectEqual(place(200, 0), wrapped(place(200, 0), 0, loop));
    try testing.expectEqual(place(200, 0), wrapped(place(200, 0), unit, .{ .in = 5, .out = 5 }));
}

test "a walk goes a step a frame, round a held loop, and ends at either end of the track" {
    // forwards, between frames
    var w = Walk.begin(.{ .frame = 10 }, unit + unit / 2, null, 14);
    try testing.expect(!w.ended);
    w.advance();
    try testing.expectEqual(place(11, 1 << 31), w.at);
    w.advance();
    try testing.expectEqual(place(13, 0), w.at);
    w.advance();
    try testing.expect(w.ended);
    try testing.expectEqual(place(14, 0), w.at);
    // in reverse, off the track's first frame
    w = Walk.begin(.{ .frame = 1 }, -unit, null, 14);
    w.advance();
    try testing.expectEqual(place(0, 0), w.at);
    try testing.expect(!w.ended);
    w.advance();
    try testing.expect(w.ended);
    try testing.expectEqual(place(0, 0), w.at);
    // round a loop, both ways: the frame after its last is its first
    w = Walk.begin(.{ .frame = 102 }, unit, .{ .in = 100, .out = 104 }, 1000);
    w.advance();
    try testing.expect(!w.crossed);
    w.advance();
    try testing.expectEqual(place(100, 0), w.at);
    try testing.expect(w.crossed);
    w = Walk.begin(.{ .frame = 1 }, -unit, .{ .in = 0, .out = 4 }, 1000);
    w.advance();
    w.advance();
    try testing.expectEqual(place(3, 0), w.at);
    try testing.expect(w.crossed and !w.ended);
    // a step longer than the track's start is from the loop's: still inside the loop
    w = Walk.begin(.{ .frame = 1 }, -8 * unit, .{ .in = 0, .out = 3 }, 1000);
    w.advance();
    try testing.expectEqual(place(2, 0), w.at);
    // a position past the loop's end when the walk begins is inside it at once, and that is no crossing
    w = Walk.begin(.{ .frame = 105 }, unit, .{ .in = 100, .out = 104 }, 1000);
    try testing.expectEqual(place(101, 0), w.at);
    try testing.expect(!w.crossed);
    // a walk that begins past the track's end has ended; one standing still stays
    try testing.expect(Walk.begin(.{ .frame = 14 }, unit, null, 14).ended);
    w = Walk.begin(.{ .frame = 5, .part = 9 }, 0, null, 14);
    w.advance();
    try testing.expectEqual(place(5, 9), w.at);
}

test "a walk at the top of what 32 bits of frames hold ends, and does not wrap round" {
    const frames = std.math.maxInt(u32);
    var w = Walk.begin(.{ .frame = frames - 3 }, 8 * unit - 1, null, frames);
    try testing.expect(!w.ended);
    w.advance();
    try testing.expect(w.ended);
    try testing.expectEqual(place(frames, 0), w.at);
}
