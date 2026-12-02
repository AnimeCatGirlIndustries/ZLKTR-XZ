//! mtd-block-write: one raw erase block written to a NAND partition, and nothing else.
//!
//!     mtd-block-write DEVICE OFFSET FILE
//!     mtd-block-write --version
//!
//! FILE holds the block as it is to lie on the chip: every page in order, its data then its
//! spare bytes. The block at OFFSET of DEVICE is erased, and each page that is not all 0xff
//! is programmed raw. The first thing that fails ends it there: no block is marked bad,
//! nothing is written elsewhere in its place, nothing is tried again and nothing is erased
//! a second time. What is written in which order, and whether it then reads back as it
//! should, is the caller's: the controller's software, over SSH, on a unit in recovery.
//!
//! It says nothing when it has written the block and ends with status 0. Otherwise it says
//! why in one word on standard error (`Failed`) and ends with status 1. `--version` writes
//! `mtd-block-write v1` to standard output. The form, the words and the statuses are
//! published: docs/components/recovery/spec/README.md.
const std = @import("std");
const os = @import("os");
const block = @import("recovery").block;

/// What `--version` writes. The caller refuses a writer that says anything else.
const version = "mtd-block-write v1\n";

/// The most a block's file may hold, and it must hold less: 256 KiB, the old project's
/// number (xzii recovery/mtd.zig), nearly twice the unit's raw block of 135,168 bytes.
const file_limit = 256 * 1024;

/// Where the file is read to. The program's one buffer, and not on its stack.
var file_bytes: [file_limit]u8 = undefined;

/// Why nothing, or not everything, was written: the word said on standard error.
const Failed = error{
    /// Not one of the two forms.
    Arguments,
    /// The offset is a number too large, or no number.
    Overflow,
    InvalidCharacter,
    /// FILE could not be opened, could not be read, or holds `file_limit` bytes or more.
    InputOpen,
    InputRead,
    InputTooLarge,
    /// DEVICE could not be opened for reading and writing.
    DeviceOpen,
    /// The kernel refused one of the flash's calls: the device's geometry, the block's bad
    /// mark, the erase, or a page's programming. What was done before it stays done.
    MtdIoctl,
    /// The device or the place is not one a raw block is written at, or the file is not a
    /// raw block's length (block.zig, `accepted`). Nothing was erased.
    InvalidGeometry,
    InvalidLength,
    /// The block is marked bad. Nothing was erased.
    BadBlock,
};

pub fn main(init: std.process.Init.Minimal) u8 {
    run(init.args.vector) catch |failed| {
        _ = os.sys.write(2, @errorName(failed));
        _ = os.sys.write(2, "\n");
        return 1;
    };
    return 0;
}

fn run(vector: []const [*:0]const u8) Failed!void {
    const asked = try block.asked(if (vector.len == 0) vector else vector[1..]);
    const write = switch (asked) {
        .version => {
            _ = os.sys.write(1, version);
            return;
        },
        .write => |write| write,
    };
    // the file whole, before the device is opened
    const raw = try read(write.file);
    const device = os.sys.open(write.device, .{ .ACCMODE = .RDWR }, 0) orelse return error.DeviceOpen;
    defer os.sys.close(device);
    const info = os.mtd.info(device) orelse return error.MtdIoctl;
    const accepted = try block.accepted(info, write.offset, raw.len);
    if (os.mtd.blockIsBad(device, write.offset) orelse return error.MtdIoctl) return error.BadBlock;
    if (os.mtd.erase(device, write.offset, info.erase_bytes) != .SUCCESS) return error.MtdIoctl;
    var n: u32 = 0;
    while (n < accepted.pages) : (n += 1) {
        const page = accepted.page(raw, n) orelse continue;
        if (os.mtd.programRaw(device, write.offset + page.at, page.data, page.spare) != .SUCCESS) return error.MtdIoctl;
    }
}

/// The whole of the file at `path`, which must be shorter than the buffer.
fn read(path: [*:0]const u8) Failed![]const u8 {
    const file = os.sys.open(path, .{ .ACCMODE = .RDONLY }, 0) orelse return error.InputOpen;
    defer os.sys.close(file);
    var used: usize = 0;
    while (used < file_bytes.len) {
        switch (os.sys.read(file, file_bytes[used..])) {
            .err => return error.InputRead,
            .bytes => |bytes| {
                if (bytes.len == 0) return file_bytes[0..used];
                used += bytes.len;
            },
        }
    }
    return error.InputTooLarge;
}
