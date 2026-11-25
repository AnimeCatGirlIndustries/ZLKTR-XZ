//! A jog's reply: the one table of what its bytes say (spec/controls.md, "The jog's reply").
//! 24 bytes, in the order the kernel's link driver hands them over; what each means was read
//! from the stock application, the service schematics and the 2026-11-23 sitting's log (the
//! evidence is the spec's). Pure.
const std = @import("std");
const board = @import("board");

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
