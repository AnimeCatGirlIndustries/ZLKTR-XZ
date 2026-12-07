//! The frame the program writes to a link at each open: the link's idle frame. The driver
//! sends the frame last written on every transfer, so one write stands on the wire until
//! the next (docs/components/deck/spec/links.md, "The driver"). Until a frame is written the driver
//! sends zeros, which carry no check a microcontroller accepts.
//!
//! The mixer's frame is made by field (`mixer_frame`), from the fields' defaults: the frame
//! the stock program settles on, its settings as the unit had them.
//!
//! The power controller has no idle frame and is written nothing: its frame is the
//! driver's. Nor have the jogs: a jog's frames are its display's, made by `jog_display` and
//! written by the thread that owns its link from what its deck holds.
//!
//! The mixer's counter and the check are the driver's, stamped on every transfer: they are
//! left zero here.
const std = @import("std");
const board = @import("board");
const mixer_frame = @import("mixer_frame.zig");

const links = board.links;

/// The frame to write to `id` at an open. The mixer's is made by field from its defaults
/// (`mixer_frame`). Null for the power controller, which is written nothing, and for the
/// jogs, whose frames are `jog_display`'s.
pub fn of(id: links.Id, out: *[links.max_write]u8) ?[]const u8 {
    if (id != .mixer) return null;
    const frame = out[0..mixer_frame.frame_len];
    mixer_frame.write(.{}, frame);
    return frame;
}

const testing = std.testing;

test "the mixer's frame at an open is its defaults'" {
    var buf: [links.max_write]u8 = undefined;
    const frame = of(.mixer, &buf).?;
    try testing.expectEqual(@as(usize, links.of(.mixer).write), frame.len);
    var made: [mixer_frame.frame_len]u8 = undefined;
    mixer_frame.write(.{}, &made);
    try testing.expectEqualSlices(u8, &made, frame);
}

test "the power controller and the jogs are written no idle frame" {
    var buf: [links.max_write]u8 = undefined;
    for ([_]links.Id{ .power, .jog_l, .jog_r }) |id| try testing.expectEqual(@as(?[]const u8, null), of(id, &buf));
}
