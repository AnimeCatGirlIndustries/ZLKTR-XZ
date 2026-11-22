//! A MIDI port's clock out: what bytes are due and when, for the clock the port follows. A
//! start is sent with the tick on a bar's first beat once the clock's transport has started,
//! and a stop at once when it has stopped or the port is given another clock. Pure: the
//! timing thread writes what this says and tells it what was written.
const std = @import("std");
const midi = @import("midi.zig");
const Timeline = @import("timeline.zig").Timeline;

/// Bytes for a port, and the host time they are due.
pub const Bytes = struct {
    t_ns: u64,
    bytes: [2]u8,
    len: u8,
};

pub const Port = struct {
    state: State = .idle,
    /// The time of the last tick written.
    last_ns: u64 = 0,

    pub const State = enum {
        /// No start has been sent, or a stop has since.
        idle,
        /// A start has been sent and no stop since.
        started,
        /// A stop is owed before anything else is written.
        stop_owed,
    };

    /// The port has been given another clock, or none: a port that was sent a start is sent
    /// a stop before another clock's ticks.
    pub fn refollowed(port: *Port) void {
        if (port.state == .started) port.state = .stop_owed;
    }

    /// The followed clock's transport is not running: a port that was sent a start is owed
    /// a stop.
    pub fn clockStopped(port: *Port) void {
        if (port.state == .started) port.state = .stop_owed;
    }

    /// The next bytes after `after_ns`, and when: a stop at once when one is owed; else a
    /// tick of `clock`, the clock the port follows, with a start before the tick on a bar's
    /// first beat when the clock's transport runs and no start has been sent. Null for a
    /// port that follows no clock that exists and owes no stop.
    pub fn next(port: Port, clock: ?Timeline, after_ns: u64) ?Bytes {
        if (port.state == .stop_owed) return .{ .t_ns = after_ns, .bytes = .{ midi.byte.stop, 0 }, .len = 1 };
        const c = clock orelse return null;
        const tick = midi.nextTick(c, @max(after_ns, port.last_ns));
        const bar_ticks = @as(i64, midi.ticks_per_beat) * c.quantum;
        if (c.playing and port.state == .idle and @mod(tick.index, bar_ticks) == 0)
            return .{ .t_ns = tick.t_ns, .bytes = .{ midi.byte.start, midi.byte.clock }, .len = 2 };
        return .{ .t_ns = tick.t_ns, .bytes = .{ midi.byte.clock, 0 }, .len = 1 };
    }

    /// The bytes `next` gave were written.
    pub fn sent(port: *Port, written: Bytes) void {
        switch (written.bytes[0]) {
            midi.byte.stop => port.state = .idle,
            midi.byte.start => {
                port.state = .started;
                port.last_ns = written.t_ns;
            },
            else => port.last_ns = written.t_ns,
        }
    }
};

const testing = std.testing;

/// 120 beats a minute, four beats a bar, beat 0 at the first second.
const standing: Timeline = .{ .source = .global, .quantum = 4, .beat_ns = 500_000_000, .origin_ns = 1_000_000_000 };

test "a port that follows no clock is written nothing; one whose clock stands still in transport is written ticks and no start" {
    var port: Port = .{};
    try testing.expectEqual(@as(?Bytes, null), port.next(null, 1_000_000_000));
    var after: u64 = 1_000_000_000;
    for (0..30) |_| {
        const due = port.next(standing, after).?;
        try testing.expectEqual(@as(u8, 1), due.len);
        try testing.expectEqual(midi.byte.clock, due.bytes[0]);
        try testing.expect(due.t_ns > after);
        port.sent(due);
        after = due.t_ns;
    }
    try testing.expectEqual(Port.State.idle, port.state);
}

test "the transport starts in the middle of a bar: the start comes with the tick on the next bar's first beat, once" {
    var port: Port = .{};
    // some ticks into the first bar, the transport starts
    var after: u64 = 1_000_000_000;
    for (0..30) |_| {
        const due = port.next(standing, after).?;
        port.sent(due);
        after = due.t_ns;
    }
    var playing = standing;
    playing.playing = true;
    var started_at: ?u64 = null;
    for (0..200) |_| {
        const due = port.next(playing, after).?;
        port.sent(due);
        after = due.t_ns;
        if (due.len == 2) {
            try testing.expectEqual(midi.byte.start, due.bytes[0]);
            try testing.expectEqual(midi.byte.clock, due.bytes[1]);
            started_at = due.t_ns;
            break;
        }
    }
    // beat 4, two seconds after beat 0 at 120 beats a minute
    try testing.expectEqual(@as(?u64, 3_000_000_000), started_at);
    try testing.expectEqual(Port.State.started, port.state);
    // one start only
    try testing.expectEqual(@as(u8, 1), port.next(playing, after).?.len);
}

test "the transport stops, or the port is given another clock: a stop at once, then ticks again" {
    var playing = standing;
    playing.playing = true;
    for ([_]enum { stopped, refollowed }{ .stopped, .refollowed }) |why| {
        var port: Port = .{ .state = .started, .last_ns = 3_000_000_000 };
        switch (why) {
            .stopped => port.clockStopped(),
            .refollowed => port.refollowed(),
        }
        const after: u64 = 3_100_000_000;
        // owed even when the port now follows nothing
        const stop = port.next(null, after).?;
        try testing.expectEqual(midi.byte.stop, stop.bytes[0]);
        try testing.expectEqual(@as(u8, 1), stop.len);
        try testing.expectEqual(after, stop.t_ns);
        port.sent(stop);
        try testing.expectEqual(Port.State.idle, port.state);
        try testing.expectEqual(midi.byte.clock, port.next(standing, after).?.bytes[0]);
    }
    // a port that was never sent a start is owed no stop
    var idle: Port = .{};
    idle.clockStopped();
    idle.refollowed();
    try testing.expectEqual(Port.State.idle, idle.state);
}
