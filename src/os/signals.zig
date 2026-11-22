//! Signals as a descriptor. A program blocks the signals it handles before it starts any
//! thread, so every thread inherits the mask, and reads them from a signalfd in its event
//! thread's ring like every other event. There is no signal handler.
const std = @import("std");
const sys = @import("sys.zig");

const linux = std.os.linux;

/// Block `handled` for this thread and those it starts, and return the descriptor they
/// arrive on.
pub fn open(handled: []const linux.SIG) error{ SignalMask, SignalFd }!i32 {
    var set = linux.sigemptyset();
    for (handled) |signal| linux.sigaddset(&set, signal);
    if (sys.failed(linux.sigprocmask(linux.SIG.BLOCK, &set, null))) return error.SignalMask;
    const rc = linux.signalfd(-1, &set, linux.SFD.NONBLOCK | linux.SFD.CLOEXEC);
    if (sys.failed(rc)) return error.SignalFd;
    return @intCast(rc);
}

/// The next waiting signal, or null when none waits. Several of one signal waiting are one.
pub fn next(fd: i32) ?linux.SIG {
    var info: linux.signalfd_siginfo = undefined;
    return switch (sys.read(fd, std.mem.asBytes(&info))) {
        .bytes => |got| if (got.len == @sizeOf(linux.signalfd_siginfo)) @fromBackingInt(@intCast(info.signo)) else null,
        .err => null,
    };
}
