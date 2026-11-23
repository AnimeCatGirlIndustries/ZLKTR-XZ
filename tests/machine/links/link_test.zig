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
//! The cases share one machine, and the driver keeps what it is asked and what it is
//! written across opens, so their order is part of them: a case says which link's first
//! open it is. The mixer is left with a frame waiting and its device not answering, and
//! nothing after reads it. The last case unbinds a device and binds it again.
const std = @import("std");
const os = @import("os");
const board = @import("board");
const deck = @import("deck");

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
    var link = Link.init(.power);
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

test "the outputs call: nothing asked since the driver bound, then up, then down" {
    var link = Link.init(.power);
    try testing.expect(link.open());
    defer link.close();
    try testing.expectEqual(Link.Outputs.unasked, link.outputsAsked().?);
    try testing.expect(link.outputs(true));
    try testing.expectEqual(Link.Outputs.up, link.outputsAsked().?);
    try testing.expect(link.outputs(false));
    try testing.expectEqual(Link.Outputs.down, link.outputsAsked().?);
    // closed, it asks nothing and is told nothing
    link.close();
    try testing.expect(!link.outputs(true));
    try testing.expectEqual(@as(?Link.Outputs, null), link.outputsAsked());
}

test "the panel's first open: the state, its idle frame taken, and no reply" {
    var link = Link.init(.panel);
    try testing.expect(link.open());
    defer link.close();
    try testing.expectEqual(@as(u32, 1), link.written);
    try testing.expectEqual(@as(u32, 0), link.refused);
    try expectAnswering(&link);
    // its model has no far end here and answers zeros, which fail the driver's check
    try testing.expectEqual(Reader.Next.nothing, await(&link, quiet_ms));
    try testing.expectEqual(@as(u32, 0), link.reader.frames);
}

test "a node has one reader: a second open is refused until the first is closed" {
    var first = Link.init(.panel);
    var second = Link.init(.panel);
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

test "the mixer's first open, its device never asking: the frame waits, the device is then not answering, and a second frame is refused" {
    var link = Link.init(.mixer);
    try testing.expect(link.open());
    defer link.close();
    try testing.expectEqual(@as(u32, 1), link.written);
    try expectAnswering(&link);
    try testing.expectEqual(Reader.Next.nothing, await(&link, quiet_ms));
    // the driver gives a ready line 500 ms from the frame's writing
    const waited = os.sys.monotonicNs();
    try testing.expectEqual(State{ .not_answering = .ready_timeout }, (await(&link, 800)).record.state.now);
    try testing.expect(os.sys.monotonicNs() - waited > 300 * std.time.ns_per_ms);
    try testing.expectEqual(State{ .not_answering = .ready_timeout }, link.reader.state.?);

    // opened again: told the state as it stands, and the frame of this open is refused,
    // the first still waiting
    link.close();
    try testing.expect(link.open());
    try testing.expectEqual(@as(u32, 1), link.written);
    try testing.expectEqual(@as(u32, 1), link.refused);
    try testing.expectEqual(State{ .not_answering = .ready_timeout }, (await(&link, 500)).record.state.now);
}

/// The name the SPI bus gives a link's device, which the driver is bound and unbound by:
/// the device whose node in the device tree carries the link's label.
fn busName(id: board.links.Id, buf: *[16]u8) ![]const u8 {
    for (0..8) |bus| {
        for (0..4) |select| {
            const name = try std.fmt.bufPrint(buf, "spi{d}.{d}", .{ bus, select });
            var path_buf: [64]u8 = undefined;
            const path = try std.fmt.bufPrintSentinel(&path_buf, "/sys/bus/spi/devices/{s}/of_node/label", .{name}, 0);
            var label_buf: [32]u8 = undefined;
            const label = switch (os.sys.readFile(path, &label_buf)) {
                .whole => |text| text,
                .too_long, .err => continue,
            };
            if (std.mem.eql(u8, std.mem.trimEnd(u8, label, "\x00"), board.links.of(id).label)) return name;
        }
    }
    std.debug.print("no SPI device is labelled {s}\n", .{board.links.of(id).label});
    return error.TestUnexpectedResult;
}

fn tell(path: [*:0]const u8, text: []const u8) !void {
    const fd = os.sys.open(path, .{ .ACCMODE = .WRONLY }, 0) orelse return error.TestUnexpectedResult;
    defer os.sys.close(fd);
    switch (os.sys.write(fd, text)) {
        .wrote => |n| try testing.expectEqual(text.len, n),
        .err => |e| {
            std.debug.print("{s} refused {s}: {t}\n", .{ path, text, e });
            return error.TestUnexpectedResult;
        },
    }
}

test "the right jog's first open, its device unbound under its reader: the link is gone and closed; bound again, it opens, is told the state and is written again" {
    var name_buf: [16]u8 = undefined;
    const name = try busName(.jog_r, &name_buf);
    var link = Link.init(.jog_r);
    try testing.expect(link.open());
    defer link.close();
    try expectAnswering(&link);
    try testing.expectEqual(@as(u32, 1), link.written);

    try tell("/sys/bus/spi/drivers/mculink/unbind", name);
    try testing.expectEqual(Reader.Next.gone, await(&link, 1000));
    try testing.expect(!link.isOpen());
    // the node leaves /dev with its device
    var tries: u32 = 0;
    while (link.open()) : (tries += 1) {
        link.close();
        try testing.expect(tries < 1000);
        sleepMs(1);
    }

    try tell("/sys/bus/spi/drivers/mculink/bind", name);
    tries = 0;
    while (!link.open()) : (tries += 1) {
        try testing.expect(tries < 2000);
        sleepMs(1);
    }
    try expectAnswering(&link);
    // a driver newly bound has been written nothing: the frame is taken, and it carries the
    // link's count of frames written
    try testing.expectEqual(@as(u32, 2), link.written);
    try testing.expectEqual(@as(u32, 0), link.refused);
    try testing.expectEqual(@as(u16, 2), link.counter);

    // and the device that was not touched is as it was
    var power = Link.init(.power);
    try testing.expect(power.open());
    defer power.close();
    try expectAnswering(&power);
    try testing.expect(await(&power, 200) == .record);
}
