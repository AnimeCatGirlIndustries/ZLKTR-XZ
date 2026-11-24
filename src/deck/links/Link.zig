//! One microcontroller's node, owned: opened, read, closed, by the one thread that has it.
//! The kernel's link driver allows a node one reader (xz-linux,
//! xz/docs/mculink/spec/README.md); what the driver sends a link, and why a reader needs to
//! write nothing to be answered, is in NOT-MOVED.md, "What a link is sent".
const std = @import("std");
const os = @import("os");
const board = @import("board");
const Reader = @import("Reader.zig");
const idle_frames = @import("idle_frames.zig");

const Link = @This();
const log = std.log.scoped(.links);

reader: Reader,
/// The node's descriptor while it is open.
node: ?i32 = null,
/// Frames written, and writes the driver refused because the frame before still waited to
/// go out.
written: u32 = 0,
refused: u32 = 0,
/// The counter the next written frame carries, where the link's frames have one: how many
/// frames this link has been written.
counter: u16 = 0,

pub fn init(id: board.links.Id) Link {
    return .{ .reader = .{ .link = id } };
}

fn of(self: *const Link) board.links.Link {
    return board.links.of(self.reader.link);
}

/// Open the node: at start and after it was added again, the same way, and write the link
/// its idle frame at once: until a frame is written the driver sends zeros. The power
/// controller has none and is written nothing, so the machine's outputs stay as they were;
/// nor have the jogs, whose frames are their displays', written by their owner after the
/// open (`jog_display`).
/// False when the node does not open; a link that is open stays as it is.
pub fn open(self: *Link) bool {
    if (self.node != null) return true;
    self.node = os.sys.open(self.of().node, .{ .ACCMODE = .RDWR, .NONBLOCK = true }, 0) orelse return false;
    self.reader.begin();
    self.writeIdle();
    return true;
}

fn writeIdle(self: *Link) void {
    var buf: [board.links.max_write]u8 = undefined;
    const frame = idle_frames.of(self.reader.link, self.counter, &buf) orelse return;
    // refused because the frame written before still waits to go out: that frame stands,
    // which is an idle frame too, and the count says it happened. Anything else is a fault
    // of the node
    switch (self.write(frame)) {
        .wrote, .busy => {},
        .failed => |e| log.err("{s}: the idle frame was not written: {t}", .{ self.of().node, e }),
    }
}

pub const Wrote = union(enum) {
    /// Taken: it is what the link is sent from its next transfer.
    wrote,
    /// Refused because the frame written before it still waits to go out; the node is
    /// writable again once that one has.
    busy,
    /// Refused for another reason, or the node is not open.
    failed: std.os.linux.E,
};

/// Write one frame, not waiting: taken only while no frame written before it waits to go
/// out (the link's spec, "When a write is taken"). A frame taken moves the counter the
/// link's next frame carries; a refusal is counted. Says nothing: what to make of a refusal
/// is the caller's.
pub fn write(self: *Link, frame: []const u8) Wrote {
    std.debug.assert(frame.len == self.of().write);
    const fd = self.node orelse return .{ .failed = .BADF };
    switch (os.sys.write(fd, frame)) {
        .wrote => {
            self.written += 1;
            self.counter +%= 1;
            return .wrote;
        },
        .err => |e| {
            self.refused += 1;
            return if (e == .AGAIN) .busy else .{ .failed = e };
        },
    }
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
