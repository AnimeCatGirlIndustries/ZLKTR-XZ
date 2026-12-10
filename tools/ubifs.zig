//! A UBIFS image as the build made it (zbuild/system.zig): its first node, the superblock,
//! read so that the image is held to what it was asked for by something that is not its
//! maker; every node outside the LEB properties' tree checked against its checksum; and the
//! two things mkfs.ubifs takes from the moment it runs set, so that one tree is one image at
//! every making.
//!
//! What mkfs.ubifs takes from the moment: the superblock's UUID, which it draws at random,
//! and each inode's three times, which it reads from the tree it is handed (the change time
//! being the moment the container unpacked the file, which nothing can set). Here every
//! inode's times are 0, as the root image's are, and the UUID is made from the image itself:
//! the first sixteen bytes of the SHA-256 of the image with those times 0 and the UUID
//! itself 0, marked as a UUID of its maker's own scheme (version 8, RFC 9562). Each changed
//! node's checksum is made again. Nothing else is changed: no node moves, and no other node
//! refers to an inode's times or to the UUID.
//!
//! The format is the kernel's (`fs/ubifs/ubifs-media.h`: `struct ubifs_ch`,
//! `struct ubifs_sb_node`, `struct ubifs_ino_node`, `struct ubifs_pad_node`): every number
//! little-endian, each named below with where it lies. A node begins on eight bytes; what
//! is between one node's end and the next eight is 0xFF; a block's last node is followed
//! by a padding node and zeros, or by padding bytes (0xCE), to the next I/O unit, and the
//! rest of the block is 0xFF. The superblock's block holds, after it, the node mkfs.ubifs
//! writes for a signature, which an image that is not signed leaves empty and the kernel
//! does not read. The LEB properties' tree (`lpt`) has nodes of another form and is not
//! walked; it says how much of each block is used, which nothing here changes.
const std = @import("std");

/// How every node begins.
const node_magic: u32 = 0x06101831;
/// A node's header: the magic, the checksum, the sequence number, the length, the type.
const header_bytes = 24;
/// The superblock node, header and all.
pub const superblock_bytes = 4096;

/// The node types this file looks inside.
const inode_type: u8 = 0;
const pad_type: u8 = 5;
const superblock_type: u8 = 6;

/// An inode node with no data, header and all; where its times lie: the seconds of its
/// access, change and modification, eight bytes each, then their nanoseconds, four each.
const inode_bytes = 160;
const inode_times_at = 56;
const inode_times_end = 92;

/// A padding node: its header, then how many zero bytes follow it.
const pad_node_bytes = 28;
/// What fills too little room for a padding node.
const padding_byte: u8 = 0xCE;

/// The superblock's flag of a signed image, whose nodes are hashed into the index: one
/// whose times or UUID were changed here would no longer be the image signed.
const authentication_flag: u32 = 0x10;
/// The blocks before the log: the superblock's, and the master node's two.
const head_blocks = 3;

/// Where the superblock's fields lie, from the end of its header.
const at = struct {
    const flags = 4;
    const min_io = 8;
    const block = 12;
    const blocks = 16;
    const max_blocks = 20;
    const log_blocks = 32;
    const lpt_blocks = 36;
    const orphan_blocks = 40;
    const compressor = 60;
    const uuid = 84;
};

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
    /// As the maker wrote it, or as `normalize` made it from the image.
    uuid: [16]u8,
    flags: u32,
    /// The log's, the LEB properties' and the orphans' blocks, which follow the head's.
    log_blocks: u32,
    lpt_blocks: u32,
    orphan_blocks: u32,

    pub const Error = error{ TooShort, NotUbifs, NotASuperblock, Damaged };

    /// The superblock at the head of `image`, or why there is none.
    pub fn read(image: []const u8) Error!Superblock {
        if (image.len < superblock_bytes) return error.TooShort;
        if (std.mem.readInt(u32, image[0..4], .little) != node_magic) return error.NotUbifs;
        if (image[20] != superblock_type or std.mem.readInt(u32, image[16..20], .little) != superblock_bytes) return error.NotASuperblock;
        if (!sound(image[0..superblock_bytes])) return error.Damaged;
        const node = image[header_bytes..superblock_bytes];
        return .{
            .min_io_unit_bytes = std.mem.readInt(u32, node[at.min_io..][0..4], .little),
            .logical_erase_block_bytes = std.mem.readInt(u32, node[at.block..][0..4], .little),
            .logical_erase_blocks = std.mem.readInt(u32, node[at.blocks..][0..4], .little),
            .max_logical_erase_blocks = std.mem.readInt(u32, node[at.max_blocks..][0..4], .little),
            .compressor = @fromBackingInt(@intCast(std.mem.readInt(u16, node[at.compressor..][0..2], .little))),
            .uuid = node[at.uuid..][0..16].*,
            .flags = std.mem.readInt(u32, node[at.flags..][0..4], .little),
            .log_blocks = std.mem.readInt(u32, node[at.log_blocks..][0..4], .little),
            .lpt_blocks = std.mem.readInt(u32, node[at.lpt_blocks..][0..4], .little),
            .orphan_blocks = std.mem.readInt(u32, node[at.orphan_blocks..][0..4], .little),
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

/// The checksum of a node: CRC-32 over everything after itself, with no final inversion.
fn checksum(node: []const u8) u32 {
    return std.hash.crc.@"CRC-32/JAMCRC".hash(node[8..]);
}

fn sound(node: []const u8) bool {
    return std.mem.readInt(u32, node[4..8], .little) == checksum(node);
}

fn restamp(node: []u8) void {
    std.mem.writeInt(u32, node[4..8], checksum(node), .little);
}

/// What a walk over an image found.
pub const Walked = struct {
    /// Every node checked, padding nodes among them.
    nodes: u32 = 0,
    /// The inode nodes, whose times `normalize` set.
    inodes: u32 = 0,
};

pub const WalkError = Superblock.Error || error{ Signed, NotANode, NodeDamaged };

/// `image` with every inode's times 0 and its UUID made from itself, every node checked on
/// the way; or why it is not an image this can make so. `image` is changed only when it is
/// one.
pub fn normalize(image: []u8) WalkError!Walked {
    _ = try walk(.check, image);
    const walked = try walk(.set_times, image);
    const superblock = image[0..superblock_bytes];
    const uuid = superblock[header_bytes + at.uuid ..][0..16];
    @memset(uuid, 0);
    restamp(superblock);
    var digest: [std.crypto.hash.sha2.Sha256.digest_length]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(image, &digest, .{});
    uuid.* = digest[0..16].*;
    uuid[6] = (uuid[6] & 0x0F) | 0x80;
    uuid[8] = (uuid[8] & 0x3F) | 0x80;
    restamp(superblock);
    return walked;
}

/// Every node of `image` outside the LEB properties' tree held to its checksum.
pub fn check(image: []const u8) WalkError!Walked {
    return walk(.check, image);
}

/// `check` reads only; `set_times` sets the inodes' times of the main area and makes their
/// checksums again, the image having been checked already.
const Walk = enum { check, set_times };

fn walk(comptime what: Walk, image: if (what == .set_times) []u8 else []const u8) WalkError!Walked {
    const s = try Superblock.read(image);
    if (s.flags & authentication_flag != 0) return error.Signed;
    const block_bytes = s.logical_erase_block_bytes;
    if (block_bytes < superblock_bytes or @as(u64, s.logical_erase_blocks) * block_bytes > image.len) return error.TooShort;
    const lpt_first = head_blocks + s.log_blocks;
    const main_first = lpt_first + s.lpt_blocks + s.orphan_blocks;
    var walked: Walked = .{};
    for (0..s.logical_erase_blocks) |n| {
        if (n >= lpt_first and n < lpt_first + s.lpt_blocks) continue;
        const block = image[n * block_bytes ..][0..block_bytes];
        var place: usize = 0;
        while (place < block.len) {
            const rest = block[place..];
            if (rest.len >= header_bytes and std.mem.readInt(u32, rest[0..4], .little) == node_magic) {
                const length = std.mem.readInt(u32, rest[16..20], .little);
                if (length < header_bytes or length > rest.len) return error.NodeDamaged;
                const node = rest[0..length];
                if (!sound(node)) return error.NodeDamaged;
                walked.nodes += 1;
                if (node[20] == pad_type) {
                    if (length != pad_node_bytes) return error.NodeDamaged;
                    const zeros = std.mem.readInt(u32, node[24..28], .little);
                    if (zeros > rest.len - length) return error.NodeDamaged;
                    place += length + zeros;
                    continue;
                }
                if (node[20] == inode_type and n >= main_first) {
                    if (length < inode_bytes) return error.NodeDamaged;
                    walked.inodes += 1;
                    if (what == .set_times) {
                        @memset(node[inode_times_at..inode_times_end], 0);
                        restamp(node);
                    }
                }
                place = std.mem.alignForward(usize, place + length, 8);
            } else if (rest[0] == padding_byte) {
                while (place < block.len and block[place] == padding_byte) place += 1;
                place = std.mem.alignForward(usize, place, 8);
            } else {
                // nothing more is written in the block
                for (rest) |byte| if (byte != 0xFF) return error.NotANode;
                break;
            }
        }
    }
    return walked;
}

const testing = std.testing;

/// A superblock made here: the fields this file reads, each set by name, everything else
/// zero, and the checksum over it.
fn made(fields: struct { min_io: u32 = 2048, block: u32 = 126_976, blocks: u32 = 31, max_blocks: u32 = 528, compressor: u16 = 3, uuid_first: u8 = 0xA1, log_blocks: u32 = 0, lpt_blocks: u32 = 0, orphan_blocks: u32 = 0, flags: u32 = 0 }) [superblock_bytes]u8 {
    var image: [superblock_bytes]u8 = @splat(0);
    std.mem.writeInt(u32, image[0..4], node_magic, .little);
    std.mem.writeInt(u32, image[16..20], superblock_bytes, .little);
    image[20] = superblock_type;
    const node = image[header_bytes..];
    std.mem.writeInt(u32, node[at.flags..][0..4], fields.flags, .little);
    std.mem.writeInt(u32, node[at.min_io..][0..4], fields.min_io, .little);
    std.mem.writeInt(u32, node[at.block..][0..4], fields.block, .little);
    std.mem.writeInt(u32, node[at.blocks..][0..4], fields.blocks, .little);
    std.mem.writeInt(u32, node[at.max_blocks..][0..4], fields.max_blocks, .little);
    std.mem.writeInt(u32, node[at.log_blocks..][0..4], fields.log_blocks, .little);
    std.mem.writeInt(u32, node[at.lpt_blocks..][0..4], fields.lpt_blocks, .little);
    std.mem.writeInt(u32, node[at.orphan_blocks..][0..4], fields.orphan_blocks, .little);
    std.mem.writeInt(u16, node[at.compressor..][0..2], fields.compressor, .little);
    node[at.uuid] = fields.uuid_first;
    restamp(&image);
    return image;
}

test "a superblock's sizes, its compressor, its areas and its UUID are read where the format has them" {
    const s = try Superblock.read(&made(.{ .min_io = 512, .block = 15_360, .blocks = 7, .max_blocks = 40, .compressor = 2, .uuid_first = 0x5C, .log_blocks = 5, .lpt_blocks = 2, .orphan_blocks = 1 }));
    try testing.expectEqual(@as(u32, 512), s.min_io_unit_bytes);
    try testing.expectEqual(@as(u32, 15_360), s.logical_erase_block_bytes);
    try testing.expectEqual(@as(u32, 7), s.logical_erase_blocks);
    try testing.expectEqual(@as(u32, 40), s.max_logical_erase_blocks);
    try testing.expectEqual(Compressor.zlib, s.compressor);
    try testing.expectEqual(@as(u32, 5), s.log_blocks);
    try testing.expectEqual(@as(u32, 2), s.lpt_blocks);
    try testing.expectEqual(@as(u32, 1), s.orphan_blocks);
    try testing.expectEqualStrings("5c000000-0000-0000-0000-000000000000", &s.uuidText());
}

test "what does not begin with a whole superblock is refused, each for what it is" {
    var image = made(.{});
    try testing.expectError(error.TooShort, Superblock.read(image[0 .. superblock_bytes - 1]));
    // a byte of the block size changed after the checksum was made
    image[header_bytes + at.block] ^= 1;
    try testing.expectError(error.Damaged, Superblock.read(&image));
    image = made(.{});
    // another node's type, with a checksum that is right for it
    image[20] = 0;
    restamp(&image);
    try testing.expectError(error.NotASuperblock, Superblock.read(&image));
    image = made(.{});
    image[0] = 0x1f;
    try testing.expectError(error.NotUbifs, Superblock.read(&image));
}

/// The test image's blocks: small, and only as large as the superblock needs.
const test_block = 8192;

/// A node of `kind`, `length` bytes, its sequence number `sequence`, at `place` of `image`,
/// with its checksum. Its body is a pattern of the sequence number.
fn put(image: []u8, place: usize, kind: u8, length: u32, sequence: u64) []u8 {
    const n = image[place..][0..length];
    for (n[header_bytes..], 0..) |*byte, i| byte.* = @truncate(i *% 7 +% sequence);
    std.mem.writeInt(u32, n[0..4], node_magic, .little);
    std.mem.writeInt(u64, n[8..16], sequence, .little);
    std.mem.writeInt(u32, n[16..20], length, .little);
    n[20] = kind;
    n[21] = 0;
    n[22] = 0;
    n[23] = 0;
    restamp(n);
    return n;
}

/// A padding node at `place`, followed by zeros up to `to`.
fn pad(image: []u8, place: usize, to: usize) void {
    const zeros: u32 = @intCast(to - place - pad_node_bytes);
    const n = image[place..][0..pad_node_bytes];
    @memset(n, 0);
    std.mem.writeInt(u32, n[0..4], node_magic, .little);
    std.mem.writeInt(u32, n[16..20], pad_node_bytes, .little);
    n[20] = pad_type;
    std.mem.writeInt(u32, n[24..28], zeros, .little);
    restamp(n);
    @memset(image[place + pad_node_bytes .. to], 0);
}

/// An image as mkfs.ubifs lays one out, made here: the superblock and an empty signature
/// node, the two master blocks, a log block, an LEB properties' block (not nodes), an empty
/// orphan block, and a main block holding two inodes with times of the moment `moment`, a
/// directory entry between them, a padding node, padding bytes, and nothing after.
fn layout(allocator: std.mem.Allocator, uuid_first: u8, moment: u32) ![]u8 {
    const blocks = 7;
    const im = try allocator.alloc(u8, blocks * test_block);
    @memset(im, 0xFF);
    im[0..superblock_bytes].* = made(.{ .min_io = 2048, .block = test_block, .blocks = blocks, .max_blocks = 40, .uuid_first = uuid_first, .log_blocks = 1, .lpt_blocks = 1, .orphan_blocks = 1 });
    // the signature node mkfs.ubifs leaves empty: of type 0, which is an inode's, in the superblock's block
    @memset(put(im, superblock_bytes, 0, 64, 900)[header_bytes..], 0);
    restamp(im[superblock_bytes..][0..64]);
    pad(im, superblock_bytes + 64, superblock_bytes + 2048);
    for (1..3) |b| {
        _ = put(im, b * test_block, 7, 512, 800);
        pad(im, b * test_block + 512, b * test_block + 2048);
    }
    // the log's commit start node, 32 bytes, then too little room for a padding node
    _ = put(im, 3 * test_block, 10, 32, 1);
    @memset(im[3 * test_block + 32 ..][0..16], padding_byte);
    // the LEB properties: bit fields with checksums of their own, no node magic
    for (im[4 * test_block ..][0..600], 0..) |*byte, i| byte.* = @truncate(i *% 13);
    // the main area
    const main = 6 * test_block;
    var place: usize = main;
    for ([_]struct { kind: u8, length: u32 }{ .{ .kind = inode_type, .length = inode_bytes + 12 }, .{ .kind = 2, .length = 57 }, .{ .kind = inode_type, .length = inode_bytes } }, 2..) |n, sequence| {
        const made_node = put(im, place, n.kind, n.length, sequence);
        if (n.kind == inode_type) {
            for (0..3) |t| std.mem.writeInt(u64, made_node[inode_times_at + 8 * t ..][0..8], moment + t, .little);
            for (0..3) |t| std.mem.writeInt(u32, made_node[inode_times_at + 24 + 4 * t ..][0..4], moment *% 3, .little);
            restamp(made_node);
        }
        place = std.mem.alignForward(usize, place + n.length, 8);
    }
    pad(im, place, main + 2048);
    _ = put(im, main + 2048, 1, 2048 - 20, 9);
    @memset(im[main + 4096 - 20 ..][0..20], padding_byte);
    return im;
}

test "two makings of one tree, at two moments with two UUIDs, are one image once set; its nodes stay sound" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const one = try layout(arena, 0x11, 1_765_000_000);
    const two = try layout(arena, 0x22, 1_765_000_777);
    try testing.expect(!std.mem.eql(u8, one, two));
    // every node: the superblock, the signature and a padding node; two masters, each with
    // a padding node; the commit start; two inodes, a directory entry, a padding node and a
    // data node
    const walked = try check(one);
    try testing.expectEqual(@as(u32, 13), walked.nodes);
    try testing.expectEqual(@as(u32, 2), walked.inodes);

    try testing.expectEqual(walked, try normalize(one));
    _ = try normalize(two);
    try testing.expectEqualSlices(u8, one, two);
    try testing.expectEqual(walked, try check(one));
    // the times are 0, and the signature node in the superblock's block is as it was
    const main = 6 * test_block;
    try testing.expect(std.mem.allEqual(u8, one[main + inode_times_at .. main + inode_times_end], 0));
    try testing.expect(std.mem.allEqual(u8, one[superblock_bytes + header_bytes ..][0 .. 64 - header_bytes], 0));
    // the UUID is of the version and variant of a maker's own scheme, and is not the one drawn
    const s = try Superblock.read(one);
    try testing.expectEqual(@as(u8, 0x80), s.uuid[6] & 0xF0);
    try testing.expectEqual(@as(u8, 0x80), s.uuid[8] & 0xC0);
    try testing.expect(s.uuid[0] != 0x11);
}

test "another tree is another UUID" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const one = try layout(arena, 0x11, 5);
    const other = try layout(arena, 0x11, 5);
    // a byte of the data node's body, and its checksum made again
    other[6 * test_block + 2048 + 100] ^= 1;
    restamp(other[6 * test_block + 2048 ..][0 .. 2048 - 20]);
    _ = try normalize(one);
    _ = try normalize(other);
    try testing.expect(!std.mem.eql(u8, (try Superblock.read(one)).uuid[0..], (try Superblock.read(other)).uuid[0..]));
}

test "an image with a node that is not sound, bytes that are no node, or a signature is refused, and left as it was" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    // the second inode's mode (after the first inode, 176 bytes, and the entry, 64; at 104
    // of the node) changed after its checksum was made
    const damaged = try layout(arena, 0x11, 5);
    damaged[6 * test_block + 240 + 104] ^= 1;
    const before = try arena.dupe(u8, damaged);
    try testing.expectError(error.NodeDamaged, normalize(damaged));
    try testing.expectEqualSlices(u8, before, damaged);
    // a byte written where nothing more is
    const stray = try layout(arena, 0x11, 5);
    stray[6 * test_block + 5000] = 0;
    try testing.expectError(error.NotANode, check(stray));
    // a node that says it is longer than what is left of its block (the empty orphan block)
    const long = try layout(arena, 0x11, 5);
    _ = put(long, 5 * test_block, 10, 128, 3);
    std.mem.writeInt(u32, long[5 * test_block + 16 ..][0..4], test_block + 8, .little);
    try testing.expectError(error.NodeDamaged, check(long));
    // a signed image
    const signed = try layout(arena, 0x11, 5);
    signed[0..superblock_bytes].* = made(.{ .min_io = 2048, .block = test_block, .blocks = 7, .max_blocks = 40, .log_blocks = 1, .lpt_blocks = 1, .orphan_blocks = 1, .flags = authentication_flag });
    try testing.expectError(error.Signed, normalize(signed));
    // fewer blocks than the superblock says
    const short = try layout(arena, 0x11, 5);
    try testing.expectError(error.TooShort, check(short[0 .. 6 * test_block]));
}
