//! A UBIFS image's first node, the superblock: what the file system says of itself, read
//! here so that an image the build made (zbuild/system.zig) is held to what it was asked
//! for by something that is not its maker. Nothing else of the file system is read.
//!
//! The format is the kernel's (`fs/ubifs/ubifs-media.h`, `struct ubifs_ch` and
//! `struct ubifs_sb_node`): every number little-endian, each named below with where it lies.
const std = @import("std");

/// How every node begins.
const node_magic: u32 = 0x06101831;
/// The superblock's node type.
const superblock_type: u8 = 6;
/// A node's header: the magic, the checksum, the sequence number, the length, the type.
const header_bytes = 24;
/// The superblock node, header and all.
pub const superblock_bytes = 4096;

/// The compressors a file system may name as its default, by the number it names them.
pub const Compressor = enum(u16) { none = 0, lzo = 1, zlib = 2, zstd = 3, _ };

pub const Superblock = struct {
    min_io_unit_bytes: u32,
    logical_erase_block_bytes: u32,
    /// The blocks the file system takes now, which is the image's length.
    logical_erase_blocks: u32,
    /// The most it may grow to on its volume.
    max_logical_erase_blocks: u32,
    compressor: Compressor,
    /// Drawn at random by the maker: no two makings have the same.
    uuid: [16]u8,

    pub const Error = error{ TooShort, NotUbifs, NotASuperblock, Damaged };

    /// The superblock at the head of `image`, or why there is none.
    pub fn read(image: []const u8) Error!Superblock {
        if (image.len < superblock_bytes) return error.TooShort;
        if (std.mem.readInt(u32, image[0..4], .little) != node_magic) return error.NotUbifs;
        if (image[20] != superblock_type or std.mem.readInt(u32, image[16..20], .little) != superblock_bytes) return error.NotASuperblock;
        // the checksum is over everything after itself
        if (std.mem.readInt(u32, image[4..8], .little) != std.hash.crc.@"CRC-32/JAMCRC".hash(image[8..superblock_bytes])) return error.Damaged;
        const node = image[header_bytes..superblock_bytes];
        return .{
            .min_io_unit_bytes = std.mem.readInt(u32, node[8..12], .little),
            .logical_erase_block_bytes = std.mem.readInt(u32, node[12..16], .little),
            .logical_erase_blocks = std.mem.readInt(u32, node[16..20], .little),
            .max_logical_erase_blocks = std.mem.readInt(u32, node[20..24], .little),
            .compressor = @fromBackingInt(@intCast(std.mem.readInt(u16, node[60..62], .little))),
            .uuid = node[84..100].*,
        };
    }

    /// The UUID as it is written: 8-4-4-4-12.
    pub fn uuidText(s: Superblock) [36]u8 {
        const digits = std.fmt.bytesToHex(s.uuid, .lower);
        var text: [36]u8 = undefined;
        _ = std.fmt.bufPrint(&text, "{s}-{s}-{s}-{s}-{s}", .{ digits[0..8], digits[8..12], digits[12..16], digits[16..20], digits[20..32] }) catch unreachable;
        return text;
    }
};

const testing = std.testing;

/// A superblock made here: the fields this file reads, each set by name, everything else
/// zero, and the checksum over it.
fn made(fields: struct { min_io: u32 = 2048, block: u32 = 126_976, blocks: u32 = 31, max_blocks: u32 = 528, compressor: u16 = 3, uuid_first: u8 = 0xA1 }) [superblock_bytes]u8 {
    var image: [superblock_bytes]u8 = @splat(0);
    std.mem.writeInt(u32, image[0..4], node_magic, .little);
    std.mem.writeInt(u32, image[16..20], superblock_bytes, .little);
    image[20] = superblock_type;
    const node = image[header_bytes..];
    std.mem.writeInt(u32, node[8..12], fields.min_io, .little);
    std.mem.writeInt(u32, node[12..16], fields.block, .little);
    std.mem.writeInt(u32, node[16..20], fields.blocks, .little);
    std.mem.writeInt(u32, node[20..24], fields.max_blocks, .little);
    std.mem.writeInt(u16, node[60..62], fields.compressor, .little);
    node[84] = fields.uuid_first;
    std.mem.writeInt(u32, image[4..8], std.hash.crc.@"CRC-32/JAMCRC".hash(image[8..]), .little);
    return image;
}

test "a superblock's sizes, its compressor and its UUID are read where the format has them" {
    const s = try Superblock.read(&made(.{ .min_io = 512, .block = 15_360, .blocks = 7, .max_blocks = 40, .compressor = 2, .uuid_first = 0x5C }));
    try testing.expectEqual(@as(u32, 512), s.min_io_unit_bytes);
    try testing.expectEqual(@as(u32, 15_360), s.logical_erase_block_bytes);
    try testing.expectEqual(@as(u32, 7), s.logical_erase_blocks);
    try testing.expectEqual(@as(u32, 40), s.max_logical_erase_blocks);
    try testing.expectEqual(Compressor.zlib, s.compressor);
    try testing.expectEqualStrings("5c000000-0000-0000-0000-000000000000", &s.uuidText());
}

test "what does not begin with a whole superblock is refused, each for what it is" {
    var image = made(.{});
    try testing.expectError(error.TooShort, Superblock.read(image[0 .. superblock_bytes - 1]));
    // a byte of the block size changed after the checksum was made
    image[header_bytes + 12] ^= 1;
    try testing.expectError(error.Damaged, Superblock.read(&image));
    image = made(.{});
    // another node's type, with a checksum that is right for it
    image[20] = 0;
    std.mem.writeInt(u32, image[4..8], std.hash.crc.@"CRC-32/JAMCRC".hash(image[8..]), .little);
    try testing.expectError(error.NotASuperblock, Superblock.read(&image));
    image = made(.{});
    image[0] = 0x1f;
    try testing.expectError(error.NotUbifs, Superblock.read(&image));
}
