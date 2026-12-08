const std = @import("std");
const os = @import("os");
const signals = os.signals;

const linux = std.os.linux;
const testing = std.testing;

test "a handled signal sent to the process is read from the descriptor, and then none waits" {
    const fd = try signals.open(&.{ .TERM, .USR1 });
    defer os.sys.close(fd);
    try testing.expectEqual(@as(?linux.SIG, null), signals.next(fd));
    _ = linux.kill(linux.getpid(), .USR1);
    try testing.expectEqual(@as(?linux.SIG, .USR1), signals.next(fd));
    _ = linux.kill(linux.getpid(), .TERM);
    try testing.expectEqual(@as(?linux.SIG, .TERM), signals.next(fd));
    try testing.expectEqual(@as(?linux.SIG, null), signals.next(fd));
}

test "a child that ended is a signal on the descriptor, and the child is there to take in" {
    const fd = try signals.open(&.{.CHLD});
    defer os.sys.close(fd);
    const argv = [_:null]?[*:0]const u8{"/no/such/program"};
    const envp = [_:null]?[*:0]const u8{};
    const pid = os.process.spawn("/no/such/program", &argv, &envp, null).?;
    // the signal is asked for until it has come: the child ends in its own time
    const limit = os.sys.monotonicNs() + 5 * std.time.ns_per_s;
    const got = while (os.sys.monotonicNs() < limit) {
        if (signals.next(fd)) |signal| break signal;
    } else null;
    try testing.expectEqual(@as(?linux.SIG, .CHLD), got);
    try testing.expectEqual(pid, os.process.reap().?.pid);
}
