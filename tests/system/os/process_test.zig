//! A child that runs to its end with a status of its own, and one a signal ends, are met at
//! every run on the emulator, where the test init starts each test binary by these calls
//! (tests/emulator/init.zig). Here: what needs no second program.
const std = @import("std");
const os = @import("os");

const testing = std.testing;

test "with no child there is none to take in, waited for or not" {
    try testing.expectEqual(@as(?os.process.Ended, null), os.process.reap(.look));
    try testing.expectEqual(@as(?os.process.Ended, null), os.process.reap(.wait));
}

test "a program that cannot be run is a child that ends at once with the status for that" {
    const argv = [_:null]?[*:0]const u8{"/no/such/program"};
    const envp = [_:null]?[*:0]const u8{};
    const pid = os.process.spawn("/no/such/program", &argv, &envp).?;
    const ended = os.process.reap(.wait).?;
    try testing.expectEqual(pid, ended.pid);
    try testing.expectEqual(os.process.Ended.How{ .exited = os.process.not_run }, ended.how);
    try testing.expectEqual(@as(?os.process.Ended, null), os.process.reap(.look));
}
