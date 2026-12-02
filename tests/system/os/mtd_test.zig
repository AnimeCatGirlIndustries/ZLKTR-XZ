const std = @import("std");
const os = @import("os");

const linux = std.os.linux;
const testing = std.testing;

test "a descriptor that is no MTD device answers none of the flash's calls" {
    const fd = os.sys.open("/dev/null", .{ .ACCMODE = .RDWR }, 0).?;
    defer os.sys.close(fd);
    try testing.expectEqual(@as(?os.mtd.Info, null), os.mtd.info(fd));
    try testing.expectEqual(@as(?bool, null), os.mtd.blockIsBad(fd, 0));
    try testing.expectEqual(linux.E.NOTTY, os.mtd.erase(fd, 0, 4096));
    try testing.expectEqual(linux.E.NOTTY, os.mtd.programRaw(fd, 0, "data", "spare"));
}
