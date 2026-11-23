//! The kernel's device events: a device added or removed, told on the uevent netlink
//! socket. One descriptor in the ring; a message is one event.
//!
//! A message is the kernel's own text: `<action>@<devpath>`, then `KEY=value` strings, each
//! ended by a zero byte. `parse` reads one; it is pure.
const std = @import("std");
const sys = @import("sys.zig");

const linux = std.os.linux;

/// The kernel's buffer for one event (UEVENT_BUFFER_SIZE): no message is longer.
pub const max_message = 2048;

/// The kernel's own multicast group for these events (the other is udev's).
const kernel_group = 1;

/// What happened to a device. `change` is what a device says of itself while it stays: a
/// card put into a reader that was already plugged, or taken out of it.
pub const Action = enum { add, remove, change, other };

pub const Event = struct {
    action: Action,
    /// The device's place in the kernel's tree of devices, as the event's first line names
    /// it; `SUBSYSTEM` and `DEVNAME`, empty when the event names none. They point into
    /// the message.
    devpath: []const u8,
    subsystem: []const u8,
    devname: []const u8,
};

/// One message as an event. Null when it is not the kernel's form.
fn parse(message: []const u8) ?Event {
    var parts = std.mem.splitScalar(u8, message, 0);
    const head = parts.first();
    const at = std.mem.indexOfScalar(u8, head, '@') orelse return null;
    var event: Event = .{
        .action = if (std.mem.eql(u8, head[0..at], "add")) .add else if (std.mem.eql(u8, head[0..at], "remove")) .remove else if (std.mem.eql(u8, head[0..at], "change")) .change else .other,
        .devpath = head[at + 1 ..],
        .subsystem = "",
        .devname = "",
    };
    while (parts.next()) |part| {
        if (value(part, "SUBSYSTEM=")) |v| event.subsystem = v;
        if (value(part, "DEVNAME=")) |v| event.devname = v;
    }
    return event;
}

fn value(part: []const u8, key: []const u8) ?[]const u8 {
    return if (std.mem.startsWith(u8, part, key)) part[key.len..] else null;
}

/// The socket the kernel's events arrive on: readable when one waits. Opened before the
/// devices it tells of, so nothing that happens to them afterwards is missed.
pub fn open() error{ UeventSocket, UeventBind }!i32 {
    const rc = linux.socket(linux.AF.NETLINK, linux.SOCK.DGRAM | linux.SOCK.NONBLOCK | linux.SOCK.CLOEXEC, linux.NETLINK.KOBJECT_UEVENT);
    if (sys.failed(rc)) return error.UeventSocket;
    const fd: i32 = @intCast(rc);
    errdefer sys.close(fd);
    const address: linux.sockaddr.nl = .{ .pid = 0, .groups = kernel_group };
    if (sys.failed(linux.bind(fd, @ptrCast(&address), @sizeOf(linux.sockaddr.nl)))) return error.UeventBind;
    return fd;
}

/// The next waiting event, or null when none waits. Its strings are valid until the next
/// call with the same buffer. A message that is not the kernel's form is passed over.
pub fn next(fd: i32, buf: *[max_message]u8) ?Event {
    while (true) {
        switch (sys.read(fd, buf)) {
            .bytes => |got| if (parse(got)) |event| return event,
            .err => |e| if (e != .INTR) return null,
        }
    }
}

/// Have the kernel say again that each device of a class was added: `class_dir` is the
/// class's directory in /sys (`/sys/class/block`), and each device there is told `add`,
/// which the kernel then says to every listener as it said it the first time. So what was
/// there before a listener opened its socket is met the same way as what comes after. How
/// many were told; null when the directory cannot be read.
pub fn replay(class_dir: [*:0]const u8) ?u32 {
    const dir = sys.open(class_dir, .{ .ACCMODE = .RDONLY, .DIRECTORY = true }, 0) orelse return null;
    defer sys.close(dir);
    var told: u32 = 0;
    // the kernel's own records of a directory's entries: an inode and an offset of eight
    // bytes each, the record's length in two, a type in one, then the name and its zero
    var buf: [2048]u8 align(8) = undefined;
    while (true) {
        const got = linux.getdents64(dir, &buf, buf.len);
        if (sys.failed(got) or got == 0) break;
        var at: usize = 0;
        while (at < got) {
            const len = std.mem.readInt(u16, buf[at + 16 ..][0..2], native_endian);
            const name = std.mem.sliceTo(buf[at + 19 .. at + len], 0);
            at += len;
            if (std.mem.eql(u8, name, ".") or std.mem.eql(u8, name, "..")) continue;
            var path_buf: [300]u8 = undefined;
            const path = std.fmt.bufPrintSentinel(&path_buf, "{s}/uevent", .{name}, 0) catch continue;
            const rc = linux.openat(dir, path, .{ .ACCMODE = .WRONLY, .CLOEXEC = true }, 0);
            if (sys.failed(rc)) continue;
            const fd: i32 = @intCast(rc);
            if (sys.write(fd, "add") == .wrote) told += 1;
            sys.close(fd);
        }
    }
    return told;
}

const native_endian = @import("builtin").cpu.arch.endian();

const testing = std.testing;

test "a node's add and remove are read from the kernel's text" {
    const add = "add@/devices/virtual/misc/mcu-jog-l\x00ACTION=add\x00DEVPATH=/devices/virtual/misc/mcu-jog-l\x00SUBSYSTEM=misc\x00MAJOR=10\x00MINOR=122\x00DEVNAME=mcu-jog-l\x00SEQNUM=1203\x00";
    const a = parse(add).?;
    try testing.expectEqual(Action.add, a.action);
    try testing.expectEqualStrings("misc", a.subsystem);
    try testing.expectEqualStrings("mcu-jog-l", a.devname);
    try testing.expectEqualStrings("/devices/virtual/misc/mcu-jog-l", a.devpath);

    const r = parse("remove@/devices/virtual/misc/mcu-power\x00ACTION=remove\x00SUBSYSTEM=misc\x00DEVNAME=mcu-power\x00").?;
    try testing.expectEqual(Action.remove, r.action);
    try testing.expectEqualStrings("mcu-power", r.devname);
}

test "a change, another action, an event with no device name, and what is not an event" {
    // a card put into a reader: the disk says it has changed
    const card = parse("change@/devices/platform/soc/2184200.usb/ci_hdrc.1/usb1/1-1/1-1.1/1-1.1:1.0/host0/target0:0:0/0:0:0:0/block/sda\x00ACTION=change\x00SUBSYSTEM=block\x00DEVNAME=sda\x00DISK_MEDIA_CHANGE=1\x00").?;
    try testing.expectEqual(Action.change, card.action);
    try testing.expectEqualStrings("block", card.subsystem);
    try testing.expectEqualStrings("sda", card.devname);
    const c = parse("bind@/devices/platform/soc\x00ACTION=bind\x00SUBSYSTEM=platform\x00").?;
    try testing.expectEqual(Action.other, c.action);
    try testing.expectEqualStrings("", c.devname);
    try testing.expect(parse("libudev\x00\xfe\xed\xca\xfe") == null);
    try testing.expect(parse("") == null);
}
