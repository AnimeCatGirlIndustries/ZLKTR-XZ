const std = @import("std");
const os = @import("os");
const input = os.input;

const testing = std.testing;

test "a node that is not there has no axes, is no pointer and does not open" {
    // past every number the kernel gives an event node: it has 1,024 of them
    const n = 4_000_000_000;
    try testing.expectEqual(@as(usize, 0), input.relativeAxes(n).count());
    try testing.expect(!input.isPointer(input.relativeAxes(n)));
    try testing.expectEqual(@as(?i32, null), input.open(n));
}

test "a descriptor that is no input node takes neither the clock's call nor the levels'" {
    const fd = os.sys.open("/dev/null", .{ .ACCMODE = .RDWR }, 0).?;
    defer os.sys.close(fd);
    try testing.expect(!input.setMonotonic(fd));
    try testing.expectEqual(@as(?input.Keys, null), input.keyLevels(fd));
}
