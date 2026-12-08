//! A drive as it is first met: what a block device in one of the unit's sockets holds, by
//! its first sector. Pure: whoever reads the sector and mounts the drive is elsewhere
//! (docs/components/deck/spec/files.md, "A drive's life in a socket").
//!
//! A drive is exFAT, and nothing else is mounted: the kernel carries no other file system
//! for a stick (xz-linux's kernel spec: "exFAT and no other file system for a stick"), and
//! every block device that appears in a socket, a disk and each of its partitions, is asked
//! the same question. The first that holds exFAT is the socket's drive.
const std = @import("std");

/// Bytes of a block device's first sector that say what it holds.
pub const sector_bytes = 512;

/// The kernel's name for the file system, as a mount takes it.
pub const file_system: [:0]const u8 = "exfat";

pub const Holds = enum {
    /// An exFAT volume: a drive.
    exfat,
    /// Anything else: a partition table, another file system, an encrypted volume, nothing.
    /// It is not mounted, and the deck cannot tell these apart.
    other,
};

/// What a block device holds, from its first sector. exFAT names itself in the eight bytes
/// after its jump, and those bytes are that name in nothing else.
pub fn holds(sector: *const [sector_bytes]u8) Holds {
    return if (std.mem.eql(u8, sector[3..11], "EXFAT   ")) .exfat else .other;
}

const testing = std.testing;

fn blank() [sector_bytes]u8 {
    return @splat(0);
}

test "an exFAT volume is told by its name after the jump" {
    var sector = blank();
    // the jump every exFAT volume begins with, then its name, padded with spaces
    sector[0..3].* = .{ 0xEB, 0x76, 0x90 };
    sector[3..11].* = "EXFAT   ".*;
    try testing.expectEqual(Holds.exfat, holds(&sector));
}

test "a partition table, FAT32, NTFS and an empty sector are each not a drive" {
    // a table's first sector: the two bytes that mark it, and no name
    var table = blank();
    table[510] = 0x55;
    table[511] = 0xAA;
    try testing.expectEqual(Holds.other, holds(&table));
    // FAT32 names itself elsewhere, and its eight bytes here are its formatter's
    var fat = blank();
    fat[3..11].* = "MSDOS5.0".*;
    fat[82..87].* = "FAT32".*;
    try testing.expectEqual(Holds.other, holds(&fat));
    var ntfs = blank();
    ntfs[3..11].* = "NTFS    ".*;
    try testing.expectEqual(Holds.other, holds(&ntfs));
    try testing.expectEqual(Holds.other, holds(&blank()));
    // the name without its padding is not the name
    var short = blank();
    short[3..8].* = "EXFAT".*;
    try testing.expectEqual(Holds.other, holds(&short));
}
