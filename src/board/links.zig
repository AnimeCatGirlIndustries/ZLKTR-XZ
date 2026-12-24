//! The microcontrollers of the control surface the deck talks to, and the links to them: the
//! power controller, the mixer and the two jogs. Each is a node of the kernel's link driver;
//! a read gives one reply of the microcontroller's, a write is one frame to it. The panel's
//! microcontroller has a port from the SoC too, but for its firmware's update only (the
//! service manual's schematic, "PNL_xCS1: For Update from i.MX"): its keys, knobs and lights
//! travel on the mixer's link, so the deck has no link to it, and the kernel transfers on
//! that port only when an update tool writes (its node `/dev/mcu-panel-update`).
//!
//! The authority for every number here is the driver's own table: xz-linux,
//! xz/docs/mculink/spec/README.md, "The table of kinds" and "Device tree". The driver is
//! what runs, so where this table and that one differ this one is wrong. It is here, and
//! not in the deck program, because the emulator's runner speaks for the far end of the
//! links and must agree with the program without being made of it.
const std = @import("std");

pub const Id = enum(u3) {
    power,
    mixer,
    jog_l,
    jog_r,
};

pub const count = std.enums.values(Id).len;

/// When the driver transfers with a microcontroller.
pub const Pacing = enum {
    /// Every 2 ms from binding, whatever the device does.
    polled,
    /// Once each time the device asserts its ready line: the driver adds no least gap.
    gated,
};

pub const Link = struct {
    id: Id,
    /// The device's name in the device tree, which a log and a count are named by.
    label: []const u8,
    /// Its node.
    node: [:0]const u8,
    /// Bytes in a reply: what one read's frame holds.
    read: u16,
    /// Bytes in a frame written to it.
    write: u16,
    pacing: Pacing,
    /// Where in a written frame the driver puts its own two-byte counter, big endian, on
    /// every transfer; null where it puts none. The driver also stamps every written frame's
    /// tail (the check and its two zeros) on the links that have a counter.
    counter: ?u16 = null,
};

pub const table = [count]Link{
    .{ .id = .power, .label = "power", .node = "/dev/mcu-power", .read = 36, .write = 116, .pacing = .polled },
    .{ .id = .mixer, .label = "mixer", .node = "/dev/mcu-mixer", .read = 56, .write = 96, .pacing = .gated, .counter = 8 },
    .{ .id = .jog_l, .label = "jog-l", .node = "/dev/mcu-jog-l", .read = 24, .write = 148, .pacing = .gated, .counter = 78 },
    .{ .id = .jog_r, .label = "jog-r", .node = "/dev/mcu-jog-r", .read = 24, .write = 148, .pacing = .gated, .counter = 78 },
};

comptime {
    for (table, 0..) |link, i| std.debug.assert(@backingInt(link.id) == i);
}

pub fn of(id: Id) Link {
    return table[@backingInt(id)];
}

/// Where the power controller's reply says the machine's power switch: 1 on, 0 off (the
/// spec, "The power switch").
pub const power_switch_byte = 27;

/// Where it says each deck's SHIFT key, the left's then the right's, and the second key,
/// labelled REC, which alone wakes the controller from standby: bit 0, 1 while down (the
/// spec, "Standby and wake").
pub const power_shift_bytes = [2]u8{ 11, 23 };
pub const power_second_key_byte = 24;

/// The longest reply of any link.
pub const max_read = blk: {
    var m: u16 = 0;
    for (table) |link| m = @max(m, link.read);
    break :blk m;
};

/// The longest frame written to any link.
pub const max_write = blk: {
    var m: u16 = 0;
    for (table) |link| m = @max(m, link.write);
    break :blk m;
};

/// How every frame ends, either way: the check over all the bytes before it, high byte
/// first, then two zero bytes.
pub const check_len = 2;
pub const tail_len = check_len + 2;

/// The check of a frame's bytes: CRC-16/X-25 (reflected polynomial 0x8408, initial value
/// and final XOR 0xFFFF).
pub fn check(bytes: []const u8) u16 {
    return std.hash.crc.@"CRC-16/IBM-SDLC".hash(bytes);
}

/// Whether a whole frame carries the check of its own bytes.
pub fn checked(frame: []const u8) bool {
    if (frame.len < tail_len) return false;
    const covered = frame.len - tail_len;
    return check(frame[0..covered]) == std.mem.readInt(u16, frame[covered..][0..check_len], .big);
}

/// Give a whole frame the check of its own bytes.
pub fn stamp(frame: []u8) void {
    const covered = frame.len - tail_len;
    std.mem.writeInt(u16, frame[covered..][0..check_len], check(frame[0..covered]), .big);
}

const testing = std.testing;

test "the check is CRC-16/X-25" {
    try testing.expectEqual(@as(u16, 0x906e), check("123456789"));
}

test "the bytes each reply's check covers are the driver's table's" {
    // xz-linux, the table of kinds: 0 to 31, 0 to 51, 0 to 19
    const covered = [count]usize{ 32, 52, 20, 20 };
    for (table, covered) |link, n| try testing.expectEqual(n, link.read - tail_len);
    try testing.expectEqual(@as(u16, 56), max_read);
    try testing.expectEqual(@as(u16, 148), max_write);
}

test "a frame is checked whole: its check, a changed byte, a frame too short to hold one" {
    var frame: [of(.jog_l).read]u8 = @splat(0);
    frame[10] = 0x7a;
    const covered = frame.len - tail_len;
    try testing.expect(!checked(&frame));
    stamp(&frame);
    try testing.expectEqual(check(frame[0..covered]), std.mem.readInt(u16, frame[covered..][0..check_len], .big));
    try testing.expect(checked(&frame));
    frame[3] ^= 1;
    try testing.expect(!checked(&frame));
    try testing.expect(!checked(frame[0..3]));
}
