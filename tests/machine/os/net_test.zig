const std = @import("std");
const os = @import("os");

const linux = std.os.linux;
const testing = std.testing;

test "the loopback interface, which the kernel makes down, is brought up; one that is not there is an error" {
    var buf: [16]u8 = undefined;
    const before = std.mem.trimEnd(u8, os.sys.readFile("/sys/class/net/lo/flags", &buf).whole, "\n");
    try testing.expectEqual(@as(u32, 0), try std.fmt.parseInt(u32, before[2..], 16) & 1);
    try testing.expectEqual(linux.E.SUCCESS, os.net.bringUp("lo"));
    const after = std.mem.trimEnd(u8, os.sys.readFile("/sys/class/net/lo/flags", &buf).whole, "\n");
    try testing.expectEqual(@as(u32, 1), try std.fmt.parseInt(u32, after[2..], 16) & 1);
    // up already: the same answer
    try testing.expectEqual(linux.E.SUCCESS, os.net.bringUp("lo"));
    try testing.expectEqual(linux.E.NODEV, os.net.bringUp("nosuch0"));
    try testing.expectEqual(linux.E.NAMETOOLONG, os.net.bringUp("a-name-too-long-for-an-interface"));
}
