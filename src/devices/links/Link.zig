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
const mixer_frame = @import("mixer_frame.zig");
const Reader = @import("Reader.zig");

const Link = @This();

reader: Reader,
/// What this opener does with the node.
use: Use,
/// The node's descriptor while it is open.
node: ?i32 = null,
/// Frames written, and for the erp controller's node states given its driver: a running
/// total, which wraps.
written: u32 = 0,

/// What an opener does with a node: read and write it, write it alone, or read it alone, which
/// the driver of the erp controller's does not count as a holder of the outputs. Only an opener
/// that reads takes the node's one reader; a second is refused by the driver. A deck reads
/// its jog's node itself (threads/deck.zig), not through a link.
pub const Use = enum {
    read_write,
    write,
    read,

    fn accMode(use: Use) std.posix.ACCMODE {
        return switch (use) {
            .read_write => .RDWR,
            .write => .WRONLY,
            .read => .RDONLY,
        };
    }

    pub fn reads(use: Use) bool {
        return use != .write;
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
/// machine's state for the mixer, `mixer_frame.of` its settings; the jogs' displays for the jogs).
/// Until a frame is written the driver sends zeros. One that only writes is told no state
/// and reads nothing.
/// False when the node does not open; a link that is open stays as it is.
pub fn open(self: *Link) bool {
    if (self.node != null) return true;
    self.node = os.sys.open(self.of().node, .{ .ACCMODE = self.use.accMode(), .NONBLOCK = true }, 0) orelse return false;
    if (self.use.reads()) self.reader.begin();
    return true;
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
/// out (the link's spec, "When a write is taken"). A frame taken is counted. The frame's
/// counter and check, where it has them, are left to the driver. A node that has gone
/// (`ENODEV`) is closed here, as `next` closes it, so a link that only writes is opened again
/// when its device is added again. Says nothing: what to make of a refusal is the caller's.
pub fn write(self: *Link, frame: []const u8) Wrote {
    std.debug.assert(frame.len == self.of().write);
    const fd = self.node orelse return .{ .failed = .BADF };
    switch (os.sys.write(fd, frame)) {
        .wrote => {
            self.written +%= 1;
            return .wrote;
        },
        .err => |e| {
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

/// The frame a program last wrote to the mixer, as it was written (`MCULINK_IOC_GIVEN`): the
/// driver repeats it whether a program runs or not. Null when the node is not open, or none has
/// been written since the kernel started or the device came.
pub fn mixerGiven(self: *const Link) ?[mixer_frame.frame_len]u8 {
    std.debug.assert(self.reader.link == .mixer);
    const fd = self.node orelse return null;
    var frame: [mixer_frame.frame_len]u8 = undefined;
    return if (os.sys.ioctl(fd, ioc_mixer_given, @intFromPtr(&frame)) == .SUCCESS) frame else null;
}

const ioc_mixer_given = os.ioctl.number(.read, 0xd8, 6, mixer_frame.frame_len);

/// The erp controller's calls, on its node alone. Its frame is the driver's, made from the
/// state a program sets (`erpSet`): by the controller's firmware, as the kernel's project
/// reads it, the mute's release asked in it makes the controller release its mute 2 s after
/// the later of the request and its own 10 s from its start, and a request taken back
/// closes nothing. Once released, the mute closes only at the controller's power-down
/// (docs/components/deck/spec/machine.md, "The outputs, by the firmware").
const ioc_mute_state = os.ioctl.number(.read, 0xd8, 2, @sizeOf(i32));

/// Whether the frame written last has gone out on the wire: the node writable again (the
/// driver's `EPOLLOUT`), asked without waiting. False while the node is not open.
pub fn goneOut(self: *const Link) bool {
    const fd = self.node orelse return false;
    return os.sys.writable(fd);
}

/// What the driver holds of the mute's release (`MCULINK_IOC_MUTE_STATE`): what was asked,
/// whether a transfer has carried it to the erp controller, and the controller's mute as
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
};

/// What the driver holds of the mute's release. Null when the node is not open or the driver
/// does not say.
pub fn outputsState(self: *const Link) ?OutputsState {
    std.debug.assert(self.reader.link == .erp);
    const fd = self.node orelse return null;
    var value: i32 = 0;
    if (os.sys.ioctl(fd, ioc_mute_state, @intFromPtr(&value)) != .SUCCESS) return null;
    return .{ .up = value & 1 != 0, .carried = value & 2 != 0, .mute_open = value & 4 != 0 };
}

/// Every field of the erp controller's frame the driver lets its holder set
/// (`struct mculink_erp_state`, the argument of `MCULINK_IOC_ERP_SET`): the
/// driver composes the frame from them, with its check.
pub const ErpState = extern struct {
    /// Each deck's lights, the frame's bytes 0 to 51 and 52 to 103: twelve colour lights of
    /// four bytes, a byte not read, eight key lights' bits, a byte not read, a USB STOP
    /// light in bit 0 (`lights/deck_block.zig`).
    lights: [board.decks][lights_len]u8,
    /// 1: the mute's release asked (byte 109 bit 0): the outputs asked open.
    mute_off: u8,
    /// 1: the standby light lit (byte 104 bit 0).
    standby_light: u8,
    reserved: [2]u8 = .{ 0, 0 },

    /// The length of one deck's light block.
    pub const lights_len = 52;
};

const ioc_erp_set = os.ioctl.number(.write, 0xd8, 3, @sizeOf(ErpState));
const ioc_erp_get = os.ioctl.number(.read, 0xd8, 4, @sizeOf(ErpState));

/// The fields of the erp controller's frame as the driver holds them: what a program before set,
/// or the driver's own. Null when the node is not open or the driver does not say.
pub fn erpHeld(self: *const Link) ?ErpState {
    std.debug.assert(self.reader.link == .erp);
    const fd = self.node orelse return null;
    var state: ErpState = undefined;
    return if (os.sys.ioctl(fd, ioc_erp_get, @intFromPtr(&state)) == .SUCCESS) state else null;
}

/// Every field of the erp controller's frame at once. The kernel's error: SUCCESS when
/// the state is what the link is sent from its next transfer, and it is counted as a frame
/// written is.
pub fn erpSet(self: *Link, state: *const ErpState) std.os.linux.E {
    std.debug.assert(self.reader.link == .erp);
    const fd = self.node orelse return .BADF;
    const e = os.sys.ioctl(fd, ioc_erp_set, @intFromPtr(state));
    if (e == .SUCCESS) self.written +%= 1;
    return e;
}

test "the calls are the link driver's request numbers" {
    try std.testing.expectEqual(@as(u32, 0x8060d806), ioc_mixer_given);
    try std.testing.expectEqual(@as(u32, 0x8004d802), ioc_mute_state);
    try std.testing.expectEqual(@as(u32, 0x406cd803), ioc_erp_set);
    try std.testing.expectEqual(@as(u32, 0x806cd804), ioc_erp_get);
}
