//! A directory read in the order of its names: what mkfs.ubifs is given in place of the C
//! library's directory reading when it makes the system volume (zbuild/system.zig), loaded
//! before the C library (`LD_PRELOAD`).
//!
//! mkfs.ubifs numbers the inodes and lays out the nodes in the order `readdir` gives a
//! directory's entries, and that order is the container's file system's: on ext4 under
//! overlayfs it follows the names' hashes under a seed each file system draws when it is
//! made, on tmpfs the order the entries were made in. So one tree made into a volume on two
//! machines, or on one machine after its containers' disk is made again, was two volumes.
//! With this, every directory is read in the bytewise order of its names, wherever it is.
//!
//! `opendir`, `readdir`, `dirfd` and `closedir`, the four mkfs.ubifs calls, are made here
//! from the kernel's calls alone, with no C library: a directory is read whole when it is
//! opened, into a mapping of its own, and its records (the kernel's `linux_dirent64`, which
//! is musl's `struct dirent` byte for byte) are handed out in their names' order. A
//! directory that does not fit the mapping is not opened.
const std = @import("std");
const builtin = @import("builtin");
const linux = std.os.linux;

/// Where a record's name lies: after its inode, its offset, its length and its type.
const name_at = @offsetOf(linux.dirent64, "name");

/// Each open directory's mapping: the `Dir`, then the records, then their order. Virtual
/// space, of which only what is written is ever memory.
const mapping_bytes = 8 * 1024 * 1024;
/// Of it, what the records may take.
const records_bytes = 6 * 1024 * 1024;

const Dir = struct {
    fd: linux.fd_t,
    records: []u8,
    /// Each record's place in `records`, in the order of their names.
    order: []u32,
    next: usize = 0,
};

comptime {
    // the deck's tools are built for every host; only a Linux build is ever loaded
    if (builtin.os.tag == .linux) {
        @export(&opendir, .{ .name = "opendir" });
        @export(&readdir, .{ .name = "readdir" });
        @export(&dirfd, .{ .name = "dirfd" });
        @export(&closedir, .{ .name = "closedir" });
    }
}

fn opendir(path: [*:0]const u8) callconv(.c) ?*Dir {
    const opened = linux.open(path, .{ .ACCMODE = .RDONLY, .DIRECTORY = true, .CLOEXEC = true }, 0);
    if (linux.errno(opened) != .SUCCESS) return null;
    const fd: linux.fd_t = @intCast(opened);
    const mapped = linux.mmap(null, mapping_bytes, .{ .READ = true, .WRITE = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true }, -1, 0);
    if (linux.errno(mapped) != .SUCCESS) {
        _ = linux.close(fd);
        return null;
    }
    const memory: [*]align(std.heap.page_size_min) u8 = @ptrFromInt(mapped);
    const records = memory[std.mem.alignForward(usize, @sizeOf(Dir), 8)..records_bytes];
    var used: usize = 0;
    while (true) {
        const got = linux.getdents64(fd, records[used..].ptr, @intCast(records.len - used));
        // a record that no longer fits is refused by the kernel
        if (linux.errno(got) != .SUCCESS) {
            _ = linux.munmap(memory, mapping_bytes);
            _ = linux.close(fd);
            return null;
        }
        if (got == 0) break;
        used += got;
    }
    const order_space: [*]u32 = @ptrCast(@alignCast(memory + records_bytes));
    const order = sort(records[0..used], order_space[0 .. (mapping_bytes - records_bytes) / @sizeOf(u32)]) orelse {
        _ = linux.munmap(memory, mapping_bytes);
        _ = linux.close(fd);
        return null;
    };
    const dir: *Dir = @ptrCast(memory);
    dir.* = .{ .fd = fd, .records = records[0..used], .order = order };
    return dir;
}

fn readdir(dir: *Dir) callconv(.c) ?*linux.dirent64 {
    if (dir.next == dir.order.len) return null;
    defer dir.next += 1;
    return @ptrCast(@alignCast(dir.records.ptr + dir.order[dir.next]));
}

fn dirfd(dir: *Dir) callconv(.c) c_int {
    return dir.fd;
}

fn closedir(dir: *Dir) callconv(.c) c_int {
    const fd = dir.fd;
    _ = linux.munmap(@ptrCast(dir), mapping_bytes);
    return if (linux.errno(linux.close(fd)) == .SUCCESS) 0 else -1;
}

fn nameOf(records: []const u8, at: u32) []const u8 {
    return std.mem.sliceTo(records[at + name_at ..], 0);
}

/// The places of the records in `records`, as the kernel lays them one after another, put
/// in `space` in the order of their names; null when there are more than it holds.
fn sort(records: []const u8, space: []u32) ?[]u32 {
    var count: usize = 0;
    var at: usize = 0;
    while (at < records.len) {
        if (count == space.len) return null;
        space[count] = @intCast(at);
        count += 1;
        at += std.mem.readInt(u16, records[at + @offsetOf(linux.dirent64, "reclen") ..][0..2], builtin.cpu.arch.endian());
    }
    const order = space[0..count];
    std.mem.sort(u32, order, records, struct {
        fn before(of: []const u8, x: u32, y: u32) bool {
            return std.mem.lessThan(u8, nameOf(of, x), nameOf(of, y));
        }
    }.before);
    return order;
}

const testing = std.testing;

/// A record as the kernel writes one: its inode, its offset, its length (rounded up to
/// eight), its type and its name with a zero.
fn record(list: *std.ArrayList(u8), inode: u64, name: []const u8) !void {
    const length = std.mem.alignForward(usize, name_at + name.len + 1, 8);
    const at = list.items.len;
    try list.appendNTimes(testing.allocator, 0, length);
    const endian = builtin.cpu.arch.endian();
    std.mem.writeInt(u64, list.items[at..][0..8], inode, endian);
    std.mem.writeInt(u64, list.items[at + 8 ..][0..8], 0x7fff_0000 + at, endian);
    std.mem.writeInt(u16, list.items[at + 16 ..][0..2], @intCast(length), endian);
    list.items[at + 18] = 4;
    @memcpy(list.items[at + name_at ..][0..name.len], name);
}

test "a directory's records are handed out in the bytewise order of their names, whatever order they came in" {
    var list: std.ArrayList(u8) = .empty;
    defer list.deinit(testing.allocator);
    // the order a hash under some seed gives, "." and ".." among the rest
    for ([_][]const u8{ "usr", "..", "init", "bin", ".", "a-b", "a", "lib" }, 1..) |name, inode| try record(&list, inode, name);
    var space: [16]u32 = undefined;
    const order = sort(list.items, &space).?;
    var names: [8][]const u8 = undefined;
    for (order, &names) |at, *name| name.* = nameOf(list.items, at);
    try testing.expectEqualDeep([8][]const u8{ ".", "..", "a", "a-b", "bin", "init", "lib", "usr" }, names);
    // and more records than places is refused
    try testing.expectEqual(@as(?[]u32, null), sort(list.items, space[0..7]));
}
