//! What the drive's machine tests share: a stick asked of the test runner and waited for in
//! the kernel's own events, found by its socket and by what it holds, never by a name.
const std = @import("std");
const os = @import("os");
const board = @import("board");
const deck = @import("deck");
const far = @import("far");

const drive = deck.disk.drive;
const Socket = board.usb.Socket;

/// A block device's name, as the kernel gave it: `sda1`.
pub const Name = deck.disk.volume.Name;

/// How long the kernel may take to find a stick plugged in, or to see one gone. On the unit
/// a stick was readable 2.5 s after it was plugged (xzii's storage spec).
const found_within_ns = 15 * std.time.ns_per_s;

/// The next block device the kernel adds to, or removes from, a socket: waited for.
pub fn awaitBlock(events: i32, action: os.uevent.Action, socket: Socket) !Name {
    const until = os.sys.monotonicNs() + found_within_ns;
    var buf: [os.uevent.max_message]u8 = undefined;
    while (os.sys.monotonicNs() < until) {
        const event = os.uevent.next(events, &buf) orelse {
            far.sleepMs(5);
            continue;
        };
        if (event.action != action or !std.mem.eql(u8, event.subsystem, "block")) continue;
        if (board.usb.socketOf(event.devpath) != socket) continue;
        return Name.of(event.devname) orelse error.TestUnexpectedResult;
    }
    std.debug.print("no block device was {s} in {s} within {d} s\n", .{ if (action == .add) "added" else "removed", socket.device(), found_within_ns / std.time.ns_per_s });
    return error.TestUnexpectedResult;
}

/// What a block device holds, by its first sector.
pub fn holdsOf(name: *const Name) !drive.Holds {
    var path_buf: [48]u8 = undefined;
    const path = try std.fmt.bufPrintSentinel(&path_buf, "/dev/{s}", .{name.slice()}, 0);
    const fd = os.sys.open(path, .{ .ACCMODE = .RDONLY }, 0) orelse return error.TestUnexpectedResult;
    defer os.sys.close(fd);
    var sector: [drive.sector_bytes]u8 = undefined;
    var have: usize = 0;
    while (have < sector.len) {
        const got = os.sys.read(fd, sector[have..]).bytes;
        if (got.len == 0) return error.TestUnexpectedResult;
        have += got.len;
    }
    return drive.holds(&sector);
}

/// Ask for a stick in a socket and wait for the kernel to find its volume: of the block
/// devices it adds there, a disk and its partition, the one that holds exFAT.
pub fn plugged(events: i32, socket: Socket) !Name {
    far.stickPlug(socket);
    while (true) {
        const name = try awaitBlock(events, .add, socket);
        if (try holdsOf(&name) == .exfat) return name;
    }
}

/// Ask for a socket's stick to be pulled and wait for the kernel to take its volume away.
pub fn pulled(events: i32, socket: Socket, name: *const Name) !void {
    far.stickPull(socket);
    while (true) {
        const gone = try awaitBlock(events, .remove, socket);
        if (gone.eql(name.*)) return;
    }
}
