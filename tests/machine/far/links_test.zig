//! The links with something at their far ends: a microcontroller's reply arrives as a
//! record, a changed one is told and a repeated one is not, and what the program wrote a link
//! is what the link was sent. A reply that fails its check cannot be made at a far end: the
//! emulated microcontrollers stamp their own (the emulator's docs/interface.md), so that is
//! the driver's to test.
//!
//! These run on a machine where links have been opened before (by tests/machine/links/ and
//! by the deck program the supervisor's cases start): the left jog's case binds its device
//! again first (`far.rebound`), so that its open is the first since the driver bound.
const std = @import("std");
const board = @import("board");
const deck = @import("deck");
const devices = @import("devices");
const far = @import("far");

const testing = std.testing;
const links = board.links;
const Link = devices.links.Link;
const record = devices.links.record;
const control_map = devices.links.control_map;

/// How long a reply is waited for: the far end acts when the test runner has read the
/// console, which is tens of milliseconds.
const reply_ms = 2000;

/// A jog answers nothing for its first 6 s after its supply comes (xz-linux jog.md, "After
/// its start"): its link is not set up and its ready line stays away. The far area's first
/// binary can reach the left jog's case within that.
const jog_start_ms = 6000;

/// The link's next reply, waited for up to `within_ms`; what the driver says of the
/// device's state meanwhile is kept in the case's `said` and passed over.
fn awaitFrame(link: *Link, within_ms: u64, said: *?record.State) !record.Frame {
    const wait: far.Wait = .within(within_ms);
    while (!wait.over()) {
        switch (link.next()) {
            .record => |r| switch (r) {
                .frame => |frame| return frame,
                .state => |state| said.* = state.now,
            },
            .skipped => {},
            .nothing => far.sleepMs(1),
            .gone => {
                std.debug.print("{s}: the node went while a reply was awaited\n", .{links.of(link.reader.link).label});
                return error.TestUnexpectedResult;
            },
        }
    }
    std.debug.print("{s}: no reply in {d} ms; {d} told since the open, {d} lost, its state {any}\n", .{ links.of(link.reader.link).label, within_ms, link.reader.frames, link.reader.lost, said.* });
    return error.TestUnexpectedResult;
}

/// The replies asked of the link's far end so far, read and dropped once they have gone over
/// the link; the last may still be the driver's to tell.
fn drain(link: *Link) !void {
    try far.replied(link.reader.link);
    while (link.next() == .record) {}
}

/// Whether a reply of the mixer's is `sent`, but for the bits of byte 0 the mixer sets over a
/// far end's reply (standby prepared, the echo of the link's re-arm, test mode, idle: the
/// kernel's mixer.md), and so for the check over them.
fn mixerSaid(got: []const u8, sent: []const u8) bool {
    const own: u8 = 0x80 | 0x40 | 0x10 | 0x08 | 0x01;
    const n = links.of(.mixer).read - links.tail_len;
    return got.len == sent.len and (got[0] & ~own) == (sent[0] & ~own) and std.mem.eql(u8, got[1..n], sent[1..n]);
}

/// The mixer's replies read until one is `sent` (as `mixerSaid` has it): one made
/// before it was sent, or the mixer's own, is passed over.
fn awaitMixer(link: *Link, sent: []const u8) !record.Frame {
    const wait: far.Wait = .within(15_000);
    while (!wait.over()) {
        switch (link.next()) {
            .record => |r| switch (r) {
                .frame => |frame| if (mixerSaid(frame.bytes, sent)) return frame,
                .state => {},
            },
            .skipped => {},
            .nothing => far.sleepMs(1),
            .gone => return error.TestUnexpectedResult,
        }
    }
    return error.TestUnexpectedResult;
}

test "the mixer: a reply at its far end is told once; the same again is not; a changed one is" {
    // The mixer takes a far end's reply as its inputs
    var link = Link.init(.mixer, .read_write);
    try testing.expect(link.open());
    defer link.close();
    // opening writes nothing; the program's owner of the machine writes the mixer its frame,
    // refused as busy only while a frame an earlier case wrote still waits for its transfer,
    // which is the same frame
    switch (link.write(&far.controls.mixerAtRest())) {
        .wrote, .busy => {},
        .failed => return error.TestUnexpectedResult,
    }
    try drain(&link);

    const first = far.replyOf(.mixer, &.{.{ 3, 1 }});
    far.reply(.mixer, &first);
    const told = try awaitMixer(&link, &first);

    // the same reply stood again changes nothing; the next one told with these inputs is the
    // changed one, numbered after
    far.reply(.mixer, &first);
    const second = far.replyOf(.mixer, &.{.{ 3, 2 }});
    far.reply(.mixer, &second);
    const next = try awaitMixer(&link, &second);
    try testing.expect(next.seq > told.seq);
    try testing.expectEqual(@as(u32, 0), link.reader.lost);

    // and the frame written after the open is what the mixer was sent
    far.sent(.mixer, &far.controls.mixerAtRest());
}

test "the erp controller: a slider moved at its far end is a change of that deck's tempo control" {
    var link = Link.init(.erp, .read_write);
    try testing.expect(link.open());
    defer link.close();
    var decoder: control_map.Decoder = .{};
    var out: [control_map.max_changes]control_map.Change = undefined;
    // the device's state as the driver says it meanwhile, said where a reply does not come
    var said: ?record.State = null;
    // the reply standing: every control on the link as it stands, the sliders first, all at 0
    const standing = try awaitFrame(&link, reply_ms, &said);
    const levels = decoder.feed(.erp, standing, link.reader.fresh, &out);
    try testing.expectEqual(@as(usize, control_map.max_changes), levels.len);
    for (levels) |level| try testing.expect(level.level and level.value == 0);

    // the right deck's slider, bytes 14 and 15, with the switch still on and the
    // controller's 01 00 at bytes 28 and 29, as every reply of its carries (`far.replyOf`)
    const moved = far.replyOf(.erp, &.{ .{ 14, 0x12 }, .{ 15, 0x34 } });
    far.reply(.erp, &moved);
    const frame = try awaitFrame(&link, reply_ms, &said);
    try testing.expectEqualSlices(u8, &moved, frame.bytes);
    const changes = decoder.feed(.erp, frame, link.reader.fresh, &out);
    try testing.expectEqual(@as(usize, 1), changes.len);
    try testing.expectEqual(control_map.Control{ .tempo = .right }, changes[0].control);
    try testing.expectEqual(@as(u16, 0x1234), changes[0].value);
    try testing.expect(!changes[0].level);
}

test "the left jog's first open, read as its deck reads it and written as its display is: the reply standing at the open is told first, then each one sent, in order; the display's frame is what it was sent" {
    try far.rebound(.jog_l);
    // the device's state as the driver last said it while a reply was awaited
    var said: ?record.State = null;
    // a reader's open, as the deck's, and the display's, write-only, as the program has it
    var link = Link.init(.jog_l, .read_write);
    try testing.expect(link.open());
    defer link.close();
    var display = Link.init(.jog_l, .write);
    try testing.expect(display.open());
    defer display.close();
    // nothing is written at either open: a jog's frames are its display's
    try testing.expectEqual(@as(u32, 0), link.written + display.written);
    // the display's first frame with nothing loaded, as its thread writes it, and taken:
    // the driver was rebound, so nothing waits before it. A jog uses its far end's inputs
    // only with a frame that passes its check, and the driver sends zeros until the first
    // write and the frame last written from then on (xz-linux jog.md, "The transfer")
    const shown = far.seat.unloaded(.left);
    try testing.expectEqual(devices.links.Link.Wrote.wrote, display.write(&shown));
    try testing.expectEqual(@as(u32, 1), display.written);

    // each reply the jog would build from that frame: its byte 0 the frame's bits 7, 6, 2
    // and 0, all clear in it (no standby, no saver), and byte 1 its test, none
    try testing.expectEqual(@as(u8, 0), shown[0] & (0x80 | 0x40 | 0x04 | 0x01));
    const standing = far.replyOf(.jog_l, &.{.{ 11, 33 }});
    const a = far.replyOf(.jog_l, &.{ .{ 10, 0x01 }, .{ 11, 0x21 } });
    const b = far.replyOf(.jog_l, &.{.{ 11, 150 }});
    const c = far.replyOf(.jog_l, &.{.{ 11, 77 }});
    // first a reply that stands, read once it is: the reply the jog held at the open, from
    // whatever stood before, is told before it (one always is, after an open)
    far.reply(.jog_l, &standing);
    const wait: far.Wait = .within(15_000);
    var seq = while (true) {
        const frame = awaitFrame(&link, jog_start_ms + reply_ms, &said) catch |e| {
            std.debug.print("jog-l: the reply standing was never told\n", .{});
            return e;
        };
        if (std.mem.eql(u8, frame.bytes, &standing)) break frame.seq;
        if (wait.over()) {
            std.debug.print("jog-l: the reply standing was never told; the last told {x}\n", .{frame.bytes});
            return error.TestUnexpectedResult;
        }
    };
    const frames = link.reader.frames;
    far.reply(.jog_l, &a);
    far.reply(.jog_l, &b);
    far.reply(.jog_l, &c);
    // all three over the link: what is left to wait for is the driver's telling of them
    try far.replied(.jog_l);

    // each read as the deck reads it, through the jog's own table, one after the other
    for ([_]*const [links.of(.jog_l).read]u8{ &a, &b, &c }, [_]u16{ 289, 150, 77 }) |want, period| {
        const frame = try awaitFrame(&link, reply_ms, &said);
        try testing.expectEqualSlices(u8, want, frame.bytes);
        try testing.expectEqual(seq + 1, frame.seq);
        seq = frame.seq;
        try testing.expectEqual(@as(?u16, period), deck.jog.reply.read(frame.bytes[0..deck.jog.reply.len]).period);
    }
    try testing.expectEqual(frames + 3, link.reader.frames);
    try testing.expectEqual(@as(u32, 0), link.reader.lost);
    // with a device that asks, the frame written went out: it is answering
    try testing.expectEqual(record.State.answering, said.?);
    far.sent(.jog_l, &shown);
}
