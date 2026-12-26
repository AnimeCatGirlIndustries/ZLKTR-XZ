//! The kernel's device events: a device added or removed, told on the uevent netlink
//! socket. One descriptor in the ring; a message is one event.
//!
//! A message is the kernel's own text: `<action>@<devpath>`, then `KEY=value` strings, each
//! ended by a zero byte. `parse` reads one; it is pure.
const std = @import("std");
const sys = @import("sys.zig");
const Dir = @import("dir.zig");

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
    /// A block device's `DISKSEQ`: which disk it is of all the kernel has had, the same
    /// for a disk and its partitions. 0 when the event names none.
    diskseq: u64 = 0,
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
        if (value(part, "DISKSEQ=")) |v| event.diskseq = std.fmt.parseInt(u64, v, 10) catch 0;
    }
    return event;
}

fn value(part: []const u8, key: []const u8) ?[]const u8 {
    return if (std.mem.startsWith(u8, part, key)) part[key.len..] else null;
}

/// The socket the kernel's events arrive on: readable when one waits. Opened before the
/// devices it tells of, so nothing that happens to them afterwards is missed. `room` is
/// the bytes asked of the kernel for events that wait (it gives twice what is asked,
/// no less than its own least and no more than the system's most); null leaves its
/// default. Events past the room are dropped and the next read says `lost`.
pub fn open(room: ?u31) error{ UeventSocket, UeventBind, UeventRoom }!i32 {
    const rc = linux.socket(linux.AF.NETLINK, linux.SOCK.DGRAM | linux.SOCK.NONBLOCK | linux.SOCK.CLOEXEC, linux.NETLINK.KOBJECT_UEVENT);
    if (sys.failed(rc)) return error.UeventSocket;
    const fd: i32 = @intCast(rc);
    errdefer sys.close(fd);
    if (room) |bytes| {
        const asked: c_int = bytes;
        if (sys.failed(linux.setsockopt(fd, linux.SOL.SOCKET, linux.SO.RCVBUF, std.mem.asBytes(&asked), @sizeOf(c_int)))) return error.UeventRoom;
    }
    const address: linux.sockaddr.nl = .{ .pid = 0, .groups = kernel_group };
    if (sys.failed(linux.bind(fd, @ptrCast(&address), @sizeOf(linux.sockaddr.nl)))) return error.UeventBind;
    return fd;
}

/// What a read of the socket gave.
pub const Next = union(enum) {
    event: Event,
    /// Nothing waits.
    none,
    /// The kernel had no room for an event and dropped it (`ENOBUFS`): something was added
    /// or removed and will never be told. What still waits is read as usual; the hearer
    /// then looks at what is there (`Present`).
    lost,
};

/// The next waiting event. Its strings are valid until the next call with the same
/// buffer. A message that is not the kernel's form is passed over.
pub fn next(fd: i32, buf: *[max_message]u8) Next {
    while (true) {
        switch (sys.read(fd, buf)) {
            .bytes => |got| if (parse(got)) |event| return .{ .event = event },
            .err => |e| if (taken(e)) |end| return end,
        }
    }
}

/// What a failed read means; null for one to make again.
fn taken(e: linux.E) ?Next {
    return switch (e) {
        .INTR => null,
        .NOBUFS => .lost,
        else => .none,
    };
}

/// The devices of a class that are there now, one at a time: what a hearer reads after
/// events were lost. `class_dir` is the class's directory in /sys (`/sys/class/block`),
/// where each device is a link to its place in the kernel's tree.
pub const Present = struct {
    dir: Dir,
    link: [link_max]u8 = undefined,

    /// A block device behind the hub is about 130 bytes from the class's directory.
    const link_max = 512;

    pub const Device = struct {
        /// The device's name, as an event's `DEVNAME`.
        name: []const u8,
        /// Its place in the kernel's tree as the link gives it, relative to the class's
        /// directory: the same elements as an event's path, after `../..`.
        devpath: []const u8,
        /// A block device's `DISKSEQ`, as an event's; 0 when it has none or it could not
        /// be read.
        diskseq: u64,
    };

    /// What became of a device asked for by name.
    pub const Found = union(enum) {
        there: Device,
        /// The class has no device of the name.
        gone,
        /// The kernel would not say.
        unread,
    };

    pub fn open(class_dir: [*:0]const u8) ?Present {
        return .{ .dir = Dir.open(class_dir) orelse return null };
    }

    pub fn close(self: *Present) void {
        self.dir.close();
    }

    /// The next device; null at the end, or when the kernel refuses to list more
    /// (`cutShort`). An entry that is no link, or whose link is longer than `link_max`, is
    /// passed over. Valid until the next call of this or of `find`.
    pub fn next(self: *Present) ?Device {
        while (self.dir.next()) |name| {
            switch (self.find(name)) {
                .there => |device| return device,
                .gone, .unread => {},
            }
        }
        return null;
    }

    /// The list `next` gave was not all of the class: the kernel refused to list more.
    pub fn cutShort(self: *const Present) bool {
        return self.dir.cut_short;
    }

    /// The device of this name, whatever `next` has given. Valid until the next call of
    /// this or of `next`.
    pub fn find(self: *Present, name: [:0]const u8) Found {
        const rc = linux.readlinkat(self.dir.fd, name, &self.link, self.link.len);
        if (sys.failed(rc)) return if (linux.errno(rc) == .NOENT) .gone else .unread;
        if (rc == self.link.len) return .unread;
        return .{ .there = .{ .name = name, .devpath = self.link[0..rc], .diskseq = self.diskseq(name) } };
    }

    /// The device's own account of itself (its `uevent` file) is a few short lines.
    const account_max = 256;

    fn diskseq(self: *const Present, name: []const u8) u64 {
        var path_buf: [Dir.name_max + "/uevent".len + 1]u8 = undefined;
        const path = std.fmt.bufPrintSentinel(&path_buf, "{s}/uevent", .{name}, 0) catch return 0;
        const rc = linux.openat(self.dir.fd, path, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
        if (sys.failed(rc)) return 0;
        const fd: i32 = @intCast(rc);
        defer sys.close(fd);
        var account: [account_max]u8 = undefined;
        return switch (sys.readWhole(fd, &account)) {
            .whole => |text| seqIn(text),
            .too_long, .err => 0,
        };
    }
};

/// The `DISKSEQ` of a device's own account of itself, a line a key; 0 when it names none.
fn seqIn(account: []const u8) u64 {
    var lines = std.mem.splitScalar(u8, account, '\n');
    while (lines.next()) |line| {
        if (value(line, "DISKSEQ=")) |v| return std.fmt.parseInt(u64, v, 10) catch 0;
    }
    return 0;
}

/// Have the kernel say again that each device of a class was added: `class_dir` is the
/// class's directory in /sys (`/sys/class/block`), and each device there is told `add`,
/// which the kernel then says to every listener as it said it the first time. So what was
/// there before a listener opened its socket is met the same way as what comes after. How
/// many were told; null when the directory cannot be read.
pub fn replay(class_dir: [*:0]const u8) ?u32 {
    var devices = Dir.open(class_dir) orelse return null;
    defer devices.close();
    var told: u32 = 0;
    while (devices.next()) |name| {
        var path_buf: [300]u8 = undefined;
        const path = std.fmt.bufPrintSentinel(&path_buf, "{s}/uevent", .{name}, 0) catch continue;
        const rc = linux.openat(devices.fd, path, .{ .ACCMODE = .WRONLY, .CLOEXEC = true }, 0);
        if (sys.failed(rc)) continue;
        const fd: i32 = @intCast(rc);
        if (sys.write(fd, "add") == .wrote) told += 1;
        sys.close(fd);
    }
    return told;
}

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

test "a block device's disk is read from its event and from its own account" {
    const add = "add@/devices/platform/soc/usb1/1-1/1-1.1/host0/block/sda/sda1\x00ACTION=add\x00SUBSYSTEM=block\x00DEVNAME=sda1\x00DEVTYPE=partition\x00DISKSEQ=12\x00PARTN=1\x00SEQNUM=1300\x00";
    try testing.expectEqual(@as(u64, 12), parse(add).?.diskseq);
    // an event that names none
    try testing.expectEqual(@as(u64, 0), parse("add@/devices/virtual/misc/x\x00SUBSYSTEM=misc\x00").?.diskseq);
    try testing.expectEqual(@as(u64, 12), seqIn("MAJOR=8\nMINOR=1\nDEVNAME=sda1\nDEVTYPE=partition\nDISKSEQ=12\nPARTN=1\n"));
    try testing.expectEqual(@as(u64, 0), seqIn("MAJOR=1\nMINOR=0\nDEVNAME=ram0\n"));
}

test "a full buffer says events were lost; an empty socket says none waits" {
    try testing.expectEqual(Next.lost, taken(.NOBUFS).?);
    try testing.expectEqual(Next.none, taken(.AGAIN).?);
    // an interrupted read is made again
    try testing.expect(taken(.INTR) == null);
    // any other error ends the turn's reading as an empty socket does
    try testing.expectEqual(Next.none, taken(.BADF).?);
}
