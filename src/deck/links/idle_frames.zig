//! The frame the program writes to a link at each open: the link's idle frame. The driver
//! sends the frame last written on every transfer, so one write stands on the wire until
//! the next (NOT-MOVED.md, "What a link is sent"). Until a frame is written the driver
//! sends zeros, which carry no check a microcontroller accepts.
//!
//! The four frames are bus traffic, recorded on the unit under the stock software: what
//! the stock program was sending each microcontroller, read off the wire. Nothing here is
//! from the deck's software or its storage, and what a field means is not known unless
//! said. They are taken as xzii tracked them at bfd982e7 (deck/input/outframe.zig, which
//! its tests held to the two records below), in the driver's byte order, whole, with the
//! counter and the check each was recorded with.
//!
//!   panel, mixer   the frame the stock program settles on after its start, the same in
//!                  two traced starts (2026-11-16 and 2026-11-17): xzii's
//!                  docs/components/bench/reference/stock-start-links.json, the last phase
//!                  of each link, made by its bus-trace analysis. In the mixer's only the
//!                  counter and the check move from one frame to the next.
//!   jog-l, jog-r   not the stock program's start: one frame each from the middle of a
//!                  stock session (the first seen in a capture of 2026-11-13): xzii's
//!                  docs/components/bench/reference/panel-tx-fixtures.json. A jog's frames
//!                  carry its display's records, which are not built yet; this one stands
//!                  until they are.
//!
//! The power controller has no idle frame and is written nothing: the frames that open
//! and close the machine's outputs are the driver's (Link.zig, `outputs`).
//!
//! The counter and the check are stamped here as xzii's program stamped them. Both are to
//! be the driver's (NOT-MOVED.md); this file loses them in the change that takes that
//! kernel.
const std = @import("std");
const board = @import("board");

const links = board.links;

fn hex(comptime h: []const u8) [h.len / 2]u8 {
    var out: [h.len / 2]u8 = undefined;
    _ = std.fmt.hexToBytes(&out, h) catch unreachable;
    return out;
}

const panel = hex("a5a5a5a5a5a5a5a5a5a5a5a500000000b04a0000");
const mixer = hex("200000002c0105a1002d0330000000007fffffff00000000000000007fffffff" ++
    "0000000000000000000000000000000000000000000000000000000000000000" ++
    "00000000000000000000000000000000000000000000000000000000b8a50000");
const jog_l = hex("0020000012220c830140e45310210a042041290000de800001f7010100000001" ++
    "0000000f00000080ffffff0000000001f7019995000000ffff00009959000000" ++
    "0000000000000200000d000001c0e2fe100020010100000000000000007f7f00" ++
    "0000000000000000000000000000000000000000000000000000000000000000" ++
    "00000000000000000000000000000000491c0000");
const jog_r = hex("0020000012220c830140e7312021080424412900005e80000000000000000000" ++
    "000000e803ffffffffffffffffff000000009995000000ffff00009959000000" ++
    "000000ffffff0000000d000001c0001c200020010100000000000000007f7f00" ++
    "0000000000000000000000000000000000000000000000000000000000000000" ++
    "0000000000000000000000000000000090440000");

fn recorded(id: links.Id) ?[]const u8 {
    return switch (id) {
        .power => null,
        .panel => &panel,
        .mixer => &mixer,
        .jog_l => &jog_l,
        .jog_r => &jog_r,
    };
}

/// Where a link's frames carry a counter, high byte first: in the stock program's frames
/// it moves with every frame written.
fn counterAt(id: links.Id) ?usize {
    return switch (id) {
        .mixer => 8,
        .jog_l, .jog_r => 78,
        .power, .panel => null,
    };
}

/// The frame to write to `id` at an open, its counter (where it has one) set to `counter`
/// and its check stamped. Null for the power controller, which is written nothing.
pub fn of(id: links.Id, counter: u16, out: *[links.max_write]u8) ?[]const u8 {
    const stock = recorded(id) orelse return null;
    const frame = out[0..stock.len];
    @memcpy(frame, stock);
    if (counterAt(id)) |at| std.mem.writeInt(u16, frame[at..][0..2], counter, .big);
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

test "a frame with its counter moved carries the counter and a check that passes; the rest is as recorded" {
    var buf: [links.max_write]u8 = undefined;
    const frame = of(.jog_l, 0x1234, &buf).?;
    try testing.expectEqual(@as(u16, 0x1234), std.mem.readInt(u16, frame[78..80], .big));
    try testing.expect(links.checked(frame));
    try testing.expectEqualSlices(u8, jog_l[0..78], frame[0..78]);
    try testing.expectEqualSlices(u8, jog_l[80..144], frame[80..144]);
    // with the counter it was recorded with, the mixer's frame is the recorded one
    var again: [links.max_write]u8 = undefined;
    try testing.expectEqualSlices(u8, &mixer, of(.mixer, 0x002d, &again).?);
    // the panel's has no counter: whatever is asked, the recorded frame
    try testing.expectEqualSlices(u8, &panel, of(.panel, 7, &again).?);
}

test "the power controller is written no frame" {
    var buf: [links.max_write]u8 = undefined;
    try testing.expectEqual(@as(?[]const u8, null), of(.power, 0, &buf));
}
