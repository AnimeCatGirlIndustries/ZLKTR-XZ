//! The kernel's lock on a file (`flock`), held by an open of it and gone with that open,
//! however its process ends: taken, and looked for without being tried.
const std = @import("std");
const sys = @import("sys.zig");

const linux = std.os.linux;

/// The most of the kernel's list of locks read: about sixty of them.
const list_max = 4096;

/// Take the lock of the file that is open at `fd`, not waiting for it. False when another open
/// has it.
pub fn take(fd: i32) bool {
    // LOCK_EX and LOCK_NB, which the standard library does not have (asm-generic/fcntl.h)
    return !sys.failed(linux.flock(fd, 2 | 4));
}

pub const Look = union(enum) {
    free,
    /// By the process of this number; 0 for one that has none here.
    held: u32,
    /// The list could not be read, or is longer than what is read of it and has no lock on the
    /// file there.
    unknown,
};

/// Whether anyone has the lock on the file at `path`, by the kernel's list of locks: trying
/// it would refuse, for that instant, a program that takes it. Free when there is no such file.
/// Reading the list makes every other taker of a lock on the machine wait.
pub fn look(path: [*:0]const u8) Look {
    var sx: linux.Statx = undefined;
    if (sys.failed(linux.statx(linux.AT.FDCWD, path, 0, .{ .INO = true }, &sx))) return .free;
    const file: File = .{ .major = sx.dev_major, .minor = sx.dev_minor, .inode = sx.ino };
    var buf: [list_max]u8 = undefined;
    return switch (sys.readFile("/proc/locks", &buf)) {
        .whole => |list| if (listed(list, file)) |by| .{ .held = by } else .free,
        .too_long => if (listed(&buf, file)) |by| .{ .held = by } else .unknown,
        .err => .unknown,
    };
}

const File = struct { major: u32, minor: u32, inode: u64 };

/// Who holds a `flock` on this file, by the text of /proc/locks. A line a lock: its
/// number, its kind, two words more, the holder's process, and the file as its device's two
/// numbers in hexadecimal and its inode in decimal (`1: FLOCK  ADVISORY  WRITE 71 00:15:9 0
/// EOF`). One that is waited for has `->` before its kind, and is not held.
fn listed(list: []const u8, file: File) ?u32 {
    var buf: [48]u8 = undefined;
    const name = std.fmt.bufPrint(&buf, "{x:0>2}:{x:0>2}:{d}", .{ file.major, file.minor, file.inode }) catch unreachable;
    var lines = std.mem.tokenizeScalar(u8, list, '\n');
    while (lines.next()) |line| {
        var words = std.mem.tokenizeScalar(u8, line, ' ');
        _ = words.next() orelse continue;
        if (!std.mem.eql(u8, words.next() orelse continue, "FLOCK")) continue;
        for (0..2) |_| _ = words.next();
        const by = words.next() orelse continue;
        if (std.mem.eql(u8, words.next() orelse continue, name)) return std.fmt.parseInt(u32, by, 10) catch 0;
    }
    return null;
}

const testing = std.testing;

test "a file's lock and its holder are found in the kernel's list by its device and inode: another file's, another kind's and one only waited for are not it" {
    const list =
        \\1: POSIX  ADVISORY  WRITE 60 00:15:9 0 EOF
        \\2: FLOCK  ADVISORY  WRITE 71 00:15:12 0 EOF
        \\2: -> FLOCK  ADVISORY  WRITE 72 00:15:13 0 EOF
        \\3: FLOCK  ADVISORY  WRITE 73 b3:1a:4096 0 EOF
        \\
    ;
    try testing.expectEqual(@as(?u32, 71), listed(list, .{ .major = 0, .minor = 0x15, .inode = 12 }));
    try testing.expectEqual(@as(?u32, 73), listed(list, .{ .major = 0xb3, .minor = 0x1a, .inode = 4096 }));
    for ([_]File{
        .{ .major = 0, .minor = 0x15, .inode = 9 },
        .{ .major = 0, .minor = 0x15, .inode = 13 },
        .{ .major = 0, .minor = 0x15, .inode = 1 },
        .{ .major = 1, .minor = 0x15, .inode = 12 },
    }) |file| try testing.expect(listed(list, file) == null);
    try testing.expect(listed("", .{ .major = 0, .minor = 0x15, .inode = 12 }) == null);
}
