//! The unit's flash as a root on it meets it: the NAND's geometry, the UBI partition and its
//! volumes. The layout is the kernel project's, and its numbers are copied here from its
//! note, `../xz-linux/xz/docs/kernel/notes/flash-root.md` ("The proposed map"): this file is
//! their one place in this project, and what a file system made for a volume is told
//! (zbuild/system.zig) is worked out from them here, never typed beside them.
//!
//! When the kernel's note moves a number, it moves here, and nothing else does.
const std = @import("std");

const mib = 1024 * 1024;

/// How a NAND chip is written and erased.
pub const Geometry = struct {
    /// The least that is written at once.
    page_bytes: u32,
    /// The least that is erased at once.
    erase_block_bytes: u32,

    /// The smallest unit a file system on it may write: a page. The unit's controller
    /// writes no part of a page.
    pub fn minIoUnitBytes(g: Geometry) u32 {
        return g.page_bytes;
    }

    /// What UBI leaves a volume of each erase block: all of it but UBI's two headers, the
    /// erase counter's and the volume's, each of which takes a page of its own where no
    /// part of a page can be written.
    pub fn logicalEraseBlockBytes(g: Geometry) u32 {
        return g.erase_block_bytes - ubi_header_pages * g.page_bytes;
    }

    /// The most logical erase blocks a file system may take of a volume of `volume_bytes`:
    /// the whole blocks that many bytes hold. Rounded down: whichever way the volume's maker
    /// rounds its size to blocks, the volume has these.
    pub fn maxLogicalEraseBlocks(g: Geometry, volume_bytes: u64) u32 {
        return @intCast(volume_bytes / g.logicalEraseBlockBytes());
    }

    /// The erase blocks from `start_bytes` up to `end_bytes`.
    pub fn eraseBlocks(g: Geometry, start_bytes: u64, end_bytes: u64) u32 {
        return @intCast((end_bytes - start_bytes) / g.erase_block_bytes);
    }
};

/// UBI's headers at the head of every erase block: the erase counter's and the volume's.
const ubi_header_pages = 2;

/// The unit's NAND: 2 KiB pages, 128 KiB erase blocks (the note, "Why UBIFS, not F2FS").
pub const nand: Geometry = .{ .page_bytes = 2048, .erase_block_bytes = 128 * 1024 };

/// The chip's whole size, its pages' data alone: 256 MiB.
pub const chip_bytes = 256 * mib;

/// The spare bytes beside each page (its ECC and bad-block mark), as the kernel says of the
/// chip at its start (`nand: 256 MiB, SLC, erase size: 128 KiB, page size: 2048, OOB size:
/// 64`); the emulator's chip file holds them after each page's data.
pub const spare_bytes_a_page = 64;

/// The emulator's chip file: every page of the chip with its spare bytes (276,824,064).
pub const chip_file_bytes: u64 = chip_bytes / nand.page_bytes * (nand.page_bytes + spare_bytes_a_page);

/// The one UBI partition: everything from 25 MiB up to 255 MiB (the note's map, row `ubi`).
pub const ubi = struct {
    pub const name = "ubi";
    pub const start_bytes = 25 * mib;
    pub const end_bytes = 255 * mib;
};

pub const Volume = struct {
    name: []const u8,
    /// Null: what the partition has left once the others are made.
    bytes: ?u64,
};

/// UBI's volumes, in the order they are made (the note, "UBI's volumes").
pub const system: Volume = .{ .name = "system", .bytes = 64 * mib };
pub const config: Volume = .{ .name = "config", .bytes = 8 * mib };
pub const data: Volume = .{ .name = "data", .bytes = null };
pub const volumes = [_]Volume{ system, config, data };

/// What mkfs.ubifs is told of the flash for a file system on `volume`: its -m, -e and -c.
pub const Ubifs = struct {
    min_io_unit_bytes: u32,
    logical_erase_block_bytes: u32,
    max_logical_erase_blocks: u32,

    pub fn of(g: Geometry, volume: Volume) Ubifs {
        return .{
            .min_io_unit_bytes = g.minIoUnitBytes(),
            .logical_erase_block_bytes = g.logicalEraseBlockBytes(),
            .max_logical_erase_blocks = g.maxLogicalEraseBlocks(volume.bytes.?),
        };
    }

    /// The most bytes an image of the file system may be: every block it may take.
    pub fn maxImageBytes(u: Ubifs) u64 {
        return @as(u64, u.max_logical_erase_blocks) * u.logical_erase_block_bytes;
    }
};

/// The read-only root's file system, on the unit's `system` volume.
pub const system_ubifs: Ubifs = .of(nand, system);

comptime {
    // an erase block is whole pages, the partition whole erase blocks, and the volumes
    // that have a size fit in it with blocks to spare for UBI's own and for `data`
    std.debug.assert(nand.erase_block_bytes % nand.page_bytes == 0);
    std.debug.assert(ubi.start_bytes % nand.erase_block_bytes == 0);
    std.debug.assert(ubi.end_bytes % nand.erase_block_bytes == 0);
    var sized: u64 = 0;
    for (volumes) |v| sized += v.bytes orelse 0;
    std.debug.assert(sized < @as(u64, nand.eraseBlocks(ubi.start_bytes, ubi.end_bytes)) * nand.logicalEraseBlockBytes());
}

const testing = std.testing;

test "a logical erase block is an erase block less UBI's two header pages" {
    // a chip made here: 512-byte pages, 16 KiB erase blocks
    const small: Geometry = .{ .page_bytes = 512, .erase_block_bytes = 16 * 1024 };
    try testing.expectEqual(@as(u32, 512), small.minIoUnitBytes());
    try testing.expectEqual(@as(u32, 16 * 1024 - 2 * 512), small.logicalEraseBlockBytes());
}

test "a volume's block count is rounded down: a part of a block is not one" {
    const small: Geometry = .{ .page_bytes = 512, .erase_block_bytes = 16 * 1024 };
    const block = small.logicalEraseBlockBytes();
    try testing.expectEqual(@as(u32, 10), small.maxLogicalEraseBlocks(10 * block));
    try testing.expectEqual(@as(u32, 9), small.maxLogicalEraseBlocks(10 * block - 1));
    try testing.expectEqual(@as(u32, 10), small.maxLogicalEraseBlocks(11 * block - 1));
}

test "the unit's system volume: 2048-byte I/O, 126976-byte blocks, 528 of them" {
    // the kernel's note says the same of a logical block ("126,976 bytes a logical block"),
    // and its trial made the volume's file system with these three
    try testing.expectEqual(@as(u32, 2048), system_ubifs.min_io_unit_bytes);
    try testing.expectEqual(@as(u32, 126_976), system_ubifs.logical_erase_block_bytes);
    try testing.expectEqual(@as(u32, 528), system_ubifs.max_logical_erase_blocks);
    // and no more than the 64 MiB the volume is, by less than a block
    try testing.expect(system_ubifs.maxImageBytes() <= system.bytes.?);
    try testing.expect(system.bytes.? - system_ubifs.maxImageBytes() < system_ubifs.logical_erase_block_bytes);
}

test "the UBI partition is 1840 erase blocks, as the kernel's attach counted them" {
    try testing.expectEqual(@as(u32, 1840), nand.eraseBlocks(ubi.start_bytes, ubi.end_bytes));
}
