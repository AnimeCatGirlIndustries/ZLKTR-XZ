//! A root image's archive made the same bytes at every making (zbuild/root.zig): the
//! kernel's cpio form, "newc", as an archiver wrote it from a tree, with what the archiver
//! took from the file system it ran on, and not from the tree, set here.
//!
//! An entry is "070701", thirteen fields of eight hexadecimal digits (inode, mode, owner,
//! group, links, modification time, size, the device's two numbers, the node's two, the
//! name's length with its zero, a checksum this form leaves zero), the name and its zero,
//! padded to four, then the data, padded to four. The last entry is named `TRAILER!!!`;
//! what follows it is zeros, to the archiver's block.
//!
//! Set in every entry: the inode number, given in the archive's order from 1, so that
//! entries that were one file (a hard link) keep one number between them; the device's
//! numbers, 0; the modification time, 0; the owner and the group, 0, root's, which owns
//! everything in a root here; the checksum, 0. The trailer's inode number is 0. Nothing else
//! is changed: the names and their order, the modes, the links' counts, the nodes' numbers
//! and the data are the archiver's.
const std = @import("std");

const magic = "070701";
const header_bytes = 110;
const trailer = "TRAILER!!!";

/// The fields, by their place in the header.
const Field = enum(u4) { inode, mode, uid, gid, links, mtime, size, dev_major, dev_minor, node_major, node_minor, name_size, check };

pub const Error = error{ NotNewc, Truncated, NotZerosAfter, OutOfMemory };

/// `archive` with every entry's fields set as this file's head says, in place. Returns the
/// number of entries, the trailer not counted.
pub fn normalize(arena: std.mem.Allocator, archive: []u8) Error!usize {
    // each file the archiver saw, by its device and inode, to the number given it here
    var given: std.AutoHashMapUnmanaged([3]u32, u32) = .empty;
    var at: usize = 0;
    var entries: usize = 0;
    while (true) {
        if (archive.len - at < header_bytes) return error.Truncated;
        const header = archive[at..][0..header_bytes];
        if (!std.mem.eql(u8, header[0..magic.len], magic)) return error.NotNewc;
        const name_size = try get(header, .name_size);
        const size = try get(header, .size);
        const name_end = at + header_bytes + name_size;
        if (name_size == 0 or name_end > archive.len) return error.Truncated;
        const name = archive[at + header_bytes .. name_end - 1];
        const data_at = std.mem.alignForward(usize, name_end, 4);
        const next = std.mem.alignForward(usize, data_at + size, 4);
        if (next > archive.len) return error.Truncated;

        const is_trailer = std.mem.eql(u8, name, trailer);
        const inode: u32 = if (is_trailer) 0 else inode: {
            const seen = try given.getOrPut(arena, .{ try get(header, .dev_major), try get(header, .dev_minor), try get(header, .inode) });
            if (!seen.found_existing) seen.value_ptr.* = @intCast(given.count());
            break :inode seen.value_ptr.*;
        };
        set(header, .inode, inode);
        for ([_]Field{ .dev_major, .dev_minor, .mtime, .uid, .gid, .check }) |field| set(header, field, 0);
        at = next;
        if (is_trailer) break;
        entries += 1;
    }
    for (archive[at..]) |byte| if (byte != 0) return error.NotZerosAfter;
    return entries;
}

fn get(header: *const [header_bytes]u8, field: Field) Error!u32 {
    const from = magic.len + 8 * @as(usize, @backingInt(field));
    return std.fmt.parseInt(u32, header[from..][0..8], 16) catch error.NotNewc;
}

fn set(header: *[header_bytes]u8, field: Field, value: u32) void {
    const from = magic.len + 8 * @as(usize, @backingInt(field));
    _ = std.fmt.bufPrint(header[from..][0..8], "{X:0>8}", .{value}) catch unreachable;
}

const testing = std.testing;

/// An entry as an archiver writes it: the fields given by name, the rest as a file system
/// on some machine would have them.
fn entry(list: *std.ArrayList(u8), name: []const u8, fields: struct { inode: u32, mode: u32 = 0o100644, links: u32 = 1, dev_minor: u32 = 0x2c, mtime: u32 = 0x6750_0000, uid: u32 = 0 }, data: []const u8) !void {
    const values = [13]u32{ fields.inode, fields.mode, fields.uid, 0, fields.links, fields.mtime, @intCast(data.len), 0, fields.dev_minor, 0, 0, @intCast(name.len + 1), 0 };
    try list.appendSlice(testing.allocator, magic);
    for (values) |value| try list.print(testing.allocator, "{X:0>8}", .{value});
    try list.appendSlice(testing.allocator, name);
    try list.append(testing.allocator, 0);
    while (list.items.len % 4 != 0) try list.append(testing.allocator, 0);
    try list.appendSlice(testing.allocator, data);
    while (list.items.len % 4 != 0) try list.append(testing.allocator, 0);
}

/// One tree as two archivers on two machines write it: the same names, modes and data, other
/// inode numbers, device numbers and times. `bin/sh` and `bin/sh2` are one file.
fn tree(list: *std.ArrayList(u8), machine: u32) !void {
    try entry(list, "bin", .{ .inode = 900 + machine, .mode = 0o40755, .links = 2, .dev_minor = machine, .mtime = machine }, "");
    try entry(list, "bin/sh", .{ .inode = 77 * machine, .mode = 0o100755, .links = 2, .dev_minor = machine, .uid = machine }, "");
    try entry(list, "bin/sh2", .{ .inode = 77 * machine, .mode = 0o100755, .links = 2, .dev_minor = machine, .uid = machine }, "#!x\n");
    try entry(list, "init", .{ .inode = 5 + machine, .mode = 0o120777, .dev_minor = machine }, "/sbin/supervisor");
    try entry(list, trailer, .{ .inode = machine, .mode = 0, .dev_minor = 0, .mtime = 0 }, "");
    try list.appendNTimes(testing.allocator, 0, 512 - list.items.len % 512);
}

test "two makings of one tree on two machines are the same archive once set" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    var one: std.ArrayList(u8) = .empty;
    defer one.deinit(testing.allocator);
    var two: std.ArrayList(u8) = .empty;
    defer two.deinit(testing.allocator);
    try tree(&one, 3);
    try tree(&two, 41);
    try testing.expect(!std.mem.eql(u8, one.items, two.items));
    try testing.expectEqual(@as(usize, 4), try normalize(arena_state.allocator(), one.items));
    try testing.expectEqual(@as(usize, 4), try normalize(arena_state.allocator(), two.items));
    try testing.expectEqualSlices(u8, one.items, two.items);
}

test "inode numbers are given in the archive's order from 1, a hard link keeping its file's; the rest is the archiver's" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    var list: std.ArrayList(u8) = .empty;
    defer list.deinit(testing.allocator);
    try tree(&list, 9);
    _ = try normalize(arena_state.allocator(), list.items);
    var at: usize = 0;
    // bin, bin/sh, bin/sh2 (bin/sh's file), init, the trailer
    for ([_]u32{ 1, 2, 2, 3, 0 }, [_]u32{ 0o40755, 0o100755, 0o100755, 0o120777, 0 }, [_]u32{ 2, 2, 2, 1, 1 }) |inode, mode, links| {
        const header = list.items[at..][0..header_bytes];
        try testing.expectEqual(inode, try get(header, .inode));
        try testing.expectEqual(mode, try get(header, .mode));
        try testing.expectEqual(links, try get(header, .links));
        for ([_]Field{ .dev_major, .dev_minor, .mtime, .uid, .gid, .check }) |field| try testing.expectEqual(@as(u32, 0), try get(header, field));
        const name_end = at + header_bytes + try get(header, .name_size);
        at = std.mem.alignForward(usize, std.mem.alignForward(usize, name_end, 4) + try get(header, .size), 4);
    }
}

test "what is not a whole newc archive is refused" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var list: std.ArrayList(u8) = .empty;
    defer list.deinit(testing.allocator);
    try tree(&list, 2);
    // cut inside the trailer's header
    const whole = try arena.dupe(u8, list.items);
    const trailer_at = std.mem.indexOf(u8, whole, trailer).? - header_bytes;
    try testing.expectError(error.Truncated, normalize(arena, try arena.dupe(u8, whole[0 .. trailer_at + 50])));
    // no trailer: the archive ends after an entry
    try testing.expectError(error.Truncated, normalize(arena, try arena.dupe(u8, whole[0..trailer_at])));
    // the old binary form's magic
    const old = try arena.dupe(u8, whole);
    old[5] = '7';
    try testing.expectError(error.NotNewc, normalize(arena, old));
    // a field that is not hexadecimal
    const bad = try arena.dupe(u8, whole);
    bad[magic.len + 8 * 6] = 'g';
    try testing.expectError(error.NotNewc, normalize(arena, bad));
    // something after the trailer
    const after = try arena.dupe(u8, whole);
    after[after.len - 1] = 1;
    try testing.expectError(error.NotZerosAfter, normalize(arena, after));
}
