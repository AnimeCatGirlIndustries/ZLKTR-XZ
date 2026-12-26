//! A directory's entries, as the kernel lists them (getdents64): their names, one at a time,
//! in the kernel's order, `.` and `..` passed over.
const std = @import("std");
const sys = @import("sys.zig");

const linux = std.os.linux;

const Dir = @This();

/// The kernel's limit on one entry's name (NAME_MAX).
pub const name_max = 255;

/// The bytes of the kernel's records taken at a time: a few dozen entries.
pub const records_max = 2048;

/// The directory, open; another file is opened relative to it with `openat`.
fd: i32,
records: [records_max]u8 align(@alignOf(linux.dirent64)) = undefined,
/// The records taken, and how far into them the names have been given.
got: usize = 0,
at: usize = 0,
/// The kernel refused to list more: the names given are not all of them.
cut_short: bool = false,

/// The directory at `path`, open for its entries; null when it cannot be opened.
pub fn open(path: [*:0]const u8) ?Dir {
    return .{ .fd = sys.open(path, .{ .ACCMODE = .RDONLY, .DIRECTORY = true }, 0) orelse return null };
}

pub fn close(d: *Dir) void {
    sys.close(d.fd);
}

/// The next entry's name, valid until the next call; null at the end, or when the kernel
/// refuses to list more.
pub fn next(d: *Dir) ?[:0]const u8 {
    while (true) {
        if (d.at == d.got) {
            const got = linux.getdents64(d.fd, &d.records, d.records.len);
            if (sys.failed(got)) d.cut_short = true;
            if (sys.failed(got) or got == 0) return null;
            d.got = got;
            d.at = 0;
        }
        const entry: *align(1) linux.dirent64 = @ptrCast(&d.records[d.at]);
        d.at += entry.reclen;
        const name = std.mem.sliceTo(@as([*:0]const u8, @ptrCast(&entry.name)), 0);
        if (std.mem.eql(u8, name, ".") or std.mem.eql(u8, name, "..")) continue;
        return name;
    }
}
