//! Writes an initramfs for the emulator's machine (zig build test-deck): a cpio archive in
//! the kernel's "newc" form, uncompressed.
//!
//!   initramfs OUT ENTRY...
//!
//! An ENTRY is `PATH=FILE`, the program FILE at PATH in the archive, or `PATH:=TEXT`, a file
//! at PATH holding TEXT. The directories the first program mounts on (dev, proc, sys, tmp,
//! run) are always there, and so is every directory an entry's path lies in.
const std = @import("std");

const mount_points = [_][]const u8{ "dev", "proc", "sys", "tmp", "run" };

const directory_mode = 0o040755;
const program_mode = 0o100755;
const file_mode = 0o100644;

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(arena);
    if (args.len < 3) return error.Usage;
    const cwd = std.Io.Dir.cwd();

    var file = try cwd.createFile(io, args[1], .{});
    defer file.close(io);
    var buffer: [64 * 1024]u8 = undefined;
    var file_writer = file.writer(io, &buffer);
    const out = &file_writer.interface;

    var archive: Archive = .{ .out = out, .arena = arena };
    for (mount_points) |name| try archive.directory(name);
    for (args[2..]) |entry| {
        if (std.mem.indexOf(u8, entry, ":=")) |at| {
            try archive.parents(entry[0..at]);
            try archive.entry(entry[0..at], file_mode, entry[at + 2 ..]);
        } else if (std.mem.indexOfScalar(u8, entry, '=')) |at| {
            try archive.parents(entry[0..at]);
            try archive.entry(entry[0..at], program_mode, try cwd.readFileAlloc(io, entry[at + 1 ..], arena, .unlimited));
        } else return error.Usage;
    }
    try archive.entry("TRAILER!!!", 0, "");
    try out.flush();
}

const Archive = struct {
    out: *std.Io.Writer,
    arena: std.mem.Allocator,
    /// Bytes written, for the padding to four.
    written: usize = 0,
    /// Each entry its own inode number: the kernel takes two entries of one number for links.
    inode: u32 = 1,
    /// The directories already in the archive.
    made: std.ArrayList([]const u8) = .empty,

    /// Every directory `path` lies in, outermost first, each once.
    fn parents(self: *Archive, path: []const u8) !void {
        var at: usize = 0;
        while (std.mem.indexOfScalarPos(u8, path, at, '/')) |slash| : (at = slash + 1) {
            try self.directory(path[0..slash]);
        }
    }

    fn directory(self: *Archive, name: []const u8) !void {
        for (self.made.items) |have| if (std.mem.eql(u8, have, name)) return;
        try self.made.append(self.arena, name);
        try self.entry(name, directory_mode, "");
    }

    fn entry(self: *Archive, name: []const u8, mode: u32, data: []const u8) !void {
        // "070701", then thirteen fields of eight hexadecimal digits: inode, mode, uid, gid,
        // links, mtime, size, the device's two numbers, the node's two, the name's length
        // with its zero, and a checksum this form leaves zero
        const fields = [13]u32{ self.inode, mode, 0, 0, 1, 0, @intCast(data.len), 0, 0, 0, 0, @intCast(name.len + 1), 0 };
        try self.put("070701");
        for (fields) |field| {
            var digits: [8]u8 = undefined;
            _ = std.fmt.bufPrint(&digits, "{X:0>8}", .{field}) catch unreachable;
            try self.put(&digits);
        }
        try self.put(name);
        try self.put("\x00");
        try self.pad();
        try self.put(data);
        try self.pad();
        self.inode += 1;
    }

    fn put(self: *Archive, bytes: []const u8) !void {
        try self.out.writeAll(bytes);
        self.written += bytes.len;
    }

    fn pad(self: *Archive) !void {
        while (self.written % 4 != 0) try self.put("\x00");
    }
};
