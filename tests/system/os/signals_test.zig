const std = @import("std");
const os = @import("os");
const signals = os.signals;

const linux = std.os.linux;
const testing = std.testing;

test "a handled signal sent to the process is read from the descriptor, and then none waits" {
    const fd = try signals.open();
    defer os.sys.close(fd);
    try testing.expectEqual(@as(?signals.Signal, null), signals.next(fd));
    _ = linux.kill(linux.getpid(), .USR1);
    try testing.expectEqual(@as(?signals.Signal, .stats), signals.next(fd));
    _ = linux.kill(linux.getpid(), .TERM);
    try testing.expectEqual(@as(?signals.Signal, .stop), signals.next(fd));
    try testing.expectEqual(@as(?signals.Signal, null), signals.next(fd));
}
