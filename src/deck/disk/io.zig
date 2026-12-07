//! The disk thread's files: who asks an op, which volume is which, and the one `Files` the
//! thread has. In a file of its own because the thread and the loader both ask ops.
const std = @import("std");
const board = @import("board");
const config = @import("../config.zig");
const files = @import("../files/root.zig");

const Socket = board.usb.Socket;
const sockets = board.usb.sockets;

/// Who asked an op of `files`: a result is routed by it.
pub const Who = union(enum) {
    /// The read of a block device's first sector, for this socket.
    check: Socket,
    /// An op of a lane's load. `epoch` is the lane's count of loads and unloads when it
    /// was asked: a result for a lane since unloaded is known for one.
    lane: struct { lane: u8, epoch: u16, what: What },
    /// An op of the settings' write to a drive (`preferences.zig`).
    preferences,
    /// The file navigator's one outstanding directory operation.
    browser,
    /// A file let go of: its result changes nothing.
    closed,

    /// A track's file opened, and read.
    pub const What = enum { open, read };
};

/// Where a track or a folder is read from: a socket's drive, or the peer.
pub const Source = union(enum) {
    drive: Socket,
    peer,

    pub fn volume(self: Source) files.Volume {
        return switch (self) {
            .drive => |socket| volumeOf(socket),
            .peer => peer,
        };
    }

    pub fn eql(a: Source, b: Source) bool {
        return switch (a) {
            .drive => |s| b == .drive and b.drive == s,
            .peer => b == .peer,
        };
    }

    /// Every source, in the order the browser's first page lists them: each socket's drive,
    /// then the peer.
    pub const all = all: {
        var list: [sockets + 1]Source = undefined;
        for (std.enums.values(Socket), 0..) |socket, i| list[i] = .{ .drive = socket };
        list[sockets] = .peer;
        break :all list;
    };
};

pub const Files = files.Files(Who, .{ .flights = config.files.in_flight, .volumes = sockets + 2, .open = config.files.open, .peer = .{ .files = config.files.peer_files, .requests = config.files.peer_in_flight, .msize = config.net.msize, .flush_within_ns = config.load.read_within_ms * std.time.ns_per_ms } });

/// A socket's drive as `files` knows it.
pub fn volumeOf(socket: Socket) files.Volume {
    return .of(@backingInt(socket));
}

/// The directory the kernel keeps its devices' nodes in, as a volume of its own: a first
/// sector is asked for as any file's bytes are.
pub const nodes: files.Volume = .of(sockets);

/// Another device's files, over a 9P session the disk thread opened: a volume of its own.
pub const peer: files.Volume = .of(sockets + 1);

test "a socket's drive and the nodes' directory are each a volume of their own" {
    try std.testing.expectEqual(@as(usize, 0), volumeOf(.usb_1).index());
    try std.testing.expectEqual(@as(usize, 1), volumeOf(.usb_2).index());
    try std.testing.expectEqual(@as(usize, sockets), nodes.index());
    try std.testing.expectEqual(@as(usize, sockets + 1), peer.index());
}
