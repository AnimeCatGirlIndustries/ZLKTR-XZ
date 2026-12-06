//! One microcontroller's node, owned: opened, read, closed, by the one thread that has it.
//! The kernel's link driver allows a node one reader and counts no writer, "so one thread
//! may read while another writes, on one shared file or two" (xz-linux,
//! xz/docs/mculink/spec/README.md, "One reader a node"). So a link is opened by its use:
//! a jog's node is read by its deck and written, write-only, by the thread that draws its
//! display (docs/components/deck/spec/controls.md, "The node's two opens"). What the driver
//! sends a link, and why a reader needs to write nothing to be answered, is in
//! docs/components/deck/spec/links.md, "The driver, as the program meets it".
const std = @import("std");
const os = @import("os");
const board = @import("board");
const Reader = @import("Reader.zig");
const idle_frames = @import("idle_frames.zig");

const Link = @This();
const log = std.log.scoped(.links);

reader: Reader,
/// What this opener does with the node.
use: Use,
/// The node's descriptor while it is open.
node: ?i32 = null,
/// Frames written, and writes the driver refused because the frame before still waited to
/// go out.
written: u32 = 0,
refused: u32 = 0,
/// The counter the next written frame carries, where the link's frames have one: how many
/// frames this link has been written.
counter: u16 = 0,

/// What an opener does with a node: read it, write it, or both. Only an opener that reads
/// takes the node's one reader; a second is refused by the driver.
pub const Use = enum {
    read_write,
    read,
    write,

    fn accMode(use: Use) std.posix.ACCMODE {
        return switch (use) {
            .read_write => .RDWR,
            .read => .RDONLY,
            .write => .WRONLY,
        };
    }

    pub fn reads(use: Use) bool {
        return use != .write;
    }

    pub fn writes(use: Use) bool {
        return use != .read;
    }
};

pub fn init(id: board.links.Id, use: Use) Link {
    return .{ .reader = .{ .link = id }, .use = use };
}

fn of(self: *const Link) board.links.Link {
    return board.links.of(self.reader.link);
}

/// Open the node: at start and after it was added again, the same way. Opening writes
/// nothing: what a link is sent first, and when, is its writer's to say (the owner of the
/// machine's state for the mixer and the panel, `writeIdle` or a frame of its own; the jogs'
/// displays for the jogs). Until a frame is written the driver sends zeros. An opener that
/// only reads writes nothing; one that only writes is told no state and reads nothing.
/// False when the node does not open; a link that is open stays as it is.
pub fn open(self: *Link) bool {
    if (self.node != null) return true;
    self.node = os.sys.open(self.of().node, .{ .ACCMODE = self.use.accMode(), .NONBLOCK = true }, 0) orelse return false;
    if (self.use.reads()) self.reader.begin();
    return true;
}

/// Write the link its idle frame (`idle_frames`), not waiting: what the write came to. A
/// link with none (the power controller, the jogs) is written nothing, and that is `wrote`.
/// A refusal for another reason than the frame before still waiting is said.
pub fn writeIdle(self: *Link) Wrote {
    var buf: [board.links.max_write]u8 = undefined;
    const frame = idle_frames.of(self.reader.link, self.counter, &buf) orelse return .wrote;
    const wrote = self.write(frame);
    switch (wrote) {
        .wrote, .busy => {},
        .failed => |e| log.err("{s}: the idle frame was not written: {t}", .{ self.of().node, e }),
    }
    return wrote;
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
/// link's next frame carries; a refusal is counted. A node that has gone (`ENODEV`) is
/// closed here, as `next` closes it, so a link that only writes is opened again when its
/// device is added again. Says nothing: what to make of a refusal is the caller's.
pub fn write(self: *Link, frame: []const u8) Wrote {
    std.debug.assert(self.use.writes());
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
            if (e == .AGAIN) return .busy;
            if (e == .NODEV) self.close();
            return .{ .failed = e };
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
    std.debug.assert(self.use.reads());
    const fd = self.node orelse return .nothing;
    const got = self.reader.next(fd);
    if (got == .gone) self.close();
    return got;
}

/// The outputs call, on the power controller's node alone: the driver sends one of its two
/// recorded frames. By the power controller's firmware, as the kernel's project reads it,
/// "up" (the running frame) asks the controller to release its mute, which it does 2 s after
/// the later of the request and its own 12 s from power-up; "down" (the wound-down frame)
/// darkens lights and closes nothing. Once released, the mute closes only at the
/// controller's power-down (the spec, "The outputs call").
const ioc_outputs = os.ioctl.number(.write, 0xd8, 1, @sizeOf(i32));
const ioc_outputs_state = os.ioctl.number(.read, 0xd8, 2, @sizeOf(i32));

/// Ask the mute's release ("up"), or send the wound-down frame ("down"). The call returns
/// when the frame is what the link is sent, not when it has gone out. False, and said, when the node is not
/// open or the driver refuses.
pub fn outputs(self: *Link, up: bool) bool {
    std.debug.assert(self.reader.link == .power and self.use.writes());
    const fd = self.node orelse return false;
    var value: i32 = @intFromBool(up);
    const e = os.sys.ioctl(fd, ioc_outputs, @intFromPtr(&value));
    if (e == .SUCCESS) return true;
    log.err("{s}: the outputs were not {s}: {t}", .{ self.of().node, if (up) "brought up" else "taken down", e });
    return false;
}

/// Whether the frame written last has gone out on the wire: the node writable again (the
/// driver's `EPOLLOUT`), asked without waiting. False while the node is not open.
pub fn goneOut(self: *const Link) bool {
    const fd = self.node orelse return false;
    return os.sys.writable(fd);
}

/// What the driver holds of the outputs call (`MCULINK_IOC_OUTPUTS_STATE`): what was asked,
/// whether a transfer has carried it to the power controller, and the controller's mute as
/// the driver knows it. When the mute opens is the controller's and the driver's; a release
/// taken back closes nothing.
pub const OutputsState = struct {
    /// The release asked ("up"); false: not asked, or taken back ("down"). An opener that set
    /// nothing finds what the last writer's close left: not asked.
    up: bool,
    /// A transfer has carried what was asked (bit 1).
    carried: bool,
    /// The controller's mute open, by its firmware's rule as the driver follows it (bit 2):
    /// the driver's word, valid from the node's existence.
    mute_open: bool,
    /// A warm start: the controller kept its state across this boot's reset, the mute as the
    /// last run left it (bit 3).
    warm: bool,
};

/// What the driver holds of the outputs call. Null when the node is not open or the driver
/// does not say.
pub fn outputsState(self: *const Link) ?OutputsState {
    std.debug.assert(self.reader.link == .power);
    const fd = self.node orelse return null;
    var value: i32 = 0;
    if (os.sys.ioctl(fd, ioc_outputs_state, @intFromPtr(&value)) != .SUCCESS) return null;
    return .{ .up = value & 1 != 0, .carried = value & 2 != 0, .mute_open = value & 4 != 0, .warm = value & 8 != 0 };
}

test "the outputs calls are the link driver's request numbers" {
    try std.testing.expectEqual(@as(u32, 0x4004d801), ioc_outputs);
    try std.testing.expectEqual(@as(u32, 0x8004d802), ioc_outputs_state);
}
