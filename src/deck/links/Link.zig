//! One microcontroller's node, owned: opened, read, closed, by the one thread that has it.
//! The kernel's link driver allows a node one reader (xz-linux,
//! xz/docs/mculink/spec/README.md); what the driver sends a link, and why a reader needs to
//! write nothing to be answered, is in NOT-MOVED.md, "What a link is sent".
const std = @import("std");
const os = @import("os");
const board = @import("board");
const Reader = @import("Reader.zig");

const Link = @This();
const log = std.log.scoped(.links);

reader: Reader,
/// The node's descriptor while it is open.
node: ?i32 = null,

pub fn init(id: board.links.Id) Link {
    return .{ .reader = .{ .link = id } };
}

fn of(self: *const Link) board.links.Link {
    return board.links.of(self.reader.link);
}

/// Open the node: at start and after it was added again, the same way. False when it does
/// not open; a link that is open stays as it is.
pub fn open(self: *Link) bool {
    if (self.node != null) return true;
    self.node = os.sys.open(self.of().node, .{ .ACCMODE = .RDWR, .NONBLOCK = true }, 0) orelse return false;
    self.reader.begin();
    return true;
}

pub fn close(self: *Link) void {
    if (self.node) |fd| os.sys.close(fd);
    self.node = null;
}

pub fn isOpen(self: *const Link) bool {
    return self.node != null;
}

/// The next record. A node that has gone is closed here: the link is then not open, and
/// is opened again when its device is added again.
pub fn next(self: *Link) Reader.Next {
    const fd = self.node orelse return .nothing;
    const got = self.reader.next(fd);
    if (got == .gone) self.close();
    return got;
}

/// The outputs call, on the power controller's node alone: the machine's analogue outputs
/// are muted until the power controller is sent the frame that opens them, and the driver
/// holds that frame and the one that closes them (the spec, "The outputs call").
const ioc_outputs = os.ioctl.number(.write, 0xd8, 1, @sizeOf(i32));
const ioc_outputs_state = os.ioctl.number(.read, 0xd8, 2, @sizeOf(i32));

/// Bring the machine's outputs up, or take them down. The call returns when the frame is
/// what the link is sent, not when it has gone out. False, and said, when the node is not
/// open or the driver refuses.
pub fn outputs(self: *Link, up: bool) bool {
    std.debug.assert(self.reader.link == .power);
    const fd = self.node orelse return false;
    var value: i32 = @intFromBool(up);
    const e = os.sys.ioctl(fd, ioc_outputs, @intFromPtr(&value));
    if (e == .SUCCESS) return true;
    log.err("{s}: the outputs were not {s}: {t}", .{ self.of().node, if (up) "brought up" else "taken down", e });
    return false;
}

pub const Outputs = enum {
    up,
    down,
    /// Nothing was asked since the driver bound, or a written frame has replaced what was:
    /// the outputs are as that frame leaves them, muted when it is zeros.
    unasked,
};

/// What was last asked of the outputs, as the driver holds it. Null when the node is not
/// open or the driver does not say.
pub fn outputsAsked(self: *const Link) ?Outputs {
    std.debug.assert(self.reader.link == .power);
    const fd = self.node orelse return null;
    var value: i32 = 0;
    if (os.sys.ioctl(fd, ioc_outputs_state, @intFromPtr(&value)) != .SUCCESS) return null;
    return switch (value) {
        1 => .up,
        0 => .down,
        else => .unasked,
    };
}

test "the outputs calls are the link driver's request numbers" {
    try std.testing.expectEqual(@as(u32, 0x4004d801), ioc_outputs);
    try std.testing.expectEqual(@as(u32, 0x8004d802), ioc_outputs_state);
}
