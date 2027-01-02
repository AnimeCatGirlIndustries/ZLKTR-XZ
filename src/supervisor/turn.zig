//! A turn of the loop, carried out: what the loop's two decisions (loop.zig) need found out
//! beforehand and done afterwards. Each function here is one of those: the children that
//! ended, the program's last beat, what a process that is due finds, the start itself, a
//! report said and written, the signals, the power switch, and the end; and `Turns` is a turn's
//! two halves made of them.
const std = @import("std");
const os = @import("os");
const board = @import("board");
const kernel = @import("kernel.zig");
const plan = @import("plan.zig");
const modes = @import("mode.zig");
const services = @import("services.zig");
const Loop = @import("loop.zig").Loop;
const Ending = @import("stop.zig").Ending;
const Finish = @import("stop.zig").Finish;

const log = std.log.scoped(.supervisor);

/// The most ended children taken in at one turn; more are taken at the next, which comes
/// at once: their signal is still waiting.
pub const max_reaped = 16;

/// The children that have ended since the last turn, into `out`.
pub fn reap(out: *[max_reaped]os.process.Ended) []const os.process.Ended {
    var n: usize = 0;
    while (n < out.len) : (n += 1) out[n] = os.process.reap() orelse break;
    return out[0..n];
}

/// The program's beats, timed by the monotonic clock: a beat is a change of the heartbeat
/// file's stamp (`os.heartbeat.stamp`), seen at a turn and timed then, so a wall clock set
/// back or forward neither hides a hung program nor ages a live one. A beat is seen at the
/// turn after it, a turn being at most `kick_period_ms` apart.
pub const Beats = struct {
    stamp: ?i128 = null,
    at: ?u64 = null,

    /// When the program last beat, as a time of the monotonic clock; null when it has not.
    pub fn last(self: *Beats, now: u64) ?u64 {
        const stamp = os.heartbeat.stamp() orelse return self.at;
        if (self.stamp != stamp) {
            self.stamp = stamp;
            self.at = now;
        }
        return self.at;
    }
};

/// The loop's turns as they are carried out: what each half needs is found out, decided by the
/// machine, and done.
pub const Turns = struct {
    machine: Loop,
    /// The hardware watchdog, when it could be opened.
    watchdog: ?i32,
    /// Where the power switch's level is read.
    switch_level: [:0]const u8,
    /// The lock of the tools that change the unit.
    lock: [*:0]const u8,
    lock_unknown_said: bool = false,
    beats: Beats = .{},

    /// The first half, and the starts of what is due: whether the watchdog was to be kicked.
    pub fn begin(t: *Turns, now: u64) bool {
        var report: services.Report = .{};
        var ended: [max_reaped]os.process.Ended = undefined;
        const tool = t.machine.outlived(now) and changing(t.lock, &t.lock_unknown_said);
        const begun = t.machine.begin(now, t.beats.last(now), reap(&ended), tool, &report);
        if (begun.kick) {
            if (t.watchdog) |fd| os.watchdog.kick(fd);
        }
        if (begun.kill) |pid| signal(&.{pid}, &.{.kill});
        carryOut(&report);

        for (t.machine.items[0..t.machine.n], 0..) |*it, i| {
            if (!begun.due[i]) continue;
            var binary: [services.path_max + 1]u8 = undefined;
            var said: services.Report = .{};
            switch (it.launch(find(it.service, &binary), &said)) {
                .held => {},
                // one that could not be started stays due, and is tried again at the next turn
                .start => |launch| if (spawn(it.service, launch.path, launch.args)) |pid| it.ran(pid, os.sys.monotonicNs()),
            }
            carryOut(&said);
        }
        return begun.kick;
    }

    /// The second half, `signaled` the end a signal asked since the last turn. What the stop ends
    /// in, and the sleep, are left to the caller.
    pub fn end(t: *Turns, now: u64, signaled: ?Ending) Loop.End {
        var report: services.Report = .{};
        const switch_off = switchOff(t.switch_level);
        const tool = t.machine.looksForTool(switch_off, signaled) and changing(t.lock, &t.lock_unknown_said);
        const ending = t.machine.end(now, switch_off, signaled, tool, &report);
        carryOut(&report);
        if (ending.darken) darken();
        signal(ending.pids[0..ending.n_pids], ending.signals[0..ending.n_pids]);
        return ending;
    }
};

/// What a process that is due finds: whether its hold file is there, and the binary its
/// path file names (into `binary`) with whether that can be run.
pub fn find(sv: plan.Service, binary: *[services.path_max + 1]u8) services.Found {
    var found: services.Found = .{};
    if (sv.hold_file) |path| found.held = os.sys.exists(path);
    if (sv.path_file) |path| {
        var text: [services.path_max + 2]u8 = undefined;
        if (services.namedBinary(kernel.readText(path, &text), binary)) |named| {
            found.binary = .{ .path = named, .executable = os.sys.isExecutable(named) };
        }
    }
    return found;
}

/// What a started program is told of where programs are: the first program starts with no
/// environment of its own.
pub const environment = [_:null]?[*:0]const u8{"PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"};

/// Start a process in its service's cgroup, which it joins before it runs: its process
/// number, or null when no process could be made. An argument that is the plan's word for the Ethernet interface is
/// given as that interface's name.
pub fn spawn(sv: plan.Service, path: [:0]const u8, args: []const [:0]const u8) ?u32 {
    std.debug.assert(args.len <= plan.max_args);
    var argv: [plan.max_args + 2:null]?[*:0]const u8 = @splat(null);
    argv[0] = path.ptr;
    for (args, 1..) |arg, i| argv[i] = kernel.interface(arg).ptr;
    var group: [kernel.path_max]u8 = undefined;
    const procs = std.fmt.bufPrintSentinel(&group, "/sys/fs/cgroup/{s}/cgroup.procs", .{sv.cgroup}, 0) catch unreachable;
    return os.process.spawn(path.ptr, &argv, &environment, .{ .cgroup = procs.ptr }) orelse {
        log.warn("spawn {s}: no process could be made", .{sv.name});
        return null;
    };
}

/// A report of the machine's, carried out: its lines said, how a process ended written to
/// its exit file, the diagnostic shown.
pub fn carryOut(report: *const services.Report) void {
    for (0..report.n_lines) |i| log.info("{s}", .{report.line(i)});
    for (report.files[0..report.n_files]) |*file| kernel.write(file.path, file.value());
    if (report.diagnostic()) |text| showDiagnostic(text);
    if (report.left_out != 0) log.warn("{d} of this turn's lines, writes or diagnostics did not fit its report and were left out", .{report.left_out});
}

/// The panel is the program's; with the program gone, the console is what is left.
pub fn showDiagnostic(text: []const u8) void {
    log.info("DIAGNOSTIC: {s}", .{text});
}

/// The panel's light put out: the kernel keeps the last picture of a program that is gone, and
/// one that is not started again would leave a screen that looks alive and answers nothing.
fn darken() void {
    log.info("the panel's light is put out: its program is not started again", .{});
    kernel.write(board.panel.light.path, "0");
}

/// The longest level read from the power switch's file: `on` or `off`.
const level_max = 16;

/// The power switch's level reads `off`. A file that cannot be read is not `off`.
pub fn switchOff(level: [:0]const u8) bool {
    var buf: [level_max]u8 = undefined;
    return std.mem.startsWith(u8, kernel.readText(level, &buf), "off");
}

/// Send each of these processes its signal.
pub fn signal(pids: []const u32, signals: []const services.Signal) void {
    for (pids, signals) |pid, sig| _ = os.process.signal(pid, switch (sig) {
        .term => .TERM,
        .hup => .HUP,
        .kill => .KILL,
    });
}

/// Whether a tool that changes the unit is at work, by the lock each holds. A list of locks that
/// does not say is said, once in `unknown_said`, and no tool is waited for.
pub fn changing(lock: [*:0]const u8, unknown_said: *bool) bool {
    switch (os.flock.look(lock)) {
        .free => return false,
        .held => return true,
        .unknown => {
            if (!unknown_said.*) log.warn("the kernel's list of locks cannot be read whole: no tool is waited for", .{});
            unknown_said.* = true;
            return false;
        },
    }
}

/// The end: everything written out, the sticks and then the NAND's writable volumes let go,
/// and the kernel asked for what the stop ends in (`Finish.calls`): a power-off, whose handlers
/// send the erp controller the last frame, or a restart. A restart is for what its asker's file
/// says (`modes.ofRestart`, for `given_up`, the program given up); it goes into a kernel loaded
/// for a kexec (a controller's `kexec -l` before it asked) or through the loader. It comes back
/// only when the machine is still running, and says why. Each wait in it is the kernel's and has
/// no bound of its own: the watchdog, not kicked from here, ends one that does not end. So each
/// step is said as it is done, and the line that does not come says where the end waits.
pub fn finish(stopped: Finish, given_up: bool, sticks_dir: []const u8, volumes: []const plan.Mount) void {
    const began = os.sys.monotonicNs();
    os.sys.writeOut();
    log.info("written out in {d} ms", .{(os.sys.monotonicNs() - began) / std.time.ns_per_ms});
    unmountUnder(sticks_dir);
    letGoVolumes(volumes);
    log.info("the kernel is asked for the {t} now", .{stopped.then});
    const loaded = os.power.kexecLoaded();
    // a tool may have begun while the writing out took its time
    var last = stopped;
    if (loaded and !last.changing) last.changing = os.flock.look(plan.tools_lock) == .held;
    const mode = if (stopped.then == .power_off) .normal else modes.ofRestart(given_up, restartMode(os.power.restart_mode_path));
    const calls = last.calls(loaded, mode);
    if (loaded and calls[0] == .restart) log.warn("restart: through the loader, not into the loaded kernel: something still runs", .{});
    for (calls) |call| switch (call) {
        .power_off => log.info("power off: {t}", .{os.power.powerOff()}),
        .kexec => {
            log.info("restart: into the loaded kernel by kexec", .{});
            log.warn("restart: the kexec came back ({t}): restarting through the loader", .{os.power.kexec()});
        },
        .named => {
            var buf: [256]u8 = undefined;
            log.info("restart: for {s}, through the loader", .{mode.word()});
            if (!modes.known(mode, os.power.restartWords(&buf))) log.warn("restart: this kernel has no word for {s}: the loader starts the player", .{mode.word()});
            log.warn("restart: {t}", .{os.power.restartWith(mode.word())});
        },
        .restart => log.info("restart: {t}", .{os.power.restart()}),
    };
}

/// What the restart asked is for, by the file its asker left: the player with no file, and
/// with one that names no mode, which is said.
pub fn restartMode(path: [:0]const u8) modes.Mode {
    var buf: [64]u8 = undefined;
    const text = switch (os.sys.readFile(path, &buf)) {
        .whole => |text| text,
        .too_long => "",
        .err => return .normal,
    };
    return modes.named(text) orelse {
        log.warn("restart: {s} names no mode: for the player", .{path});
        return .normal;
    };
}

/// The kernel's list of mounts; empty, and said, when it cannot be read whole.
fn mountList(buf: *[os.mount.list_max]u8) []const u8 {
    return os.mount.list(buf) orelse {
        log.warn("the kernel's list of mounts cannot be read whole: nothing is let go of", .{});
        return "";
    };
}

/// Let go of each of these volumes that has a file system mounted on it, in the reverse of
/// their mounting (`letGo`, which for a UBIFS volume commits its journal). A place with
/// nothing mounted (a unit whose NAND is not laid out) is passed over unsaid.
pub fn letGoVolumes(volumes: []const plan.Mount) void {
    var text: [os.mount.list_max]u8 = undefined;
    const mounts = mountList(&text);
    var left = volumes.len;
    while (left > 0) {
        left -= 1;
        if (os.mount.mounted(mounts, volumes[left].target)) letGo(volumes[left].target);
    }
}

/// Let go of every file system mounted under `dir` (the second field of /proc/mounts), in
/// the list's order.
pub fn unmountUnder(dir: []const u8) void {
    var text: [os.mount.list_max]u8 = undefined;
    var places = os.mount.under(mountList(&text), dir);
    while (places.next()) |place| {
        var buf: [256]u8 = undefined;
        const z = std.fmt.bufPrintSentinel(&buf, "{s}", .{place}, 0) catch {
            log.warn("unmount {s}: {t}", .{ place, std.os.linux.E.NAMETOOLONG });
            continue;
        };
        letGo(z);
    }
}

/// Unmount the file system at `place`. When something still holds a file on it (a program
/// that outlived its kill) it is made read-only where it stands, which commits what was
/// written; the kernel refuses that while a file on it is open for writing, and then it is
/// left as it is, with what was written already on the flash or the stick by the `sync`
/// before.
fn letGo(place: [*:0]const u8) void {
    switch (os.mount.unmount(place)) {
        .SUCCESS => log.info("unmounted {s}", .{place}),
        .BUSY => switch (os.mount.remountReadOnly(place)) {
            .SUCCESS => log.warn("{s} is busy: made read-only", .{place}),
            else => |e| log.warn("{s} is held open for writing: left mounted, written out by the sync ({t})", .{ place, e }),
        },
        else => |e| log.warn("unmount {s}: {t}", .{ place, e }),
    }
}
