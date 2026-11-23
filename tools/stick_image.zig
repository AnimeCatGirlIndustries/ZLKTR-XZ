//! Puts an exFAT volume behind a partition table, as a stick's image for the emulator's
//! machine (zbuild/stick.zig).
//!
//!   stick_image VOLUME SHA256 OUT
//!   stick_image describe IMAGE
//!
//! VOLUME is the volume as the exFAT tools' formatter made it; SHA256 is what its bytes are
//! pinned to. A volume that is anything else stops here: the same inputs are to give the
//! same stick, and a formatter that no longer does is said, not passed on. OUT is the
//! image: a table of one partition, the volume a megabyte in. It says nothing when it has
//! made one; `describe` says what an image is, for the step that installs it.
//!
//! It writes a partition table and nothing of a file system: the volume's every byte is
//! the formatter's.
const std = @import("std");

const Sha256 = std.crypto.hash.sha2.Sha256;

pub const sector_bytes = 512;
/// Where the volume begins: a megabyte in, which is where every partitioning tool of the
/// last fifteen years puts a stick's first partition.
pub const volume_at_bytes = 1024 * 1024;

/// The partition type of an exFAT volume in a table of this kind (it shares NTFS's).
const exfat_type = 0x07;

pub fn main(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(arena);
    const cwd = std.Io.Dir.cwd();
    if (args.len == 3 and std.mem.eql(u8, args[1], "describe")) {
        const made = try cwd.readFileAlloc(io, args[2], arena, .unlimited);
        var of_volume: [Sha256.digest_length]u8 = undefined;
        Sha256.hash(made[volume_at_bytes..], &of_volume, .{});
        std.debug.print("stick: {s}: {d} MiB: a partition table, and at 1 MiB an empty exFAT volume of {d} MiB, sha256 {s}: the bytes the formatter's pin holds it to, as every build of it has\n", .{ args[2], made.len / (1024 * 1024), (made.len - volume_at_bytes) / (1024 * 1024), std.fmt.bytesToHex(of_volume, .lower) });
        return 0;
    }
    if (args.len != 4) return error.Usage;

    const volume = try cwd.readFileAlloc(io, args[1], arena, .unlimited);
    var digest: [Sha256.digest_length]u8 = undefined;
    Sha256.hash(volume, &digest, .{});
    const have = std.fmt.bytesToHex(digest, .lower);
    if (!std.mem.eql(u8, &have, args[2])) {
        std.debug.print("stick: the formatter's volume is not the bytes it is pinned to: its SHA-256 is {s}, the pin {s}. The same package, label, GUID and serial gave other bytes: the pin in zbuild/stick.zig moves only once it is known why\n", .{ have, args[2] });
        return 1;
    }
    if (volume.len % sector_bytes != 0) return error.VolumeNotWholeSectors;

    var file = try cwd.createFile(io, args[3], .{});
    defer file.close(io);
    var buffer: [64 * 1024]u8 = undefined;
    var file_writer = file.writer(io, &buffer);
    const out = &file_writer.interface;
    try out.writeAll(&table(@intCast(volume.len / sector_bytes)));
    try out.splatByteAll(0, volume_at_bytes - sector_bytes);
    try out.writeAll(volume);
    try out.flush();
    return 0;
}

/// A disk's first sector: no boot code, one partition of `sectors` sectors beginning a
/// megabyte in, and the two bytes that say it is a table.
pub fn table(sectors: u32) [sector_bytes]u8 {
    var sector: [sector_bytes]u8 = @splat(0);
    const entry = sector[446..][0..16];
    // not the partition a machine starts from
    entry[0] = 0x00;
    // where it begins and ends by cylinder, head and sector: past what those can say, as
    // every disk over 8 GB has it; what is read is the two numbers after
    entry[1..4].* = .{ 0xFE, 0xFF, 0xFF };
    entry[4] = exfat_type;
    entry[5..8].* = .{ 0xFE, 0xFF, 0xFF };
    std.mem.writeInt(u32, entry[8..12], volume_at_bytes / sector_bytes, .little);
    std.mem.writeInt(u32, entry[12..16], sectors, .little);
    sector[510] = 0x55;
    sector[511] = 0xAA;
    return sector;
}

const testing = std.testing;

test "the table has one partition: the exFAT type, a megabyte in, as long as the volume" {
    const sector = table(63_488);
    try testing.expectEqual(@as(u8, 0x55), sector[510]);
    try testing.expectEqual(@as(u8, 0xAA), sector[511]);
    const entry = sector[446..462];
    try testing.expectEqual(@as(u8, 0x07), entry[4]);
    try testing.expectEqual(@as(u32, 2048), std.mem.readInt(u32, entry[8..12], .little));
    try testing.expectEqual(@as(u32, 63_488), std.mem.readInt(u32, entry[12..16], .little));
    // nothing before it, and the other three entries empty
    for (sector[0..446]) |b| try testing.expectEqual(@as(u8, 0), b);
    for (sector[462..510]) |b| try testing.expectEqual(@as(u8, 0), b);
}
