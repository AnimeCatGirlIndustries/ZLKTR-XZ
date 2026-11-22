//! Writes the emulator's test initramfs (zig build test-deck): a cpio archive in the kernel's
//! "newc" form, uncompressed, holding /init, the test binaries under /tests, and the empty
//! directories the init mounts on.
//!
//!   initramfs OUT INIT TEST...
//!
//! A test's name in the archive is its file's name. `/tests.list` names them, one to a
//! line, in the order they were given: the order the init runs them in.
const std = @import("std");

const directories = [_][]const u8{ "dev", "proc", "sys", "tmp", "run", "tests" };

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

    var archive: Archive = .{ .out = out };
    for (directories) |name| try archive.entry(name, directory_mode, "");
    try archive.entry("init", program_mode, try cwd.readFileAlloc(io, args[2], arena, .unlimited));
    var list: std.ArrayList(u8) = .empty;
    for (args[3..]) |path| {
        const base = std.fs.path.basename(path);
        const name = try std.fmt.allocPrint(arena, "tests/{s}", .{base});
        try archive.entry(name, program_mode, try cwd.readFileAlloc(io, path, arena, .unlimited));
        try list.appendSlice(arena, base);
        try list.append(arena, '\n');
    }
    try archive.entry("tests.list", file_mode, list.items);
    try archive.entry("TRAILER!!!", 0, "");
    try out.flush();
}

const Archive = struct {
    out: *std.Io.Writer,
    /// Bytes written, for the padding to four.
    written: usize = 0,
    /// Each entry its own inode number: the kernel takes two entries of one number for links.
    inode: u32 = 1,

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
