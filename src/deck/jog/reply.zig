//! A jog's reply: the one table of what its bytes say (spec/controls.md, "The jog's reply").
//! 24 bytes, in the order the kernel's link driver hands them over; what each means was read
//! from the stock application, the service schematics and a sitting's log at the unit (the
//! evidence is the spec's). Pure.
const std = @import("std");
const board = @import("board");
const Sample = @import("zlktr_core").jog.tracker.Sample;
const Pressed = @import("../engine/command.zig").Pressed;

/// The bytes of a reply.
pub const len = board.links.of(.jog_l).read;

comptime {
    std.debug.assert(board.links.of(.jog_r).read == len);
    std.debug.assert(len == 24);
}

/// Where each field is.
const at = struct {
    /// PLAY: nonzero while down.
    const play = 4;
    /// CUE: nonzero while down.
    const cue = 5;
    /// The direction of the last step: nonzero is counting down, the sign of the speed.
    const down = 6;
    /// The touch: the pressure switch under the jog's top.
    const touch = 7;
    /// The platter's absolute count, high byte first, wrapping at 16 bits.
    const count = 8;
    /// The period: ticks of 1.92 us the last two counts took.
    const period = 10;
};

/// What a reply says. Bytes 20 and 21 are its check, tested by the kernel.
pub const Reply = struct {
    play: bool,
    cue: bool,
    /// The last step counted down: the speed is negative.
    down: bool,
    touch: bool,
    count: u16,
    /// Ticks of 1.92 us the last two counts took; null when the jog says none (0 or ffff).
    period: ?u16,

    /// The reply as the tracker takes it.
    pub fn sample(self: Reply) Sample {
        return .{ .count = self.count, .period = self.period, .down = self.down, .touch = self.touch };
    }
};

/// PLAY and CUE as the jog's replies have had them: at a link's first reply, or the first
/// after it was not answering, they are levels, not edges, a key found down not pressed now.
pub const Keys = struct {
    answering: bool = false,
    play: bool = false,
    cue: bool = false,

    /// What a reply's keys did.
    pub fn feed(self: *Keys, reply: Reply) Pressed {
        const was = self.*;
        self.* = .{ .answering = true, .play = reply.play, .cue = reply.cue };
        if (!was.answering) return .{};
        return .{ .play = reply.play and !was.play, .cue = reply.cue and !was.cue, .cue_up = !reply.cue and was.cue };
    }

    /// The link not answering: CUE let go when it was down; the next reply is a first.
    pub fn lost(self: *Keys) Pressed {
        const cued = self.answering and self.cue;
        self.* = .{};
        return .{ .cue_up = cued };
    }
};

/// The reply in `bytes`.
pub fn read(bytes: *const [len]u8) Reply {
    const period = std.mem.readInt(u16, bytes[at.period..][0..2], .big);
    return .{
        .play = bytes[at.play] != 0,
        .cue = bytes[at.cue] != 0,
        .down = bytes[at.down] != 0,
        .touch = bytes[at.touch] != 0,
        .count = std.mem.readInt(u16, bytes[at.count..][0..2], .big),
        .period = if (period == 0 or period == 0xffff) null else period,
    };
}

const testing = std.testing;

/// A reply with nothing set but what the case names.
fn quiet() [len]u8 {
    return @splat(0);
}

test "a reply with nothing set: no key down, counting up, untouched, at count 0, no period" {
    try testing.expectEqual(Reply{ .play = false, .cue = false, .down = false, .touch = false, .count = 0, .period = null }, read(&quiet()));
}

test "PLAY is byte 4, CUE byte 5, each down while nonzero" {
    var play = quiet();
    play[4] = 1;
    try testing.expect(read(&play).play and !read(&play).cue);
    var cue = quiet();
    cue[5] = 0x80;
    try testing.expect(read(&cue).cue and !read(&cue).play);
}

test "byte 6 is the direction: nonzero is counting down, the speed's sign" {
    var down = quiet();
    down[6] = 1;
    try testing.expect(read(&down).down);
    try testing.expect(!read(&down).touch);
}

test "byte 7 is the touch" {
    var touched = quiet();
    touched[7] = 1;
    try testing.expect(read(&touched).touch);
    try testing.expect(!read(&touched).down);
}

test "the count is bytes 8 and 9, high byte first" {
    var counted = quiet();
    counted[8] = 0x12;
    counted[9] = 0x34;
    try testing.expectEqual(@as(u16, 0x1234), read(&counted).count);
    counted[8] = 0xff;
    counted[9] = 0xff;
    try testing.expectEqual(@as(u16, 0xffff), read(&counted).count);
}

test "the period is bytes 10 and 11, high byte first; 0 and ffff are none" {
    var timed = quiet();
    // 289 ticks: the record's own speed (spec/controls.md, "The jog's reply")
    timed[10] = 0x01;
    timed[11] = 0x21;
    try testing.expectEqual(@as(?u16, 289), read(&timed).period);
    timed[10] = 0xff;
    timed[11] = 0xff;
    try testing.expectEqual(@as(?u16, null), read(&timed).period);
    timed[10] = 0;
    timed[11] = 0;
    try testing.expectEqual(@as(?u16, null), read(&timed).period);
}

test "the first reply's keys are levels, not edges: PLAY still down at the next is no press; let go and pressed again, it is" {
    var keys: Keys = .{};
    var r = read(&quiet());
    r.play = true;
    try testing.expectEqual(Pressed{}, keys.feed(r));
    try testing.expectEqual(Pressed{}, keys.feed(r));
    r.play = false;
    _ = keys.feed(r);
    r.play = true;
    try testing.expectEqual(Pressed{ .play = true }, keys.feed(r));
}

test "CUE's edges, down and up; the link lost while CUE is down lets it go, and the next reply is a first" {
    var keys: Keys = .{};
    var r = read(&quiet());
    _ = keys.feed(r);
    r.cue = true;
    try testing.expectEqual(Pressed{ .cue = true }, keys.feed(r));
    r.cue = false;
    try testing.expectEqual(Pressed{ .cue_up = true }, keys.feed(r));
    r.cue = true;
    _ = keys.feed(r);
    try testing.expectEqual(Pressed{ .cue_up = true }, keys.lost());
    try testing.expectEqual(Pressed{}, keys.lost());
    try testing.expectEqual(Pressed{}, keys.feed(r));
}

test "a reply's sample is its count, period, direction and touch" {
    var bytes = quiet();
    bytes[6] = 1;
    bytes[7] = 1;
    bytes[9] = 7;
    bytes[11] = 200;
    try testing.expectEqual(Sample{ .count = 7, .period = 200, .down = true, .touch = true }, read(&bytes).sample());
}
