const std = @import("std");
const os = @import("os");

const linux = std.os.linux;
const testing = std.testing;

test "a file system mounted on a directory is what is seen there, and what was there is not" {
    const dir = "/tmp/os-mount-test";
    const under = dir ++ "/before";
    try testing.expect(!os.sys.failed(linux.mkdir(dir, 0o755)));
    os.sys.close(os.sys.open(under, .{ .ACCMODE = .WRONLY, .CREAT = true }, 0o644).?);
    try testing.expectEqual(linux.E.SUCCESS, os.mount.mount("tmpfs", dir, "tmpfs", .{}, "size=64k,mode=0755"));
    // the directory's own file is under the mount now
    try testing.expectEqual(@as(?i32, null), os.sys.open(under, .{ .ACCMODE = .RDONLY }, 0));
    // and what is written there is the new file system's, with the size it was given
    const fd = os.sys.open(dir ++ "/after", .{ .ACCMODE = .WRONLY, .CREAT = true }, 0o644).?;
    defer os.sys.close(fd);
    const block: [4096]u8 = @splat(0x5a);
    var wrote: usize = 0;
    for (0..32) |_| switch (os.sys.write(fd, &block)) {
        .wrote => |n| wrote += n,
        .err => |e| {
            try testing.expectEqual(linux.E.NOSPC, e);
            break;
        },
    };
    try testing.expect(wrote > 0 and wrote <= 64 * 1024);
}

test "a file system the kernel does not have, or a place that is not there, is the kernel's error" {
    try testing.expectEqual(linux.E.NODEV, os.mount.mount("none", "/tmp", "no-such-filesystem", .{}, null));
    try testing.expectEqual(linux.E.NOENT, os.mount.mount("tmpfs", "/no/such/directory", "tmpfs", .{}, null));
}

test "a mount's flags are the kernel's: what is read-only cannot be written, with the type's own options beside them" {
    const dir = "/tmp/os-mount-flags";
    try testing.expect(!os.sys.failed(linux.mkdir(dir, 0o755)));
    try testing.expectEqual(linux.E.SUCCESS, os.mount.mount("tmpfs", dir, "tmpfs", .{ .read_only = true, .nosuid = true, .nodev = true }, "mode=0755"));
    try testing.expectEqual(@as(?i32, null), os.sys.open(dir ++ "/file", .{ .ACCMODE = .WRONLY, .CREAT = true }, 0o644));
    // the kernel lists it as it was asked for
    var mounts: [8192]u8 = undefined;
    const text = os.sys.readFile("/proc/mounts", &mounts).whole;
    var lines = std.mem.splitScalar(u8, text, '\n');
    const line = while (lines.next()) |l| {
        if (std.mem.indexOf(u8, l, " " ++ dir ++ " ") != null) break l;
    } else return error.NotMounted;
    try testing.expect(std.mem.indexOf(u8, line, " ro,") != null);
    try testing.expect(std.mem.indexOf(u8, line, "nosuid") != null and std.mem.indexOf(u8, line, "nodev") != null);
    try testing.expect(std.mem.indexOf(u8, line, "mode=755") != null);
    // a flag's word given as the type's option is not one: the kernel refuses it
    try testing.expectEqual(linux.E.INVAL, os.mount.mount("tmpfs", dir, "tmpfs", .{}, "nosuid"));
}

test "a file system is unmounted only while nothing on it is held open; reading does not write when it was read where that is asked" {
    const dir = "/tmp/os-unmount-test";
    try testing.expect(!os.sys.failed(linux.mkdir(dir, 0o755)));
    try testing.expectEqual(linux.E.SUCCESS, os.mount.mount("tmpfs", dir, "tmpfs", .{ .noatime = true }, "size=64k"));
    var mounts: [8192]u8 = undefined;
    const text = os.sys.readFile("/proc/mounts", &mounts).whole;
    var lines = std.mem.splitScalar(u8, text, '\n');
    const line = while (lines.next()) |l| {
        if (std.mem.indexOf(u8, l, " " ++ dir ++ " ") != null) break l;
    } else return error.NotMounted;
    try testing.expect(std.mem.indexOf(u8, line, "noatime") != null);

    // a file held open keeps it mounted: the kernel refuses, and it is still there
    const held = os.sys.open(dir ++ "/held", .{ .ACCMODE = .WRONLY, .CREAT = true }, 0o644).?;
    try testing.expectEqual(linux.E.BUSY, os.mount.unmount(dir));
    os.sys.close(held);
    try testing.expectEqual(linux.E.SUCCESS, os.mount.unmount(dir));
    // what was written is gone with it, and there is nothing there to unmount again
    try testing.expectEqual(@as(?i32, null), os.sys.open(dir ++ "/held", .{ .ACCMODE = .RDONLY }, 0));
    try testing.expectEqual(linux.E.INVAL, os.mount.unmount(dir));
}
