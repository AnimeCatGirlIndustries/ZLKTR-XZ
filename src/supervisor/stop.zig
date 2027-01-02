//! The end of a run, as plain state: what the supervisor does between an end being asked
//! (the power switch off, SIGUSR2, SIGTERM, the program given up) and the kernel being asked
//! for it. The erp controller waits for the last frame, which the kernel sends when it is asked
//! to power off; so the order here is the whole of what happens between the switch and the
//! supply going. The spec: docs/components/supervisor/spec/README.md, "How a run ends".
const std = @import("std");
const units = @import("units.zig");
const Mode = @import("mode.zig").Mode;

/// How long what is told to stop has before it is ended: from the stop's start, or from
/// when a tool was last seen changing the unit, whichever is later.
const deadline_ns: u64 = 12 * units.s;
/// How long a process sent SIGKILL is given to end: the stop then goes on without its exit,
/// and a hung program still running is kicked for only while a tool is changing the unit
/// (loop.zig).
pub const kill_wait_ns: u64 = 1 * units.s;
/// The longest a stop waits for anything, from its start. By the erp controller's firmware it
/// waits 100 s for the last frame once the power switch is off, then cuts the supply by itself
/// (on the unit a frame 93 s after the switch was still taken): the kill's wait, the writing
/// out, the unmounts and that frame have the 15 s left, which is not measured. A restart's stop
/// has the same, since the switch may go off during it.
pub const limit_ns: u64 = 85 * units.s;
/// How often a stop that waits for a tool looks whether it has ended, which nothing tells
/// the loop.
const look_ns: u64 = 250 * units.ms;

/// What a run ends in, once its stop is done.
pub const Ending = enum {
    power_off,
    restart,

    /// The end of two asked together: a power-off is never turned into a restart.
    fn with(a: Ending, b: Ending) Ending {
        return if (a == .power_off or b == .power_off) .power_off else .restart;
    }
};

/// The stop's outcome: what the run ends in, and what the stop went on without.
pub const Finish = struct {
    then: Ending,
    /// The program or a service did not end at its SIGKILL.
    running: bool = false,
    /// A tool was still changing the unit at the limit.
    changing: bool = false,

    /// What the kernel is asked for.
    pub const Call = enum {
        power_off,
        kexec,
        /// A restart with the mode's word.
        named,
        restart,
    };

    /// The calls to make, in order: each comes back only when it did not end the run, and
    /// the next is then made. `mode` is what a restart is for: one for anything but the player
    /// is the loader's to carry out, a kernel loaded or not. `loaded` is whether a kernel is
    /// loaded for a kexec: a restart for the player starts that one, but not past something of
    /// ours that still runs, which would go on under the new kernel's feet: nothing stops a core
    /// still drawing, or a write under way. Then, and after a kexec that came back, the restart
    /// is the loader's.
    pub fn calls(f: Finish, loaded: bool, mode: Mode) []const Call {
        return switch (f.then) {
            .power_off => &.{.power_off},
            .restart => if (mode != .normal)
                &.{ .named, .restart }
            else if (loaded and !f.running and !f.changing) &.{ .kexec, .restart } else &.{.restart},
        };
    }
};

pub const Stop = union(enum) {
    /// Nothing has asked for an end.
    running,
    stopping: Stopping,
    /// Everything of ours is down and the kernel has been asked for the end.
    off,

    const Stopping = struct {
        /// When the program and the services were told to stop.
        since: u64,
        /// From when the deadline counts: `since`, or the last turn a tool was seen changing
        /// the unit.
        quiet_since: u64,
        /// A tool was, at the last turn.
        changing: bool,
        /// When what still ran was sent SIGKILL.
        killed: ?u64 = null,
        then: Ending,
    };

    pub const Action = union(enum) {
        none,
        /// Tell the program and the services to stop.
        tell,
        /// Their time is over: kill what still runs, the program and the services.
        kill,
        /// A stop to restart is now a stop to power off.
        to_power_off,
        /// Sync, unmount, ask the kernel for the end.
        finish: Finish,
    };

    /// One turn of the loop. `asked` is the end asked at this turn, if any (the power
    /// switch off and SIGUSR2 a power-off, SIGTERM a restart); `running` is whether the
    /// program or a service told to stop is still there; `changing` whether a tool that
    /// changes the unit is, which is waited for and not signalled.
    pub fn step(st: *Stop, asked: ?Ending, running: bool, changing: bool, now: u64) Action {
        switch (st.*) {
            .running => {
                const then = asked orelse return .none;
                if (!running and !changing) {
                    st.* = .off;
                    return .{ .finish = .{ .then = then } };
                }
                st.* = .{ .stopping = .{ .since = now, .quiet_since = now, .changing = changing, .then = then } };
                return .tell;
            },
            .stopping => |*s| {
                const was = s.then;
                if (asked) |also| s.then = was.with(also);
                s.changing = changing;
                if (changing) s.quiet_since = now;
                const over = now >= s.since + limit_ns;
                const given_up = if (s.killed) |at| now >= at + kill_wait_ns else false;
                if ((!running or given_up) and (!changing or over)) {
                    const f: Finish = .{ .then = s.then, .running = running, .changing = changing };
                    st.* = .off;
                    return .{ .finish = f };
                }
                if (s.killed == null and now >= killDue(s.*)) {
                    s.killed = now;
                    return .kill;
                }
                return if (s.then != was) .to_power_off else .none;
            },
            .off => return .none,
        }
    }

    /// When the stop next has something to do by the clock alone. Null when it waits on
    /// nothing timed.
    pub fn nextDue(st: *const Stop) ?u64 {
        const s = switch (st.*) {
            .running, .off => return null,
            .stopping => |s| s,
        };
        const at = if (s.killed) |k| k + kill_wait_ns else killDue(s);
        if (!s.changing) return at;
        // the tool was there at the last turn, `quiet_since`: a kill's second that was over by
        // then is nothing to wait for
        return @min(s.quiet_since + look_ns, if (at > s.quiet_since) at else s.since + limit_ns);
    }
};

fn killDue(s: Stop.Stopping) u64 {
    return @min(s.quiet_since + deadline_ns, s.since + limit_ns);
}

const testing = std.testing;

test "with nothing asked nothing happens" {
    var st: Stop = .running;
    try testing.expectEqual(Stop.Action.none, st.step(null, true, false, 0));
    try testing.expect(st == .running);
}

test "an end asked: the program is told once, and its exit is the end asked" {
    for ([_]Ending{ .power_off, .restart }) |asked| {
        var st: Stop = .running;
        try testing.expectEqual(Stop.Action.tell, st.step(asked, true, false, 5 * units.s));
        try testing.expectEqual(Stop.Action.none, st.step(asked, true, false, 6 * units.s));
        // nothing asked any more changes nothing: the stop completes. (The switch back on is
        // the erp controller's: it restarts the machine itself within 0.3 s)
        try testing.expectEqual(Stop.Action.none, st.step(null, true, false, 7 * units.s));
        try testing.expectEqual(Stop.Action{ .finish = .{ .then = asked } }, st.step(null, false, false, 8 * units.s));
        try testing.expect(st == .off);
        try testing.expectEqual(Stop.Action.none, st.step(asked, false, false, 9 * units.s));
    }
}

test "a stop to restart becomes a stop to power off when one is asked, said once; a power-off never becomes a restart" {
    var st: Stop = .running;
    try testing.expectEqual(Stop.Action.tell, st.step(.restart, true, false, 0));
    try testing.expectEqual(Stop.Action.none, st.step(.restart, true, false, 1 * units.s));
    try testing.expectEqual(Stop.Action.to_power_off, st.step(.power_off, true, false, 2 * units.s));
    try testing.expectEqual(Stop.Action.none, st.step(.power_off, true, false, 3 * units.s));
    try testing.expectEqual(Stop.Action.none, st.step(.restart, true, false, 4 * units.s));
    try testing.expectEqual(Stop.Action{ .finish = .{ .then = .power_off } }, st.step(null, false, false, 5 * units.s));
    var off: Stop = .running;
    _ = off.step(.power_off, true, false, 0);
    try testing.expectEqual(Stop.Action.none, off.step(.restart, true, false, 1 * units.s));
    try testing.expectEqual(Stop.Action{ .finish = .{ .then = .power_off } }, off.step(.restart, false, false, 2 * units.s));
}

test "a program that does not exit is ended at the deadline, and the end does not wait for it for ever" {
    var st: Stop = .running;
    try testing.expectEqual(Stop.Action.tell, st.step(.restart, true, false, 0));
    try testing.expectEqual(Stop.Action.none, st.step(null, true, false, deadline_ns - 1));
    try testing.expectEqual(Stop.Action.kill, st.step(null, true, false, deadline_ns));
    try testing.expectEqual(Stop.Action.none, st.step(null, true, false, deadline_ns + kill_wait_ns - 1));
    try testing.expectEqual(Stop.Action{ .finish = .{ .then = .restart, .running = true } }, st.step(null, true, false, deadline_ns + kill_wait_ns));
}

test "a stop is due at its deadline, then at the end of the wait for an ended program" {
    var st: Stop = .running;
    try testing.expectEqual(@as(?u64, null), st.nextDue());
    _ = st.step(.power_off, true, false, 3 * units.s);
    try testing.expectEqual(@as(?u64, 3 * units.s + deadline_ns), st.nextDue());
    _ = st.step(null, true, false, 3 * units.s + deadline_ns);
    try testing.expectEqual(@as(?u64, 3 * units.s + deadline_ns + kill_wait_ns), st.nextDue());
    _ = st.step(null, false, false, 3 * units.s + deadline_ns + kill_wait_ns);
    try testing.expectEqual(@as(?u64, null), st.nextDue());
}

test "with no program there an end asked is that end at once" {
    var st: Stop = .running;
    try testing.expectEqual(Stop.Action{ .finish = .{ .then = .restart } }, st.step(.restart, false, false, 0));
}

test "a tool that changes the unit is waited for, with the program gone or never there, and its end is the stop's" {
    for ([_]bool{ true, false }) |running| {
        var st: Stop = .running;
        try testing.expectEqual(Stop.Action.tell, st.step(.power_off, running, true, 0));
        // it is looked for a quarter of a second on: nothing wakes the loop at its end
        try testing.expectEqual(@as(?u64, 250 * units.ms), st.nextDue());
        try testing.expectEqual(Stop.Action.none, st.step(null, false, true, 60 * units.s));
        try testing.expectEqual(Stop.Action{ .finish = .{ .then = .power_off } }, st.step(null, false, false, 61 * units.s));
    }
}

test "the deadline counts from when a tool was last seen: the program that started it is not ended under it" {
    var st: Stop = .running;
    _ = st.step(.restart, true, true, 0);
    try testing.expectEqual(Stop.Action.none, st.step(null, true, true, 30 * units.s));
    try testing.expectEqual(Stop.Action.none, st.step(null, true, false, 31 * units.s));
    try testing.expectEqual(@as(?u64, 30 * units.s + deadline_ns), st.nextDue());
    try testing.expectEqual(Stop.Action.none, st.step(null, true, false, 30 * units.s + deadline_ns - 1));
    try testing.expectEqual(Stop.Action.kill, st.step(null, true, false, 30 * units.s + deadline_ns));
}

test "a stop waits 85 s and no longer: what runs is then ended, and a tool still there is gone on without, said in the outcome" {
    // with nothing running
    var st: Stop = .running;
    _ = st.step(.power_off, false, true, 0);
    try testing.expectEqual(Stop.Action.none, st.step(null, false, true, limit_ns - 1));
    try testing.expectEqual(Stop.Action{ .finish = .{ .then = .power_off, .changing = true } }, st.step(null, false, true, limit_ns));
    // with the program there too: ended first, and given its second
    var both: Stop = .running;
    _ = both.step(.restart, true, true, 0);
    _ = both.step(null, true, true, limit_ns - 100 * units.ms);
    try testing.expectEqual(@as(?u64, limit_ns), both.nextDue());
    try testing.expectEqual(Stop.Action.kill, both.step(null, true, true, limit_ns));
    try testing.expectEqual(Stop.Action.none, both.step(null, true, true, limit_ns + kill_wait_ns - 1));
    try testing.expectEqual(Stop.Action{ .finish = .{ .then = .restart, .running = true, .changing = true } }, both.step(null, true, true, limit_ns + kill_wait_ns));
    // a tool gone just before the limit gives the program no more than the limit
    var late: Stop = .running;
    _ = late.step(.restart, true, true, 0);
    _ = late.step(null, true, true, 80 * units.s);
    _ = late.step(null, true, false, 81 * units.s);
    try testing.expectEqual(@as(?u64, limit_ns), late.nextDue());
}

test "a restart starts a loaded kernel, and the loader's when that comes back; never past something that still runs; a power-off is neither" {
    const Call = Finish.Call;
    try testing.expectEqualSlices(Call, &.{ .kexec, .restart }, (Finish{ .then = .restart }).calls(true, .normal));
    try testing.expectEqualSlices(Call, &.{.restart}, (Finish{ .then = .restart }).calls(false, .normal));
    try testing.expectEqualSlices(Call, &.{.restart}, (Finish{ .then = .restart, .running = true }).calls(true, .normal));
    try testing.expectEqualSlices(Call, &.{.restart}, (Finish{ .then = .restart, .changing = true }).calls(true, .normal));
    try testing.expectEqualSlices(Call, &.{.power_off}, (Finish{ .then = .power_off }).calls(true, .normal));
}

test "a restart for anything but the player is the loader's, with its word, a kernel loaded or not; a power-off has no mode" {
    const Call = Finish.Call;
    for ([_]bool{ true, false }) |loaded| {
        try testing.expectEqualSlices(Call, &.{ .named, .restart }, (Finish{ .then = .restart }).calls(loaded, .maintenance));
        try testing.expectEqualSlices(Call, &.{ .named, .restart }, (Finish{ .then = .restart, .running = true }).calls(loaded, .secondary));
        try testing.expectEqualSlices(Call, &.{.power_off}, (Finish{ .then = .power_off }).calls(loaded, .update));
    }
}

test "a tool first seen in the second after the kill is waited for as any is, with what was killed gone or still there" {
    for ([_]bool{ true, false }) |running| {
        var st: Stop = .running;
        _ = st.step(.power_off, true, false, 0);
        try testing.expectEqual(Stop.Action.kill, st.step(null, true, false, deadline_ns));
        try testing.expectEqual(Stop.Action.none, st.step(null, running, true, deadline_ns + 500 * units.ms));
        for ([_]u64{ deadline_ns + kill_wait_ns, 60 * units.s, limit_ns - 100 * units.ms }) |now| {
            try testing.expectEqual(Stop.Action.none, st.step(null, running, true, now));
            // and it is looked for again later than now, and no later than the limit
            const next = st.nextDue().?;
            try testing.expect(next > now and next <= @min(now + look_ns, limit_ns));
        }
        var over = st;
        try testing.expectEqual(Stop.Action{ .finish = .{ .then = .power_off, .running = running, .changing = true } }, over.step(null, running, true, limit_ns));
        try testing.expectEqual(Stop.Action{ .finish = .{ .then = .power_off, .running = running } }, st.step(null, running, false, limit_ns - 50 * units.ms));
    }
}
