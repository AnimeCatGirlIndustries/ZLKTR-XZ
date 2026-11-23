//! A file system put in its place in the tree.
const std = @import("std");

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

/// Take the file system mounted on `target` out of the tree: what was written to it is on
/// its device when this returns. Not by force and not lazily: while anything on it is held
/// open the kernel refuses (BUSY), and it stays mounted. The kernel's error: SUCCESS when
/// it is unmounted.
pub fn unmount(target: [*:0]const u8) linux.E {
    return linux.errno(linux.umount2(target, 0));
}
