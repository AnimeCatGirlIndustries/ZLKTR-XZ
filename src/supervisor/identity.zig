//! The unit's identity: its Ethernet address and serial number, as the U-Boot environment
//! holds them.
//!
//! A function of the environment's bytes; nothing is read or written here.
const std = @import("std");

/// One environment sector: a little-endian CRC-32 of the rest, then `name=value` strings,
/// each ended by a zero byte, the list ended by a second one.
pub const sector_bytes = 0x20000;
/// The longest serial number kept. The unit's is 12 characters.
const serial_max = 32;

/// The address U-Boot's default environment carries (`CONFIG_ETHADDR` in the vendor's
/// `mx6q_sabresd.h`): every unit whose environment was rewritten has it, so it is no
/// unit's own.
const default_mac = [6]u8{ 0x00, 0x04, 0x9f, 0x02, 0x68, 0x5e };

pub const Identity = struct {
    mac: [6]u8,
    serial: [serial_max]u8,
    serial_len: u8,

    pub fn serialText(id: *const Identity) []const u8 {
        return id.serial[0..id.serial_len];
    }
};

/// Why a sector yields no identity. The names are what the record says after `missing`.
pub const Missing = enum {
    /// the sector is not an environment: its checksum does not match
    @"no-environment",
    /// an environment without `ethaddr`, or with one that is not six hexadecimal bytes
    @"no-address",
    /// `ethaddr` is the default environment's, or not a single station's address
    @"default-address",
    /// an environment without `serial_num`, or with one too long or not printable
    @"no-serial",
};

pub const Result = union(enum) {
    found: Identity,
    missing: Missing,
};

/// The value of `name` in an environment's strings, or null.
fn value(strings: []const u8, name: []const u8) ?[]const u8 {
    var rest = strings;
    while (rest.len > 0 and rest[0] != 0) {
        const end = std.mem.indexOfScalar(u8, rest, 0) orelse return null;
        const item = rest[0..end];
        if (item.len > name.len and item[name.len] == '=' and std.mem.eql(u8, item[0..name.len], name)) {
            return item[name.len + 1 ..];
        }
        rest = rest[end + 1 ..];
    }
    return null;
}

/// An address as the loader and sysfs write it: six hex pairs between colons.
pub fn parseMac(text: []const u8) ?[6]u8 {
    if (text.len != 17) return null;
    var mac: [6]u8 = undefined;
    for (0..6) |i| {
        if (i > 0 and text[i * 3 - 1] != ':') return null;
        mac[i] = std.fmt.parseInt(u8, text[i * 3 ..][0..2], 16) catch return null;
    }
    return mac;
}

/// The identity one environment sector holds.
pub fn fromSector(sector: []const u8) Result {
    if (sector.len != sector_bytes) return .{ .missing = .@"no-environment" };
    if (std.mem.readInt(u32, sector[0..4], .little) != std.hash.Crc32.hash(sector[4..])) {
        return .{ .missing = .@"no-environment" };
    }
    const strings = sector[4..];
    const mac = parseMac(value(strings, "ethaddr") orelse return .{ .missing = .@"no-address" }) orelse
        return .{ .missing = .@"no-address" };
    // the group bit, or all zeros: not an address a station has
    if (std.mem.eql(u8, &mac, &default_mac) or mac[0] & 1 != 0 or std.mem.allEqual(u8, &mac, 0)) {
        return .{ .missing = .@"default-address" };
    }
    const serial = value(strings, "serial_num") orelse return .{ .missing = .@"no-serial" };
    if (serial.len == 0 or serial.len > serial_max) return .{ .missing = .@"no-serial" };
    for (serial) |c| if (c <= ' ' or c > '~') return .{ .missing = .@"no-serial" };
    var id: Identity = .{ .mac = mac, .serial = undefined, .serial_len = @intCast(serial.len) };
    @memset(&id.serial, 0);
    @memcpy(id.serial[0..serial.len], serial);
    return .{ .found = id };
}

/// The identity record the supervisor publishes: two lines, `mac` and `serial`.
pub fn record(id: *const Identity, out: []u8) []const u8 {
    return std.fmt.bufPrint(out, "mac {x:0>2}:{x:0>2}:{x:0>2}:{x:0>2}:{x:0>2}:{x:0>2}\nserial {s}\n", .{
        id.mac[0], id.mac[1], id.mac[2], id.mac[3], id.mac[4], id.mac[5], id.serialText(),
    }) catch unreachable;
}

pub const record_max = 4 + 17 + 1 + 7 + serial_max + 1;

const testing = std.testing;

/// An environment sector holding these strings.
fn testSector(strings: []const u8) [sector_bytes]u8 {
    var s: [sector_bytes]u8 = @splat(0);
    @memcpy(s[4..][0..strings.len], strings);
    std.mem.writeInt(u32, s[0..4], std.hash.Crc32.hash(s[4..]), .little);
    return s;
}

test "an environment with both values is the identity" {
    const s = testSector("bootdelay=0\x00ethaddr=02:12:34:AB:cd:Ef\x00kernel_bank=A\x00serial_num=ABCD012345EF\x00");
    const r = fromSector(&s);
    try testing.expect(r == .found);
    try testing.expectEqualSlices(u8, &.{ 0x02, 0x12, 0x34, 0xab, 0xcd, 0xef }, &r.found.mac);
    try testing.expectEqualStrings("ABCD012345EF", r.found.serialText());
    var buf: [record_max]u8 = undefined;
    try testing.expectEqualStrings("mac 02:12:34:ab:cd:ef\nserial ABCD012345EF\n", record(&r.found, &buf));
}

test "a sector that is not an environment" {
    var s = testSector("ethaddr=02:12:34:ab:cd:ef\x00serial_num=X1\x00");
    s[100] ^= 1;
    try testing.expectEqual(Missing.@"no-environment", fromSector(&s).missing);
    const blank: [sector_bytes]u8 = @splat(0xff);
    try testing.expectEqual(Missing.@"no-environment", fromSector(&blank).missing);
    try testing.expectEqual(Missing.@"no-environment", fromSector(blank[0..100]).missing);
}

test "the default environment's address is nobody's" {
    const s = testSector("ethaddr=00:04:9f:02:68:5e\x00serial_num=X1\x00");
    try testing.expectEqual(Missing.@"default-address", fromSector(&s).missing);
    const group = testSector("ethaddr=01:00:5e:00:00:01\x00serial_num=X1\x00");
    try testing.expectEqual(Missing.@"default-address", fromSector(&group).missing);
    const zero = testSector("ethaddr=00:00:00:00:00:00\x00serial_num=X1\x00");
    try testing.expectEqual(Missing.@"default-address", fromSector(&zero).missing);
}

test "a missing or malformed address" {
    const none = testSector("bootdelay=0\x00serial_num=X1\x00");
    try testing.expectEqual(Missing.@"no-address", fromSector(&none).missing);
    for ([_][]const u8{ "ethaddr=02:12:34:ab:cd\x00", "ethaddr=02-12-34-ab-cd-ef\x00", "ethaddr=02:12:34:ab:cd:eg\x00", "ethaddr=\x00" }) |bad| {
        const s = testSector(bad);
        try testing.expectEqual(Missing.@"no-address", fromSector(&s).missing);
    }
    // a name that only starts the same is not the name
    const other = testSector("ethaddr2=02:12:34:ab:cd:ef\x00xethaddr=02:12:34:ab:cd:ef\x00serial_num=X1\x00");
    try testing.expectEqual(Missing.@"no-address", fromSector(&other).missing);
}

test "a missing or unusable serial number" {
    const none = testSector("ethaddr=02:12:34:ab:cd:ef\x00");
    try testing.expectEqual(Missing.@"no-serial", fromSector(&none).missing);
    const empty = testSector("ethaddr=02:12:34:ab:cd:ef\x00serial_num=\x00");
    try testing.expectEqual(Missing.@"no-serial", fromSector(&empty).missing);
    const long = testSector("ethaddr=02:12:34:ab:cd:ef\x00serial_num=0123456789012345678901234567890123\x00");
    try testing.expectEqual(Missing.@"no-serial", fromSector(&long).missing);
    const spaced = testSector("ethaddr=02:12:34:ab:cd:ef\x00serial_num=AB CD\x00");
    try testing.expectEqual(Missing.@"no-serial", fromSector(&spaced).missing);
}

test "strings after the list's end are not read" {
    const s = testSector("bootdelay=0\x00\x00ethaddr=02:12:34:ab:cd:ef\x00serial_num=X1\x00");
    try testing.expectEqual(Missing.@"no-address", fromSector(&s).missing);
}
