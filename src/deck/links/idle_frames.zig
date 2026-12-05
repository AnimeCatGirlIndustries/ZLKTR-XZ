//! The frame the program writes to a link at each open: the link's idle frame. The driver
//! sends the frame last written on every transfer, so one write stands on the wire until
//! the next (docs/components/deck/spec/links.md, "The driver"). Until a frame is written the driver
//! sends zeros, which carry no check a microcontroller accepts.
//!
//! The panel's frame is the one the stock program writes the panel from its first frame to
//! its last, the same in three traced starts (spec/links.md, "What a stock cold start sends"),
//! in the driver's byte order, whole, with its check. By the panel's firmware it is three
//! constant blocks, the two decks' and a common one, which the panel echoes in its reply; no
//! control reaches that link (xz-linux's mculink spec, panel.md). What each block's bytes mean
//! is not stated: they are copied, labelled so.
//!
//! The mixer's frame is made by field (`mixer_frame`), from the fields' defaults: the frame
//! the stock program settles on, its settings as the unit had them.
//!
//! The power controller has no idle frame and is written nothing: its frame is the
//! driver's. Nor have the jogs: a jog's frames are its display's, made by `jog_display` and
//! written by the thread that owns its link from what its deck holds.
//!
//! The mixer's counter and every frame's check are stamped by the program until the driver
//! stamps them (spec/links.md, Open).
const std = @import("std");
const board = @import("board");
const mixer_frame = @import("mixer_frame.zig");

const links = board.links;

fn hex(comptime h: []const u8) [h.len / 2]u8 {
    var out: [h.len / 2]u8 = undefined;
    _ = std.fmt.hexToBytes(&out, h) catch unreachable;
    return out;
}

// What is known of each frame's parts is said beside it; every other byte is carried as it
// was observed, its meaning not known. The names are from xzii's
// docs/boards/xdj-xz/panel-protocol.md ("Transmit commands") and the kernel's
// xz/docs/mculink/notes/write-ring.md ("What stock's wire shows").

/// The panel's, 20 bytes.
///   0 to 11    twelve bytes of 0xa5: not known. The stock program wrote this same frame
///              every time, 245 times in the capture
///   12 to 15   zero
///   16, 17     the check of bytes 0 to 15
///   18, 19     zero
const panel = hex("a5a5a5a5a5a5a5a5a5a5a5a500000000b04a0000");

fn recorded(id: links.Id) ?[]const u8 {
    return switch (id) {
        .power => null,
        .panel => &panel,
        .mixer => null,
        .jog_l, .jog_r => null,
    };
}

/// The frame to write to `id` at an open, the mixer's carrying `counter`, its check stamped.
/// The mixer's is made by field from its defaults (`mixer_frame`). Null for the power
/// controller, which is written nothing, and for the jogs, whose frames are `jog_display`'s.
pub fn of(id: links.Id, counter: u16, out: *[links.max_write]u8) ?[]const u8 {
    if (id == .mixer) {
        const frame = out[0..mixer_frame.frame_len];
        mixer_frame.write(.{}, counter, frame);
        return frame;
    }
    const stock = recorded(id) orelse return null;
    const frame = out[0..stock.len];
    @memcpy(frame, stock);
    links.stamp(frame);
    return frame;
}

const testing = std.testing;

test "the recorded frames are as long as the driver's write length and pass the check as recorded" {
    for (links.table) |link| {
        const frame = recorded(link.id) orelse continue;
        try testing.expectEqual(@as(usize, link.write), frame.len);
        try testing.expect(links.checked(frame));
        try testing.expectEqualSlices(u8, &.{ 0, 0 }, frame[frame.len - 2 ..]);
    }
}

test "the mixer's frame at an open is its defaults' with the counter given; the panel's is the recorded one whatever is asked" {
    var buf: [links.max_write]u8 = undefined;
    const frame = of(.mixer, 0x1234, &buf).?;
    try testing.expectEqual(@as(usize, links.of(.mixer).write), frame.len);
    try testing.expectEqual(@as(u16, 0x1234), std.mem.readInt(u16, frame[8..10], .big));
    try testing.expect(links.checked(frame));
    var made: [mixer_frame.frame_len]u8 = undefined;
    mixer_frame.write(.{}, 0x1234, &made);
    try testing.expectEqualSlices(u8, &made, frame);
    var again: [links.max_write]u8 = undefined;
    try testing.expectEqualSlices(u8, &panel, of(.panel, 7, &again).?);
}

test "the power controller and the jogs are written no idle frame" {
    var buf: [links.max_write]u8 = undefined;
    for ([_]links.Id{ .power, .jog_l, .jog_r }) |id| try testing.expectEqual(@as(?[]const u8, null), of(id, 0, &buf));
}
