//! A child that runs to its end with a status of its own, and one a signal ends, are met at
//! every run on the emulator, where the test init starts each test binary by these calls
//! (tests/emulator/init.zig). Here: what needs no second program.
const std = @import("std");
const os = @import("os");

const testing = std.testing;

test "with no child there is none to take in" {
    try testing.expectEqual(@as(?os.process.Ended, null), os.process.reap());
}

test "a program that cannot be run is a child that ends at once with the status for that" {
    const argv = [_:null]?[*:0]const u8{"/no/such/program"};
    const envp = [_:null]?[*:0]const u8{};
    const pid = os.process.spawn("/no/such/program", &argv, &envp, null).?;
    // it ends in its own time: looked for until it has, for no longer than five seconds
    const until = os.sys.monotonicNs() + 5 * std.time.ns_per_s;
    const ended = while (os.sys.monotonicNs() < until) {
        if (os.process.reap()) |child| break child;
        const nap: std.os.linux.timespec = .{ .sec = 0, .nsec = std.time.ns_per_ms };
        _ = std.os.linux.nanosleep(&nap, null);
    } else return error.TestUnexpectedResult;
    try testing.expectEqual(pid, ended.pid);
    try testing.expectEqual(os.process.Ended.How{ .exited = os.process.not_run }, ended.how);
    try testing.expectEqual(@as(?os.process.Ended, null), os.process.reap());
}
