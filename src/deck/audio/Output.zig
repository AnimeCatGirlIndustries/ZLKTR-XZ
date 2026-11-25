//! One deck's playback device, owned: found by the card's id, opened never waiting, asked
//! for the deck's stream and prepared; then written a block at a time and asked where it
//! is. Each call returns what the kernel said, as one union, and decides nothing: what a
//! deck's thread does about an underrun or a link with no clock is its own (its phase),
//! not this file's.
//!
//! The device never waits: a write when it has no room is refused, and said. What a deck's
//! thread waits on, in its ring, is the descriptor here (`fd`), ready for writing when
//! there is room for a block.
//!
//! The card and what it takes are xz-linux's xz/docs/audio/spec/README.md, "The card".
const std = @import("std");
const os = @import("os");
const board = @import("board");
const config = @import("../config.zig");
const pcm = @import("pcm.zig");
const words = @import("words.zig");
const timing = @import("../timing/report.zig");

const linux = std.os.linux;

const Output = @This();

/// The device, open. Closed by `close` and by nothing else.
fd: i32,
/// How many times the device has been prepared: its stream. Every count of frames here is
/// of this stream, from its prepare.
stream: u32 = 1,
/// Frames written to the device.
written: u64 = 0,
/// The deck's stream: its format and channels (`config.audio.streams`).
shape: config.audio.Stream,
/// Frames the device had taken at the last status asked: the kernel's count, unwound from
/// the boundary it counts round.
taken: u64 = 0,
/// The kernel's own count at the last status asked.
taken_raw: usize = 0,
/// What the kernel counts a stream's frames round.
boundary: usize,

/// The frames a deck's device holds: `config.audio.periods` blocks.
pub const buffer_frames = config.audio.periods * words.block_frames;

/// Why a device could not be had.
pub const Refused = enum {
    /// No sound card has the id of the deck's.
    no_card,
    /// The card's device for this deck could not be opened: it is not there, or is held.
    device,
    /// The device does not take the deck's stream: its rate, its format, its channels.
    stream,
    /// It took the stream at another period or another buffer than was asked.
    period,
    /// It did not take how the stream is to be run.
    settings,
    /// It could not be prepared.
    prepare,
};

pub const Opened = union(enum) {
    device: Output,
    refused: Refused,
};

/// A deck's device, found, opened, asked for the deck's stream and prepared: ready to be
/// written from the stream's first frame. Device 0 of the card is deck 1's, device 1 deck
/// 2's. Not a hot path: it reads files and may wait on the card.
pub fn open(which: board.Deck) Opened {
    const card = find() orelse return .{ .refused = .no_card };
    var path: [32]u8 = undefined;
    const node = std.fmt.bufPrintSentinel(&path, "/dev/snd/pcmC{d}D{d}p", .{ card, @backingInt(which) }, 0) catch unreachable;
    const fd = os.sys.open(node, .{ .ACCMODE = .RDWR, .NONBLOCK = true }, 0) orelse return .{ .refused = .device };
    const stream = config.audio.streams[@backingInt(which)];
    var hw = pcm.hwParams(.{ .rate = config.arena.rate, .format = stream.format, .channels = stream.channels, .period_frames = words.block_frames, .periods = config.audio.periods });
    if (os.sys.ioctl(fd, pcm.request.hw_params, @intFromPtr(&hw)) != .SUCCESS) return refuse(fd, .stream);
    const settled = pcm.settled(&hw) orelse return refuse(fd, .period);
    // a block and a period are one thing from here on: any other is refused now, by name
    if (settled.period_frames != words.block_frames or settled.buffer_frames != buffer_frames) return refuse(fd, .period);
    var sw = pcm.swParams(settled);
    if (os.sys.ioctl(fd, pcm.request.sw_params, @intFromPtr(&sw)) != .SUCCESS) return refuse(fd, .settings);
    if (os.sys.ioctl(fd, pcm.request.prepare, 0) != .SUCCESS) return refuse(fd, .prepare);
    // the kernel hands back what it counts the stream's frames round
    return .{ .device = .{ .fd = fd, .boundary = sw.boundary, .shape = stream } };
}

fn refuse(fd: i32, why: Refused) Opened {
    os.sys.close(fd);
    return .{ .refused = why };
}

/// The number of the card whose id is the deck's; never a number taken for granted.
fn find() ?u32 {
    for (0..8) |card| {
        var path: [40]u8 = undefined;
        var id: [32]u8 = undefined;
        const id_path = std.fmt.bufPrintSentinel(&path, "/sys/class/sound/card{d}/id", .{card}, 0) catch unreachable;
        const said_id = switch (os.sys.readFile(id_path, &id)) {
            .whole => |text| text,
            .too_long, .err => continue,
        };
        if (std.mem.eql(u8, std.mem.trimEnd(u8, said_id, "\n"), config.audio.card)) return @intCast(card);
    }
    return null;
}

pub fn close(self: *Output) void {
    os.sys.close(self.fd);
}

/// What the device said to a call.
pub const Said = union(enum) {
    /// It was done.
    done,
    /// The stream's buffer ran empty and the kernel stopped it: prepared, it takes blocks
    /// again from a new stream's first frame.
    underrun,
    /// The card's driver suspended the stream: its link has no clock. Prepared, it runs
    /// again once the clock is back, and is suspended again while it is away.
    suspended,
    /// A write the device had no room for whole: nothing waits here, so it is said.
    no_room,
    /// Anything else, as the kernel's error.
    failed: linux.E,
};

/// A kernel's error from the device as what the device said.
pub fn said(e: linux.E) Said {
    return switch (e) {
        .SUCCESS => .done,
        .PIPE => .underrun,
        .STRPIPE => .suspended,
        .AGAIN => .no_room,
        else => .{ .failed = e },
    };
}

/// Write one block: the device's words, as `words.make` made them for this deck's stream.
/// One call that never waits. A hot path.
pub fn write(self: *Output, block: *const words.Block) Said {
    const frame_bytes = words.frameBytes(self.shape);
    std.debug.assert(block.frame_bytes == frame_bytes);
    const whole = block.bytes();
    switch (os.sys.write(self.fd, whole)) {
        .wrote => |bytes| {
            // the device takes whole frames; fewer than the block is a block it had no
            // room for whole, and what it did take is counted as written
            self.written += bytes / frame_bytes;
            return if (bytes == whole.len) .done else .no_room;
        },
        .err => |e| return said(e),
    }
}

/// Make the device ready to be written from a stream's first frame: after an underrun,
/// and after the driver suspended it. A new stream: its counts begin again. It may wait
/// on the card: never called in a turn that is to be short.
pub fn prepare(self: *Output) Said {
    const e = os.sys.ioctl(self.fd, pcm.request.prepare, 0);
    if (e != .SUCCESS) return said(e);
    self.stream +%= 1;
    self.written = 0;
    self.taken = 0;
    self.taken_raw = 0;
    return .done;
}

/// Where the device is.
pub const Status = struct {
    state: pcm.State,
    /// The stream and its last period's end, as a deck reports it.
    clock: timing.Report,
    /// Frames written to the stream.
    written: u64,
    /// Room in the device's buffer, in frames.
    room: u32,
};

pub const Asked = union(enum) {
    is: Status,
    failed: linux.E,
};

/// Ask the device where it is: one call. A hot path.
pub fn status(self: *Output) Asked {
    var s: pcm.Status = undefined;
    const e = os.sys.ioctl(self.fd, pcm.request.status, @intFromPtr(&s));
    if (e != .SUCCESS) return .{ .failed = e };
    self.taken += moved(self.taken_raw, s.taken, self.boundary);
    self.taken_raw = s.taken;
    const edge = pcm.edge(&s);
    return .{ .is = .{
        .state = s.state,
        .clock = .{
            .stream = self.stream,
            .edge_frames = if (edge != null) self.taken else 0,
            .edge_ns = if (edge) |at| at.ns else 0,
        },
        .written = self.written,
        .room = @intCast(@min(s.room, buffer_frames)),
    } };
}

/// How far the kernel's count of a stream's frames moved from `before` to `now`: it counts
/// round `boundary`, a multiple of the buffer that on the deck is reached in under seven
/// hours of one stream.
fn moved(before: usize, now: usize, boundary: usize) usize {
    return if (now >= before) now - before else now + (boundary - before);
}

const testing = std.testing;

test "the kernel's errors as what the device said: an underrun, a link with no clock, no room, and anything else by its name" {
    try testing.expectEqual(Said.done, said(.SUCCESS));
    try testing.expectEqual(Said.underrun, said(.PIPE));
    try testing.expectEqual(Said.suspended, said(.STRPIPE));
    try testing.expectEqual(Said.no_room, said(.AGAIN));
    try testing.expectEqual(Said{ .failed = .NODEV }, said(.NODEV));
    try testing.expectEqual(Said{ .failed = .BADFD }, said(.BADFD));
    try testing.expectEqual(Said{ .failed = .INTR }, said(.INTR));
}

test "the kernel's count of frames is unwound from the boundary it counts round" {
    // a period on, and none
    try testing.expectEqual(@as(usize, 128), moved(1024, 1152, 1 << 30));
    try testing.expectEqual(@as(usize, 0), moved(1024, 1024, 1 << 30));
    // round the deck's boundary, 2^30 for a buffer of 256 frames: from a period before it
    // to a period after
    try testing.expectEqual(@as(usize, 256), moved((1 << 30) - 128, 128, 1 << 30));
    try testing.expectEqual(@as(usize, 128), moved((1 << 30) - 128, 0, 1 << 30));
}

test "a deck's device holds the configuration's periods of a block" {
    try testing.expectEqual(256, buffer_frames);
}
