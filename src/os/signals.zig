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
    var set = linux.sigemptyset();
    linux.sigaddset(&set, .TERM);
    linux.sigaddset(&set, .INT);
    linux.sigaddset(&set, .USR1);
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
