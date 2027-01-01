//! A link over its real node: the kernel's link driver on the emulator's machine, whose
//! microcontrollers are models. The power controller's has a far end, the test runner,
//! which holds one good reply on it; the mixer and the jogs answer only once a frame is
//! written them.
//!
//! What is shown is the node's contract as the program meets it: what an open is told, a
//! device at rest, the frame written at an open, the one reader, the state call, a node
//! that goes and comes back. What a reply holds is not shown here: nothing on this machine
//! is a microcontroller.
//!
//! The cases share one machine with what ran before them (the supervisor's cases start the
//! deck program, which opens every link), and the driver keeps what it is asked and what
//! it is written across opens. So a case about a link's first open since the driver bound
//! binds the link's device again first (`far.rebound`), and holds whatever ran before it.
//! The last case also unbinds a device under its reader and binds it again.
const std = @import("std");
const os = @import("os");
const board = @import("board");
const deck = @import("deck");
const far = @import("far");

const linux = std.os.linux;
const testing = std.testing;
const Link = deck.links.Link;
const Reader = deck.links.Reader;
const State = deck.links.record.State;

/// Long enough to see that a polled link is silent: ten of its exchanges (2 ms each).
const quiet_ms = 20;

fn sleepMs(ms: u64) void {
    const t: linux.timespec = .{ .sec = @intCast(ms / 1000), .nsec = @intCast((ms % 1000) * std.time.ns_per_ms) };
    _ = linux.nanosleep(&t, null);
}

/// The link's next record or its end, waited for; `.nothing` when none came in `ms`.
fn await(link: *Link, ms: u64) Reader.Next {
    const until = os.sys.monotonicNs() + ms * std.time.ns_per_ms;
    while (true) {
        // a record passed over is read on from, as a wait for the next
        const got = link.next();
        if (got != .nothing and got != .skipped) return got;
        if (os.sys.monotonicNs() >= until) return .nothing;
        if (got == .nothing) sleepMs(1);
    }
}

/// An open's first record: the device's state.
fn expectAnswering(link: *Link) !void {
    try testing.expectEqual(State.answering, (await(link, 500)).record.state.now);
    try testing.expectEqual(State.answering, link.reader.state.?);
}

test "the power controller's node: an open is told the state, then the present reply alone, whatever an earlier open left unread, then nothing" {
    {
        // an earlier open, closed with its replies unread
        var earlier = Link.init(.erp, .read_write);
        try testing.expect(earlier.open());
        sleepMs(quiet_ms);
        earlier.close();
    }
    var link = Link.init(.erp, .read_write);
    try testing.expect(link.open());
    defer link.close();
    try expectAnswering(&link);
    // the reply standing on the link, as the driver checked it, and none from before the open
    const present = switch (await(&link, quiet_ms)) {
        .record => |r| switch (r) {
            .frame => |frame| frame,
            .state => return error.StateNotReply,
        },
        else => return error.NoReply,
    };
    try testing.expectEqual(@as(usize, board.links.of(.erp).read), present.bytes.len);
    const covered = present.bytes.len - board.links.tail_len;
    try testing.expectEqual(board.links.check(present.bytes[0..covered]), std.mem.readInt(u16, present.bytes[covered..][0..board.links.check_len], .big));
    try testing.expectEqual(Reader.Next.nothing, await(&link, quiet_ms));
    try testing.expectEqual(@as(u32, 1), link.reader.frames);
    try testing.expectEqual(@as(u32, 0), link.reader.lost);
    try testing.expectEqual(@as(u32, 0), link.reader.malformed);
    try testing.expectEqual(@as(u32, 0), link.reader.unknown);
    // and it was written nothing
    try testing.expectEqual(@as(u32, 0), link.written);
}

/// The outputs' state once a transfer has carried what was asked, waited for: the link is
/// polled every 2 ms, so within a few polls.
fn awaitCarried(link: *const Link) !Link.OutputsState {
    const until = os.sys.monotonicNs() + 500 * std.time.ns_per_ms;
    while (os.sys.monotonicNs() < until) {
        const state = link.outputsState().?;
        if (state.carried) return state;
        os.sys.sleepNs(2 * std.time.ns_per_ms);
    }
    return error.TestUnexpectedResult;
}

test "the state call: the release not asked since the driver bound, then asked and carried, then taken back and carried" {
    try far.rebound(.erp);
    var link = Link.init(.erp, .read_write);
    try testing.expect(link.open());
    defer link.close();
    // from binding the driver sends the controller a frame it accepts, no release asked
    try testing.expect(!(try awaitCarried(&link)).up);
    var state = deck.lights.deck_block.rest;
    state.mute_off = 1;
    try testing.expectEqual(std.os.linux.E.SUCCESS, link.erpSet(&state));
    try testing.expect(link.outputsState().?.up);
    try testing.expect((try awaitCarried(&link)).up);
    state.mute_off = 0;
    try testing.expectEqual(std.os.linux.E.SUCCESS, link.erpSet(&state));
    try testing.expect(!link.outputsState().?.up);
    try testing.expect(!(try awaitCarried(&link)).up);
    // closed, it asks nothing and is told nothing
    link.close();
    try testing.expectEqual(std.os.linux.E.BADF, link.erpSet(&state));
    try testing.expectEqual(@as(?Link.OutputsState, null), link.outputsState());
}

test "a node has one reader: a second open is refused until the first is closed" {
    var first = Link.init(.erp, .read_write);
    var second = Link.init(.erp, .read_write);
    try testing.expect(first.open());
    try testing.expect(!second.open());
    try testing.expect(!second.isOpen());
    try testing.expectEqual(Reader.Next.nothing, second.next());
    // a link that did not open wrote nothing
    try testing.expectEqual(@as(u32, 0), second.written);
    first.close();
    try testing.expect(second.open());
    second.close();
}

test "a jog's node is read by one opener and written by another at once: a write-only open is no reader, a second reader is refused" {
    // a first open since the driver bound: nothing an earlier case wrote waits on the node
    try far.rebound(.jog_l);
    // a reader's open: the node's one reader
    var reads = Link.init(.jog_l, .read_write);
    try testing.expect(reads.open());
    defer reads.close();
    try expectAnswering(&reads);
    // a reader writes nothing at its open
    try testing.expectEqual(@as(u32, 0), reads.written);
    // the display's open, write-only, beside it: the driver counts no writer
    var writes = Link.init(.jog_l, .write);
    try testing.expect(writes.open());
    defer writes.close();
    var frame: [board.links.of(.jog_l).write]u8 = undefined;
    deck.links.jog_display.frame(.{ .number = 0, .held = false, .body = .{ .status = .{} } }, .left, .simple, (deck.lights.Lights{}).jogAt(.left, 0), false, &frame);
    // taken, or refused because a frame written before still waits: either way the node
    // took the write from an opener that is not its reader
    switch (writes.write(&frame)) {
        .wrote, .busy => {},
        .failed => return error.TestUnexpectedResult,
    }
    // a second reader is refused while the first holds the node
    var both = Link.init(.jog_l, .read_write);
    try testing.expect(!both.open());
    // and a second writer is not
    var also = Link.init(.jog_l, .write);
    try testing.expect(also.open());
    also.close();
}

test "the mixer's first open: the state, nothing written; its frame, asked, taken; then the mixer answers it" {
    try far.rebound(.mixer);
    var link = Link.init(.mixer, .read_write);
    try testing.expect(link.open());
    defer link.close();
    // an open writes nothing; the machine's owner writes the mixer its frame
    try testing.expectEqual(@as(u32, 0), link.written);
    try testing.expectEqual(Link.Wrote.wrote, link.write(&deck.links.mixer_frame.of(.{}, deck.config.lights.levels.mixer_buttons_less_one)));
    try testing.expectEqual(@as(u32, 1), link.written);
    try expectAnswering(&link);
    // the mixer as its firmware is takes its ready line low within milliseconds of its reset
    // and answers every frame (the kernel's mixer.md); the driver stamps the frame's counter
    // and check, which the program left zero
    switch (await(&link, 800)) {
        .record => |r| switch (r) {
            .frame => |got| {
                try testing.expectEqual(@as(usize, board.links.of(.mixer).read), got.bytes.len);
                try testing.expectEqual(State.answering, link.reader.state.?);
            },
            .state => return error.TestUnexpectedResult,
        },
        .nothing, .skipped, .gone => return error.TestUnexpectedResult,
    }
}

/// The right jog display's first frame with nothing loaded.
fn displayFirst() [board.links.of(.jog_r).write]u8 {
    var frame: [board.links.of(.jog_r).write]u8 = undefined;
    deck.links.jog_display.frame(.{ .number = 0, .held = false, .body = .{ .status = .{} } }, .right, .simple, (deck.lights.Lights{}).jogAt(.right, 0), false, &frame);
    return frame;
}

test "the right jog's first open, its device unbound under its reader: the link is gone and closed; bound again, it opens, is told the state and is written again" {
    try far.rebound(.jog_r);
    var link = Link.init(.jog_r, .read_write);
    try testing.expect(link.open());
    defer link.close();
    try expectAnswering(&link);
    // a jog is written nothing at its open: its frames are its display's, written by the
    // link's owner, here as the controls thread writes the first of them
    try testing.expectEqual(@as(u32, 0), link.written);
    try testing.expectEqual(Link.Wrote.wrote, link.write(&displayFirst()));
    try testing.expectEqual(@as(u32, 1), link.written);

    try far.unbind(.jog_r);
    try testing.expectEqual(Reader.Next.gone, await(&link, 1000));
    try testing.expect(!link.isOpen());
    // the node leaves /dev with its device
    var tries: u32 = 0;
    while (link.open()) : (tries += 1) {
        link.close();
        try testing.expect(tries < 1000);
        sleepMs(1);
    }

    try far.bind(.jog_r);
    tries = 0;
    while (!link.open()) : (tries += 1) {
        try testing.expect(tries < 2000);
        sleepMs(1);
    }
    try expectAnswering(&link);
    // a driver newly bound has been written nothing: the frame is taken
    try testing.expectEqual(Link.Wrote.wrote, link.write(&displayFirst()));
    try testing.expectEqual(@as(u32, 2), link.written);

    // and the device that was not touched is as it was
    var erp = Link.init(.erp, .read_write);
    try testing.expect(erp.open());
    defer erp.close();
    try expectAnswering(&erp);
    try testing.expect(await(&erp, 200) == .record);
}
