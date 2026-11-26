//! What is asked of a file, and what comes back: the one vocabulary for every file the
//! program touches, whatever holds it. An act on a file is a value, an `Op` handed over and
//! a `Done` taken later; nothing here makes a call, and nothing that asks ever waits.
//!
//! A volume is where files are: a drive in one of the unit's sockets, or another device.
//! The same ops are asked of either, and the same results come back, so what reads a file
//! does not know which it is on (docs/components/deck/notes/files-plan.md, The vocabulary).
//!
//! An op's memory is its asker's: a path, the bytes written and the buffer read into stay
//! as they are, and are touched by nobody else, from the op handed over to its result.
const std = @import("std");
const core = @import("zlktr_core");

/// Where files are. An index into the volumes' table.
pub const Volume = enum(u8) {
    _,

    pub fn of(i: usize) Volume {
        return @fromBackingInt(@as(u8, @intCast(i)));
    }

    pub fn index(v: Volume) usize {
        return @backingInt(v);
    }
};

/// A file held open: an entry of the files' table and the count it was opened under, so
/// that a file since closed, and its entry given to another, is known for one.
pub const File = struct {
    slot: u16,
    generation: u16,
};

/// A file's or a directory's place on a volume: names separated by `/`, from the volume's
/// root. It names nothing outside its volume (`wellFormed`).
pub const Path = [:0]const u8;

/// The volume's root itself: the path with no name in it.
pub const root: Path = "";

/// The longest name a path may hold between two `/`: what exFAT allows, 255 UTF-16 units,
/// which is at most three bytes each as UTF-8.
pub const name_bytes = 255 * 3;

/// Whether a path is one this program asks of a volume: the root, or names of which none
/// is empty (so no `/` at either end and none doubled), none is `.` or `..`, and none is
/// too long. So a path cannot be absolute and cannot climb out of its volume's root, on a
/// drive and on another device alike, and the two refuse the same paths (zlktr-core's 9P
/// client holds a path to the same rule: its docs/spec/ninep.md, A path).
pub fn wellFormed(path: []const u8) bool {
    if (path.len == 0) return true;
    var names = std.mem.splitScalar(u8, path, '/');
    while (names.next()) |name| {
        if (name.len == 0 or name.len > name_bytes) return false;
        if (std.mem.eql(u8, name, ".") or std.mem.eql(u8, name, "..")) return false;
        if (std.mem.indexOfScalar(u8, name, 0) != null) return false;
    }
    return true;
}

/// What a file is opened for.
pub const Access = enum {
    /// A file there already, to read.
    read,
    /// A file to write: made if it is not there, emptied if it is.
    write_new,
    /// A directory, held so that its names can be synced.
    directory,
    /// A block device's node, read as the device's own bytes: how a drive's first sector
    /// is asked for, under the directory the kernel keeps its nodes in.
    device,
};

pub const Op = union(enum) {
    open: struct { volume: Volume, path: Path, access: Access },
    /// Bytes of a file from an offset. Its result is short only at the file's end.
    read: struct { file: File, offset: u64, into: []u8 },
    /// A directory's entries from where the last list of it ended, a directory opened
    /// anew from its first: whole entries, as many as fit `into`, in zlktr-core's listing
    /// form (`core.listing`), the same from a drive and from another device. Its result is
    /// the bytes written, and nothing at the directory's end. `into` holds at least one
    /// entry of the longest name (`list_least`). The entries come in no order.
    list: struct { file: File, into: []u8 },
    /// Bytes to a file at an offset: all of them, or a fault.
    write: struct { file: File, offset: u64, bytes: []const u8 },
    /// A file's bytes, or a directory's names, are on the volume when this is done.
    sync: File,
    /// The file is let go, whatever the result.
    close: File,
    /// `from` takes the name `to`, over whatever has it.
    rename: struct { volume: Volume, from: Path, to: Path },
    remove: struct { volume: Volume, path: Path },

    /// The volume an op is asked of, when it names one; an op on a file is its file's.
    pub fn volume(op: Op) ?Volume {
        return switch (op) {
            .open => |o| o.volume,
            .rename => |r| r.volume,
            .remove => |r| r.volume,
            .read, .list, .write, .sync, .close => null,
        };
    }
};

/// The least a list's buffer holds: one entry of the longest name.
pub const list_least = core.listing.entryBytes(name_bytes);

pub const Opened = struct {
    file: File,
    /// The file's length.
    bytes: u64,
    /// A number that is another when the file's contents are: kept with what was read of
    /// the file, to know a file changed underneath.
    version: u64,
};

pub const Done = union(enum) {
    opened: Opened,
    /// Bytes read: fewer than asked only at the file's end.
    read: u32,
    /// Bytes of entries listed: none at the directory's end.
    listed: u32,
    /// Every byte asked was written.
    wrote,
    /// A sync, a close, a rename or a removal done.
    ok,
    failed: Fault,
};

/// Why an op was not done, whatever held the file.
pub const Fault = enum {
    /// The volume left: a drive pulled, a device no longer reached. Nothing more comes of
    /// any file on it.
    gone,
    /// It was not done by its deadline and was given up.
    late,
    /// No file or directory of that path.
    not_found,
    /// The path names a directory where a file was asked, or a file where a directory.
    not_a_file,
    /// The volume is full.
    no_space,
    /// The volume takes no writes: made so, or turned so by the kernel on an error it saw.
    read_only,
    /// The volume would not: the path is not one it gives, or the act is not one it allows.
    refused,
    /// The volume is there and the act failed on it.
    failing,
};

const testing = std.testing;

test "a path is names under the volume's root, and nothing that leaves it" {
    try testing.expect(wellFormed("tone.wav"));
    try testing.expect(wellFormed("Music/Album/01 a track.flac"));
    try testing.expect(wellFormed("deck.conf.part"));
    // a name may begin with a dot or hold two; it may not be one or two dots alone
    try testing.expect(wellFormed(".hidden/a..b"));
    // the root is the path with no name
    try testing.expect(wellFormed(root));
    for ([_][]const u8{ "/", "/etc/passwd", "a/", "a//b", ".", "..", "a/../b", "a/./b", "../a" }) |bad| {
        try testing.expect(!wellFormed(bad));
    }
}

test "a name is at most what exFAT holds" {
    const longest: [name_bytes]u8 = @splat('n');
    try testing.expect(wellFormed(&longest));
    const longer: [name_bytes + 1]u8 = @splat('n');
    try testing.expect(!wellFormed(&longer));
    try testing.expect(wellFormed("d/" ++ longest));
}

test "an op that names a volume says which; an op on a file does not" {
    const v = Volume.of(2);
    try testing.expectEqual(@as(usize, 2), v.index());
    const open: Op = .{ .open = .{ .volume = v, .path = "a", .access = .read } };
    try testing.expectEqual(@as(?Volume, v), open.volume());
    const close: Op = .{ .close = .{ .slot = 0, .generation = 0 } };
    try testing.expectEqual(@as(?Volume, null), close.volume());
}
