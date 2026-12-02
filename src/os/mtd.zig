//! A partition of a raw flash chip as the kernel gives it: an MTD character device
//! (/dev/mtdN), what it says of its own geometry, and the three calls one erase block is
//! written with: whether the block is marked bad, its erase, and one page programmed with
//! its spare bytes, raw (no error correction made or placed by the kernel). The structures
//! and the request numbers are the kernel's own (Linux include/uapi/mtd/mtd-abi.h).
const std = @import("std");
const ioctl = @import("ioctl.zig");
const sys = @import("sys.zig");

const linux = std.os.linux;

/// What a device says of itself (`struct mtd_info_user`, MEMGETINFO).
pub const Info = extern struct {
    /// The kind of chip: `nand` and `mlc_nand` are the two a page with spare bytes is of.
    kind: u8,
    flags: u32,
    /// Of the whole device (a partition is one), in bytes.
    size: u32,
    /// The least that is erased at once.
    erase_bytes: u32,
    /// The least that is written at once: a page.
    page_bytes: u32,
    /// A page's spare bytes, beside its data (the out-of-band area).
    spare_bytes: u32,
    padding: u64 = 0,
};

/// `Info.kind`: SLC NAND and MLC NAND (MTD_NANDFLASH, MTD_MLCNANDFLASH).
pub const nand: u8 = 4;
pub const mlc_nand: u8 = 8;

/// `Info.flags`: the device can be written (MTD_WRITEABLE).
pub const writeable: u32 = 0x400;

/// MEMERASE64's argument (`struct erase_info_user64`).
const Erase = extern struct { start: u64, length: u64 };

/// MEMWRITE's argument (`struct mtd_write_req`): where, how much data and how many spare
/// bytes, the two buffers' addresses, and how the spare bytes are placed.
const Write = extern struct {
    start: u64,
    len: u64,
    spare_len: u64,
    data: u64,
    spare: u64,
    mode: u8,
    padding: [7]u8 = @splat(0),
};

/// `Write.mode`: the page as it is given, data and spare bytes, with nothing of the
/// kernel's put in or left out (MTD_OPS_RAW).
const raw_mode: u8 = 2;

/// The requests, all of type 'M' (the header's MEMGETINFO, MEMGETBADBLOCK, MEMERASE64 and
/// MEMWRITE).
const get_info = ioctl.number(.read, 'M', 1, @sizeOf(Info));
const get_bad_block = ioctl.number(.write, 'M', 11, @sizeOf(i64));
const erase_64 = ioctl.number(.write, 'M', 20, @sizeOf(Erase));
const write_request = ioctl.number(.read_write, 'M', 24, @sizeOf(Write));

/// What the device open at `fd` says of itself. Null when it does not answer: it is no MTD
/// device.
pub fn info(fd: i32) ?Info {
    var said: Info = undefined;
    return if (sys.ioctl(fd, get_info, @intFromPtr(&said)) == .SUCCESS) said else null;
}

/// Whether the erase block at `offset` is marked bad. Null when the kernel refuses to say.
pub fn blockIsBad(fd: i32, offset: u64) ?bool {
    var at: i64 = @intCast(offset);
    const rc = linux.ioctl(fd, get_bad_block, @intFromPtr(&at));
    return if (sys.failed(rc)) null else rc != 0;
}

/// Erase `length` bytes from `offset`, both whole erase blocks. The kernel's error: SUCCESS
/// when they are erased.
pub fn erase(fd: i32, offset: u64, length: u64) linux.E {
    var request: Erase = .{ .start = offset, .length = length };
    return sys.ioctl(fd, erase_64, @intFromPtr(&request));
}

/// Program the page at `offset` with `data` and its spare bytes with `spare`, raw. The
/// kernel's error: SUCCESS when the page is programmed.
pub fn programRaw(fd: i32, offset: u64, data: []const u8, spare: []const u8) linux.E {
    var request: Write = .{
        .start = offset,
        .len = data.len,
        .spare_len = spare.len,
        .data = @intFromPtr(data.ptr),
        .spare = @intFromPtr(spare.ptr),
        .mode = raw_mode,
    };
    return sys.ioctl(fd, write_request, @intFromPtr(&request));
}

const testing = std.testing;

test "the structures are laid out as the kernel's: 32, 16 and 48 bytes, each 64-bit field on an 8-byte boundary" {
    try testing.expectEqual(@as(usize, 32), @sizeOf(Info));
    try testing.expectEqual(@as(usize, 4), @offsetOf(Info, "flags"));
    try testing.expectEqual(@as(usize, 20), @offsetOf(Info, "spare_bytes"));
    try testing.expectEqual(@as(usize, 24), @offsetOf(Info, "padding"));
    try testing.expectEqual(@as(usize, 16), @sizeOf(Erase));
    try testing.expectEqual(@as(usize, 48), @sizeOf(Write));
    try testing.expectEqual(@as(usize, 32), @offsetOf(Write, "spare"));
    try testing.expectEqual(@as(usize, 40), @offsetOf(Write, "mode"));
}

test "the request numbers are the kernel's: MEMGETINFO, MEMGETBADBLOCK, MEMERASE64, MEMWRITE" {
    // as the header's macros give them for these sizes: _IOR('M', 1, 32 bytes),
    // _IOW('M', 11, 8 bytes), _IOW('M', 20, 16 bytes), _IOWR('M', 24, 48 bytes)
    try testing.expectEqual(@as(u32, 0x80204d01), get_info);
    try testing.expectEqual(@as(u32, 0x40084d0b), get_bad_block);
    try testing.expectEqual(@as(u32, 0x40104d14), erase_64);
    try testing.expectEqual(@as(u32, 0xc0304d18), write_request);
}
