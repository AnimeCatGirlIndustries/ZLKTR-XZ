//! A turn of the loop, carried out: what the loop's two decisions (loop.zig) need found out
//! beforehand and done afterwards. Each function here is one of those: the children that
//! ended, the program's last beat, what a process that is due finds, the start itself, a
//! report said and written, the signals, the power switch, and the end.
const std = @import("std");
const os = @import("os");
const kernel = @import("kernel.zig");
const plan = @import("plan.zig");
const services = @import("services.zig");
const Ending = @import("stop.zig").Ending;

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
    return os.process.spawn(path.ptr, &argv, &environment, procs.ptr) orelse {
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

/// The end: everything written out, the sticks and then the NAND's writable volumes let go,
/// and the kernel asked for the end:
/// a power-off, whose handlers send the power controller the last frame, or a restart. It
/// comes back only when the machine is still running, and says why. Each wait in it is the
/// kernel's and has no bound of its own: the watchdog, not kicked from here, ends one that
/// does not end. So each step is said as it is done, and the line that does not come says
/// where the end waits.
pub fn finish(then: Ending, sticks_dir: []const u8, volumes: []const plan.Mount) void {
    const began = os.sys.monotonicNs();
    os.sys.writeOut();
    log.info("written out in {d} ms", .{(os.sys.monotonicNs() - began) / std.time.ns_per_ms});
    unmountUnder(sticks_dir);
    letGoVolumes(volumes);
    log.info("the kernel is asked for the {t} now", .{then});
    switch (then) {
        .power_off => log.info("power off: {t}", .{os.power.powerOff()}),
        // a kernel loaded for a kexec (a controller's `kexec -l` before it asked for the restart)
        // is started in place of the loader; a kexec that comes back is a restart through the
        // loader after all
        .restart => {
            if (os.power.kexecLoaded()) {
                log.info("restart: into the loaded kernel by kexec", .{});
                log.warn("restart: the kexec came back ({t}): restarting through the loader", .{os.power.kexec()});
            }
            log.info("restart: {t}", .{os.power.restart()});
        },
    }
}

/// The kernel's list of mounts; empty, and said, when it cannot be read whole.
fn mountList(buf: *[os.mount.list_max]u8) []const u8 {
    return os.mount.list(buf) orelse {
        log.warn("the kernel's list of mounts cannot be read whole: nothing is let go of", .{});
        return "";
    };
}

/// Let go of each of these volumes that has a file system mounted on it, in the reverse of
/// their mounting: unmounted, which commits a UBIFS volume's journal. When something still
/// holds a file on it (the services are not waited for) it is made read-only where it
/// stands, which commits it too; the kernel refuses that while a file on it is open for
/// writing, and then it is left as it is, with what was written already on the flash by the
/// `sync` before. A place with nothing mounted (a unit whose NAND is not laid out) is passed
/// over unsaid.
pub fn letGoVolumes(volumes: []const plan.Mount) void {
    var text: [os.mount.list_max]u8 = undefined;
    const mounts = mountList(&text);
    var left = volumes.len;
    while (left > 0) {
        left -= 1;
        const target = volumes[left].target;
        if (!os.mount.mounted(mounts, target)) continue;
        const e = os.mount.unmount(target);
        if (e == .SUCCESS) {
            log.info("unmounted {s}", .{target});
        } else if (e == .BUSY) {
            const r = os.mount.remountReadOnly(target);
            if (r == .SUCCESS) log.warn("{s} is busy: made read-only", .{target}) else log.warn("{s} is held open for writing: left mounted, written out by the sync ({t})", .{ target, r });
        } else log.warn("unmount {s}: {t}", .{ target, e });
    }
}

/// Unmount every file system mounted under `dir` (the second field of /proc/mounts). One a
/// program still holds is made read-only where it stands, as the volumes are: what was
/// written is on the stick by the `sync` before, and the read-only remount commits the rest.
pub fn unmountUnder(dir: []const u8) void {
    var text: [os.mount.list_max]u8 = undefined;
    var each = os.mount.unmountUnder(mountList(&text), dir);
    while (each.next()) |done| {
        if (done.err == .SUCCESS) {
            log.info("unmounted {s}", .{done.place});
        } else if (done.err == .BUSY) {
            var buf: [os.mount.place_max]u8 = undefined;
            // it fitted: its unmount was tried, not refused as too long
            const z = std.fmt.bufPrintSentinel(&buf, "{s}", .{done.place}, 0) catch unreachable;
            const r = os.mount.remountReadOnly(z);
            if (r == .SUCCESS) log.warn("{s} is busy: made read-only", .{done.place}) else log.warn("{s} is held open for writing: left mounted, written out by the sync ({t})", .{ done.place, r });
        } else log.warn("unmount {s}: {t}", .{ done.place, done.err });
    }
}
