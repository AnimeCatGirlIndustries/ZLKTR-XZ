//! Signals as a descriptor. The program blocks the signals it handles before it starts any
//! thread, so every thread inherits the mask, and reads them from a signalfd in its event
//! thread's ring like every other event. There is no signal handler.
//!
//!   SIGTERM, SIGINT   a requested stop
//!   SIGUSR1           write the counters out
const std = @import("std");
const sys = @import("sys.zig");

const linux = std.os.linux;

pub const Signal = enum { stop, stats };

/// Block the handled signals for this thread and those it starts, and return the
/// descriptor they arrive on.
pub fn open() error{ SignalMask, SignalFd }!i32 {
    const set = handled();
    if (sys.failed(linux.sigprocmask(linux.SIG.BLOCK, &set, null))) return error.SignalMask;
    const rc = linux.signalfd(-1, &set, linux.SFD.NONBLOCK | linux.SFD.CLOEXEC);
    if (sys.failed(rc)) return error.SignalFd;
    return @intCast(rc);
}

/// The next waiting signal, or null when none waits.
pub fn next(fd: i32) ?Signal {
    var info: linux.signalfd_siginfo = undefined;
    return switch (sys.read(fd, std.mem.asBytes(&info))) {
        .bytes => |got| if (got.len != @sizeOf(linux.signalfd_siginfo)) null else if (info.signo == @backingInt(linux.SIG.USR1)) .stats else .stop,
        .err => null,
    };
}

fn handled() linux.sigset_t {
    var set = linux.sigemptyset();
    linux.sigaddset(&set, .TERM);
    linux.sigaddset(&set, .INT);
    linux.sigaddset(&set, .USR1);
    return set;
}

const testing = std.testing;

test "a handled signal sent to the process is read from the descriptor, and then none waits" {
    const fd = try open();
    defer {
        sys.close(fd);
        const set = handled();
        _ = linux.sigprocmask(linux.SIG.UNBLOCK, &set, null);
    }
    try testing.expectEqual(@as(?Signal, null), next(fd));
    _ = linux.kill(linux.getpid(), .USR1);
    try testing.expectEqual(@as(?Signal, .stats), next(fd));
    _ = linux.kill(linux.getpid(), .TERM);
    try testing.expectEqual(@as(?Signal, .stop), next(fd));
    try testing.expectEqual(@as(?Signal, null), next(fd));
}
