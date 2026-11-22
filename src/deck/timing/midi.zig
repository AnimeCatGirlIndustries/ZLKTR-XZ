//! MIDI clock out: 24 ticks a beat, and the bytes that start and stop it. The time of each
//! tick of a clock. Pure: no device or clock is read here.
const std = @import("std");
const units = @import("zlktr_core").units;
const Timeline = @import("timeline.zig").Timeline;

pub const ticks_per_beat = 24;

/// The system real-time bytes this program writes.
pub const byte = struct {
    pub const clock: u8 = 0xF8;
    pub const start: u8 = 0xFA;
    pub const stop: u8 = 0xFC;
};

/// A tick of a clock: tick `index` falls on beat `index / 24`.
pub const Tick = struct {
    index: i64,
    t_ns: u64,
};

/// The first tick of the clock after `after_ns`. Computed from the timeline each time, so a
/// change of tempo moves the very next tick.
pub fn nextTick(tl: Timeline, after_ns: u64) Tick {
    const beat_ns: i128 = tl.beat_ns;
    const dt: i128 = @as(i128, after_ns) - tl.origin_ns;
    // the clock's place in ticks, as a fraction over `whole`
    const whole = beat_ns * units.beat;
    const place = (@as(i128, tl.origin_beat) * beat_ns + dt * units.beat) * ticks_per_beat;
    const index = @divFloor(place, whole) + 1;
    const from_origin = -@divFloor(-(index * whole - @as(i128, tl.origin_beat) * beat_ns * ticks_per_beat), ticks_per_beat * @as(i128, units.beat));
    return .{ .index = @intCast(index), .t_ns = @intCast(tl.origin_ns + from_origin) };
}

const testing = std.testing;

const test_clock: Timeline = .{ .source = .global, .quantum = 4, .beat_ns = 500_000_000, .origin_ns = 1_000_000_000, .origin_beat = 0 };

test "the ticks of a clock: 24 a beat, each at its time" {
    // just before the origin the next tick is the one on the origin's beat
    try testing.expectEqual(Tick{ .index = 0, .t_ns = 1_000_000_000 }, nextTick(test_clock, 999_999_999));
    // 500 ms over 24 ticks: 20,833,333.3 ns apart, each the first whole nanosecond at or after its time
    try testing.expectEqual(Tick{ .index = 1, .t_ns = 1_020_833_334 }, nextTick(test_clock, 1_000_000_000));
    try testing.expectEqual(Tick{ .index = 24, .t_ns = 1_500_000_000 }, nextTick(test_clock, 1_479_166_667));
    // walking the ticks loses nothing over ten beats
    var t: u64 = 999_999_999;
    for (0..241) |i| {
        const tick = nextTick(test_clock, t);
        try testing.expectEqual(@as(i64, @intCast(i)), tick.index);
        try testing.expect(tick.t_ns > t);
        t = tick.t_ns;
    }
    try testing.expectEqual(@as(u64, 6_000_000_000), t);
    // before the origin ticks have negative numbers
    try testing.expectEqual(@as(i64, -23), nextTick(test_clock, 500_000_000).index);
}

test "a clock whose tempo changed, its beat continuous through the change: the very next tick moves, and none is lost" {
    const first = nextTick(test_clock, 1_000_000_000);
    // between tick 1 and tick 2 the clock doubles its tempo: the same clock from `at` on,
    // with its beat there as its new origin
    const at = first.t_ns + 5_000_000;
    var faster = test_clock;
    faster.origin_beat = test_clock.beatAt(at);
    faster.origin_ns = at;
    faster.beat_ns = 250_000_000;
    const second = nextTick(faster, at);
    try testing.expectEqual(@as(i64, 2), second.index);
    // tick 2 was 15.83 ms away at the old tempo: half that at the new, to the micro-beat the
    // change's own beat is kept to (half a microsecond at this tempo)
    const away = second.t_ns - at;
    try testing.expect(away > 7_916_667 - 500 and away < 7_916_667 + 500);
}

test "a tick is the first whole nanosecond at or after its time, at a tempo that does not divide evenly" {
    // 174 beats a minute: 344,827,586 ns a beat, held as that integer
    const clock: Timeline = .{ .source = .link, .quantum = 4, .beat_ns = 344_827_586, .origin_ns = 0, .origin_beat = 0 };
    var t: u64 = 0;
    var last_index: i64 = 0;
    for (0..24 * 16) |_| {
        const tick = nextTick(clock, t);
        try testing.expectEqual(last_index + 1, tick.index);
        // never before its beat: the clock's beat at the tick's time has reached the tick's
        try testing.expect(clock.beatAt(tick.t_ns) * ticks_per_beat >= tick.index * units.beat - ticks_per_beat);
        last_index = tick.index;
        t = tick.t_ns;
    }
    // sixteen beats of ticks end at the sixteenth beat's time
    try testing.expectEqual(@as(u64, 16 * 344_827_586), t);
}
