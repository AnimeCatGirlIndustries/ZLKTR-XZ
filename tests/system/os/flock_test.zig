const std = @import("std");
const os = @import("os");

const linux = std.os.linux;
const testing = std.testing;

test "a file is locked while an open of it has the lock, and looking says by whom and does not make the file" {
    // a file system in RAM where there is one: a container's own root may name a file's
    // device one way to who asks and another in the list of locks
    const dir = if (os.sys.exists("/dev/shm")) "/dev/shm" else "/tmp";
    var buf: [64]u8 = undefined;
    const path = try std.fmt.bufPrintSentinel(&buf, "{s}/zlktr-flock-{d}", .{ dir, linux.getpid() }, 0);
    defer _ = os.sys.unlink(path);
    try testing.expectEqual(.free, os.flock.look(path));
    try testing.expect(!os.sys.exists(path));
    const fd = os.sys.open(path, .{ .ACCMODE = .RDWR, .CREAT = true }, 0o600).?;
    try testing.expectEqual(.free, os.flock.look(path));
    // LOCK_EX (Linux include/uapi/asm-generic/fcntl.h)
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.flock(fd, 2)));
    try testing.expectEqual(@as(u32, @intCast(linux.getpid())), os.flock.look(path).held);
    os.sys.close(fd);
    try testing.expectEqual(.free, os.flock.look(path));
}
