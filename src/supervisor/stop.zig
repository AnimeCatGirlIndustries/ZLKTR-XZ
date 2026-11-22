//! Switching off: what the supervisor does when the power switch goes off, as plain state.
//! The power controller waits
//! for the last frame, which the kernel sends when it is asked to power off; so the order
//! here is the whole of what happens between the switch and the supply going.
const std = @import("std");
const backoff = @import("backoff.zig");

/// How long the program has from the switch to its exit before it is ended (xzii
/// supervisor/src/stop.zig:9).
const deadline_ns: u64 = 12 * backoff.s;
/// How long an ended program is waited for before the stop goes on without its exit (xzii
/// supervisor/src/stop.zig:11).
const kill_wait_ns: u64 = 1 * backoff.s;

pub const Stop = union(enum) {
    /// The switch is on.
    running,
    /// The program has been told to stop; since when, and whether it has been ended.
    stopping: struct { since: u64, ended: bool = false },
    /// Everything of ours is down and the kernel has been asked to power off.
    off,

    pub const Action = enum {
        none,
        /// Tell the program and the services to stop.
        tell,
        /// The deadline passed: end the program.
        end,
        /// Sync, unmount, ask the kernel to power off.
        power_off,
    };

    /// One turn of the loop. `switch_off` is the power switch's level; `running` is whether
    /// the program is still there.
    pub fn step(st: *Stop, switch_off: bool, running: bool, now: u64) Action {
        switch (st.*) {
            .running => {
                if (!switch_off) return .none;
                if (!running) {
                    st.* = .off;
                    return .power_off;
                }
                st.* = .{ .stopping = .{ .since = now } };
                return .tell;
            },
            .stopping => |*s| {
                if (!running or (s.ended and now >= s.since + deadline_ns + kill_wait_ns)) {
                    st.* = .off;
                    return .power_off;
                }
                if (!s.ended and now >= s.since + deadline_ns) {
                    s.ended = true;
                    return .end;
                }
                return .none;
            },
            .off => return .none,
        }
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

test "with the switch on nothing happens" {
    var st: Stop = .running;
    try testing.expectEqual(Stop.Action.none, st.step(false, true, 0));
    try testing.expect(st == .running);
}

test "the switch goes off: the program is told once, and its exit is the power-off" {
    var st: Stop = .running;
    try testing.expectEqual(Stop.Action.tell, st.step(true, true, 5 * backoff.s));
    try testing.expectEqual(Stop.Action.none, st.step(true, true, 6 * backoff.s));
    // the switch back on changes nothing: the stop completes
    try testing.expectEqual(Stop.Action.none, st.step(false, true, 7 * backoff.s));
    try testing.expectEqual(Stop.Action.power_off, st.step(false, false, 8 * backoff.s));
    try testing.expect(st == .off);
    try testing.expectEqual(Stop.Action.none, st.step(true, false, 9 * backoff.s));
}

test "a program that does not exit is ended at the deadline, and the power-off does not wait for it for ever" {
    var st: Stop = .running;
    try testing.expectEqual(Stop.Action.tell, st.step(true, true, 0));
    try testing.expectEqual(Stop.Action.none, st.step(true, true, deadline_ns - 1));
    try testing.expectEqual(Stop.Action.end, st.step(true, true, deadline_ns));
    try testing.expectEqual(Stop.Action.none, st.step(true, true, deadline_ns + kill_wait_ns - 1));
    try testing.expectEqual(Stop.Action.power_off, st.step(true, true, deadline_ns + kill_wait_ns));
}

test "a stop is due at its deadline, then at the end of the wait for an ended program" {
    var st: Stop = .running;
    try testing.expectEqual(@as(?u64, null), st.nextDue());
    _ = st.step(true, true, 3 * backoff.s);
    try testing.expectEqual(@as(?u64, 3 * backoff.s + deadline_ns), st.nextDue());
    _ = st.step(true, true, 3 * backoff.s + deadline_ns);
    try testing.expectEqual(@as(?u64, 3 * backoff.s + deadline_ns + kill_wait_ns), st.nextDue());
    _ = st.step(true, false, 3 * backoff.s + deadline_ns + kill_wait_ns);
    try testing.expectEqual(@as(?u64, null), st.nextDue());
}

test "with no program there the switch is the power-off at once" {
    var st: Stop = .running;
    try testing.expectEqual(Stop.Action.power_off, st.step(true, false, 0));
}
