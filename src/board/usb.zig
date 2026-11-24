//! The unit's two USB-A sockets, where a drive or a MIDI device is plugged. Both are behind
//! one hub on the SoC's second host port, so the kernel names what is in them by the hub's
//! ports: `1-1.1` and `1-1.2` (xz-linux's tree, `usb-hub@44` under `&usbh1`; xz-emu's
//! docs/spec/README.md, "A USB stick", which has the same names on the emulator's machine).
//!
//! The panel's labels are the other way round from the hub's ports. The socket nearest the
//! screen, labelled "USB 1" on the panel, is the hub's port 2: a stick plugged there on the
//! unit was found as `1-1.2` and mounted under `2` (2026-11-23, Colin at the unit, the disk
//! thread's line read by xzii-services). So the panel's "USB 2" is the hub's port 1, by
//! there being two; nothing has yet been plugged into it on the unit.
//!
//! The program names a socket as the panel does, everywhere a person reads it: its log, the
//! directory its drive is mounted in, and which is first (the coordinator's word, from
//! Colin's finding, 2026-11-23). Only the kernel's names and the emulator's runner go by
//! the hub's port.
const std = @import("std");

/// A socket, by the panel's label.
pub const Socket = enum(u1) {
    /// "USB 1", nearest the screen.
    usb_1,
    /// "USB 2".
    usb_2,

    /// The kernel's name for what is plugged into it: a directory of
    /// /sys/bus/usb/devices, and an element of the device path of everything behind it.
    pub fn device(socket: Socket) []const u8 {
        return switch (socket) {
            .usb_1 => "1-1.2",
            .usb_2 => "1-1.1",
        };
    }

    /// The hub's port it is on: 1 or 2.
    pub fn hubPort(socket: Socket) u8 {
        return switch (socket) {
            .usb_1 => 2,
            .usb_2 => 1,
        };
    }

    /// Its number on the panel: 1 or 2.
    pub fn label(socket: Socket) u8 {
        return @as(u8, @backingInt(socket)) + 1;
    }
};

pub const sockets = std.enums.values(Socket).len;

/// Where a drive in a socket is mounted: a directory of its own under this one. The deck
/// program mounts there, the supervisor unmounts whatever is there before a power-off, and
/// the packaging project's tools take a mount there for a stick's (the inventory, section 7).
pub const sticks_dir = "/run/stick/";

/// The kernel's name for the hub both sockets are behind: a directory of
/// /sys/bus/usb/devices, and the element before a socket's in a device's path.
pub const hub = "1-1";

/// What the kernel says of a device at high speed, in megabits a second: its `speed` file
/// in /sys/bus/usb/devices. Both sockets are high speed (measured on the unit: the hub at
/// 480, both ports high speed; xz-emu's docs/reference/usb-hub.md).
pub const high_speed = "480";

/// The socket a device is plugged into, from its place in the kernel's tree of devices (a
/// device event's path, or a /sys/block link): the one whose name is an element of the
/// path. Null for a device that is not behind either: the machine's own, or one on the
/// other host port.
pub fn socketOf(device_path: []const u8) ?Socket {
    var elements = std.mem.splitScalar(u8, device_path, '/');
    while (elements.next()) |element| {
        for (std.enums.values(Socket)) |socket| {
            if (std.mem.eql(u8, element, socket.device())) return socket;
        }
    }
    return null;
}

const testing = std.testing;

test "a device's socket is the one on the hub's port in its path: the hub's port 2 is the panel's USB 1" {
    // a stick's partition, as the kernel's event names it, on the hub's port 1: USB 2
    try testing.expectEqual(@as(?Socket, .usb_2), socketOf("/devices/platform/soc/2100000.bus/2184200.usb/ci_hdrc.1/usb1/1-1/1-1.1/1-1.1:1.0/host0/target0:0:0/0:0:0:0/block/sda/sda1"));
    try testing.expectEqual(@as(?Socket, .usb_1), socketOf("/devices/platform/soc/2100000.bus/2184200.usb/ci_hdrc.1/usb1/1-1/1-1.2/1-1.2:1.0/host1/target1:0:0/1:0:0:0/block/sdb"));
}

test "a socket's hub port and its panel number: USB 1 on port 2, USB 2 on port 1" {
    try testing.expectEqual(@as(u8, 2), Socket.usb_1.hubPort());
    try testing.expectEqual(@as(u8, 1), Socket.usb_2.hubPort());
    try testing.expectEqual(@as(u8, 1), Socket.usb_1.label());
    try testing.expectEqual(@as(u8, 2), Socket.usb_2.label());
    for (std.enums.values(Socket)) |socket| {
        try testing.expectEqualStrings(socket.device()[hub.len + 1 ..], &[_]u8{'0' + socket.hubPort()});
    }
}

test "a socket's name is the hub's with its port" {
    for (std.enums.values(Socket)) |socket| {
        try testing.expect(std.mem.startsWith(u8, socket.device(), hub ++ "."));
    }
}

test "what is not behind the hub's two ports is in no socket" {
    // the hub itself
    try testing.expectEqual(@as(?Socket, null), socketOf("/devices/platform/soc/2100000.bus/2184200.usb/ci_hdrc.1/usb1/1-1"));
    // a name that only begins like a port's
    try testing.expectEqual(@as(?Socket, null), socketOf("/devices/platform/soc/2184200.usb/ci_hdrc.1/usb1/1-1/1-1.10/block/sda"));
    try testing.expectEqual(@as(?Socket, null), socketOf("/devices/virtual/block/loop0"));
    try testing.expectEqual(@as(?Socket, null), socketOf(""));
}
