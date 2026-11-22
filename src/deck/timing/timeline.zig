//! A clock as a level: a tempo, and a beat at a time. Whoever holds a `Timeline` can say the
//! beat at any time, so nothing ticks between threads. Pure; no clock is read here.
const std = @import("std");
const units = @import("zlktr_core").units;

const Beats = units.Beats;

/// Which clock. A case is here when something makes that clock: the decks' own master clock
/// and a MIDI clock coming in on a port are clocks nothing makes yet.
pub const Source = enum {
    /// The machine's own.
    global,
    /// The Link session's.
    link,
};

/// One clock on the host clock (`CLOCK_MONOTONIC`, nanoseconds).
pub const Timeline = struct {
    /// Moves with every change.
    gen: u32 = 0,
    source: Source,
    /// Beats a bar.
    quantum: u8,
    /// The clock's transport.
    playing: bool = false,
    /// The tempo.
    beat_ns: units.BeatNs,
    /// A host time, and the clock's beat at it.
    origin_ns: u64,
    origin_beat: Beats = 0,

    /// The clock's beat at a host time, before the origin as well as after.
    pub fn beatAt(self: Timeline, t_ns: u64) Beats {
        const beat_ns: i128 = self.beat_ns;
        const dt: i128 = @as(i128, t_ns) - self.origin_ns;
        return self.origin_beat + @as(Beats, @intCast(@divFloor(dt * units.beat, beat_ns)));
    }
};

const testing = std.testing;

test "a clock says its beat at any time, before its origin as well as after" {
    // 120 beats a minute, beat 8 at the tenth second
    const clock: Timeline = .{ .source = .global, .quantum = 4, .beat_ns = 500_000_000, .origin_ns = 10_000_000_000, .origin_beat = 8 * units.beat };
    try testing.expectEqual(8 * units.beat, clock.beatAt(10_000_000_000));
    try testing.expectEqual(9 * units.beat, clock.beatAt(10_500_000_000));
    try testing.expectEqual(8 * units.beat + units.beat / 2, clock.beatAt(10_250_000_000));
    // a beat that has not been reached is not yet said: the beat is rounded down
    try testing.expectEqual(8 * units.beat + 999_999, clock.beatAt(10_499_999_999));
    // before the origin, and before beat 0
    try testing.expectEqual(7 * units.beat, clock.beatAt(9_500_000_000));
    try testing.expectEqual(-12 * units.beat, clock.beatAt(0));
    try testing.expectEqual(-12 * units.beat - 1, clock.beatAt(0) - 1);
}
