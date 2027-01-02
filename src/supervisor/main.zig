//! The supervisor: PID 1 on the deck. A fixed list of duties: it brings the system up
//! (mounts, system state, the unit's identity and the network's link), starts the services
//! and the deck program, then runs the loop that gates the watchdog on the program's
//! heartbeat and restarts what exits, until an end is asked: the power switch off or SIGUSR2
//! a power-off, SIGTERM or the release's program given up a restart
//! (docs/components/supervisor/spec/README.md). Then the program is told to stop, awaited, the
//! sticks and the NAND's volumes unmounted, and the kernel asked for the end.
//!
//! What it does is a plan's list of steps, chosen by the kernel's command line and carried
//! out here by one switch; what the loop decides is the loop's machine, carried out here a
//! turn at a time. No allocation: every buffer is fixed.
//!
//!   plan        the duties as data: each plan's list of steps, and the loop's numbers
//!   start       the start's steps carried out against the kernel
//!   kernel      the kernel's files and tasks as the steps and the turns read and write them
//!   wakes       what wakes the loop: a child that ended, a signal, the power switch, the clock
//!   loop        a turn of the loop as two decisions: the kick, the exits, the stop, the sleep
//!   turn        a turn carried out: what the decisions need found out, and what they say done
//!   services    a supervised process as a machine: when it is started, what its exit means
//!   backoff     when a process that exited is started again, and when it is given up
//!   units       the unit of time: nanoseconds of the monotonic clock
//!   watchdog    whether the watchdog is kicked: the gate on the program's heartbeat
//!   wake        how long the loop sleeps
//!   stop        the end of a run: what is done between an end asked and the kernel's
//!   mode        what a restart is for, by the word its loader reads
//!   cmdline     what the kernel's command line lacks of the audio core's isolation
//!   identity    the unit's Ethernet address and serial number, from the loader's environment
//!   irq         the audio interrupt and its thread, by name
const std = @import("std");
const os = @import("os");

pub const plan = @import("plan.zig");
pub const start = @import("start.zig");
pub const kernel = @import("kernel.zig");
pub const wakes = @import("wakes.zig");
pub const loop = @import("loop.zig");
pub const turn = @import("turn.zig");
pub const services = @import("services.zig");
pub const backoff = @import("backoff.zig");
pub const units = @import("units.zig");
pub const watchdog = @import("watchdog.zig");
pub const wake = @import("wake.zig");
pub const stop = @import("stop.zig");
pub const mode = @import("mode.zig");
pub const cmdline = @import("cmdline.zig");
pub const identity = @import("identity.zig");
pub const irq = @import("irq.zig");

/// Every line goes to the console and, once the kernel's log is open, there too.
pub const std_options: std.Options = .{ .logFn = os.log.write };

/// How long a device node a plan expects is waited for.
const expect_ns = 3 * units.s;

pub fn main() void {
    // /proc first, and alone: the plan's words are on the kernel's command line
    start.mount(plan.proc);
    var text: [os.cmdline.line_max]u8 = undefined;
    const line = os.cmdline.read(&text) orelse "";
    const asked = plan.asked(line);
    const duties = plan.of(asked.kind, asked.emulator);

    // the hardware watchdog, once the plan has opened it: kicked from then to the end
    var device: ?i32 = null;
    var waking: wakes = undefined;
    for (duties.steps) |step| switch (step) {
        .mount => |m| start.mount(m),
        .directory => |path| start.directory(path),
        .watchdog => {
            device = os.watchdog.open();
            if (device) |fd| os.watchdog.kick(fd);
        },
        .check_isolation => |cpu| start.checkIsolation(line, cpu),
        .write => |w| kernel.write(w.path, w.value),
        .open_log => os.log.openKernelLog(),
        .audio_interrupt => |a| start.audioInterrupt(a),
        .find_ethernet => |drivers| start.findEthernet(drivers),
        .identity => |source| start.applyIdentity(source),
        .link_up => |interface| start.linkUp(interface),
        .expect => |node| start.expect(node, expect_ns),
        .open_wakes => |switch_input| waking = wakes.open(switch_input) orelse return sitOnDiagnostic(duties, device),
        // the loop's: it starts them at its first turn
        .service, .program => {},
    };

    var machine: loop.Loop = .init(duties);
    if (duties.restarts_given_up) {
        var words: [256]u8 = undefined;
        machine.restarts_given_up = mode.mayFail(line, os.power.restartWords(&words));
    }
    var beats: turn.Beats = .{};
    var locks_said = false;
    while (true) {
        const now = os.sys.monotonicNs();
        var report: services.Report = .{};
        var ended: [turn.max_reaped]os.process.Ended = undefined;
        const outlived = machine.outlived(now) and turn.changing(plan.tools_lock, &locks_said);
        const begun = machine.begin(now, beats.last(now), turn.reap(&ended), outlived, &report);
        if (begun.kick) {
            if (device) |fd| os.watchdog.kick(fd);
        }
        if (begun.kill) |pid| turn.signal(&.{pid}, &.{.kill});
        turn.carryOut(&report);

        for (machine.items[0..machine.n], 0..) |*it, i| {
            if (!begun.due[i]) continue;
            var binary: [services.path_max + 1]u8 = undefined;
            var said: services.Report = .{};
            switch (it.launch(turn.find(it.service, &binary), &said)) {
                .held => {},
                // one that could not be started stays due, and is tried again at the next turn
                .start => |launch| if (turn.spawn(it.service, launch.path, launch.args)) |pid| it.ran(pid, os.sys.monotonicNs()),
            }
            turn.carryOut(&said);
        }

        var last: services.Report = .{};
        const switch_off = turn.switchOff(duties.switch_level);
        const signaled = waking.take();
        const changing = machine.looksForTool(switch_off, signaled) and turn.changing(plan.tools_lock, &locks_said);
        const end = machine.end(now, switch_off, signaled, changing, &last);
        turn.carryOut(&last);
        if (end.darken) turn.darken();
        turn.signal(end.pids[0..end.n_pids], end.signals[0..end.n_pids]);
        switch (end.action) {
            .finish => |stopped| turn.finish(stopped, machine.given_up, duties.sticks_dir, duties.volumes),
            .none, .tell, .kill, .to_power_off => {},
        }
        waking.wait(end.sleep_until);
    }
}

/// The end of a start that cannot run the loop: the diagnostic, nothing started, the
/// watchdog fed on a timer so the machine stays up to be read rather than reset.
fn sitOnDiagnostic(duties: plan.Plan, device: ?i32) void {
    turn.showDiagnostic("the supervisor cannot wait on its children: this kernel is not one of ours");
    while (true) {
        if (device) |fd| os.watchdog.kick(fd);
        os.sys.sleepNs(duties.kick_period_ms * units.ms);
    }
}

test {
    _ = plan;
    _ = start;
    _ = kernel;
    _ = wakes;
    _ = loop;
    _ = turn;
    _ = services;
    _ = backoff;
    _ = units;
    _ = watchdog;
    _ = wake;
    _ = stop;
    _ = mode;
    _ = cmdline;
    _ = identity;
    _ = irq;
}
