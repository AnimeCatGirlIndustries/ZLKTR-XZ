//! A drive's directory listed: the call the kernel gives a ring no request for, made by
//! the disk thread's helper (`disk/Mounter.zig`) and by nobody else, since it waits on the
//! drive. The entries are written in zlktr-core's listing form, so that what lists a
//! directory reads a drive's as it reads another device's (`op.zig`, `list`).
const std = @import("std");
const core = @import("zlktr_core");
const op = @import("zlktr_core").files.op;

const linux = std.os.linux;
const native_endian = @import("builtin").cpu.arch.endian();

pub const Listed = union(enum) {
    /// Bytes of entries written; none at the directory's end.
    listed: u32,
    failed: linux.E,
};

/// The next entries of the directory `fd`, from where its last listing ended: whole
/// entries, as many as fit `into`, which holds at least `op.list_least`. A file and a
/// directory are entries; a link and a device are passed over. A name no listing carries (one
/// too long, or not UTF-8) is an entry of an empty name, so that what shows the directory can
/// say there is one; a hidden one is passed over. The directory's place is left after the
/// last entry written, so the next call goes on from it.
pub fn list(fd: i32, into: []u8) Listed {
    std.debug.assert(into.len >= op.list_least);
    var put: usize = 0;
    // the kernel's own records of a directory's entries: an inode and the next record's
    // offset, eight bytes each, the record's length in two, its kind in one, then the
    // name and its zero
    var records: [4096]u8 align(8) = undefined;
    while (true) {
        // where the directory is before these records, to go back to when none fits
        var place: i64 = switch (seek(fd, 0, linux.SEEK.CUR)) {
            .at => |at| at,
            .failed => |e| return .{ .failed = e },
        };
        const got = linux.getdents64(fd, &records, records.len);
        if (linux.errno(got) != .SUCCESS) return .{ .failed = linux.errno(got) };
        if (got == 0) return .{ .listed = @intCast(put) };
        var at: usize = 0;
        while (at < got) {
            const after = std.mem.readInt(i64, records[at + 8 ..][0..8], native_endian);
            const len = std.mem.readInt(u16, records[at + 16 ..][0..2], native_endian);
            const name: [:0]const u8 = std.mem.sliceTo(@as([*:0]const u8, @ptrCast(records[at + 19 ..].ptr)), 0);
            at += len;
            const entry = entryOf(fd, name) orelse {
                place = after;
                continue;
            };
            const wrote = core.listing.put(into[put..], entry) catch nameless: {
                if (core.listing.hidden(name)) {
                    place = after;
                    continue;
                }
                break :nameless core.listing.put(into[put..], no_name) catch unreachable;
            } orelse {
                // no room: the directory goes back to before this entry
                return switch (seek(fd, place, linux.SEEK.SET)) {
                    .at => .{ .listed = @intCast(put) },
                    .failed => |e| .{ .failed = e },
                };
            };
            put += wrote;
            place = after;
        }
    }
}

/// What stands for a file whose name no listing carries.
const no_name: core.listing.Entry = .{ .name = "", .directory = false, .bytes = 0, .version = 0 };

test "a name with a slash in it is no name: it is listed as one that cannot be shown, and never looked up as a path" {
    try std.testing.expectEqual(@as(?core.listing.Entry, no_name), entryOf(-1, "a/b.wav"));
}

/// The file's place moved, on the deck's 32-bit kernel interface and a 64-bit one alike.
fn seek(fd: i32, offset: i64, whence: u32) union(enum) { at: i64, failed: linux.E } {
    if (@sizeOf(usize) == 4) {
        var result: linux.off_t = undefined;
        const rc = linux.llseek(fd, offset, &result, whence);
        if (linux.errno(rc) != .SUCCESS) return .{ .failed = linux.errno(rc) };
        return .{ .at = result };
    }
    const rc = linux.lseek(fd, offset, whence);
    if (linux.errno(rc) != .SUCCESS) return .{ .failed = linux.errno(rc) };
    return .{ .at = @bitCast(rc) };
}

/// A name's entry: its kind, length and time, asked of the directory without following a
/// link. Null for `.` and `..`, and what is neither a file nor a directory; `no_name` for a
/// name no path may hold (`op.isName`), as one too long.
fn entryOf(fd: i32, name: [:0]const u8) ?core.listing.Entry {
    if (!op.isName(name)) return if (core.listing.hidden(name)) null else no_name;
    var facts: linux.Statx = undefined;
    const rc = linux.statx(fd, name.ptr, linux.AT.SYMLINK_NOFOLLOW, .{ .TYPE = true, .SIZE = true, .MTIME = true }, &facts);
    if (linux.errno(rc) != .SUCCESS) return null;
    const directory = facts.mode & linux.S.IFMT == linux.S.IFDIR;
    if (!directory and facts.mode & linux.S.IFMT != linux.S.IFREG) return null;
    return .{
        .name = name,
        .directory = directory,
        .bytes = if (directory) 0 else facts.size,
        .version = op.versionOf(facts.mtime.sec),
    };
}
