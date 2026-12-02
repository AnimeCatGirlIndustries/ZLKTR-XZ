//! What `mtd-block-write` decides, with nothing done: what it was asked, whether the device
//! and the place are ones a raw erase block may be written at, how long that block's file
//! must be, and which of its pages are programmed. Pure: the program (mtd_block_write.zig)
//! reads the file, asks the device and carries this out.
//!
//! A raw erase block is every page of the block in order, each as its data and then its
//! spare bytes, exactly as they are to lie on the chip: the caller has made the error
//! correction and the spare bytes itself.
const std = @import("std");
const os = @import("os");

/// What the program was asked.
pub const Asked = union(enum) {
    /// `--version`, alone.
    version,
    /// DEVICE OFFSET FILE.
    write: Write,

    pub const Write = struct {
        /// The MTD character device of the partition.
        device: [*:0]const u8,
        /// Where the block starts, in bytes from the partition's start.
        offset: u64,
        /// The file holding the raw block.
        file: [*:0]const u8,
    };
};

/// The program's arguments after its own name, read in their order: `--version` alone; or
/// a device, then an offset (decimal, or with `0x`, `0o` or `0b` before it), then a file,
/// and nothing after. An offset that is no number is the standard library's own error for
/// it; everything else that is not one of the two forms is `Arguments`.
pub fn asked(args: []const [*:0]const u8) error{ Arguments, Overflow, InvalidCharacter }!Asked {
    if (args.len == 0) return error.Arguments;
    if (std.mem.eql(u8, std.mem.sliceTo(args[0], 0), "--version")) return if (args.len == 1) .version else error.Arguments;
    if (args.len < 2) return error.Arguments;
    const offset = try std.fmt.parseInt(u64, std.mem.sliceTo(args[1], 0), 0);
    if (args.len != 3) return error.Arguments;
    return .{ .write = .{ .device = args[0], .offset = offset, .file = args[2] } };
}

/// One erase block as it is written: its pages, and what a page is.
pub const Block = struct {
    pages: u32,
    page_bytes: u32,
    spare_bytes: u32,

    /// A page of a raw block: its data and its spare bytes, and where in the erase block
    /// its data goes.
    pub const Page = struct {
        /// In bytes from the erase block's start.
        at: u64,
        data: []const u8,
        spare: []const u8,
    };

    /// A page's length in a raw block: its data and its spare bytes.
    pub fn rawPageBytes(b: Block) u64 {
        return @as(u64, b.page_bytes) + b.spare_bytes;
    }

    /// The length a raw block's file must have, exactly.
    pub fn rawBytes(b: Block) u64 {
        return b.pages * b.rawPageBytes();
    }

    /// Page `n` of the raw block `raw`, which is `rawBytes` long; or null when every byte of
    /// it, data and spare, is 0xff. That is what an erased page holds: such a page is left
    /// as the erase made it and is not programmed.
    pub fn page(b: Block, raw: []const u8, n: u32) ?Page {
        const stride: usize = @intCast(b.rawPageBytes());
        const bytes = raw[n * stride ..][0..stride];
        if (std.mem.allEqual(u8, bytes, 0xff)) return null;
        return .{ .at = @as(u64, n) * b.page_bytes, .data = bytes[0..b.page_bytes], .spare = bytes[b.page_bytes..] };
    }
};

/// The erase block at `offset` of the device that says `info` of itself, to be written from
/// a file of `raw_len` bytes; or why it is not written. `InvalidGeometry`: the device is no
/// NAND or cannot be written, it gives no size for its erase block, its page or its spare
/// bytes, its erase block is not whole pages, the offset is not an erase block's start, or
/// the block does not lie whole inside the device. `InvalidLength`: the file is not exactly
/// the block's pages, each with its spare bytes. Nothing is erased or written for either.
pub fn accepted(info: os.mtd.Info, offset: u64, raw_len: u64) error{ InvalidGeometry, InvalidLength }!Block {
    if (info.kind != os.mtd.nand and info.kind != os.mtd.mlc_nand) return error.InvalidGeometry;
    if (info.flags & os.mtd.writeable == 0) return error.InvalidGeometry;
    if (info.erase_bytes == 0 or info.page_bytes == 0 or info.spare_bytes == 0) return error.InvalidGeometry;
    if (info.erase_bytes % info.page_bytes != 0) return error.InvalidGeometry;
    if (offset % info.erase_bytes != 0) return error.InvalidGeometry;
    if (offset > info.size or info.erase_bytes > info.size - offset) return error.InvalidGeometry;
    const block: Block = .{ .pages = info.erase_bytes / info.page_bytes, .page_bytes = info.page_bytes, .spare_bytes = info.spare_bytes };
    if (raw_len != block.rawBytes()) return error.InvalidLength;
    return block;
}

const testing = std.testing;

/// A device made here: a writable NAND of 8 KiB, with 512-byte pages that have 16 spare
/// bytes, erased 2 KiB at a time. A raw block of it is 4 pages of 528 bytes.
const small: os.mtd.Info = .{ .kind = os.mtd.nand, .flags = os.mtd.writeable, .size = 8192, .erase_bytes = 2048, .page_bytes = 512, .spare_bytes = 16 };
const small_raw = 4 * (512 + 16);

test "the arguments are --version alone, or a device, an offset and a file" {
    try testing.expectEqual(Asked.version, try asked(&.{"--version"}));
    const write = (try asked(&.{ "/dev/mtd4", "131072", "/tmp/block" })).write;
    try testing.expectEqualStrings("/dev/mtd4", std.mem.sliceTo(write.device, 0));
    try testing.expectEqual(@as(u64, 131072), write.offset);
    try testing.expectEqualStrings("/tmp/block", std.mem.sliceTo(write.file, 0));
    // the offset as a caller may write it: hexadecimal by its prefix
    try testing.expectEqual(@as(u64, 0x20000), (try asked(&.{ "/dev/mtd4", "0x20000", "/tmp/block" })).write.offset);
}

test "anything else is refused: no argument, one that is not --version, a word after it, two, four, an offset that is no number" {
    try testing.expectError(error.Arguments, asked(&.{}));
    try testing.expectError(error.Arguments, asked(&.{"/dev/mtd4"}));
    try testing.expectError(error.Arguments, asked(&.{ "/dev/mtd4", "0" }));
    try testing.expectError(error.Arguments, asked(&.{ "/dev/mtd4", "0", "/tmp/block", "more" }));
    try testing.expectError(error.InvalidCharacter, asked(&.{ "/dev/mtd4", "second", "/tmp/block" }));
    // one more than the largest offset there is, and one below the smallest
    try testing.expectError(error.Overflow, asked(&.{ "/dev/mtd4", "18446744073709551616", "/tmp/block" }));
    try testing.expectError(error.Overflow, asked(&.{ "/dev/mtd4", "-2048", "/tmp/block" }));
    // --version is asked alone
    try testing.expectError(error.Arguments, asked(&.{ "--version", "now" }));
    try testing.expectError(error.Arguments, asked(&.{ "--version", "0", "/tmp/block" }));
}

test "a block of a writable NAND at an erase block's start is accepted: its pages, and its raw length" {
    const block = try accepted(small, 2048, small_raw);
    try testing.expectEqual(Block{ .pages = 4, .page_bytes = 512, .spare_bytes = 16 }, block);
    try testing.expectEqual(@as(u64, 528), block.rawPageBytes());
    try testing.expectEqual(@as(u64, 2112), block.rawBytes());
    // the first and the last block of the device, and MLC NAND as well as SLC
    _ = try accepted(small, 0, small_raw);
    _ = try accepted(small, 6144, small_raw);
    var mlc = small;
    mlc.kind = os.mtd.mlc_nand;
    _ = try accepted(mlc, 0, small_raw);
}

test "the unit's NAND: 2048-byte pages with 64 spare bytes, 128 KiB erase blocks; a raw block is 64 pages, 135,168 bytes" {
    // a 1 MiB partition of it
    const unit: os.mtd.Info = .{ .kind = os.mtd.nand, .flags = os.mtd.writeable, .size = 1024 * 1024, .erase_bytes = 128 * 1024, .page_bytes = 2048, .spare_bytes = 64 };
    const block = try accepted(unit, 128 * 1024, 135_168);
    try testing.expectEqual(@as(u32, 64), block.pages);
    try testing.expectEqual(@as(u64, 135_168), block.rawBytes());
}

test "an offset that is not an erase block's start, or a block past the device's end, is refused" {
    // one page in, one byte in, one byte short of the next block
    try testing.expectError(error.InvalidGeometry, accepted(small, 512, small_raw));
    try testing.expectError(error.InvalidGeometry, accepted(small, 1, small_raw));
    try testing.expectError(error.InvalidGeometry, accepted(small, 4095, small_raw));
    // the device's end, the block after it, and the largest offset there is
    try testing.expectError(error.InvalidGeometry, accepted(small, 8192, small_raw));
    try testing.expectError(error.InvalidGeometry, accepted(small, 10240, small_raw));
    try testing.expectError(error.InvalidGeometry, accepted(small, std.math.maxInt(u64), small_raw));
}

test "a device that is no NAND, that cannot be written, or whose geometry is none is refused" {
    // each made here from the small device with the one field under test changed
    var nor = small;
    nor.kind = 3;
    try testing.expectError(error.InvalidGeometry, accepted(nor, 0, small_raw));
    var read_only = small;
    read_only.flags = 0;
    try testing.expectError(error.InvalidGeometry, accepted(read_only, 0, small_raw));
    var no_erase = small;
    no_erase.erase_bytes = 0;
    try testing.expectError(error.InvalidGeometry, accepted(no_erase, 0, small_raw));
    var no_page = small;
    no_page.page_bytes = 0;
    try testing.expectError(error.InvalidGeometry, accepted(no_page, 0, small_raw));
    var no_spare = small;
    no_spare.spare_bytes = 0;
    try testing.expectError(error.InvalidGeometry, accepted(no_spare, 0, 4 * 512));
    // an erase block that is not whole pages
    var ragged = small;
    ragged.erase_bytes = 2000;
    try testing.expectError(error.InvalidGeometry, accepted(ragged, 0, small_raw));
    // a device smaller than one erase block
    var tiny = small;
    tiny.size = 1024;
    try testing.expectError(error.InvalidGeometry, accepted(tiny, 0, small_raw));
}

test "a file that is not exactly the block's raw length is refused: a byte short, a byte long, the data without the spare bytes, nothing" {
    try testing.expectError(error.InvalidLength, accepted(small, 0, small_raw - 1));
    try testing.expectError(error.InvalidLength, accepted(small, 0, small_raw + 1));
    try testing.expectError(error.InvalidLength, accepted(small, 0, 2048));
    try testing.expectError(error.InvalidLength, accepted(small, 0, 0));
    // the geometry is judged first: a wrong place with a wrong length is a wrong place
    try testing.expectError(error.InvalidGeometry, accepted(small, 512, 5));
}

test "a page is its data, then its spare bytes, at its place in the block; a page that is all 0xff is not programmed" {
    const block = try accepted(small, 0, small_raw);
    // made here: the block erased but for one data byte of page 1 and one spare byte of
    // page 3, so pages 0 and 2 stay as the erase made them
    var raw: [small_raw]u8 = @splat(0xff);
    raw[528 + 7] = 0x00;
    raw[3 * 528 + 512 + 15] = 0xa5;
    try testing.expectEqual(@as(?Block.Page, null), block.page(&raw, 0));
    try testing.expectEqual(@as(?Block.Page, null), block.page(&raw, 2));
    const first = block.page(&raw, 1).?;
    try testing.expectEqual(@as(u64, 512), first.at);
    try testing.expectEqual(@as(usize, 512), first.data.len);
    try testing.expectEqual(@as(usize, 16), first.spare.len);
    try testing.expectEqual(@as(u8, 0x00), first.data[7]);
    const last = block.page(&raw, 3).?;
    try testing.expectEqual(@as(u64, 1536), last.at);
    try testing.expectEqual(@as(u8, 0xa5), last.spare[15]);
    // the page's bytes are the block's own, not a copy
    try testing.expectEqual(@intFromPtr(&raw[3 * 528]), @intFromPtr(last.data.ptr));
}
