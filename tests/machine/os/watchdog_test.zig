//! The hardware watchdog on the machine. A test binary of its own, the last the suite runs
//! (zbuild/tests.zig): if the hand-back at its end ever failed, the machine would reset, and
//! it must not take another binary's results with it. The runner fails a machine that reset.
const std = @import("std");
const os = @import("os");

const linux = std.os.linux;
const testing = std.testing;

/// The kernel's request for setting the watchdog's period, in seconds (WDIOC_SETTIMEOUT).
const set_timeout = os.ioctl.number(.read_write, 'W', 6, @sizeOf(c_int));

fn sleepMs(n: u32) void {
    const t: linux.timespec = .{ .sec = @intCast(n / 1000), .nsec = @intCast(@as(u64, n % 1000) * std.time.ns_per_ms) };
    _ = linux.nanosleep(&t, null);
}

test "the watchdog, opened and kicked within its period, leaves the machine running" {
    const fd = os.watchdog.open().?;
    // a period short enough for a test to outlast
    var seconds: c_int = 1;
    try testing.expectEqual(linux.E.SUCCESS, os.sys.ioctl(fd, set_timeout, @intFromPtr(&seconds)));
    try testing.expectEqual(@as(c_int, 1), seconds);
    // kicked four times a period, for longer than a period: without the kicks the machine
    // would have reset by the end of this loop
    for (0..6) |_| {
        os.watchdog.kick(fd);
        sleepMs(250);
    }
    // The supervisor never closes the watchdog. A test must hand it back, the kernel's own
    // way: the character that says the close is meant, then the close; the kernel kicks it
    // from then on. Then past its period with nobody of ours kicking: a watchdog still
    // counting would reset the machine here.
    try testing.expectEqual(os.sys.Write{ .wrote = 1 }, os.sys.write(fd, "V"));
    os.sys.close(fd);
    sleepMs(1500);
}
