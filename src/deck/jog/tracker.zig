//! The jog tracker: a model of the physical platter, kept from every reply of the jog's link,
//! the one source of truth about the wheel (spec/controls.md, "The jog tracker"). One a deck,
//! on that deck's thread, held beside the deck's state. Pure: it is fed each reply with its
//! time, and answers, for any time, where the platter is and how fast it turns.
//!
//! The place is the jog's absolute count, unwrapped. The speed is the jog's own period,
//! measured by its timer to 1.92 us, as stock's: `K / period`, signed by the reply's
//! direction. Never counts divided by a reply's time, which is known to about 1 ms, 3.6
//! counts at the record's speed.
const std = @import("std");
const config = @import("../config.zig");
const sinc = @import("../sinc/root.zig");
const Reply = @import("reply.zig").Reply;

const Step = sinc.position.Step;
const unit = sinc.position.unit;
const jog = config.deck.jog;

/// One count in 2^16: a place between counts.
pub const one: i64 = 1 << 16;

/// A turn's time, in picoseconds and nanoseconds: 1.8 s at the arena's rate (D40).
const turn_ps: i128 = @as(i128, jog.turn_frames) * 1_000_000_000_000 / config.arena.rate;
const turn_ns: i128 = @divExact(turn_ps, 1000);

/// The speed of a period, as a deck's step: `K / period` with K = turn time x 2 counts /
/// (6,480 counts x 1.92 us), 289.35 (spec/controls.md, "The jog's reply"). 1.0, a deck's
/// `unit`, is the record's own speed.
pub fn speedOf(period: u32) Step {
    std.debug.assert(period != 0);
    return @intCast(@divTrunc(@as(i128, unit) * turn_ps * jog.counts_a_period, @as(i128, jog.counts_a_turn) * jog.period_tick_ps * period));
}

/// Under this the platter is still (stock's player).
pub const still: Step = @intCast(@divTrunc(@as(i128, unit) * jog.still_ppm, 1_000_000));

/// What a reply left: its time, the count unwrapped, and the speed it gave.
pub const Sample = struct {
    ns: u64,
    count: i64,
    speed: Step,
};

/// What a reply changed that the platter's state machine and the deck act on. At a link's
/// first reply, or the first after it was not answering, PLAY and CUE are levels, not edges:
/// a key found down was not pressed now. The touch found down there is a hand on the record,
/// a state, as on a turntable: it is given as the touch going on, and the platter is held
/// (the coordinator, for Colin, 2026-11-25).
pub const Edges = struct {
    /// The touch went on or off; at the first reply, on when it is found down.
    touch: ?bool = null,
    /// PLAY went down.
    play: bool = false,
    /// CUE went down.
    cue: bool = false,
    /// Replies were missed before this one (a gap in their numbers): the count was taken the
    /// nearer way.
    gap: bool = false,
    /// The counts the platter moved in this reply, signed: 0 when it did not.
    moved: i32 = 0,
};

/// Where the platter is and how fast it turns, at a time.
pub const At = struct {
    /// The count unwrapped, in `one`s.
    place: i64,
    speed: Step,
};

pub const Tracker = struct {
    /// The link has answered since it was opened, or since it last did not.
    answering: bool = false,
    /// The platter's place: the first reply's count, plus every movement since.
    count: i64 = 0,
    /// The latest reply's count as it came, to take the next movement from.
    raw: u16 = 0,
    /// The latest reply's period, when it had one.
    period: ?u16 = null,
    /// The latest reply's speed.
    speed: Step = 0,
    /// The latest reply's speed is believed: its last two counts went the same way.
    believed: bool = false,
    /// The way the count last moved: -1, 0 before it has, or 1.
    way: i2 = 0,
    /// When the count last moved.
    moved_ns: u64 = 0,
    /// The touch, PLAY and CUE as the latest reply had them; when the touch last changed.
    touch: bool = false,
    touch_ns: u64 = 0,
    play: bool = false,
    cue: bool = false,
    /// The number the next reply should carry.
    seq: u32 = 0,
    recent: [jog.recent]Sample = undefined,
    /// How many of `recent` hold a reply, and where the newest is.
    len: u8 = 0,
    newest: u8 = 0,

    /// A reply, its time and its number, taken in.
    pub fn feed(self: *Tracker, reply: Reply, ns: u64, seq: u32) Edges {
        var edges: Edges = .{};
        if (!self.answering) {
            // the first reply: the count as it is, with no movement and no speed; the keys
            // levels; a touch found down a hand already on the record
            self.* = .{ .answering = true, .count = reply.count, .raw = reply.count, .period = reply.period, .moved_ns = ns, .touch = reply.touch, .touch_ns = ns, .play = reply.play, .cue = reply.cue, .seq = seq +% 1 };
            self.keep(.{ .ns = ns, .count = self.count, .speed = 0 });
            if (reply.touch) edges.touch = true;
            return edges;
        }
        edges.gap = seq != self.seq;
        self.seq = seq +% 1;
        // each movement the nearer way round 16 bits
        const moved: i32 = @as(i16, @bitCast(reply.count -% self.raw));
        self.raw = reply.count;
        edges.moved = moved;
        if (moved != 0) {
            const way: i2 = if (moved > 0) 1 else -1;
            const counting_down = moved < 0;
            // the period spans two counts: believed only when they went the same way, in
            // this reply or with the movement before, and the reply's direction agrees
            self.believed = (@abs(moved) >= 2 or way == self.way) and counting_down == reply.down;
            self.way = way;
            self.count += moved;
            self.moved_ns = ns;
        }
        self.period = reply.period;
        self.speed = if (self.believed) if (reply.period) |p| if (reply.down) -speedOf(p) else speedOf(p) else 0 else 0;
        if (reply.touch != self.touch) {
            edges.touch = reply.touch;
            self.touch = reply.touch;
            self.touch_ns = ns;
        }
        edges.play = reply.play and !self.play;
        edges.cue = reply.cue and !self.cue;
        self.play = reply.play;
        self.cue = reply.cue;
        // what the platter's speed is at this reply: a period still there with the count
        // standing is decayed as stock's, by the time since the count moved, so that a time
        // between two such replies is not the speed the platter had when it last moved
        self.keep(.{ .ns = ns, .count = self.count, .speed = self.decayed(ns) });
        return edges;
    }

    /// The link is not answering: the speed is 0 at once and the touch is taken as off; the
    /// next reply is as after an open. The touch's edge, when it was on.
    pub fn lost(self: *Tracker, ns: u64) Edges {
        const was_touched = self.answering and self.touch;
        self.answering = false;
        self.speed = 0;
        self.believed = false;
        self.touch = false;
        self.len = 0;
        if (was_touched) self.touch_ns = ns;
        return .{ .touch = if (was_touched) false else null };
    }

    /// Where the platter is and how fast it turns at `ns`: between two replies, each in a
    /// line between them, each reply's speed as decayed at its time; past the newest, its
    /// speed decayed as stock's and its place held within one count of it, and on its count
    /// once it is still. A speed under the still speed is 0.
    pub fn at(self: *const Tracker, ns: u64) At {
        if (self.len == 0) return .{ .place = self.count * one, .speed = 0 };
        const newest = self.get(0);
        if (ns >= newest.ns) {
            const speed = stilled(self.decayed(ns));
            const ahead = @divTrunc(@as(i128, speed) * jog.counts_a_turn * one * (ns - newest.ns), @as(i128, unit) * turn_ns);
            return .{ .place = newest.count * one + @as(i64, @intCast(std.math.clamp(ahead, -one, one))), .speed = speed };
        }
        var back: u8 = 0;
        while (back + 1 < self.len) : (back += 1) {
            const newer = self.get(back);
            const older = self.get(back + 1);
            if (ns < older.ns) continue;
            const span: i128 = newer.ns - older.ns;
            const into: i128 = ns - older.ns;
            const place = older.count * one + @as(i64, @intCast(@divTrunc(@as(i128, newer.count - older.count) * one * into, span)));
            const speed = older.speed + @as(Step, @intCast(@divTrunc(@as(i128, newer.speed - older.speed) * into, span)));
            return .{ .place = place, .speed = stilled(speed) };
        }
        const oldest = self.get(self.len - 1);
        return .{ .place = oldest.count * one, .speed = stilled(oldest.speed) };
    }

    /// Whether `ns` falls past the newest reply kept.
    pub fn pastNewest(self: *const Tracker, ns: u64) bool {
        return self.len != 0 and ns > self.get(0).ns;
    }

    /// The latest speed at `ns`, decayed as stock's once the count has not moved for
    /// `decay_after_ms`: `K / max(period, ticks since it last moved)`.
    fn decayed(self: *const Tracker, ns: u64) Step {
        const period = self.period orelse return self.speed;
        if (self.speed == 0 or ns -| self.moved_ns <= jog.decay_after_ms * std.time.ns_per_ms) return self.speed;
        const ticks: u64 = (ns - self.moved_ns) * 1000 / jog.period_tick_ps;
        const longest: u32 = @intCast(@min(std.math.maxInt(u32), @max(period, ticks)));
        const speed = speedOf(longest);
        return if (self.speed < 0) -speed else speed;
    }

    fn keep(self: *Tracker, sample: Sample) void {
        self.newest = if (self.len == 0) 0 else @intCast((@as(usize, self.newest) + 1) % self.recent.len);
        self.recent[self.newest] = sample;
        self.len = @intCast(@min(@as(usize, self.len) + 1, self.recent.len));
    }

    /// The `back`th newest reply kept: 0 the newest.
    fn get(self: *const Tracker, back: u8) Sample {
        std.debug.assert(back < self.len);
        const n = self.recent.len;
        return self.recent[(@as(usize, self.newest) + n - back) % n];
    }
};

/// A speed under the still speed is 0.
fn stilled(speed: Step) Step {
    return if (@abs(speed) < still) 0 else speed;
}

const testing = std.testing;
const ms = std.time.ns_per_ms;

/// A reply with the count and the period the case names, counting up, untouched, no key down.
fn turning(count: u16, period: ?u16) Reply {
    return .{ .play = false, .cue = false, .down = false, .touch = false, .count = count, .period = period };
}

/// A tracker that has had one reply, at count 1000, at 1 s.
fn started() Tracker {
    var t: Tracker = .{};
    _ = t.feed(turning(1000, null), 1000 * ms, 0);
    return t;
}

test "a period of 289 ticks counting up is the record's speed forwards; counting down, backwards" {
    // 289.35 / 289: 1.0012 of the record's speed
    const s = speedOf(289);
    try testing.expect(s > unit and s - unit < unit / 500);
    var t = started();
    _ = t.feed(turning(1002, 289), 1001 * ms, 1);
    try testing.expectEqual(s, t.at(1001 * ms).speed);
    var back = started();
    var r = turning(998, 289);
    r.down = true;
    _ = back.feed(r, 1001 * ms, 1);
    try testing.expectEqual(-s, back.at(1001 * ms).speed);
}

test "0 and ffff are no period: no speed" {
    var t = started();
    _ = t.feed(turning(1002, null), 1001 * ms, 1);
    try testing.expectEqual(@as(Step, 0), t.at(1001 * ms).speed);
}

test "ten turns forwards through the 16-bit wrap are 64,800 counts more" {
    var t: Tracker = .{};
    var raw: u16 = 60_000;
    _ = t.feed(turning(raw, null), 0, 0);
    // 64,800 counts in replies of 3, a millisecond apart
    var n: u32 = 1;
    while (n <= 21_600) : (n += 1) {
        raw +%= 3;
        _ = t.feed(turning(raw, 290), @as(u64, n) * ms, n);
    }
    try testing.expectEqual(@as(i64, 60_000 + 64_800), t.count);
    try testing.expectEqual(@as(i64, (60_000 + 64_800) * one), t.at(@as(u64, 21_600) * ms).place);
}

test "the first reply has no movement and no speed, and its keys are levels, not edges; a touch found down is the touch going on" {
    var t: Tracker = .{};
    var r = turning(5000, 289);
    r.play = true;
    r.touch = true;
    const edges = t.feed(r, 0, 7);
    try testing.expectEqual(Edges{ .touch = true }, edges);
    try testing.expectEqual(@as(i64, 5000), t.count);
    try testing.expectEqual(@as(Step, 0), t.at(0).speed);
    // and PLAY still down at the next reply is no press; let go and pressed again, it is
    try testing.expect(!t.feed(r, 1 * ms, 8).play);
    r.play = false;
    _ = t.feed(r, 2 * ms, 9);
    r.play = true;
    try testing.expect(t.feed(r, 3 * ms, 10).play);
}

test "the touch's edges, on and off" {
    var t = started();
    var r = turning(1000, null);
    r.touch = true;
    try testing.expectEqual(@as(?bool, true), t.feed(r, 1001 * ms, 1).touch);
    try testing.expectEqual(@as(?bool, null), t.feed(r, 1002 * ms, 2).touch);
    r.touch = false;
    try testing.expectEqual(@as(?bool, false), t.feed(r, 1003 * ms, 3).touch);
}

test "10 ms with no new count begins stock's decay, and under 0.05 the speed is 0" {
    var t = started();
    _ = t.feed(turning(1002, 289), 1001 * ms, 1);
    // within 10 ms of the last count: the reply's speed
    try testing.expectEqual(speedOf(289), t.at(1010 * ms).speed);
    // 20 ms on: K / (20 ms of 1.92 us ticks), about 0.028: under 0.05, still
    try testing.expectEqual(@as(Step, 0), t.at(1021 * ms).speed);
    // 11 ms on: K / 5,729 ticks, 0.0505: just above still
    const s = t.at(1012 * ms).speed;
    try testing.expect(s > 0 and s < @divTrunc(speedOf(289), 10));
}

test "replies with the count standing and the period still in them (a key or the touch changed) decay as stock's between them too: the reply's speed for 10 ms, then under the still speed" {
    var t = started();
    _ = t.feed(turning(1002, 289), 1001 * ms, 1);
    // a reply each millisecond with the count standing, its period still there; read as the
    // deck reads it, between the newest two
    var n: u32 = 2;
    while (n <= 40) : (n += 1) {
        _ = t.feed(turning(1002, 289), (1000 + @as(u64, n)) * ms, n);
        const between = t.at((1000 + @as(u64, n)) * ms - ms / 2);
        // within 10 ms of the count's move, the reply's speed; past it K over the ticks since,
        // 0.0505 at 11 ms, so the line from the last reply within 10 ms is between the two;
        // then under the still speed
        if (n <= 11) try testing.expectEqual(speedOf(289), between.speed);
        if (n == 12) try testing.expect(between.speed > 0 and between.speed < speedOf(289));
        if (n >= 13) try testing.expectEqual(@as(Step, 0), between.speed);
        try testing.expectEqual(@as(i64, 1002 * one), between.place);
    }
}

test "past the newest reply a platter still is on its count, not past it" {
    var t = started();
    _ = t.feed(turning(1002, 289), 1001 * ms, 1);
    // 30 ms on with no reply: decayed under the still speed
    try testing.expectEqual(At{ .place = 1002 * one, .speed = 0 }, t.at(1031 * ms));
}

test "a gap in the replies' numbers takes the count the nearer way, and is said" {
    var t = started();
    const edges = t.feed(turning(1100, 289), 1001 * ms, 5);
    try testing.expect(edges.gap);
    try testing.expectEqual(@as(i32, 100), edges.moved);
    try testing.expectEqual(@as(i64, 1100), t.count);
    try testing.expect(!t.feed(turning(1102, 289), 1002 * ms, 6).gap);
    // the other way round the wrap: from 1102 to 65,000 is 1,638 counts back
    _ = t.feed(turning(65_000, null), 1003 * ms, 7);
    try testing.expectEqual(@as(i64, 1102 - 1638), t.count);
}

test "a link not answering zeroes the speed and lets go of the touch; its next reply is as after an open" {
    var t = started();
    var r = turning(1002, 289);
    r.touch = true;
    _ = t.feed(r, 1001 * ms, 1);
    try testing.expectEqual(@as(?bool, false), t.lost(1500 * ms).touch);
    try testing.expectEqual(@as(Step, 0), t.at(1500 * ms).speed);
    // the next reply: no movement taken from what was before; the hand still on, the touch on
    r.count = 3000;
    try testing.expectEqual(Edges{ .touch = true }, t.feed(r, 1600 * ms, 40));
    try testing.expectEqual(@as(i64, 3000), t.count);
}

test "a period after a turn-round is not believed until two counts go the same way" {
    var t = started();
    _ = t.feed(turning(1001, 289), 1001 * ms, 1);
    _ = t.feed(turning(1002, 289), 1002 * ms, 2);
    try testing.expect(t.at(1002 * ms).speed > 0);
    // turned round: one count back, its period spans the turn-round
    var back = turning(1001, 300);
    back.down = true;
    _ = t.feed(back, 1003 * ms, 3);
    try testing.expectEqual(@as(Step, 0), t.at(1003 * ms).speed);
    // a second count back: believed
    back.count = 1000;
    _ = t.feed(back, 1004 * ms, 4);
    try testing.expectEqual(-speedOf(300), t.at(1004 * ms).speed);
    // two counts in one reply the same way are believed at once
    _ = t.feed(turning(1002, 280), 1005 * ms, 5);
    try testing.expectEqual(speedOf(280), t.at(1005 * ms).speed);
}

test "a time between two replies is answered in a line between them" {
    var t = started();
    _ = t.feed(turning(1002, 300), 1001 * ms, 1);
    _ = t.feed(turning(1006, 200), 1003 * ms, 2);
    // a quarter of the way from the first to the second
    const a = t.at(1001 * ms + ms / 2);
    try testing.expectEqual(@as(i64, 1003 * one), a.place);
    try testing.expectEqual(speedOf(300) + @divTrunc(speedOf(200) - speedOf(300), 4), a.speed);
}

test "past the newest reply the place goes on at its speed, held within one count of it" {
    var t = started();
    _ = t.feed(turning(1002, 289), 1001 * ms, 1);
    // 1 ms on at the record's speed: 3.6 counts ahead, held to one
    try testing.expectEqual(@as(i64, 1003 * one), t.at(1002 * ms).place);
    // 0.1 ms on: 0.36 of a count
    const near = t.at(1001 * ms + ms / 10).place;
    try testing.expect(near > 1002 * one + @divTrunc(one, 3) and near < 1002 * one + @divTrunc(one, 2));
}
