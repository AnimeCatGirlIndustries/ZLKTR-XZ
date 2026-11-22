const std = @import("std");
const sys = @import("os").sys;

const linux = std.os.linux;
const testing = std.testing;

test "a file is opened, written, read back, and a path that is not there is null" {
    try testing.expectEqual(@as(?i32, null), sys.open("/nonexistent/zlktr-xz", .{ .ACCMODE = .RDONLY }, 0));

    const fd = sys.open("/dev/null", .{ .ACCMODE = .RDWR }, 0).?;
    defer sys.close(fd);
    try testing.expectEqual(sys.Write{ .wrote = 3 }, sys.write(fd, "abc"));
    var buf: [8]u8 = undefined;
    try testing.expectEqual(@as(usize, 0), sys.read(fd, &buf).bytes.len);
    // an ioctl /dev/null does not answer
    try testing.expectEqual(linux.E.NOTTY, sys.ioctl(fd, 0x5401, 0));
}

test "a shared mapping is the descriptor's bytes" {
    const fd = sys.open("/dev/zero", .{ .ACCMODE = .RDWR }, 0).?;
    defer sys.close(fd);
    const bytes = sys.mapShared(fd, 4096, 0).?;
    defer _ = linux.munmap(bytes.ptr, bytes.len);
    try testing.expectEqual(@as(u8, 0), bytes[4095]);
}

test "the monotonic clock does not go back" {
    const a = sys.monotonicNs();
    const b = sys.monotonicNs();
    try testing.expect(b >= a);
}
