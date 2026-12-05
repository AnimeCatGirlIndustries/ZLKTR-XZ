//! The supervisor: PID 1 on the deck. A fixed list of duties: it brings the system up
//! (mounts, system state, the unit's identity and the network's link), starts the services
//! and the deck program, then runs the loop that gates the watchdog on the program's
//! heartbeat and restarts what exits, until an end is asked: the power switch off or SIGUSR2
//! a power-off, SIGTERM a restart (docs/components/supervisor/spec/README.md). Then the
//! program is told to stop, awaited, the sticks and the NAND's volumes unmounted, and the kernel asked
//! for the end.
//!
//! What it does is a plan's list of steps, chosen by the kernel's command line and carried
//! out here by one switch; what the loop decides is the loop's machine, carried out here a
//! turn at a time. No allocation: every buffer is fixed.
//!
//!   plan        the duties as data: each plan's list of steps, and the loop's numbers
//!   start       the start's steps carried out against the kernel
//!   wakes       what wakes the loop: a child that ended, a signal, the power switch, the clock
//!   loop        a turn of the loop as two decisions: the kick, the exits, the stop, the sleep
//!   turn        a turn carried out: what the decisions need found out, and what they say done
//!   services    a supervised process as a machine: when it is started, what its exit means
//!   backoff     when a process that exited is started again, and when it is given up
//!   watchdog    whether the watchdog is kicked: the gate on the program's heartbeat
//!   wake        how long the loop sleeps
//!   stop        the end of a run: what is done between an end asked and the kernel's
//!   cmdline     the kernel's command line: a key's value, and whether the audio core is isolated
//!   identity    the unit's Ethernet address and serial number, from the loader's environment
//!   irq         the audio interrupt and its thread, by name
const std = @import("std");
const os = @import("os");

pub const plan = @import("plan.zig");
pub const start = @import("start.zig");
pub const wakes = @import("wakes.zig");
pub const loop = @import("loop.zig");
pub const turn = @import("turn.zig");
pub const services = @import("services.zig");
pub const backoff = @import("backoff.zig");
pub const watchdog = @import("watchdog.zig");
pub const wake = @import("wake.zig");
pub const stop = @import("stop.zig");
pub const cmdline = @import("cmdline.zig");
pub const identity = @import("identity.zig");
pub const irq = @import("irq.zig");

const linux = std.os.linux;
const log = std.log.scoped(.supervisor);

/// Every line goes to the console and, once the kernel's log is open, there too.
pub const std_options: std.Options = .{ .logFn = os.log.write };

/// How long a device node a plan expects is waited for.
const expect_ns = 3 * backoff.s;

pub fn main() void {
    // /proc first, and alone: the plan's words are on the kernel's command line
    _ = start.mount(plan.proc);
    var line: [4096]u8 = undefined;
    const asked = plan.asked(start.readText("/proc/cmdline", &line));
    const duties = plan.of(asked.kind, asked.emulator);

    // the hardware watchdog, once the plan has opened it: kicked from then to the end
    var device: ?i32 = null;
    var waking: wakes = undefined;
    for (duties.steps) |step| switch (step) {
        .mount, .volume => |m| _ = start.mount(m),
        .watchdog => {
            device = os.watchdog.open();
            if (device) |fd| os.watchdog.kick(fd);
        },
        .check_isolation => |cpu| _ = start.checkIsolation(cpu),
        .write => |w| _ = start.write(w.path, w.value),
        .open_log => os.log.openKernelLog(),
        .audio_interrupt => |a| _ = start.audioInterrupt(a),
        .find_ethernet => |drivers| _ = start.findEthernet(drivers),
        .identity => |source| _ = start.applyIdentity(source),
        .link_up => |interface| _ = start.linkUp(interface),
        .expect => |node| _ = start.expect(node, expect_ns),
        .open_wakes => |switch_input| waking = wakes.open(switch_input) orelse return sitOnDiagnostic(duties, device),
        // the loop's: it starts them at its first turn
        .service, .program => {},
    };

    var machine: loop.Loop = .init(duties);
    while (true) {
        const now = os.sys.monotonicNs();
        var report: services.Report = .{};
        var ended: [turn.max_reaped]services.Exit = undefined;
        const begun = machine.begin(now, turn.lastBeat(now), turn.reap(&ended), &report);
        if (begun.kick) {
            if (device) |fd| os.watchdog.kick(fd);
        }
        turn.carryOut(&report);

        for (machine.items[0..machine.n], 0..) |*it, i| {
            if (!begun.due[i]) continue;
            var args: services.FileArgs = .{};
            var args_text: [services.args_file_max + 1]u8 = undefined;
            var binary: [services.path_max + 1]u8 = undefined;
            var said: services.Report = .{};
            switch (it.launch(turn.find(it.service, &args_text, &binary), &args, &said)) {
                .held => {},
                // one that could not be started stays due, and is tried again at the next turn
                .start => |launch| if (turn.spawn(it.service, launch.path, launch.args)) |pid| it.ran(pid, os.sys.monotonicNs()),
            }
            turn.carryOut(&said);
        }

        var last: services.Report = .{};
        const end = machine.end(now, turn.switchOff(duties.switch_level), waking.take(), &last);
        turn.carryOut(&last);
        if (end.signal) |sig| turn.signal(end.pids[0..end.n_pids], sig);
        switch (end.action) {
            .finish => |then| turn.finish(then, duties.sticks_dir, duties.volumes),
            .restart_switch_on => turn.finish(.restart, duties.sticks_dir, duties.volumes),
            .none, .tell, .end, .to_power_off => {},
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
        const nap: linux.timespec = .{ .sec = @intCast(duties.kick_period_ms / 1000), .nsec = @intCast((duties.kick_period_ms % 1000) * std.time.ns_per_ms) };
        _ = linux.nanosleep(&nap, null);
    }
}

test {
    _ = plan;
    _ = start;
    _ = wakes;
    _ = loop;
    _ = turn;
    _ = services;
    _ = backoff;
    _ = watchdog;
    _ = wake;
    _ = stop;
    _ = cmdline;
    _ = identity;
    _ = irq;
}
