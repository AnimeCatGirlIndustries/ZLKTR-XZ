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
/// With `group`, a cgroup's `cgroup.procs`, the child joins that cgroup before the program
/// runs, so no instruction of the program runs outside it; a join the kernel refuses leaves
/// the child where it was, and the program runs all the same.
pub fn spawn(path: [*:0]const u8, argv: [*:null]const ?[*:0]const u8, envp: [*:null]const ?[*:0]const u8, group: ?[*:0]const u8) ?u32 {
    const pid = linux.fork();
    if (sys.failed(pid)) return null;
    if (pid == 0) {
        const none = linux.sigemptyset();
        _ = linux.sigprocmask(linux.SIG.SETMASK, &none, null);
        if (group) |procs| {
            // "0" is the writing process itself
            const fd = linux.open(procs, .{ .ACCMODE = .WRONLY }, 0);
            if (!sys.failed(fd)) {
                _ = linux.write(@intCast(fd), "0", 1);
                _ = linux.close(@intCast(fd));
            }
        }
        _ = linux.execve(path, argv, envp);
        linux.exit_group(not_run);
    }
    return @intCast(pid);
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
