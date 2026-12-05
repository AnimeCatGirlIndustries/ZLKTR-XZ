//! A link over its real node: the kernel's link driver on the emulator's machine, whose
//! microcontrollers are models. The power controller's has a far end, the test runner,
//! which holds one good reply on it; the panel's has none, so its reply is zeros; the
//! mixer's and the jogs' never raise their ready lines, so they never exchange.
//!
//! What is shown is the node's contract as the program meets it: what an open is told, a
//! device at rest, the frame written at an open, the one reader, the outputs call, a frame
//! that waits for a device that never asks, a node that goes and comes back. What a reply
//! holds is not shown here: nothing on this machine is a microcontroller.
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

/// Long enough to see that a link is silent: ten of a polled link's exchanges (2 ms each), twenty
/// of the shortest a gated link may make (1 ms apart).
const quiet_ms = 20;

fn sleepMs(ms: u64) void {
    const t: linux.timespec = .{ .sec = @intCast(ms / 1000), .nsec = @intCast((ms % 1000) * std.time.ns_per_ms) };
    _ = linux.nanosleep(&t, null);
}

/// The link's next record or its end, waited for; `.nothing` when none came in `ms`.
fn await(link: *Link, ms: u64) Reader.Next {
    const until = os.sys.monotonicNs() + ms * std.time.ns_per_ms;
    while (true) {
        const got = link.next();
        if (got != .nothing or os.sys.monotonicNs() >= until) return got;
        sleepMs(1);
    }
}

/// An open's first record: the device's state.
fn expectAnswering(link: *Link) !void {
    try testing.expectEqual(State.answering, (await(link, 500)).record.state.now);
    try testing.expectEqual(State.answering, link.reader.state.?);
}

test "the power controller's node: an open is told the state, then the present reply, then nothing" {
    var link = Link.init(.power, .read_write);
    try testing.expect(link.open());
    defer link.close();
    try expectAnswering(&link);
    // the reply standing on the link, as the driver checked it; a second may follow at
    // once, the one that was waiting from before the open
    var replies: u32 = 0;
    while (true) {
        switch (await(&link, quiet_ms)) {
            .record => |r| {
                try testing.expectEqual(@as(usize, board.links.of(.power).read), r.frame.bytes.len);
                try testing.expect(board.links.checked(r.frame.bytes));
                replies += 1;
            },
            .nothing => break,
            .gone => return error.TestUnexpectedResult,
        }
    }
    try testing.expect(replies >= 1);
    try testing.expectEqual(replies, link.reader.frames);
    try testing.expectEqual(@as(u32, 0), link.reader.lost);
    try testing.expectEqual(@as(u32, 0), link.reader.malformed);
    try testing.expectEqual(@as(u32, 0), link.reader.unknown);
    // and it was written nothing
    try testing.expectEqual(@as(u32, 0), link.written + link.refused);
    // a device at rest: the reply is polled every 2 ms and told only when it changes
    try testing.expectEqual(Reader.Next.nothing, await(&link, quiet_ms));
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

test "the outputs call: the release not asked since the driver bound, then asked and carried, then taken back and carried" {
    try far.rebound(.power);
    var link = Link.init(.power, .read_write);
    try testing.expect(link.open());
    defer link.close();
    // from binding the driver sends the controller a frame it accepts, no release asked
    try testing.expect(!(try awaitCarried(&link)).up);
    try testing.expect(link.outputs(true));
    try testing.expect(link.outputsState().?.up);
    try testing.expect((try awaitCarried(&link)).up);
    try testing.expect(link.outputs(false));
    try testing.expect(!link.outputsState().?.up);
    try testing.expect(!(try awaitCarried(&link)).up);
    // closed, it asks nothing and is told nothing
    link.close();
    try testing.expect(!link.outputs(true));
    try testing.expectEqual(@as(?Link.OutputsState, null), link.outputsState());
}

test "the panel's first open: the state, nothing written; its idle frame, asked, taken; any reply the echo of what it was sent" {
    try far.rebound(.panel);
    var link = Link.init(.panel, .read_write);
    try testing.expect(link.open());
    defer link.close();
    try testing.expectEqual(@as(u32, 0), link.written);
    try testing.expectEqual(Link.Wrote.wrote, link.writeIdle());
    try testing.expectEqual(@as(u32, 1), link.written);
    try testing.expectEqual(@as(u32, 0), link.refused);
    try expectAnswering(&link);
    // The panel as its firmware is answers every exchange with the echo of the last frame it
    // accepted: zeros in its blocks until the first, then ours (the kernel's panel.md). The
    // emulator's locked model has no far end here and answers zeros, which fail the
    // driver's check: no reply at all. Either way, no reply is anything but that echo
    var sent: [board.links.max_write]u8 = undefined;
    const frame = deck.links.idle_frames.of(.panel, 0, &sent).?;
    const until = os.sys.monotonicNs() + quiet_ms * std.time.ns_per_ms;
    while (os.sys.monotonicNs() < until) {
        switch (link.next()) {
            .record => |r| switch (r) {
                .frame => |got| {
                    const zeros: [12]u8 = @splat(0);
                    try testing.expect(std.mem.eql(u8, got.bytes[0..12], &zeros) or std.mem.eql(u8, got.bytes[0..12], frame[0..12]));
                },
                .state => {},
            },
            .nothing => sleepMs(1),
            .gone => return error.TestUnexpectedResult,
        }
    }
}

test "a node has one reader: a second open is refused until the first is closed" {
    var first = Link.init(.panel, .read_write);
    var second = Link.init(.panel, .read_write);
    try testing.expect(first.open());
    try testing.expect(!second.open());
    try testing.expect(!second.isOpen());
    try testing.expectEqual(Reader.Next.nothing, second.next());
    // a link that did not open wrote nothing
    try testing.expectEqual(@as(u32, 0), second.written + second.refused);
    first.close();
    try testing.expect(second.open());
    second.close();
}

test "a jog's node is read by one opener and written by another at once: a write-only open is no reader, a second reader is refused" {
    // a first open since the driver bound: nothing an earlier case wrote waits on the node
    try far.rebound(.jog_l);
    // the deck's open: its jog, for reading, the node's one reader
    var reads = Link.init(.jog_l, .read);
    try testing.expect(reads.open());
    defer reads.close();
    try expectAnswering(&reads);
    // a reader writes nothing at its open
    try testing.expectEqual(@as(u32, 0), reads.written + reads.refused);
    // the display's open, write-only, beside it: the driver counts no writer
    var writes = Link.init(.jog_l, .write);
    try testing.expect(writes.open());
    defer writes.close();
    var frame: [board.links.of(.jog_l).write]u8 = undefined;
    deck.links.jog_display.frame(.{ .number = 0, .held = false, .body = .{ .status = .{} } }, .left, .simple, writes.counter, &frame);
    // taken, or refused because a frame written before still waits: either way the node
    // took the write from an opener that is not its reader
    switch (writes.write(&frame)) {
        .wrote, .busy => {},
        .failed => return error.TestUnexpectedResult,
    }
    // a second reader is refused while the first holds the node, read-write or read alone
    var other = Link.init(.jog_l, .read);
    try testing.expect(!other.open());
    var both = Link.init(.jog_l, .read_write);
    try testing.expect(!both.open());
    // and a second writer is not
    var also = Link.init(.jog_l, .write);
    try testing.expect(also.open());
    also.close();
}

test "the mixer's first open: the state, nothing written; its frame, asked, taken; then the mixer answers it, or, with the emulator's locked model, which never asks, is not answering at its ready line's time and refuses a second frame" {
    try far.rebound(.mixer);
    var link = Link.init(.mixer, .read_write);
    try testing.expect(link.open());
    defer link.close();
    // an open writes nothing; the machine's owner writes the mixer its frame
    try testing.expectEqual(@as(u32, 0), link.written);
    try testing.expectEqual(Link.Wrote.wrote, link.writeIdle());
    try testing.expectEqual(@as(u32, 1), link.written);
    try expectAnswering(&link);
    // The mixer as its firmware is takes its ready line low within milliseconds of its reset
    // and answers every frame (the kernel's mixer.md): its reply comes. The emulator's locked
    // model never raises the line: the frame waits, and the driver says it is not answering
    // 500 ms after the frame was written
    const waited = os.sys.monotonicNs();
    switch (await(&link, 800)) {
        .record => |r| switch (r) {
            .frame => |got| {
                try testing.expectEqual(@as(usize, board.links.of(.mixer).read), got.bytes.len);
                try testing.expectEqual(State.answering, link.reader.state.?);
            },
            .state => |said| {
                try testing.expectEqual(State{ .not_answering = .ready_timeout }, said.now);
                try testing.expect(os.sys.monotonicNs() - waited > 300 * std.time.ns_per_ms);
                // opened again: told the state as it stands, and the frame of this open is
                // refused, the first still waiting
                link.close();
                try testing.expect(link.open());
                try testing.expectEqual(Link.Wrote.busy, link.writeIdle());
                try testing.expectEqual(@as(u32, 1), link.written);
                try testing.expectEqual(@as(u32, 1), link.refused);
                try testing.expectEqual(State{ .not_answering = .ready_timeout }, (await(&link, 500)).record.state.now);
            },
        },
        .nothing, .gone => return error.TestUnexpectedResult,
    }
}

/// The right jog display's first frame with nothing loaded, carrying frame counter `counter`.
fn displayFirst(counter: u16) [board.links.of(.jog_r).write]u8 {
    var frame: [board.links.of(.jog_r).write]u8 = undefined;
    deck.links.jog_display.frame(.{ .number = 0, .held = false, .body = .{ .status = .{} } }, .right, .simple, counter, &frame);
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
    try testing.expectEqual(Link.Wrote.wrote, link.write(&displayFirst(link.counter)));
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
    // a driver newly bound has been written nothing: the frame is taken, and it carries the
    // link's count of frames written
    try testing.expectEqual(Link.Wrote.wrote, link.write(&displayFirst(link.counter)));
    try testing.expectEqual(@as(u32, 2), link.written);
    try testing.expectEqual(@as(u32, 0), link.refused);
    try testing.expectEqual(@as(u16, 2), link.counter);

    // and the device that was not touched is as it was
    var power = Link.init(.power, .read_write);
    try testing.expect(power.open());
    defer power.close();
    try expectAnswering(&power);
    try testing.expect(await(&power, 200) == .record);
}
