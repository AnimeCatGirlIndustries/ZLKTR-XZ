const std = @import("std");
const os = @import("os");
const uevent = os.uevent;

const testing = std.testing;

test "the socket opens, and with no event waiting the next is null" {
    const fd = try uevent.open();
    defer os.sys.close(fd);
    var buf: [uevent.max_message]u8 = undefined;
    try testing.expectEqual(@as(?uevent.Event, null), uevent.next(fd, &buf));
}
