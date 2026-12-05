//! The end of a run, as plain state: what the supervisor does between an end being asked
//! (the power switch off, SIGUSR2, SIGTERM) and the kernel being asked for it. The power
//! controller waits for the last frame, which the kernel sends when it is asked to power
//! off; so the order here is the whole of what happens between the switch and the supply
//! going. The spec: docs/components/supervisor/spec/README.md, "How a run ends".
const std = @import("std");
const backoff = @import("backoff.zig");

/// How long the program has from the switch to its exit before it is ended (xzii
/// supervisor/src/stop.zig:9).
const deadline_ns: u64 = 12 * backoff.s;
/// How long an ended program is waited for before the stop goes on without its exit (xzii
/// supervisor/src/stop.zig:11).
const kill_wait_ns: u64 = 1 * backoff.s;

/// What a run ends in, once its stop is done.
pub const End = enum { power_off, restart };

/// What asked the end: the power switch off, SIGUSR2 (a power-off), SIGTERM (a restart).
pub const Asked = enum {
    switch_off,
    power_off,
    restart,

    /// The end of two asked together: a power-off asked by a signal is never turned into
    /// anything else; the switch off wins over a restart.
    fn with(a: Asked, b: Asked) Asked {
        if (a == .power_off or b == .power_off) return .power_off;
        if (a == .switch_off or b == .switch_off) return .switch_off;
        return .restart;
    }
};

pub const Stop = union(enum) {
    /// Nothing has asked for an end.
    running,
    /// The program has been told to stop; since when, whether it has been ended, and what
    /// the run ends in.
    stopping: struct { since: u64, ended: bool = false, then: Asked },
    /// Everything of ours is down and the kernel has been asked for the end.
    off,

    pub const Action = union(enum) {
        none,
        /// Tell the program and the services to stop.
        tell,
        /// The deadline passed: end the program.
        end,
        /// A stop to restart is now a stop to power off.
        to_power_off,
        /// Sync, unmount, ask the kernel for the end.
        finish: End,
        /// The same, a restart: the stop was asked by the switch, and the switch reads on
        /// again at its end. The power controller obeys a power-down whatever the switch
        /// says and then stays down until the switch is cycled (its firmware, as the kernel's
        /// project reads it), so a power-off here would leave the unit dead with its switch
        /// on: the switch flicked off and back on is a restart.
        restart_switch_on,
    };

    /// One turn of the loop. `asked` is the end asked at this turn, if any: the switch off
    /// while its level reads off, or a signal's; `running` is whether the program is still
    /// there.
    pub fn step(st: *Stop, asked: ?Asked, running: bool, now: u64) Action {
        switch (st.*) {
            .running => {
                const then = asked orelse return .none;
                if (!running) {
                    st.* = .off;
                    return finished(then, asked);
                }
                st.* = .{ .stopping = .{ .since = now, .then = then } };
                return .tell;
            },
            .stopping => |*s| {
                const was = s.then;
                if (asked) |also| s.then = was.with(also);
                if (!running or (s.ended and now >= s.since + deadline_ns + kill_wait_ns)) {
                    const then = s.then;
                    st.* = .off;
                    return finished(then, asked);
                }
                if (!s.ended and now >= s.since + deadline_ns) {
                    s.ended = true;
                    return .end;
                }
                return if (s.then == .power_off and was != .power_off) .to_power_off else if (s.then == .switch_off and was == .restart) .to_power_off else .none;
            },
            .off => return .none,
        }
    }

    /// The end the stop finishes in: a stop asked by the switch is a power-off while the
    /// switch still reads off at this turn, and a restart when it reads on again.
    fn finished(then: Asked, now_asked: ?Asked) Action {
        return switch (then) {
            .power_off => .{ .finish = .power_off },
            .restart => .{ .finish = .restart },
            .switch_off => if (now_asked == .switch_off) .{ .finish = .power_off } else .restart_switch_on,
        };
    }

    /// When the stop next has something to do by the clock alone: the deadline, then the
    /// end of the wait for an ended program. Null when it waits on nothing timed.
    pub fn nextDue(st: *const Stop) ?u64 {
        return switch (st.*) {
            .running, .off => null,
            .stopping => |s| s.since + deadline_ns + if (s.ended) kill_wait_ns else 0,
        };
    }
};

const testing = std.testing;

test "with nothing asked nothing happens" {
    var st: Stop = .running;
    try testing.expectEqual(Stop.Action.none, st.step(null, true, 0));
    try testing.expect(st == .running);
}

test "an end asked by a signal: the program is told once, and its exit is the end asked" {
    for ([_]struct { Asked, End }{ .{ .power_off, .power_off }, .{ .restart, .restart } }) |pair| {
        var st: Stop = .running;
        try testing.expectEqual(Stop.Action.tell, st.step(pair[0], true, 5 * backoff.s));
        try testing.expectEqual(Stop.Action.none, st.step(pair[0], true, 6 * backoff.s));
        try testing.expectEqual(Stop.Action.none, st.step(null, true, 7 * backoff.s));
        try testing.expectEqual(Stop.Action{ .finish = pair[1] }, st.step(null, false, 8 * backoff.s));
        try testing.expect(st == .off);
        try testing.expectEqual(Stop.Action.none, st.step(pair[0], false, 9 * backoff.s));
    }
}

test "the switch off: a power-off while it still reads off at the end, a restart when it reads on again" {
    var off: Stop = .running;
    try testing.expectEqual(Stop.Action.tell, off.step(.switch_off, true, 0));
    try testing.expectEqual(Stop.Action.none, off.step(.switch_off, true, 1 * backoff.s));
    try testing.expectEqual(Stop.Action{ .finish = .power_off }, off.step(.switch_off, false, 2 * backoff.s));

    var back: Stop = .running;
    try testing.expectEqual(Stop.Action.tell, back.step(.switch_off, true, 0));
    // the switch back on: nothing asked any more, the stop goes on
    try testing.expectEqual(Stop.Action.none, back.step(null, true, 1 * backoff.s));
    try testing.expectEqual(Stop.Action.restart_switch_on, back.step(null, false, 2 * backoff.s));
    try testing.expect(back == .off);

    // the switch off with no program running: a power-off at once
    var idle: Stop = .running;
    try testing.expectEqual(Stop.Action{ .finish = .power_off }, idle.step(.switch_off, false, 0));
    // SIGUSR2's power-off stays a power-off with the switch on
    var usr2: Stop = .running;
    _ = usr2.step(.power_off, true, 0);
    try testing.expectEqual(Stop.Action{ .finish = .power_off }, usr2.step(null, false, 1 * backoff.s));
}

test "a stop to restart becomes a stop to power off when one is asked, said once; a power-off never becomes a restart" {
    var st: Stop = .running;
    try testing.expectEqual(Stop.Action.tell, st.step(.restart, true, 0));
    try testing.expectEqual(Stop.Action.none, st.step(.restart, true, 1 * backoff.s));
    try testing.expectEqual(Stop.Action.to_power_off, st.step(.power_off, true, 2 * backoff.s));
    try testing.expectEqual(Stop.Action.none, st.step(.power_off, true, 3 * backoff.s));
    try testing.expectEqual(Stop.Action.none, st.step(.restart, true, 4 * backoff.s));
    try testing.expectEqual(Stop.Action{ .finish = .power_off }, st.step(null, false, 5 * backoff.s));
    var off: Stop = .running;
    _ = off.step(.power_off, true, 0);
    try testing.expectEqual(Stop.Action.none, off.step(.restart, true, 1 * backoff.s));
    try testing.expectEqual(Stop.Action{ .finish = .power_off }, off.step(.restart, false, 2 * backoff.s));
}

test "a program that does not exit is ended at the deadline, and the end does not wait for it for ever" {
    var st: Stop = .running;
    try testing.expectEqual(Stop.Action.tell, st.step(.restart, true, 0));
    try testing.expectEqual(Stop.Action.none, st.step(null, true, deadline_ns - 1));
    try testing.expectEqual(Stop.Action.end, st.step(null, true, deadline_ns));
    try testing.expectEqual(Stop.Action.none, st.step(null, true, deadline_ns + kill_wait_ns - 1));
    try testing.expectEqual(Stop.Action{ .finish = .restart }, st.step(null, true, deadline_ns + kill_wait_ns));
}

test "a stop is due at its deadline, then at the end of the wait for an ended program" {
    var st: Stop = .running;
    try testing.expectEqual(@as(?u64, null), st.nextDue());
    _ = st.step(.power_off, true, 3 * backoff.s);
    try testing.expectEqual(@as(?u64, 3 * backoff.s + deadline_ns), st.nextDue());
    _ = st.step(null, true, 3 * backoff.s + deadline_ns);
    try testing.expectEqual(@as(?u64, 3 * backoff.s + deadline_ns + kill_wait_ns), st.nextDue());
    _ = st.step(null, false, 3 * backoff.s + deadline_ns + kill_wait_ns);
    try testing.expectEqual(@as(?u64, null), st.nextDue());
}

test "with no program there an end asked is that end at once" {
    var st: Stop = .running;
    try testing.expectEqual(Stop.Action{ .finish = .restart }, st.step(.restart, false, 0));
}
