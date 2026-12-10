//! A file system put in its place in the tree, and taken out of it; the kernel's list of
//! what is mounted where.
const std = @import("std");
const sys = @import("sys.zig");

const linux = std.os.linux;

/// What a mount is asked to keep from happening on it, whatever its type.
pub const Flags = struct {
    read_only: bool = false,
    /// No program on it runs with its file's owner's rights.
    nosuid: bool = false,
    /// No device node on it is a device.
    nodev: bool = false,
    /// No program on it is run.
    noexec: bool = false,
    /// Reading a file does not write when it was read: nothing is written to a drive that
    /// is only read.
    noatime: bool = false,

    fn bits(f: Flags) u32 {
        var all: u32 = 0;
        if (f.read_only) all |= linux.MS.RDONLY;
        if (f.nosuid) all |= linux.MS.NOSUID;
        if (f.nodev) all |= linux.MS.NODEV;
        if (f.noexec) all |= linux.MS.NOEXEC;
        if (f.noatime) all |= linux.MS.NOATIME;
        return all;
    }
};

/// Mount `source`, a file system of type `fstype`, on the directory `target`, with these
/// flags and, when there are any, the type's own options (`data`: `size=32m,mode=0755`).
/// The kernel's error: SUCCESS when it is mounted.
pub fn mount(source: [*:0]const u8, target: [*:0]const u8, fstype: [*:0]const u8, flags: Flags, data: ?[*:0]const u8) linux.E {
    return linux.errno(linux.mount(source, target, fstype, flags.bits(), @intFromPtr(data)));
}

/// Make a directory and every one above it that is not there (`mkdir -p`): the place a file
/// system is to be mounted on. One that is there already is left as it is.
pub fn makeDirs(path: []const u8) void {
    var buf: [256]u8 = undefined;
    var i: usize = 1;
    while (i <= path.len) : (i += 1) {
        if (i == path.len or path[i] == '/') {
            const dir = std.fmt.bufPrintSentinel(&buf, "{s}", .{path[0..i]}, 0) catch return;
            _ = linux.mkdirat(linux.AT.FDCWD, dir, 0o755);
        }
    }
}

/// Take the file system mounted on `target` out of the tree: what was written to it is on
/// its device when this returns. Not by force and not lazily: while anything on it is held
/// open the kernel refuses (BUSY), and it stays mounted. The kernel's error: SUCCESS when
/// it is unmounted.
pub fn unmount(target: [*:0]const u8) linux.E {
    return linux.errno(linux.umount2(target, 0));
}

/// Take the file system mounted on `target` out of the tree at once, though something on it
/// is held open: lazily, so the kernel lets it go, and its device, when the last file on it
/// is closed. Only for a file system whose device is gone, where nothing written can reach
/// it anyway. The kernel's error: SUCCESS when it is out of the tree.
pub fn detach(target: [*:0]const u8) linux.E {
    return linux.errno(linux.umount2(target, linux.MNT.DETACH));
}

/// Make the file system mounted on `target` read-only where it stands, though something on
/// it is held open: what was written to it is on its device when this returns. The kernel's
/// error: SUCCESS when it is read-only.
pub fn remountReadOnly(target: [*:0]const u8) linux.E {
    return linux.errno(linux.mount("", target, "", linux.MS.REMOUNT | linux.MS.RDONLY, 0));
}

/// The most of the kernel's list of mounts read: a machine's own and a few drives'.
pub const list_max = 4096;

/// The kernel's list of mounts, the text of /proc/mounts, read into `buf`: a line a mount,
/// whose second field is where. Null when it cannot be read or does not fit.
pub fn list(buf: *[list_max]u8) ?[]const u8 {
    return switch (sys.readFile("/proc/mounts", buf)) {
        .whole => |text| text,
        .too_long, .err => null,
    };
}

/// Whether a file system is mounted on exactly `target`, by the kernel's list of mounts.
pub fn mounted(mounts: []const u8, target: []const u8) bool {
    var places = under(mounts, target);
    while (places.next()) |place| if (std.mem.eql(u8, place, target)) return true;
    return false;
}

/// The places file systems are mounted at or under a directory, from the kernel's list of
/// mounts: `dir` ends with its `/`, so a place that only begins with the same letters is
/// not under it.
pub const Under = struct {
    lines: std.mem.SplitIterator(u8, .scalar),
    dir: []const u8,

    pub fn next(self: *Under) ?[]const u8 {
        while (self.lines.next()) |line| {
            var words = std.mem.splitScalar(u8, line, ' ');
            _ = words.next() orelse continue;
            const target = words.next() orelse continue;
            if (std.mem.startsWith(u8, target, self.dir)) return target;
        }
        return null;
    }
};

pub fn under(mounts: []const u8, dir: []const u8) Under {
    return .{ .lines = std.mem.splitScalar(u8, mounts, '\n'), .dir = dir };
}

/// The longest place `unmountUnder` unmounts.
pub const place_max = 256;

/// Every file system mounted under a directory in the kernel's list of mounts, unmounted
/// one at each `next` as `unmount` does it, in the list's order: the place, and the kernel's
/// error for it.
pub const Unmounting = struct {
    places: Under,

    pub const Unmounted = struct { place: []const u8, err: linux.E };

    pub fn next(self: *Unmounting) ?Unmounted {
        const place = self.places.next() orelse return null;
        var buf: [place_max]u8 = undefined;
        const z = std.fmt.bufPrintSentinel(&buf, "{s}", .{place}, 0) catch return .{ .place = place, .err = .NAMETOOLONG };
        return .{ .place = place, .err = unmount(z) };
    }
};

pub fn unmountUnder(mounts: []const u8, dir: []const u8) Unmounting {
    return .{ .places = under(mounts, dir) };
}

const testing = std.testing;

test "what is mounted under a directory is found in the kernel's list, and nothing that only begins like it" {
    const mounts =
        \\proc /proc proc rw,relatime 0 0
        \\/dev/sda1 /run/stick/1 exfat rw,nosuid,nodev,noexec,noatime 0 0
        \\tmpfs /run/sticky tmpfs rw 0 0
        \\/dev/sdb1 /run/stick/2 exfat rw 0 0
        \\
    ;
    var found = under(mounts, "/run/stick/");
    try testing.expectEqualStrings("/run/stick/1", found.next().?);
    try testing.expectEqualStrings("/run/stick/2", found.next().?);
    try testing.expectEqual(@as(?[]const u8, null), found.next());
    var none = under(mounts, "/mnt/");
    try testing.expectEqual(@as(?[]const u8, null), none.next());
}

test "a mount is found on exactly its place, and not on one that only begins like it" {
    const mounts =
        \\proc /proc proc rw,relatime 0 0
        \\ubi0:config /var/lib/config ubifs rw,nosuid,nodev,noexec 0 0
        \\tmpfs /var/lib/configs tmpfs rw 0 0
        \\
    ;
    try testing.expect(mounted(mounts, "/var/lib/config"));
    try testing.expect(!mounted(mounts, "/var/lib/data"));
    try testing.expect(!mounted(mounts, "/var/lib"));
    try testing.expect(mounted(mounts, "/var/lib/configs"));
}
