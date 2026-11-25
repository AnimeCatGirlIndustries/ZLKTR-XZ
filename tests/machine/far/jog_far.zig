//! A jog's far end, as the far cases send it: a platter whose replies are made in the test,
//! each field named (spec/controls.md, "The jog's reply"; AGENTS.md, test data). A reply is
//! sent to the link's far end with `far.reply`; the runner hands it over at the jog's next
//! transfer, and nothing of the program's own table (`deck.jog.reply`) makes the bytes: its
//! `read` is what each one is checked against here.
const std = @import("std");
const board = @import("board");
const deck = @import("deck");
const far = @import("far");

const links = board.links;
const reply = deck.jog.reply;

/// The record's own speed in thousandths: 1,000 is one turn in 1.8 s.
pub const Speed = i32;

/// Ticks of 1.92 us the last two counts take at the record's own speed: stock's 289.35,
/// in thousandths (the spec: speed = 289.35 / period).
const period_at_one = 289_350;

/// One jog's platter, as its microcontroller reports it.
pub const Platter = struct {
    /// The absolute count, wrapping at 16 bits.
    count: u16 = 0,
    touched: bool = false,
    play: bool = false,
    cue: bool = false,
    /// The last step counted down.
    down: bool = false,
    /// The period last reported; null is none (sent as ffff).
    period: ?u16 = null,

    /// The platter turned `counts` (negative counting down) at `speed`: the count moved
    /// round its 16 bits, the direction its sign, the period what two counts take at it.
    pub fn turn(self: *Platter, counts: i32, speed: Speed) void {
        self.count +%= @as(u16, @truncate(@as(u32, @bitCast(counts))));
        if (counts != 0) self.down = counts < 0;
        self.period = periodAt(speed);
    }

    /// The platter come to rest: no period.
    pub fn rest(self: *Platter) void {
        self.period = null;
    }

    /// Its reply, bytes made here with each field at its place, the check stamped.
    pub fn bytes(self: Platter) [reply.len]u8 {
        var out: [reply.len]u8 = @splat(0);
        out[4] = @intFromBool(self.play);
        out[5] = @intFromBool(self.cue);
        out[6] = @intFromBool(self.down);
        out[7] = @intFromBool(self.touched);
        std.mem.writeInt(u16, out[8..10], self.count, .big);
        std.mem.writeInt(u16, out[10..12], self.period orelse 0xffff, .big);
        links.stamp(&out);
        return out;
    }

    /// Its reply sent to `id`'s far end.
    pub fn send(self: Platter, id: links.Id) void {
        far.reply(id, &self.bytes());
    }
};

/// The speed `counts` in `ms` are: 3.6 counts a millisecond is the record's. A case that
/// moves a deck gives each reply the period of the rate its counts came at, as a platter's
/// microcontroller does; a period that disagrees with its counts is a platter that is not.
pub fn rate(counts: i32, ms: u64) Speed {
    return @intCast(@divTrunc(@as(i64, counts) * 10_000, 36 * @as(i64, @intCast(ms))));
}

/// The period of `speed`, held to what the field holds; none at rest.
pub fn periodAt(speed: Speed) ?u16 {
    if (speed == 0) return null;
    const ticks = @divTrunc(period_at_one, @as(i32, @intCast(@abs(speed))));
    return @intCast(std.math.clamp(ticks, 1, 0xfffe));
}

/// A gap in the replies: the far end sends nothing for `ms`.
pub fn gap(ms: u64) void {
    far.sleepMs(ms);
}

const testing = std.testing;

test "a platter's reply reads back field by field through the jog's own table" {
    var p: Platter = .{ .count = 0x1234 };
    p.turn(2, 1000);
    p.touched = true;
    const r = reply.read(&p.bytes());
    try testing.expectEqual(@as(u16, 0x1236), r.count);
    try testing.expectEqual(@as(?u16, 289), r.period);
    try testing.expect(r.touch and !r.down and !r.play and !r.cue);
    try testing.expect(links.checked(&p.bytes()));
}

test "a platter turned back counts down, its direction set; through the wrap; at rest no period" {
    var p: Platter = .{ .count = 1 };
    p.turn(-3, -2000);
    var r = reply.read(&p.bytes());
    try testing.expectEqual(@as(u16, 0xfffe), r.count);
    try testing.expect(r.down);
    try testing.expectEqual(@as(?u16, 144), r.period);
    // forwards again past the wrap
    p.turn(5, 500);
    r = reply.read(&p.bytes());
    try testing.expectEqual(@as(u16, 3), r.count);
    try testing.expect(!r.down);
    try testing.expectEqual(@as(?u16, 578), r.period);
    p.rest();
    try testing.expectEqual(@as(?u16, null), reply.read(&p.bytes()).period);
    // slower than the field can say: held to its longest
    try testing.expectEqual(@as(?u16, 0xfffe), periodAt(1));
}

test "the rate of counts in a time: 36 in 10 ms is the record's speed, back is negative" {
    try testing.expectEqual(@as(Speed, 1000), rate(36, 10));
    try testing.expectEqual(@as(Speed, -2000), rate(-72, 10));
    try testing.expectEqual(@as(Speed, 5555), rate(200, 10));
}
