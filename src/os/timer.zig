//! A time of the monotonic clock as a descriptor, readable from then on: set again it waits for
//! the new time alone, so one is enough for everything a loop waits for.
const sys = @import("sys.zig");

const linux = @import("std").os.linux;

/// Null when the kernel refuses. Its reads never wait.
pub fn open() ?i32 {
    const rc = linux.timerfd_create(.MONOTONIC, .{ .CLOEXEC = true, .NONBLOCK = true });
    return if (sys.failed(rc)) null else @intCast(rc);
}

/// Readable from `at_ns`; at once when that has passed.
pub fn set(fd: i32, at_ns: u64) void {
    // the kernel takes a time of 0 for none
    const at: linux.itimerspec = .{ .it_interval = .{ .sec = 0, .nsec = 0 }, .it_value = sys.timespec(linux.timespec, @max(at_ns, 1)) };
    _ = linux.timerfd_settime(fd, .{ .ABSTIME = true }, &at, null);
}
