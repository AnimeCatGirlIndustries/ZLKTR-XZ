//! A turn of the loop, carried out: what the loop's two decisions (loop.zig) need found out
//! beforehand and done afterwards. Each function here is one of those: the children that
//! ended, the program's last beat, what a process that is due finds, the start itself, a
//! report said and written, the signals, the power switch, and the end.
const std = @import("std");
const os = @import("os");
const backoff = @import("backoff.zig");
const plan = @import("plan.zig");
const services = @import("services.zig");
const start = @import("start.zig");
const Ending = @import("stop.zig").End;

const linux = std.os.linux;
const log = std.log.scoped(.supervisor);

/// The most ended children taken in at one turn; more are taken at the next, which comes
/// at once: their signal is still waiting.
pub const max_reaped = 16;

/// The children that have ended since the last turn, into `out`.
pub fn reap(out: *[max_reaped]services.Exit) []const services.Exit {
    var n: usize = 0;
    while (n < out.len) : (n += 1) {
        const ended = os.process.reap() orelse break;
        out[n] = .{ .pid = ended.pid, .how = switch (ended.how) {
            .exited => |status| .{ .exited = status },
            .killed => |by| .{ .killed = by },
        } };
    }
    return out[0..n];
}

/// When the program last beat, as a time of the monotonic clock; null when it has not. The
/// beat is the time its heartbeat file was last written (`os.heartbeat`), which the kernel
/// keeps by the wall clock: its age is taken from that clock and counted back from `now`.
pub fn lastBeat(now: u64) ?u64 {
    var sx: linux.Statx = undefined;
    if (os.sys.failed(linux.statx(linux.AT.FDCWD, os.heartbeat.beat_path, 0, .{ .MTIME = true }, &sx))) return null;
    var real: linux.timespec = undefined;
    if (os.sys.failed(linux.clock_gettime(.REALTIME, &real))) return null;
    const wall: i128 = @as(i128, real.sec) * std.time.ns_per_s + real.nsec;
    const beat: i128 = @as(i128, sx.mtime.sec) * std.time.ns_per_s + sx.mtime.nsec;
    if (beat > wall) return now;
    return now -| @as(u64, @intCast(wall - beat));
}

/// What a process that is due finds: whether its hold file is there, its arguments file's
/// text (into `args_text`), and the binary its path file names (into `binary`) with whether
/// that can be run.
pub fn find(sv: plan.Service, args_text: *[services.args_file_max + 1]u8, binary: *[services.path_max + 1]u8) services.Found {
    var found: services.Found = .{};
    if (sv.hold_file) |path| found.held = start.exists(path);
    if (sv.args_file) |path| found.args_text = switch (os.sys.readFile(path, args_text)) {
        .whole => |text| text,
        // a file too long to take is passed on as too long, to be refused by name
        .too_long => args_text,
        .err => "",
    };
    if (sv.path_file) |path| {
        var text: [services.path_max + 2]u8 = undefined;
        if (services.namedBinary(start.readText(path, &text), binary)) |named| {
            found.binary = .{ .path = named, .executable = start.isExecutable(named) };
        }
    }
    return found;
}

/// Start a process and put it in its service's cgroup: its process number, or null when no
/// process could be made. An argument that is the plan's word for the Ethernet interface is
/// given as that interface's name.
pub fn spawn(sv: plan.Service, path: [:0]const u8, args: []const [:0]const u8) ?u32 {
    var argv: [services.max_args + 2:null]?[*:0]const u8 = @splat(null);
    argv[0] = path.ptr;
    for (args[0..@min(args.len, services.max_args)], 1..) |arg, i| argv[i] = start.interface(arg).ptr;
    const pid = os.process.spawn(path.ptr, &argv, &start.environment) orelse {
        log.warn("spawn {s}: no process could be made", .{sv.name});
        return null;
    };
    var group: [96]u8 = undefined;
    var number: [12]u8 = undefined;
    _ = start.write(
        std.fmt.bufPrint(&group, "/sys/fs/cgroup/{s}/cgroup.procs", .{sv.cgroup}) catch unreachable,
        std.fmt.bufPrint(&number, "{d}", .{pid}) catch unreachable,
    );
    return pid;
}

/// A report of the machine's, carried out: its lines said, how a process ended written to
/// its exit file, the diagnostic shown.
pub fn carryOut(report: *const services.Report) void {
    for (0..report.n_lines) |i| log.info("{s}", .{report.line(i)});
    for (report.files[0..report.n_files]) |*file| _ = start.write(file.path, file.value());
    if (report.diagnostic()) |text| showDiagnostic(text);
    if (report.left_out != 0) log.warn("{d} of this turn's lines, writes or diagnostics did not fit its report and were left out", .{report.left_out});
}

/// The panel is the program's; with the program gone, the console is what is left.
pub fn showDiagnostic(text: []const u8) void {
    log.info("DIAGNOSTIC: {s}", .{text});
}

/// The power switch's level reads `off`. A file that cannot be read is not `off`.
pub fn switchOff(level: [:0]const u8) bool {
    var buf: [16]u8 = undefined;
    return std.mem.startsWith(u8, start.readText(level, &buf), "off");
}

/// Send each of these processes the signal.
pub fn signal(pids: []const u32, sig: services.Signal) void {
    for (pids) |pid| _ = os.process.signal(pid, switch (sig) {
        .term => .TERM,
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
pub fn finish(then: Ending, sticks_dir: []const u8, volumes: []const [:0]const u8) void {
    const began = os.sys.monotonicNs();
    os.sys.writeOut();
    log.info("written out in {d} ms", .{(os.sys.monotonicNs() - began) / std.time.ns_per_ms});
    unmountUnder(sticks_dir);
    letGoVolumes(volumes);
    log.info("the kernel is asked for the {t} now", .{then});
    switch (then) {
        .power_off => log.info("power off: {t}", .{os.power.powerOff()}),
        .restart => log.info("restart: {t}", .{os.power.restart()}),
    }
}

/// Let go of each of these places that has a file system mounted on it, in order: unmounted,
/// which commits a UBIFS volume's journal. When something still holds a file on it (the
/// services are not waited for) it is made read-only where it stands, which commits it too;
/// the kernel refuses that while a file on it is open for writing, and then it is left as it
/// is, with what was written already on the flash by the `sync` before. A place with nothing
/// mounted (a unit whose NAND is not laid out) is passed over unsaid.
pub fn letGoVolumes(targets: []const [:0]const u8) void {
    var text: [4096]u8 = undefined;
    const mounts = start.readText("/proc/mounts", &text);
    for (targets) |target| {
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

/// Unmount every file system mounted under `dir` (the second field of /proc/mounts).
pub fn unmountUnder(dir: []const u8) void {
    var text: [4096]u8 = undefined;
    var mounted = os.mount.under(start.readText("/proc/mounts", &text), dir);
    while (mounted.next()) |target| {
        var buf: [192]u8 = undefined;
        const z = std.fmt.bufPrintSentinel(&buf, "{s}", .{target}, 0) catch continue;
        const e = os.mount.unmount(z);
        if (e == .SUCCESS) log.info("unmounted {s}", .{target}) else log.warn("unmount {s}: {t}", .{ target, e });
    }
}
