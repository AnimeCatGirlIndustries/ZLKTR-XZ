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
const sinc = @import("zlktr_core").sinc;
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

/// `ppm` parts a million of `step`, toward 0: the one place a speed is taken in parts a
/// million.
pub fn partsOf(step: Step, ppm: i64) Step {
    return @intCast(@divTrunc(@as(i128, step) * ppm, 1_000_000));
}

/// Under this the platter is still (stock's player).
pub const still: Step = partsOf(unit, jog.still_ppm);

/// What a reply left: its time, the count unwrapped, and the speed it gave; and what that
/// speed falls by after it: its period, and when the next count was due.
pub const Sample = struct {
    ns: u64,
    count: i64,
    speed: Step,
    period: ?u16 = null,
    due: u64 = 0,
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
    /// CUE came up; or the link stopped answering while CUE was down.
    cue_up: bool = false,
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
    /// The link has answered once: a count goes on from `count` and `raw` after a loss.
    heard: bool = false,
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
    /// When the count last moved: the reply that moved it.
    moved_ns: u64 = 0,
    /// How long before that reply the one before it came: the replies' cadence while the
    /// platter moves, so that the next count is due this long after the last.
    cadence_ns: u64 = 0,
    /// When the latest reply came.
    reply_ns: u64 = 0,
    /// The reply that showed the platter stopped: no period, and the count where it was. Null
    /// once the count moves.
    stopped_ns: ?u64 = null,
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
            // the first reply: no movement and no speed; the keys levels; a touch found down
            // a hand already on the record. The link's very first reply's count is taken as
            // it is; after a loss the count goes on from the last, the nearer way round 16
            // bits, so that a hold's anchor and a scrub's last count are in the same count
            const count: i64 = if (self.heard) self.count + @as(i16, @bitCast(reply.count -% self.raw)) else reply.count;
            self.* = .{ .answering = true, .heard = true, .count = count, .raw = reply.count, .period = reply.period, .moved_ns = ns, .reply_ns = ns, .stopped_ns = if (reply.period == null) ns else null, .touch = reply.touch, .touch_ns = ns, .play = reply.play, .cue = reply.cue, .seq = seq +% 1 };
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
            self.cadence_ns = ns -| self.reply_ns;
            self.moved_ns = ns;
            self.stopped_ns = null;
        } else if (reply.period == null and self.stopped_ns == null) self.stopped_ns = ns;
        self.reply_ns = ns;
        self.period = reply.period;
        self.speed = if (self.believed) if (reply.period) |p| if (reply.down) -speedOf(p) else speedOf(p) else 0 else 0;
        if (reply.touch != self.touch) {
            edges.touch = reply.touch;
            self.touch = reply.touch;
            self.touch_ns = ns;
        }
        edges.play = reply.play and !self.play;
        edges.cue = reply.cue and !self.cue;
        edges.cue_up = !reply.cue and self.cue;
        self.play = reply.play;
        self.cue = reply.cue;
        // what the platter's speed is at this reply: a period still there with the count
        // standing is decayed as stock's, by the time since the count moved, so that a time
        // between two such replies is not the speed the platter had when it last moved
        self.keep(.{ .ns = ns, .count = self.count, .speed = self.decayed(ns), .period = self.period, .due = self.due() });
        return edges;
    }

    /// The link is not answering: the speed is 0 at once and the touch is taken as off; the
    /// next reply is as after an open. The touch's edge, when it was on.
    pub fn lost(self: *Tracker, ns: u64) Edges {
        const was_touched = self.answering and self.touch;
        const was_cued = self.answering and self.cue;
        self.cue = false;
        self.answering = false;
        self.speed = 0;
        self.believed = false;
        self.touch = false;
        self.stopped_ns = null;
        self.len = 0;
        if (was_touched) self.touch_ns = ns;
        return .{ .touch = if (was_touched) false else null, .cue_up = was_cued };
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
            // the older reply's speed fallen still before the newer came: the platter was at
            // rest in the gap, and its speed there is that fall, not a line to the newer
            // reply's, which would hear it turning all through it
            if (stilled(fall(older.speed, older.period, older.due, newer.ns)) == 0)
                return .{ .place = place, .speed = stilled(fall(older.speed, older.period, older.due, ns)) };
            const speed = older.speed + @as(Step, @intCast(@divTrunc(@as(i128, newer.speed - older.speed) * into, span)));
            return .{ .place = place, .speed = stilled(speed) };
        }
        const oldest = self.get(self.len - 1);
        return .{ .place = oldest.count * one, .speed = stilled(oldest.speed) };
    }

    /// The time a block made at `wake` reads the platter at: `look_back_ms` before it, so
    /// that the time nearly always falls between two replies; but never before a reply that
    /// has shown the platter stopped, so that the first block that knows of the stop is made
    /// at it, and none slides on at the speed before it.
    pub fn readAt(self: *const Tracker, wake: u64) u64 {
        const back = wake -| jog.look_back_ms * std.time.ns_per_ms;
        const stop = self.stopped_ns orelse return back;
        return if (stop <= wake) @max(back, stop) else back;
    }

    /// Whether the platter is at rest at `ns`: still, and either a reply has shown it stopped
    /// or its count has stood `rest_after_ms`. A slow deliberate move, its count moving every
    /// few milliseconds under the still speed, is not.
    pub fn rested(self: *const Tracker, ns: u64) bool {
        if (self.at(ns).speed != 0) return false;
        if (self.stopped_ns) |stop| if (stop <= ns) return true;
        return ns -| self.moved_ns >= jog.rest_after_ms * std.time.ns_per_ms;
    }

    /// Whether `ns` falls past the newest reply kept.
    pub fn pastNewest(self: *const Tracker, ns: u64) bool {
        return self.len != 0 and ns > self.get(0).ns;
    }

    /// The latest speed at `ns`: the reply's until the next count is due, one cadence after
    /// the reply that last moved it (held to `cadence_most_ms`); past that, stock's formula
    /// from then, `K / max(period, ticks overdue)`: two counts over the time the count is
    /// overdue, so no faster than a platter whose count has not come can be turning. Replies
    /// sparse but steady are never overdue; a platter stopped dead is overdue one cadence on.
    fn decayed(self: *const Tracker, ns: u64) Step {
        return fall(self.speed, self.period, self.due(), ns);
    }

    /// When the next count is due: one cadence after the reply that last moved the count.
    fn due(self: *const Tracker) u64 {
        return self.moved_ns + @min(self.cadence_ns, jog.cadence_most_ms * std.time.ns_per_ms);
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

/// `speed` at `ns`, its next count due at `due`: as it is until then; past it stock's
/// formula from then, `K / max(period, ticks overdue)`.
fn fall(speed: Step, period: ?u16, due: u64, ns: u64) Step {
    const p = period orelse return speed;
    if (speed == 0 or ns <= due) return speed;
    const ticks: u64 = (ns - due) * 1000 / jog.period_tick_ps;
    const longest: u32 = @intCast(@min(std.math.maxInt(u32), @max(p, ticks)));
    const fallen = speedOf(longest);
    return if (speed < 0) -fallen else fallen;
}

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

test "the next count is due one cadence after the last: until then the reply's speed; overdue, stock's formula from then, and under 0.05 it is 0" {
    var t = started();
    // a reply a millisecond after the first: the cadence is 1 ms, the next count due at 1002
    _ = t.feed(turning(1002, 289), 1001 * ms, 1);
    try testing.expectEqual(speedOf(289), t.at(1001 * ms + ms / 2).speed);
    try testing.expectEqual(speedOf(289), t.at(1002 * ms).speed);
    // 1 ms overdue: K / 520 ticks, 0.556
    try testing.expectEqual(speedOf(520), t.at(1003 * ms).speed);
    // 11 ms overdue: K / 5,729 ticks, 0.0505, just above still; 20 ms, still
    try testing.expectEqual(speedOf(5729), t.at(1013 * ms).speed);
    try testing.expectEqual(@as(Step, 0), t.at(1022 * ms).speed);
}

test "replies sparse but steady are never overdue: the speed stands between them" {
    var t = started();
    // twice the record's speed, 72 counts every 10 ms
    var n: u32 = 1;
    var count: u16 = 1000;
    while (n <= 5) : (n += 1) {
        count += 72;
        _ = t.feed(turning(count, 144), (1000 + 10 * @as(u64, n)) * ms, n);
    }
    // 9.9 ms past the newest, the next not yet due
    try testing.expectEqual(speedOf(144), t.at(1059 * ms + 9 * ms / 10).speed);
}

test "the wait for the next count is held to 10 ms, after however late a reply" {
    var t = started();
    // a reply 40 ms after the one before: due 10 ms after it, not 40
    _ = t.feed(turning(1002, 289), 1040 * ms, 1);
    try testing.expectEqual(speedOf(289), t.at(1050 * ms).speed);
    try testing.expectEqual(speedOf(520), t.at(1051 * ms).speed);
}

test "replies with the count standing and the period still in them (a key or the touch changed) are overdue as the platter is: between them the speed falls too" {
    var t = started();
    _ = t.feed(turning(1002, 289), 1001 * ms, 1);
    // a reply each millisecond with the count standing, its period still there; read as the
    // deck reads it, between the newest two
    var n: u32 = 2;
    while (n <= 40) : (n += 1) {
        _ = t.feed(turning(1002, 289), (1000 + @as(u64, n)) * ms, n);
        const between = t.at((1000 + @as(u64, n)) * ms - ms / 2);
        // due at 1002: the line from the reply's speed there to the next reply's, overdue;
        // still once the replies either side are more than 11.6 ms overdue
        if (n == 2) try testing.expectEqual(speedOf(289), between.speed);
        if (n == 3) try testing.expect(between.speed > speedOf(520) and between.speed < speedOf(289));
        if (n >= 15) try testing.expectEqual(@as(Step, 0), between.speed);
        try testing.expectEqual(@as(i64, 1002 * one), between.place);
    }
}

test "across a gap in which the platter came to rest the speed is the older reply's fall, not a line to the newer reply's" {
    var t = started();
    _ = t.feed(turning(1004, 289), 1001 * ms, 1);
    // 300 ms on, the platter turning again
    _ = t.feed(turning(1008, 289), 1301 * ms, 2);
    // 2 ms before the newer reply: still, though both replies were at the record's speed
    try testing.expectEqual(@as(Step, 0), t.at(1299 * ms).speed);
    // and within the older's cadence after it, its own speed
    try testing.expectEqual(speedOf(289), t.at(1001 * ms + ms / 2).speed);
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

test "the first reply after the link was lost goes on from the count before it, the nearer way through the wrap, with no movement and no speed" {
    var t: Tracker = .{};
    _ = t.feed(turning(65_530, null), 0, 0);
    _ = t.lost(10 * ms);
    // the platter moved ten counts while the link was down, through the 16-bit wrap
    const edges = t.feed(turning(4, 289), 500 * ms, 0);
    try testing.expectEqual(@as(i64, 65_540), t.count);
    try testing.expectEqual(@as(i32, 0), edges.moved);
    try testing.expectEqual(@as(Step, 0), t.at(500 * ms).speed);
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
