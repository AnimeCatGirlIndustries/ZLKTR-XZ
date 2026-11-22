const std = @import("std");
const os = @import("os");

const linux = std.os.linux;
const testing = std.testing;

test "an interface that is down is given an address, and the kernel then says it has it" {
    // an address of the test's own: locally administered, one station's
    try testing.expectEqual(linux.E.SUCCESS, os.net.setAddress("eth0", .{ 0x02, 0x58, 0x5a, 0x00, 0x00, 0x01 }));
    var buf: [32]u8 = undefined;
    try testing.expectEqualStrings("02:58:5a:00:00:01\n", os.sys.readFile("/sys/class/net/eth0/address", &buf).whole);
}

test "an interface that is not there, or a name none can have, is an error" {
    try testing.expectEqual(linux.E.NODEV, os.net.setAddress("nosuch0", .{ 0x02, 0, 0, 0, 0, 1 }));
    try testing.expectEqual(linux.E.NAMETOOLONG, os.net.setAddress("a-name-too-long-for-an-interface", .{ 0x02, 0, 0, 0, 0, 1 }));
}
