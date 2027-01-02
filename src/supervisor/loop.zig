//! The loop, as a machine: what the supervisor decides at each turn. A turn is two
//! decisions with the starts between them, and this file holds no effect of its own:
//!
//!   begin   given the time, the program's last beat, the children that exited and, where a
//!           hung program is still there, whether a tool is changing the unit: whether the
//!           watchdog is kicked, what each exit means, and which processes are due
//!   (whoever performs the turn starts what is due: `Supervised.launch`, then `ran`)
//!   end     given the power switch, the signals PID 1 was sent and, where the turn asks, whether
//!           a tool is changing the unit: whether the stop begins or goes on and what it ends in,
//!           who is signalled, whether the panel's light is put out, and how long the loop may sleep
//!
//! The loop turns when a child exits, when PID 1 is sent a signal it takes, when the power
//! switch's key moves, and when the clock says something is due.
const std = @import("std");
const os = @import("os");
const services = @import("services.zig");
const units = @import("units.zig");
const wake = @import("wake.zig");
const Plan = @import("plan.zig").Plan;
const Stop = @import("stop.zig").Stop;
const Ending = @import("stop.zig").Ending;
const kill_wait_ns = @import("stop.zig").kill_wait_ns;
const Watchdog = @import("watchdog.zig").Watchdog;

const Supervised = services.Supervised;
const Report = services.Report;

/// The most processes a plan may have supervised.
pub const max_supervised = 8;

pub const Loop = struct {
    items: [max_supervised]Supervised = undefined,
    n: usize = 0,
    watchdog: Watchdog,
    stop: Stop = .running,
    kick_period: u64,
    /// That the kernel did not end the run was said.
    off_said: bool = false,
    /// When the hung program was sent SIGKILL, while it is still running; and whether its not
    /// ending was said.
    hung_ended: ?u64 = null,
    /// What was last said of a hung program that did not end: each change of it is said.
    hung_said: enum { nothing, kicked, not_kicked } = .nothing,
    /// That the stop waits for a tool was said.
    tool_said: bool = false,
    /// The stop has yet to ask the services that stop at SIGHUP: a shell's end hangs up its
    /// terminal, and a tool that was started there ends with it.
    hup_owed: bool = false,
    /// The program given up is a restart into the maintenance program.
    restarts_given_up: bool = false,
    /// That restart is asked for.
    given_up: bool = false,
    /// The program given up, where no restart is made of it, leaves the panel's light to be put
    /// out; and that it stays for a tool was said.
    light_owed: bool = false,
    light_said: bool = false,

    /// The loop of a plan: its services and its program, none started yet.
    pub fn init(plan: Plan) Loop {
        var l: Loop = .{
            .watchdog = .{ .timeout = plan.heartbeat_limit_s * units.s },
            .kick_period = plan.kick_period_ms * units.ms,
        };
        for (plan.steps) |step| switch (step) {
            .service, .program => |sv| {
                l.items[l.n] = .{ .service = sv, .is_program = step == .program };
                l.n += 1;
            },
            else => {},
        };
        return l;
    }

    /// Whether the kick turns on a tool: a hung program is still there `kill_wait_ns` after its
    /// SIGKILL. Only then is it found out before a turn whether a tool is changing the unit.
    pub fn outlived(l: *const Loop, now: u64) bool {
        const at = l.hung_ended orelse return false;
        return l.stop == .running and l.programPid() != null and now -| at >= kill_wait_ns;
    }

    pub const Begin = struct {
        /// Kick the watchdog. False when the kernel did not end the run, or a hung program
        /// sent SIGKILL has not ended `kill_wait_ns` later and no tool is changing the unit.
        kick: bool,
        /// The running program, hung: its beat stalled. It is sent SIGKILL, and started again
        /// as after any failure.
        kill: ?u32 = null,
        /// Which of `items` are to be started now.
        due: [max_supervised]bool,
    };

    /// The first half of a turn. `beat` is the time of the program's heartbeat, when it has
    /// one; `exits` are the children reaped since the last turn; `changing` is whether a tool is
    /// changing the unit, found out only where `outlived` asks for it.
    pub fn begin(l: *Loop, now: u64, beat: ?u64, exits: []const os.process.Ended, changing: bool, report: *Report) Begin {
        if (beat) |at| l.watchdog.beat(at);
        // while the program is being stopped its heartbeat means nothing; one that is not
        // running has not hung. Once the kernel has been asked for the end the loop is here
        // only if that call came back: the watchdog is fed no more, and resets the machine
        var kill: ?u32 = null;
        const kick = switch (l.stop) {
            .running => l.gate(now, changing, &kill, report),
            .stopping => true,
            .off => false,
        };
        if (l.stop == .off and !l.off_said) {
            l.off_said = true;
            report.say("the kernel did not end the run: the watchdog is fed no more, and resets the machine", .{});
        }
        const switching_off = l.stop != .running;
        for (exits) |exit| {
            for (l.items[0..l.n]) |*it| if (it.exited(exit, now, switching_off, report)) break;
        }
        // what restarts has the loader's picture next, so its light is left
        if (report.diagnostic() != null) {
            if (l.restarts_given_up) l.given_up = true else l.light_owed = true;
        }
        var due: [max_supervised]bool = @splat(false);
        // the machine switching off: what exits stays down, and nothing is started
        if (!switching_off) for (l.items[0..l.n], 0..) |*it, i| {
            // a run that goes on forgets its old exits
            if (it.state == .running) it.policy.onHealthy(now);
            due[i] = it.due(now);
        };
        return .{ .kick = kick, .kill = kill, .due = due };
    }

    pub const End = struct {
        action: Stop.Action,
        /// The processes signalled, and what each is sent. `tell` asks every running
        /// process to stop as its service says (`Service.asked_by`), but a shell only once
        /// no tool is at work, at whichever turn that is; `kill`, at the deadline, ends every
        /// one still running. No other action signals.
        pids: [max_supervised]u32 = undefined,
        signals: [max_supervised]services.Signal = undefined,
        n_pids: usize = 0,
        /// Put the panel's light out: the program is given up, and nothing it left on the screen
        /// answers.
        darken: bool = false,
        /// The loop sleeps until then, unless a child or the power switch wakes it.
        sleep_until: u64,

        fn send(e: *End, pid: u32, signal: services.Signal) void {
            e.pids[e.n_pids] = pid;
            e.signals[e.n_pids] = signal;
            e.n_pids += 1;
        }
    };

    /// Whether the turn's second half turns on a tool: it is a stop's, or begins one, or the
    /// panel's light is to be put out. Only then is it found out whether a tool is changing the
    /// unit.
    pub fn looksForTool(l: *const Loop, switch_off: bool, signaled: ?Ending) bool {
        return l.light_owed or switch (l.stop) {
            .running => switch_off or signaled != null or l.given_up,
            .stopping => true,
            .off => false,
        };
    }

    /// The second half of a turn, after what was due has been started. `switch_off` is the
    /// power switch's level; `signaled` is the end PID 1 was asked for by a signal since the
    /// last turn (SIGUSR2 a power-off, SIGTERM a restart), if any; `changing` is whether a
    /// tool is changing the unit, which a stop waits for, and the putting out of the panel's light:
    /// a screen that goes dark during a write asks for the switch.
    pub fn end(l: *Loop, now: u64, switch_off: bool, signaled: ?Ending, changing: bool, report: *Report) End {
        // the switch off is a power-off, whatever a signal asked; a program given up asks last
        const asked: ?Ending = if (switch_off) .power_off else signaled orelse if (l.given_up) .restart else null;
        var out: End = .{ .action = l.stop.step(asked, l.anyRunning(), changing, now), .sleep_until = 0 };
        switch (out.action) {
            .none => {},
            .tell => {
                if (switch_off)
                    report.say("the power switch is off: the program is told to stop", .{})
                else if (signaled) |by| switch (by) {
                    .power_off => report.say("USR2: the program is told to stop, then the machine powers off", .{}),
                    .restart => report.say("TERM: the program is told to stop, then the machine restarts", .{}),
                } else report.say("the program is given up: what else runs is told to stop, then the machine restarts for maintenance", .{});
                l.hup_owed = true;
                for (l.items[0..l.n]) |*it| switch (it.state) {
                    .running => |pid| if (it.service.asked_by == .term) out.send(pid, .term),
                    // from here nothing restarts
                    .pending, .held => it.state = .stopped,
                    .stopped, .failed => {},
                };
            },
            .kill => {
                report.say("what still ran at the deadline is ended: the program and every service", .{});
                for (l.items[0..l.n]) |it| switch (it.state) {
                    .running => |pid| out.send(pid, .kill),
                    else => {},
                };
                l.hup_owed = false;
            },
            .to_power_off => report.say("the stop ends in a power-off, not a restart", .{}),
            .finish => |f| {
                if (f.running) report.say("what was ended has not gone: the stop goes on without it", .{});
                if (f.changing) report.say("a tool is still changing the unit: the stop waits no longer", .{});
                switch (f.then) {
                    .power_off => report.say("stopped: the kernel is asked to power off", .{}),
                    .restart => report.say("stopped: the kernel is asked to restart", .{}),
                }
            },
        }
        if (l.stop == .stopping and l.hup_owed and !changing) {
            l.hup_owed = false;
            for (l.items[0..l.n]) |it| switch (it.state) {
                .running => |pid| if (it.service.asked_by == .hup) out.send(pid, .hup),
                else => {},
            };
        }
        if (changing and l.stop == .stopping and !l.tool_said) {
            l.tool_said = true;
            report.say("a tool is changing the unit: the stop waits for it", .{});
        }
        if (l.light_owed) {
            if (!changing) {
                l.light_owed = false;
                out.darken = true;
            } else if (!l.light_said) {
                l.light_said = true;
                report.say("a tool is changing the unit: the panel's light stays until it has ended", .{});
            }
        }
        var next: ?u64 = l.stop.nextDue();
        for (l.items[0..l.n]) |it| switch (it.state) {
            .pending => |at| next = if (next) |n| @min(n, at) else at,
            else => {},
        };
        out.sleep_until = wake.deadline(now, l.kick_period, &.{next});
        return out;
    }

    /// The gate on the watchdog while running. A program whose beat has stalled is hung: it is
    /// sent SIGKILL (into `kill`) and the kicks go on, since the supervisor is well and the
    /// program is started again; one still running `kill_wait_ns` after its SIGKILL has not
    /// ended, and the kicks stop, so the hardware watchdog resets the machine. While a tool is
    /// changing the unit they go on, since that reset would cut its write. Each change is said.
    fn gate(l: *Loop, now: u64, changing: bool, kill: *?u32, report: *Report) bool {
        const since = l.programRunningSince() orelse {
            l.hung_ended = null;
            l.hung_said = .nothing;
            return true;
        };
        if (l.watchdog.shouldKick(since, now)) return true;
        if (l.hung_ended) |at| {
            if (now -| at < kill_wait_ns) return true;
            if (changing) {
                if (l.hung_said != .kicked) {
                    l.hung_said = .kicked;
                    report.say("the hung program did not end: watchdog kicked while a tool is changing the unit", .{});
                }
                return true;
            }
            if (l.hung_said != .not_kicked) {
                l.hung_said = .not_kicked;
                report.say("the hung program did not end: watchdog not kicked", .{});
            }
            return false;
        }
        l.hung_ended = now;
        kill.* = l.programPid();
        report.say("program heartbeat stalled: the program is ended", .{});
        return true;
    }

    fn programPid(l: *const Loop) ?u32 {
        for (l.items[0..l.n]) |it| if (it.is_program) switch (it.state) {
            .running => |pid| return pid,
            else => {},
        };
        return null;
    }

    /// When the program's present run was started; null when it is not running. The run the
    /// watchdog's gate judges.
    fn programRunningSince(l: *const Loop) ?u64 {
        for (l.items[0..l.n]) |it| if (it.is_program and it.state == .running) return it.started;
        return null;
    }

    /// The program or a service still running: what the stop waits for, every process it told.
    fn anyRunning(l: *const Loop) bool {
        for (l.items[0..l.n]) |it| if (it.state == .running) return true;
        return false;
    }
};

const testing = std.testing;
const plans = @import("plan.zig");
const s = units.s;
const ms = units.ms;

/// What the performer of a turn does between the two halves, with nothing found for any
/// start and process numbers counted from 1.
const Machine = struct {
    loop: Loop,
    report: Report = .{},
    pids: u32 = 0,
    /// The end a signal asks for at the next turn, taken by it.
    signaled: ?Ending = null,
    /// A tool is changing the unit.
    changing: bool = false,

    fn turn(m: *Machine, now: u64, beat: ?u64, exits: []const os.process.Ended, switch_off: bool) Turned {
        m.report = .{};
        const begun = m.loop.begin(now, beat, exits, m.loop.outlived(now) and m.changing, &m.report);
        for (m.loop.items[0..m.loop.n], 0..) |*it, i| {
            if (!begun.due[i]) continue;
            switch (it.launch(.{}, &m.report)) {
                .held => {},
                .start => {
                    m.pids += 1;
                    it.ran(m.pids, now);
                },
            }
        }
        const signaled = m.signaled;
        m.signaled = null;
        // as the performer: a tool is looked for only where the turn asks
        const changing = m.loop.looksForTool(switch_off, signaled) and m.changing;
        return .{ .begin = begun, .end = m.loop.end(now, switch_off, signaled, changing, &m.report) };
    }

    const Turned = struct { begin: Loop.Begin, end: Loop.End };

    /// The plan's first turn at `from`, then its program failing until it is given up: that turn,
    /// and its time.
    fn giveUp(m: *Machine, from: u64) !struct { Turned, u64 } {
        var at = from;
        _ = m.turn(at, null, &.{}, false);
        for (0..5) |_| {
            const t = m.turn(at, at, &.{.{ .pid = m.pidOf("deck"), .how = .{ .killed = 11 } }}, false);
            if (m.report.diagnostic() != null) return .{ t, at };
            try testing.expect(t.end.action == .none and !t.end.darken and !m.loop.given_up);
            at += 9 * s;
            _ = m.turn(at, at, &.{}, false);
        }
        return error.TestUnexpectedResult;
    }

    fn said(m: *const Machine, text: []const u8) bool {
        for (0..m.report.n_lines) |i| if (std.mem.eql(u8, m.report.line(i), text)) return true;
        return false;
    }

    fn pidOf(m: *const Machine, name: []const u8) u32 {
        for (m.loop.items[0..m.loop.n]) |it| if (std.mem.eql(u8, it.service.name, name)) return it.state.running;
        unreachable;
    }

    /// Every process still running, exited with status 0: the exits of a turn in which the
    /// stop's wait ends.
    fn allExited(m: *const Machine, buf: *[max_supervised]os.process.Ended) []const os.process.Ended {
        var n: usize = 0;
        for (m.loop.items[0..m.loop.n]) |it| switch (it.state) {
            .running => |pid| {
                buf[n] = .{ .pid = pid, .how = .{ .exited = 0 } };
                n += 1;
            },
            else => {},
        };
        return buf[0..n];
    }
};

test "every plan's processes fit, the program marked; the first turn starts them all and kicks" {
    for (std.enums.values(plans.Kind)) |kind| {
        var m: Machine = .{ .loop = .init(plans.of(kind, false)) };
        const expected: usize = switch (kind) {
            .release => 3,
            .utility => 5,
            .recovery => 4,
        };
        try testing.expectEqual(expected, m.loop.n);
        const t = m.turn(100 * s, null, &.{}, false);
        try testing.expect(t.begin.kick);
        for (m.loop.items[0..m.loop.n], 0..) |it, i| {
            try testing.expect(t.begin.due[i]);
            try testing.expect(it.state == .running);
            try testing.expectEqual(std.mem.eql(u8, it.service.name, "deck"), it.is_program);
        }
        try testing.expectEqual(Stop.Action.none, t.end.action);
        // nothing is due by the clock: one kick period
        try testing.expectEqual(@as(u64, 102 * s), t.end.sleep_until);
        // and at the next turn nothing is due at all
        const again = m.turn(102 * s, null, &.{}, false);
        for (0..m.loop.n) |i| try testing.expect(!again.begin.due[i]);
    }
}

test "a running program whose heartbeat stalls is ended, the kicks going on; one that does not end within a second stops them; once it is not running they go on" {
    var m: Machine = .{ .loop = .init(plans.of(.release, false)) };
    const t0: u64 = 500 * s;
    _ = m.turn(t0, null, &.{}, false);
    try testing.expect(m.turn(t0 + 9 * s, null, &.{}, false).begin.kick); // its grace
    const stalled = m.turn(t0 + 11 * s, null, &.{}, false);
    try testing.expect(stalled.begin.kick);
    try testing.expectEqual(@as(?u32, m.pidOf("deck")), stalled.begin.kill);
    try testing.expect(m.said("program heartbeat stalled: the program is ended"));
    // within the second its end is waited for, kicked, and it is not sent SIGKILL again
    const waiting = m.turn(t0 + 11 * s + 500 * ms, null, &.{}, false);
    try testing.expect(waiting.begin.kick and waiting.begin.kill == null);
    // a second on and still there: the kicks stop, said once
    try testing.expect(!m.turn(t0 + 12 * s + 100 * ms, null, &.{}, false).begin.kick);
    try testing.expect(m.said("the hung program did not end: watchdog not kicked"));
    try testing.expect(!m.turn(t0 + 13 * s, null, &.{}, false).begin.kick);
    try testing.expect(!m.said("the hung program did not end: watchdog not kicked"));
    // it exits: waiting to be restarted is no hang. The gate is asked before the exit is
    // taken in, so the kicks go on from the turn after
    _ = m.turn(t0 + 24 * s, t0 + 12 * s, &.{.{ .pid = m.pidOf("deck"), .how = .{ .exited = 1 } }}, false);
    try testing.expect(m.said("deck failed; restart in 500 ms"));
    try testing.expect(m.turn(t0 + 24 * s + 100 * ms, t0 + 12 * s, &.{}, false).begin.kick);
}

test "a hung program that does not end while a tool is changing the unit: the kicks go on, and stop at the first turn with no tool at work, each change said" {
    const goes_on = "the hung program did not end: watchdog kicked while a tool is changing the unit";
    const stops = "the hung program did not end: watchdog not kicked";
    for ([_]plans.Kind{ .release, .utility }) |kind| {
        var m: Machine = .{ .loop = .init(plans.of(kind, false)), .changing = true };
        const t0: u64 = 500 * s;
        _ = m.turn(t0, null, &.{}, false);
        // the tool is nothing to a program that beats, nor to one just ended
        try testing.expect(!m.loop.outlived(t0 + 9 * s));
        try testing.expect(m.turn(t0 + 11 * s, null, &.{}, false).begin.kill != null);
        try testing.expect(!m.loop.outlived(t0 + 11 * s + 999 * ms));
        try testing.expect(m.loop.outlived(t0 + 12 * s));
        const first = m.turn(t0 + 12 * s, null, &.{}, false);
        try testing.expect(first.begin.kick and first.begin.kill == null);
        try testing.expect(m.said(goes_on) and !m.said(stops));
        try testing.expect(m.turn(t0 + 300 * s, null, &.{}, false).begin.kick);
        try testing.expect(!m.said(goes_on));
        // each change is said, so the last line is the one that holds
        for (0..2) |_| {
            m.changing = false;
            try testing.expect(!m.turn(t0 + 302 * s, null, &.{}, false).begin.kick);
            try testing.expect(m.said(stops) and !m.said(goes_on));
            m.changing = true;
            try testing.expect(m.turn(t0 + 302 * s, null, &.{}, false).begin.kick);
            try testing.expect(m.said(goes_on) and !m.said(stops));
        }
        // one that does end after all is started again, and the next hang is a hang of its own
        _ = m.turn(t0 + 303 * s, null, &.{.{ .pid = m.pidOf("deck"), .how = .{ .killed = 9 } }}, false);
        try testing.expect(!m.loop.outlived(t0 + 400 * s));
        m.changing = false;
        try testing.expect(m.turn(t0 + 304 * s, null, &.{}, false).begin.kick);
        try testing.expect(m.turn(t0 + 315 * s, null, &.{}, false).begin.kill != null);
    }
}

test "a process that exited is started again when its delay is over, and the loop sleeps until then" {
    var m: Machine = .{ .loop = .init(plans.of(.release, false)) };
    const t0: u64 = 1000 * s;
    _ = m.turn(t0, null, &.{}, false);
    const exit = m.turn(t0 + 1 * s, t0 + 1 * s, &.{.{ .pid = m.pidOf("udhcpc"), .how = .{ .exited = 1 } }}, false);
    try testing.expect(m.said("udhcpc exited with status 1"));
    try testing.expectEqual(@as(u64, t0 + 1 * s + 500 * ms), exit.end.sleep_until);
    const early = m.turn(t0 + 1 * s + 100 * ms, t0 + 1 * s, &.{}, false);
    try testing.expect(!early.begin.due[0]);
    const due = m.turn(t0 + 1 * s + 500 * ms, t0 + 1 * s, &.{}, false);
    try testing.expect(due.begin.due[0]);
    try testing.expect(m.loop.items[0].state == .running);
    try testing.expectEqual(@as(u64, t0 + 3 * s + 500 * ms), due.end.sleep_until);
}

test "the power switch off: every running process is told once; when the program and every service have exited, the power-off; nothing is started again" {
    var m: Machine = .{ .loop = .init(plans.of(.release, false)) };
    const t0: u64 = 1000 * s;
    _ = m.turn(t0, null, &.{}, false);
    const deck = m.pidOf("deck");
    const told = m.turn(t0 + 5 * s, t0 + 5 * s, &.{}, true);
    try testing.expectEqual(Stop.Action.tell, told.end.action);
    try testing.expectEqual(@as(usize, 3), told.end.n_pids);
    try testing.expect(m.said("the power switch is off: the program is told to stop"));
    // the stop's deadline is what the loop next waits for by the clock, inside a kick period
    try testing.expectEqual(@as(u64, t0 + 7 * s), told.end.sleep_until);
    // a service exits meanwhile: it stays down, and the heartbeat no longer gates the kick
    const waiting = m.turn(t0 + 6 * s, t0 + 5 * s, &.{.{ .pid = m.pidOf("udhcpc"), .how = .{ .exited = 0 } }}, true);
    try testing.expectEqual(Stop.Action.none, waiting.end.action);
    try testing.expect(waiting.end.n_pids == 0);
    try testing.expect(m.loop.items[0].state == .stopped);
    for (0..m.loop.n) |i| try testing.expect(!waiting.begin.due[i]);
    // long past the heartbeat's limit, and still kicked
    try testing.expect(m.turn(t0 + 16 * s, t0 + 5 * s, &.{}, true).begin.kick);
    // the program exits with a service still running: waited for
    var n: Machine = .{ .loop = .init(plans.of(.release, false)) };
    _ = n.turn(t0, null, &.{}, false);
    _ = n.turn(t0 + 5 * s, t0 + 5 * s, &.{}, true);
    const left = n.turn(t0 + 7 * s, t0 + 5 * s, &.{.{ .pid = deck, .how = .{ .exited = 0 } }}, false);
    try testing.expectEqual(Stop.Action.none, left.end.action);
    try testing.expect(n.said("deck exited with status 0"));
    // and then every service: the power-off
    var exits: [max_supervised]os.process.Ended = undefined;
    const off = n.turn(t0 + 8 * s, t0 + 5 * s, n.allExited(&exits), false);
    try testing.expectEqual(Stop.Action{ .finish = .{ .then = .power_off } }, off.end.action);
    try testing.expect(n.said("stopped: the kernel is asked to power off"));
    try testing.expect(off.end.n_pids == 0);
    for (0..n.loop.n) |i| try testing.expect(!off.begin.due[i]);
}

test "what does not exit is ended at the deadline, the program and every service still running, and the watchdog is kicked to the end" {
    var m: Machine = .{ .loop = .init(plans.of(.release, false)) };
    const t0: u64 = 1000 * s;
    _ = m.turn(t0, null, &.{}, false);
    const deck = m.pidOf("deck");
    _ = m.turn(t0 + 1 * s, t0 + 1 * s, &.{}, true);
    // no beat since the switch: the stop does not wait on the heartbeat
    const late = m.turn(t0 + 12 * s, t0 + 1 * s, &.{}, true);
    try testing.expect(late.begin.kick);
    try testing.expectEqual(Stop.Action.none, late.end.action);
    const ended = m.turn(t0 + 13 * s, t0 + 1 * s, &.{}, true);
    try testing.expectEqual(Stop.Action.kill, ended.end.action);
    try testing.expectEqual(@as(usize, 3), ended.end.n_pids);
    try testing.expect(std.mem.indexOfScalar(u32, ended.end.pids[0..ended.end.n_pids], deck) != null);
    try testing.expect(m.said("what still ran at the deadline is ended: the program and every service"));
    // and the power-off does not wait for it for ever
    try testing.expectEqual(@as(u64, t0 + 14 * s), ended.end.sleep_until);
    try testing.expectEqual(Stop.Action{ .finish = .{ .then = .power_off, .running = true } }, m.turn(t0 + 14 * s, t0 + 1 * s, &.{}, true).end.action);
    try testing.expect(m.said("what was ended has not gone: the stop goes on without it"));
}

test "a stop waits for a tool that is changing the unit, said once, looked for and kicked for meanwhile; its end is the restart, and at the limit the stop goes on without it" {
    const waits = "a tool is changing the unit: the stop waits for it";
    var m: Machine = .{ .loop = .init(plans.of(.release, false)), .changing = true };
    const t0: u64 = 1000 * s;
    _ = m.turn(t0, null, &.{}, false);
    // with no end asked a tool is nothing to the loop
    try testing.expect(!m.said(waits));
    m.signaled = .restart;
    try testing.expectEqual(Stop.Action.tell, m.turn(t0 + 1 * s, null, &.{}, false).end.action);
    try testing.expect(m.said(waits));
    var exits: [max_supervised]os.process.Ended = undefined;
    const alone = m.turn(t0 + 2 * s, null, m.allExited(&exits), false);
    try testing.expectEqual(Stop.Action.none, alone.end.action);
    try testing.expectEqual(t0 + 2 * s + 250 * ms, alone.end.sleep_until);
    try testing.expect(!m.said(waits));
    const later = m.turn(t0 + 60 * s, null, &.{}, false);
    try testing.expect(later.begin.kick and later.end.action == .none);
    var n = m;
    m.changing = false;
    try testing.expectEqual(Stop.Action{ .finish = .{ .then = .restart } }, m.turn(t0 + 61 * s, null, &.{}, false).end.action);
    try testing.expectEqual(Stop.Action{ .finish = .{ .then = .restart, .changing = true } }, n.turn(t0 + 86 * s, null, &.{}, false).end.action);
    try testing.expect(n.said("a tool is still changing the unit: the stop waits no longer"));
}

test "the stop asks each process as its service says: the serial shell by SIGHUP, which a shell ends at, the rest by SIGTERM; at the deadline every one by SIGKILL" {
    var m: Machine = .{ .loop = .init(plans.of(.utility, false)) };
    const t0: u64 = 1000 * s;
    _ = m.turn(t0, null, &.{}, false);
    const shell = m.pidOf("getty");
    const told = m.turn(t0 + 5 * s, t0 + 5 * s, &.{}, true);
    try testing.expectEqual(Stop.Action.tell, told.end.action);
    try testing.expectEqual(@as(usize, 5), told.end.n_pids);
    for (told.end.pids[0..told.end.n_pids], told.end.signals[0..told.end.n_pids]) |pid, sig| {
        try testing.expectEqual(if (pid == shell) services.Signal.hup else services.Signal.term, sig);
    }
    const ended = m.turn(t0 + 17 * s, t0 + 5 * s, &.{}, true);
    try testing.expectEqual(Stop.Action.kill, ended.end.action);
    for (ended.end.signals[0..ended.end.n_pids]) |sig| try testing.expectEqual(services.Signal.kill, sig);
}

test "the serial shell is asked to stop only once no tool is at work: its end would hang up the terminal a tool was started on; the rest are asked at once" {
    var m: Machine = .{ .loop = .init(plans.of(.utility, false)), .changing = true };
    const t0: u64 = 1000 * s;
    try testing.expect(!m.loop.looksForTool(false, null));
    _ = m.turn(t0, null, &.{}, false);
    try testing.expect(m.loop.looksForTool(true, null) and m.loop.looksForTool(false, .restart));
    const shell = m.pidOf("getty");
    const told = m.turn(t0 + 5 * s, null, &.{}, true);
    try testing.expectEqual(@as(usize, 4), told.end.n_pids);
    for (told.end.signals[0..told.end.n_pids]) |sig| try testing.expectEqual(services.Signal.term, sig);
    try testing.expect(m.loop.looksForTool(false, null));
    try testing.expectEqual(@as(usize, 0), m.turn(t0 + 40 * s, null, &.{}, true).end.n_pids);
    m.changing = false;
    const asked = m.turn(t0 + 41 * s, null, &.{}, true);
    try testing.expectEqualSlices(u32, &.{shell}, asked.end.pids[0..asked.end.n_pids]);
    try testing.expectEqual(services.Signal.hup, asked.end.signals[0]);
    try testing.expectEqual(@as(usize, 0), m.turn(t0 + 42 * s, null, &.{}, true).end.n_pids);
}

test "with the power switch on nothing is signalled and nothing stops" {
    var m: Machine = .{ .loop = .init(plans.of(.utility, true)) };
    for (0..5) |i| {
        const t = m.turn((100 + 2 * i) * s, (100 + 2 * i) * s, &.{}, false);
        try testing.expectEqual(Stop.Action.none, t.end.action);
        try testing.expect(t.end.n_pids == 0 and t.begin.kick);
    }
    try testing.expectEqual(@as(usize, 0), m.report.n_lines);
}

test "recovery has no program: the switch tells its services, and their exits are the power-off; the watchdog is always kicked" {
    var m: Machine = .{ .loop = .init(plans.of(.recovery, false)) };
    try testing.expect(m.turn(100 * s, null, &.{}, false).begin.kick);
    try testing.expect(m.turn(10_000 * s, null, &.{}, false).begin.kick);
    try testing.expectEqual(Stop.Action.tell, m.turn(10_002 * s, null, &.{}, true).end.action);
    var exits: [max_supervised]os.process.Ended = undefined;
    try testing.expectEqual(Stop.Action{ .finish = .{ .then = .power_off } }, m.turn(10_003 * s, null, m.allExited(&exits), true).end.action);
}

test "the program given up shows the diagnostic, and the machine stays up: the watchdog is kicked" {
    var m: Machine = .{ .loop = .init(plans.of(.release, false)) };
    _, const at = try m.giveUp(1000 * s);
    try testing.expectEqualStrings("deck failed repeatedly", m.report.diagnostic().?);
    try testing.expect(m.turn(at + 3600 * s, null, &.{}, false).begin.kick);
}

test "the program given up and not restarted: the panel's light is put out at once, and with a tool changing the unit at the first turn with none at work" {
    const stays = "a tool is changing the unit: the panel's light stays until it has ended";
    for ([_]bool{ false, true }) |changing| {
        var m: Machine = .{ .loop = .init(plans.of(.utility, false)), .changing = changing };
        const given_up, const at = try m.giveUp(1000 * s);
        try testing.expectEqual(!changing, given_up.end.darken);
        try testing.expectEqual(changing, m.said(stays));
        const next = m.turn(at + 2 * s, null, &.{}, false);
        try testing.expect(!next.end.darken and next.begin.kick and !m.said(stays));
        m.changing = false;
        try testing.expectEqual(changing, m.turn(at + 4 * s, null, &.{}, false).end.darken);
        // once, and a tool begun later changes nothing
        m.changing = true;
        try testing.expect(!m.turn(at + 6 * s, null, &.{}, false).end.darken);
        try testing.expect(!m.loop.looksForTool(false, null));
    }
    // a stop that begins meanwhile waits for the same tool, and so does the light; one that gave
    // the tool up, with the kernel's end come back, leaves it lit still
    for ([_]bool{ false, true }) |ends| {
        var m: Machine = .{ .loop = .init(plans.of(.utility, false)), .changing = true };
        _, const at = try m.giveUp(1000 * s);
        try testing.expect(!m.turn(at + 1 * s, null, &.{}, true).end.darken);
        m.changing = !ends;
        const last = m.turn(at + 100 * s, null, &.{}, true);
        try testing.expectEqual(ends, last.end.darken);
        for (0..3) |i| _ = m.turn(at + (200 + i) * s, null, &.{}, true);
        try testing.expect(m.loop.stop == .off and m.loop.light_owed == !ends);
    }
    // a restart has the loader's picture next: the light is left
    var m: Machine = .{ .loop = .init(plans.of(.release, false)) };
    m.loop.restarts_given_up = true;
    const given_up, const at = try m.giveUp(1000 * s);
    try testing.expect(!given_up.end.darken and !m.turn(at + 1 * s, null, &.{}, false).end.darken);
}

test "the power switch already off at the first turn: everything is started, then told to stop at once, and nothing is started again; their exits the power-off" {
    // a machine whose controller's first reply has the switch off raises the key before
    // anything runs. The turn's order stands: what is due is started, then the stop begins
    var m: Machine = .{ .loop = .init(plans.of(.release, false)) };
    const first = m.turn(100 * s, null, &.{}, true);
    for (0..m.loop.n) |i| try testing.expect(first.begin.due[i]);
    try testing.expectEqual(Stop.Action.tell, first.end.action);
    try testing.expectEqual(@as(usize, 3), first.end.n_pids);
    try testing.expect(m.said("the power switch is off: the program is told to stop"));
    const next = m.turn(100 * s + 100 * ms, null, &.{}, true);
    for (0..m.loop.n) |i| try testing.expect(!next.begin.due[i]);
    // its program and its services gone, the power-off
    var exits: [max_supervised]os.process.Ended = undefined;
    const off = m.turn(101 * s, null, m.allExited(&exits), true);
    try testing.expectEqual(Stop.Action{ .finish = .{ .then = .power_off } }, off.end.action);
}

test "TERM: every running process is told once, their exits the restart; USR2 or the switch meanwhile makes it a power-off" {
    var m: Machine = .{ .loop = .init(plans.of(.release, false)) };
    const t0: u64 = 1000 * s;
    _ = m.turn(t0, null, &.{}, false);
    m.signaled = .restart;
    const told = m.turn(t0 + 5 * s, t0 + 5 * s, &.{}, false);
    try testing.expectEqual(Stop.Action.tell, told.end.action);
    try testing.expectEqual(@as(usize, 3), told.end.n_pids);
    try testing.expect(m.said("TERM: the program is told to stop, then the machine restarts"));
    // nothing is started again while it stops
    const waiting = m.turn(t0 + 6 * s, t0 + 5 * s, &.{.{ .pid = m.pidOf("udhcpc"), .how = .{ .exited = 0 } }}, false);
    for (0..m.loop.n) |i| try testing.expect(!waiting.begin.due[i]);
    var exits: [max_supervised]os.process.Ended = undefined;
    const restarted = m.turn(t0 + 7 * s, t0 + 5 * s, m.allExited(&exits), false);
    try testing.expectEqual(Stop.Action{ .finish = .{ .then = .restart } }, restarted.end.action);
    try testing.expect(m.said("stopped: the kernel is asked to restart"));

    // USR2 while it stops: the end is a power-off, said once
    var n: Machine = .{ .loop = .init(plans.of(.release, false)) };
    _ = n.turn(t0, null, &.{}, false);
    n.signaled = .restart;
    _ = n.turn(t0 + 1 * s, null, &.{}, false);
    n.signaled = .power_off;
    try testing.expectEqual(Stop.Action.to_power_off, n.turn(t0 + 2 * s, null, &.{}, false).end.action);
    try testing.expect(n.said("the stop ends in a power-off, not a restart"));
    try testing.expectEqual(Stop.Action{ .finish = .{ .then = .power_off } }, n.turn(t0 + 3 * s, null, n.allExited(&exits), false).end.action);

    // and the switch off while it stops, the same
    var o: Machine = .{ .loop = .init(plans.of(.release, false)) };
    _ = o.turn(t0, null, &.{}, false);
    o.signaled = .restart;
    _ = o.turn(t0 + 1 * s, null, &.{}, false);
    try testing.expectEqual(Stop.Action.to_power_off, o.turn(t0 + 2 * s, null, &.{}, true).end.action);
}

test "USR2: the stop said as the signal's, ending in the power-off; TERM during a power-off's stop changes nothing" {
    var m: Machine = .{ .loop = .init(plans.of(.release, false)) };
    const t0: u64 = 1000 * s;
    _ = m.turn(t0, null, &.{}, false);
    m.signaled = .power_off;
    try testing.expectEqual(Stop.Action.tell, m.turn(t0 + 1 * s, null, &.{}, false).end.action);
    try testing.expect(m.said("USR2: the program is told to stop, then the machine powers off"));
    m.signaled = .restart;
    try testing.expectEqual(Stop.Action.none, m.turn(t0 + 2 * s, null, &.{}, false).end.action);
    var exits: [max_supervised]os.process.Ended = undefined;
    try testing.expectEqual(Stop.Action{ .finish = .{ .then = .power_off } }, m.turn(t0 + 3 * s, null, m.allExited(&exits), false).end.action);
}

test "the kernel asked for the end and the call came back: the watchdog is fed no more, said once, so it resets the machine" {
    var m: Machine = .{ .loop = .init(plans.of(.release, false)) };
    const t0: u64 = 1000 * s;
    _ = m.turn(t0, null, &.{}, false);
    _ = m.turn(t0 + 1 * s, t0 + 1 * s, &.{}, true);
    // everything exits: the end asked of the kernel
    var all: [max_supervised]os.process.Ended = undefined;
    try testing.expectEqual(Stop.Action{ .finish = .{ .then = .power_off } }, m.turn(t0 + 2 * s, null, m.allExited(&all), true).end.action);
    // the loop is still turning: the call came back
    const after = m.turn(t0 + 3 * s, null, &.{}, true);
    try testing.expect(!after.begin.kick);
    try testing.expect(m.said("the kernel did not end the run: the watchdog is fed no more, and resets the machine"));
    _ = m.turn(t0 + 4 * s, null, &.{}, true);
    try testing.expect(!m.said("the kernel did not end the run: the watchdog is fed no more, and resets the machine"));
}

test "the program given up, where a restart may be made of it: the services are told to stop and the machine restarts, once asked and not again; the switch off meanwhile is the power-off" {
    for ([_]bool{ false, true }) |switch_off| {
        var m: Machine = .{ .loop = .init(plans.of(.release, false)) };
        m.loop.restarts_given_up = true;
        m.changing = true;
        const given_up, const at = try m.giveUp(1000 * s);
        try testing.expect(m.loop.given_up and !given_up.end.darken);
        try testing.expectEqual(Stop.Action.tell, given_up.end.action);
        try testing.expectEqual(@as(usize, 2), given_up.end.n_pids);
        try testing.expect(m.said("the program is given up: what else runs is told to stop, then the machine restarts for maintenance"));
        try testing.expect(m.said("a tool is changing the unit: the stop waits for it"));
        m.changing = false;
        const then: Ending = if (switch_off) .power_off else .restart;
        const next: Stop.Action = if (switch_off) .to_power_off else .none;
        try testing.expectEqual(next, m.turn(at + 1 * s, null, &.{}, switch_off).end.action);
        var exits: [max_supervised]os.process.Ended = undefined;
        try testing.expectEqual(Stop.Action{ .finish = .{ .then = then } }, m.turn(at + 2 * s, null, m.allExited(&exits), false).end.action);
    }
}
