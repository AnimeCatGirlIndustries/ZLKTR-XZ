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

test "the devices of a class are told to say again that they were added; a class that is not there is null" {
    try testing.expectEqual(@as(?u32, null), uevent.replay("/sys/class/no-such-class"));
    // every machine these run on has the class; where its devices may not be written to
    // (a container), none is told, and that is a count too
    try testing.expect(uevent.replay("/sys/class/block") != null);
}
