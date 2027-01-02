//! Other programs as children of this one: one started, and one that has ended taken in.
const std = @import("std");
const sys = @import("sys.zig");

const linux = std.os.linux;

/// The status a child ends with when the program it was to become could not be run.
pub const not_run = 127;

/// Start the program at `path` as a child, with these arguments and this environment: the
/// child's process number, or null when no child could be made. A program that cannot be
/// run is a child that ends at once with status `not_run`.
///
/// The child starts with no signal blocked, whatever this process blocks to read from a
/// descriptor. Between the fork and the program it makes system calls and nothing else.
///
pub fn spawn(path: [*:0]const u8, argv: [*:null]const ?[*:0]const u8, envp: [*:null]const ?[*:0]const u8, under: Under) ?u32 {
    const pid = linux.fork();
    if (sys.failed(pid)) return null;
    if (pid == 0) {
        const none = linux.sigemptyset();
        _ = linux.sigprocmask(linux.SIG.SETMASK, &none, null);
        if (under.cgroup) |procs| {
            // "0" is the writing process itself
            const fd = linux.open(procs, .{ .ACCMODE = .WRONLY }, 0);
            if (!sys.failed(fd)) {
                _ = linux.write(@intCast(fd), "0", 1);
                _ = linux.close(@intCast(fd));
            }
        }
        if (under.own_group) _ = linux.setpgid(0, 0);
        if (under.output) |fd| _ = linux.dup2(fd, 1);
        if (under.errors) |fd| _ = linux.dup2(fd, 2);
        _ = linux.execve(path, argv, envp);
        linux.exit_group(not_run);
    }
    return @intCast(pid);
}

/// What a child is given before its program runs.
pub const Under = struct {
    /// A cgroup's `cgroup.procs`: the child joins it first, so no instruction of the program
    /// runs outside it. A join the kernel refuses leaves the child where it was, and the program
    /// runs all the same.
    cgroup: ?[*:0]const u8 = null,
    /// A process group of its own: what ends this program's ends nothing of the child.
    own_group: bool = false,
    /// What it writes to on its standard output and its standard error, in place of this
    /// program's own.
    output: ?i32 = null,
    errors: ?i32 = null,
};

/// A process held by a descriptor, readable once it has ended: it is that process for as long
/// as it is open, whoever is given its number meanwhile. Null when there is no such process.
pub fn hold(pid: u32) ?i32 {
    const rc = linux.pidfd_open(@intCast(pid), 0);
    return if (sys.failed(rc)) null else @intCast(rc);
}

/// Send the process that is held `sig`. The kernel's error: SUCCESS when it was sent.
pub fn signalHeld(held: i32, sig: linux.SIG) linux.E {
    return linux.errno(linux.pidfd_send_signal(held, sig, null, 0));
}

/// When the process `pid` was started, in the kernel's ticks since its own start: with its
/// number, which process it is. Null when there is none.
pub fn startOf(pid: u32) ?u64 {
    var path: [32]u8 = undefined;
    var text: [1024]u8 = undefined;
    return switch (sys.readFile(std.fmt.bufPrintSentinel(&path, "/proc/{d}/stat", .{pid}, 0) catch unreachable, &text)) {
        .whole => |line| startIn(line),
        .too_long, .err => null,
    };
}

/// The 22nd field of a process's `stat`: the second is its name between brackets, which may hold
/// anything, so the fields are counted from the last bracket.
fn startIn(line: []const u8) ?u64 {
    const after = (std.mem.lastIndexOfScalar(u8, line, ')') orelse return null) + 1;
    var fields = std.mem.tokenizeAny(u8, line[after..], " \n");
    for (3..22) |_| _ = fields.next() orelse return null;
    return std.fmt.parseInt(u64, fields.next() orelse return null, 10) catch null;
}

test "a process's start is its 22nd field, whatever its name holds" {
    try std.testing.expectEqual(@as(?u64, 4711), startIn("12 (a) b (c) S 1 12 12 0 -1 4194560 1 2 3 4 5 6 7 8 20 0 1 0 4711 99 1\n"));
    try std.testing.expectEqual(@as(?u64, null), startIn("12 (a) S 1 12"));
    try std.testing.expectEqual(@as(?u64, null), startIn(""));
}

/// How a child ended.
pub const Ended = struct {
    pid: u32,
    how: How,

    pub const How = union(enum) {
        /// It exited with this status.
        exited: u8,
        /// This signal ended it.
        killed: u8,
    };
};

/// One child that has ended, taken in so that the kernel forgets it. It answers at once: null
/// when no child has ended, or when there is no child at all. A caller that waits for one
/// looks again in its own time, with its own limit.
pub fn reap() ?Ended {
    while (true) {
        var status: u32 = 0;
        const rc = linux.wait4(-1, @ptrCast(&status), linux.W.NOHANG, null);
        if (linux.errno(rc) == .INTR) continue;
        if (sys.failed(rc) or rc == 0) return null;
        // a child that was only stopped has not ended
        if (linux.W.IFEXITED(status)) return .{ .pid = @intCast(rc), .how = .{ .exited = linux.W.EXITSTATUS(status) } };
        if (linux.W.IFSIGNALED(status)) return .{ .pid = @intCast(rc), .how = .{ .killed = @intCast(@backingInt(linux.W.TERMSIG(status))) } };
    }
}

/// Send the process `pid` the signal `signal`. The kernel's error: SUCCESS when it was sent.
pub fn signal(pid: u32, sig: linux.SIG) linux.E {
    return linux.errno(linux.kill(@intCast(pid), sig));
}

/// The process that started this one.
pub fn parent() u32 {
    return @intCast(linux.getppid());
}
