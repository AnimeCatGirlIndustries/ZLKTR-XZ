//! The controls thread on the machine, started as the program will start it: a slider moved
//! at the power controller's far end is a tempo on that deck's ring; the outputs are
//! brought up once the decks' streams are running and silent, with no wait; a stop takes
//! them down; a jog touched and turned at its far end is a jog on its
//! deck's ring, and SHIFT a scrub that its cool-down ends on the thread's tick. It runs
//! after the links' own cases and the charting probe's, on links they have closed.
const std = @import("std");
const os = @import("os");
const board = @import("board");
const deck = @import("deck");
const far = @import("far");

const testing = std.testing;
const links = board.links;
const rt = deck.core.rt;
const engine = deck.engine;
const Controls = deck.threads.Controls;

/// The power controller's reply with the left TEMPO slider at `left` and the right at
/// `right`, the power switch on, and nothing else in it.
fn sliders(left: u16, right: u16) [links.of(.power).read]u8 {
    var frame: [links.of(.power).read]u8 = @splat(0);
    std.mem.writeInt(u16, frame[2..4], left, .big);
    std.mem.writeInt(u16, frame[14..16], right, .big);
    frame[links.power_switch_byte] = 1;
    links.stamp(&frame);
    return frame;
}

/// A deck's report as its thread publishes it once a block, at `phase`.
fn reportAt(phase: engine.report.Phase) engine.Report {
    return .{ .clock = .{}, .written = 0, .at = .{ .frame = 0 }, .step = 0, .of = null, .frames = 0, .tempo = 0, .transport = .stopped, .starved = 0, .phase = phase };
}

/// The thread with what the program's start hands it: a ring and a report a deck, and
/// the disk thread's ring, its wake and its lanes' states.
const Running = struct {
    rings: [board.decks]engine.command.Ring = @splat(.{}),
    reports: [board.decks]rt.Published(engine.Report) = @splat(.{}),
    requests: deck.disk.request.Ring = .{},
    lanes: [Controls.Disk.lane_count]rt.Published(deck.disk.lane.Said) = @splat(.{}),
    read: rt.Published(deck.disk.preferences.Preferences) = .{},
    overviews: [Controls.Disk.lane_count]rt.Published(deck.waveform.overview.Overview) = @splat(.{}),
    artworks: [Controls.Disk.lane_count]rt.Published(deck.disk.lane.Artwork) = @splat(.{}),
    browser: rt.Published(deck.disk.browser.View) = .{},
    disk_wake: i32 = undefined,
    shared: Controls.Shared = undefined,
    controls: Controls = undefined,

    fn begin(self: *Running) !void {
        try self.shared.init();
        self.disk_wake = os.sys.eventfd() orelse return error.TestUnexpectedResult;
        var decks: [board.decks]Controls.Deck = undefined;
        for (&decks, &self.rings, &self.reports) |*d, *ring, *report| d.* = .{ .commands = ring, .report = report };
        self.controls.init(&self.shared, decks, .{ .requests = &self.requests, .wake = self.disk_wake, .lanes = &self.lanes, .read = &self.read, .overviews = &self.overviews, .artworks = &self.artworks, .browser = &self.browser });
        try self.controls.start();
        try testing.expectEqual(deck.Thread.Placed.in_place, self.controls.thread.awaitInPlace(5 * std.time.ns_per_s));
    }

    /// The next tempo a deck is sent that is `want`, waited for; tempos before it (the
    /// slider as it stood) and the brake and start (the power controller's knob as it
    /// stands) are passed over. What is waited for is the command, not a time: the limit is
    /// only how long a machine that has stalled under a busy host is given.
    fn awaitTempo(self: *Running, of: board.Deck, want: i32) !void {
        const until = os.sys.monotonicNs() + 15 * std.time.ns_per_s;
        var last: ?engine.Command = null;
        while (os.sys.monotonicNs() < until) {
            var command: engine.Command = undefined;
            if (!self.rings[@backingInt(of)].pop(&command)) {
                far.sleepMs(1);
                continue;
            }
            last = command;
            switch (command) {
                .tempo => |got| if (got == want) return,
                .vinyl => {},
                else => return error.TestUnexpectedResult,
            }
        }
        std.debug.print("deck {t} was not sent a tempo of {d}; the last it was sent: {any}\n", .{ of, want, last });
        return error.TestUnexpectedResult;
    }

    /// What the thread last said of itself. A read is one attempt and gives nothing when it
    /// meets the thread publishing, which on a machine that stalls can be for a while: it
    /// is read until it is whole.
    fn said(self: *Running) !Controls.Said {
        const until = os.sys.monotonicNs() + 15 * std.time.ns_per_s;
        while (os.sys.monotonicNs() < until) {
            var value: Controls.Said = undefined;
            if (self.shared.said.read(&value) != null) return value;
            far.sleepMs(1);
        }
        return error.TestUnexpectedResult;
    }

    fn awaitOutputs(self: *Running, want: deck.control.step.Outputs, within_ms: u64) !void {
        const until = os.sys.monotonicNs() + within_ms * std.time.ns_per_ms;
        while (os.sys.monotonicNs() < until) {
            if ((try self.said()).outputs == want) return;
            far.sleepMs(5);
        }
        return error.TestUnexpectedResult;
    }
};

test "the controls thread: a slider moved at the power controller's far end is a tempo on its deck's ring, and on no other; the outputs come up as soon as the decks are running and silent, and go down at the stop" {
    var running: Running = .{};
    try running.begin();

    // The left slider at its top stop (16,354), the right at rest in its centre (7,678):
    // the left deck is sent a tenth slower, the right the track's own speed
    far.reply(.power, &sliders(16354, 7678));
    try running.awaitTempo(.left, -100_000);
    try running.awaitTempo(.right, 0);
    // The left slider to its bottom stop (17): a tenth faster, to the left deck alone
    far.reply(.power, &sliders(17, 7678));
    try running.awaitTempo(.left, 100_000);
    // and the right deck nothing more than its knob as it stood
    far.sleepMs(50);
    var command: engine.Command = undefined;
    while (running.rings[@backingInt(board.Deck.right)].pop(&command)) try testing.expect(command == .vinyl);

    // The outputs stay down while no deck has published a block
    try testing.expectEqual(deck.control.step.Outputs.down, (try running.said()).outputs);
    // Each deck publishes one, as its thread does once it has its device: one still trying
    // its device, the other running but not silent, and the outputs stay down
    var playing = reportAt(.running);
    playing.step = 1;
    running.reports[@backingInt(board.Deck.left)].publish(&reportAt(.trying));
    running.reports[@backingInt(board.Deck.right)].publish(&playing);
    far.sleepMs(100);
    try testing.expectEqual(deck.control.step.Outputs.down, (try running.said()).outputs);
    // both running and silent: the outputs come up at the thread's next look, with no wait
    for (&running.reports) |*report| report.publish(&reportAt(.running));
    try running.awaitOutputs(.up, 1_000);

    // A stop: the decks say they are done, and the outputs are taken down
    for (&running.reports) |*report| report.publish(&reportAt(.done));
    running.controls.stop();
    const last = try running.said();
    try testing.expectEqual(deck.control.step.Outputs.down, last.outputs);
    try testing.expectEqual(@as(u32, 0), last.dropped);
    try testing.expect(last.sent >= 3);
    try testing.expectEqual(@as(?i32, 100_000), last.tempo[@backingInt(board.Deck.left)]);
    try testing.expectEqual(@as(?i32, 0), last.tempo[@backingInt(board.Deck.right)]);
    // no control here asks the disk thread anything: no row of the map is LOAD yet
    try testing.expectEqual(@as(u32, 0), last.asked);
    running.shared.deinit();
    os.sys.close(running.disk_wake);

    // The thread has let go of its links: each can be opened again at once, by a thread
    // it is lent to or, as here, by whoever comes after. (A poll left waiting in the
    // thread's ring kept a node open past its close, and the driver gives a node to one
    // opener: this open was refused one run in three until the ring let go first.)
    var power = deck.links.Link.init(.power);
    try testing.expect(power.open());
    // and the driver holds what was last asked of the outputs: down
    defer power.close();
    try testing.expectEqual(deck.links.Link.Outputs.down, power.outputsAsked().?);
}

/// A reply of a link with one row's bits set, or none: the power controller's with its
/// switch on, as every reply of it is in these cases.
fn replyWith(link: links.Id, row: ?deck.links.control_map.Row) [links.max_read]u8 {
    var frame: [links.max_read]u8 = @splat(0);
    if (link == .power) frame[links.power_switch_byte] = 1;
    if (row) |r| switch (r.field) {
        .bits => |mask| frame[r.offset] |= mask,
        .byte => frame[r.offset] = 1,
        .word => std.mem.writeInt(u16, frame[r.offset..][0..2], 1, .big),
    };
    links.stamp(frame[0..links.of(link).read]);
    return frame;
}

/// How many replies of a link the thread has read, as it last said.
fn repliesOf(running: *Running, link: links.Id) !u32 {
    return (try running.said()).replies[@backingInt(link)];
}

/// Press a row's key at its link's far end. A press is a change, so the thread must have
/// read the key up before it reads it down: the reply at rest is sent and waited for as a
/// reply read (or, if the thread already holds it, nothing comes and nothing is owed),
/// and only then the reply with the key down. If the down reply is read as the key as it
/// stands (after a gap) it is let go and pressed again, up to a few times.
fn press(running: *Running, row: deck.links.control_map.Row, seen: *const fn (*Running, board.Deck) bool, of: board.Deck) !void {
    const len = links.of(row.link).read;
    var tries: u32 = 0;
    while (tries < 4) : (tries += 1) {
        const before = try repliesOf(running, row.link);
        far.reply(row.link, replyWith(row.link, null)[0..len]);
        // the reply at rest read; a polled link that already stood at it gives nothing new,
        // so the wait has a limit and is not a failure
        const rest_until = os.sys.monotonicNs() + 2 * std.time.ns_per_s;
        while (os.sys.monotonicNs() < rest_until and try repliesOf(running, row.link) == before) far.sleepMs(2);
        far.reply(row.link, replyWith(row.link, row)[0..len]);
        const until = os.sys.monotonicNs() + 5 * std.time.ns_per_s;
        while (os.sys.monotonicNs() < until) {
            if (seen(running, of)) return;
            far.sleepMs(2);
        }
    }
    std.debug.print("the key of the map's row at {t} byte {d} was pressed at the far end and the thread did nothing\n", .{ row.link, row.offset });
    return error.TestUnexpectedResult;
}

/// Whether a press of play has reached a deck's ring; tempos and anything else before it
/// are passed over.
fn playPressed(running: *Running, of: board.Deck) bool {
    var command: engine.Command = undefined;
    while (running.rings[@backingInt(of)].pop(&command)) {
        if (command == .press and command.press == .play) return true;
    }
    return false;
}

/// Whether a load for a deck has been asked of the disk thread, with its wake.
fn loadAsked(running: *Running, of: board.Deck) bool {
    var request: deck.disk.Request = undefined;
    while (running.requests.pop(&request)) {
        if (request == .load and request.load.deck == of) return os.sys.taken(running.disk_wake) != 0;
    }
    return false;
}

test "PLAY pressed at its link's far end is a press on its deck's ring; LOAD pressed is a load asked of the disk thread, with its wake: for every row the map binds to either" {
    var bound: u32 = 0;
    for (deck.links.control_map.map) |row| {
        if (row.reads != .control) continue;
        switch (row.reads.control) {
            .play, .load => bound += 1,
            .tempo, .browse, .browse_push, .browse_open, .menu, .jog, .jog_touch, .shift, .jog_mode, .tempo_reset, .vinyl_speed => {},
        }
    }
    if (bound == 0) {
        std.debug.print("no row of the control map is bound to PLAY or LOAD yet: they are bound from the sitting's log\n", .{});
        return error.TestUnexpectedResult;
    }

    var running: Running = .{};
    try running.begin();
    defer {
        running.controls.stop();
        running.shared.deinit();
        os.sys.close(running.disk_wake);
    }
    for (deck.links.control_map.map) |row| {
        if (row.reads != .control) continue;
        switch (row.reads.control) {
            .play => |of| try press(&running, row, &playPressed, of),
            .load => |of| try press(&running, row, &loadAsked, of),
            .tempo, .browse, .browse_push, .browse_open, .menu, .jog, .jog_touch, .shift, .jog_mode, .tempo_reset, .vinyl_speed => {},
        }
    }
}

/// The left jog's reply: its platter at `count`, its top touched or not.
fn jogReply(count: u16, touched: bool) [links.of(.jog_l).read]u8 {
    var frame: [links.of(.jog_l).read]u8 = @splat(0);
    frame[7] = @intFromBool(touched);
    std.mem.writeInt(u16, frame[8..10], count, .big);
    links.stamp(&frame);
    return frame;
}

/// The power controller's reply with the left deck's SHIFT down or up, its switch on, the
/// sliders and the rest at 0.
fn shiftReply(down: bool) [links.of(.power).read]u8 {
    var frame: [links.of(.power).read]u8 = @splat(0);
    frame[11] = @intFromBool(down);
    frame[links.power_switch_byte] = 1;
    links.stamp(&frame);
    return frame;
}

/// A jog at `count` meaning `as` on the left deck's ring, waited for, or at `count` meaning
/// anything when `as` is null; any other command before it is passed over: a jog's reply
/// missed is a level, which the step sends as the still jog, and the pure tests hold what
/// each reply means. This holds that the path carries it.
fn awaitJog(running: *Running, count: u16, as: ?engine.command.Meaning) !void {
    const until = os.sys.monotonicNs() + 15 * std.time.ns_per_s;
    var last: ?engine.Command = null;
    while (os.sys.monotonicNs() < until) {
        var command: engine.Command = undefined;
        if (!running.rings[@backingInt(board.Deck.left)].pop(&command)) {
            far.sleepMs(1);
            continue;
        }
        last = command;
        if (command == .jog and command.jog.count == count and (as == null or command.jog.as == as.?)) return;
    }
    std.debug.print("the left deck was not sent a jog at {d} meaning {any}; the last it was sent: {any}\n", .{ count, as, last });
    return error.TestUnexpectedResult;
}

/// A reply of the power controller sent and read by the thread. The frame must differ from
/// the one standing at the far end, which an earlier case may have left there: the driver
/// hands over a polled link's reply when it changes, and once after an open, so a frame
/// the same as the one standing is read or not by whether the thread's open came after
/// it, and the wait below meets that race (one whole run in three, 2026-11-24).
fn powerRead(running: *Running, frame: []const u8) !void {
    const before = try repliesOf(running, .power);
    far.reply(.power, frame);
    const until = os.sys.monotonicNs() + 15 * std.time.ns_per_s;
    while (os.sys.monotonicNs() < until) {
        if (try repliesOf(running, .power) != before) return;
        far.sleepMs(2);
    }
    return error.TestUnexpectedResult;
}

test "the left jog touched and turned at its far end is held on its deck's ring; turned with SHIFT a scrub; SHIFT let go, the thread's tick ends the scrub with the top still held" {
    var running: Running = .{};
    try running.begin();
    defer {
        running.controls.stop();
        running.shared.deinit();
        os.sys.close(running.disk_wake);
    }
    // the platter at rest at 1,000: noted as the link's first reply, or a nudge from the
    // count an earlier case left standing at the far end if the thread read that first
    far.reply(.jog_l, &jogReply(1000, false));
    try awaitJog(&running, 1000, null);
    // a hand on the top: the record held where it is, then turned with it
    far.reply(.jog_l, &jogReply(1000, true));
    try awaitJog(&running, 1000, .hold);
    far.reply(.jog_l, &jogReply(1100, true));
    try awaitJog(&running, 1100, .hold);
    // SHIFT down and the platter turned on: a scrub
    try powerRead(&running, &shiftReply(true));
    far.reply(.jog_l, &jogReply(1300, true));
    try awaitJog(&running, 1300, .scrub);
    // SHIFT let go with the hand still on the top: held again, from the tick after the
    // cool-down, with no reply of the jog
    try powerRead(&running, &shiftReply(false));
    try awaitJog(&running, 1300, .hold);
    // let go: nobody on it
    far.reply(.jog_l, &jogReply(1300, false));
    try awaitJog(&running, 1300, .free);
    try testing.expectEqual(@as(u32, 0), (try running.said()).dropped);
}

/// A jog's reply that moves nothing the step reads: its period at `period`, which the
/// decoder keeps and tells nobody. Each is a transfer of the jog's link, which carries the
/// frame last written to the jog: the far end of a gated link exchanges only when it has
/// something to send.
fn periodReply(comptime id: links.Id, period: u16) [links.of(id).read]u8 {
    var frame: [links.of(id).read]u8 = @splat(0);
    std.mem.writeInt(u16, frame[10..12], period, .big);
    links.stamp(&frame);
    return frame;
}

test "each jog is written its deck's display: the left, holding a track, the records of a load and then its status; the right, empty, the status of no track" {
    var running: Running = .{};
    // the left deck holds a track before the thread starts: 90 s long, stopped at 2 s, its
    // tempo +0.25%; the right deck has published nothing
    const load: deck.arena.Loaded = .{ .lane = 0, .load = 5 };
    var held = reportAt(.running);
    held.of = load;
    held.frames = 90 * deck.config.arena.rate;
    held.at = .{ .frame = 2 * deck.config.arena.rate };
    held.tempo = 25_000;
    running.reports[@backingInt(board.Deck.left)].publish(&held);
    try running.begin();
    defer {
        running.controls.stop();
        running.shared.deinit();
        os.sys.close(running.disk_wake);
    }
    // a transfer of each jog's link a reply: each takes out the frame written last, and the
    // thread writes the next when the node says it has gone
    const frames = 9;
    for (0..frames + 1) |i| {
        far.reply(.jog_l, &periodReply(.jog_l, @intCast(1000 + i)));
        if (i < 2) far.reply(.jog_r, &periodReply(.jog_r, @intCast(1000 + i)));
        far.sleepMs(50);
    }
    // what each jog's far end was sent, judged by the runner at the run's end: the records
    // in the sender's order, each with its own number and the link's frame counter, which
    // move together from 0 on a link this thread opened
    // the mode the program starts with, which no drive's file has changed here
    const mode = (deck.control.step.State{}).jog_display;
    var shown: deck.links.jog_display.View = .{ .tempo = 250, .track = .{ .loaded = .{
        .id = @bitCast(load),
        .transport = .paused,
        .playhead = 2000,
        .length = 90_000,
    } } };
    var sender: deck.links.jog_display.Sender = .{};
    var buf: [links.of(.jog_l).write]u8 = undefined;
    for (0..frames) |k| {
        // no overview is published: no strip
        const record = sender.next(shown, .{});
        try testing.expectEqual(@as(u16, @intCast(k)), record.number);
        deck.links.jog_display.frame(record, .left, mode, @intCast(k), &buf);
        far.sent(.jog_l, &buf);
    }
    shown = .{};
    deck.links.jog_display.frame(.{ .number = 0, .held = false, .body = .{ .status = shown } }, .right, mode, 0, &buf);
    far.sent(.jog_r, &buf);
}

test "a deck whose track's overview is whole has its jog sent the strip made of it, fragment by fragment between the statuses" {
    var running: Running = .{};
    // the left deck holds a track, and its lane's overview is whole before the thread starts:
    // a rising line of peaks
    const load: deck.arena.Loaded = .{ .lane = 0, .load = 6 };
    var held = reportAt(.running);
    held.of = load;
    held.frames = 60 * deck.config.arena.rate;
    running.reports[@backingInt(board.Deck.left)].publish(&held);
    const Overview = deck.waveform.overview.Overview;
    var overview: Overview = .{ .of = load, .filled = deck.waveform.overview.columns };
    for (&overview.columns, 0..) |*c, i| c.peak = @intCast(i * 255 / (deck.waveform.overview.columns - 1));
    running.overviews[deck.disk.lane.of(.left, 0)].publish(&overview);
    try running.begin();
    defer {
        running.controls.stop();
        running.shared.deinit();
        os.sys.close(running.disk_wake);
    }
    // the load's records, the first round, and the strip's 73 fragments three a round: about
    // 105 frames, each taken out by a transfer. Replies in bunches, so that transfers come no
    // faster than the thread writes four a tick: a transfer with no new frame sends the last
    // again, and no written frame is passed over
    var period: u16 = 3000;
    for (0..40) |_| {
        for (0..4) |_| {
            far.reply(.jog_l, &periodReply(.jog_l, period));
            period += 1;
        }
        far.sleepMs(20);
    }
    const jd = deck.links.jog_display;
    const mode = (deck.control.step.State{}).jog_display;
    const shown: jd.View = .{ .track = .{ .loaded = .{ .id = @bitCast(load), .transport = .paused, .playhead = 0, .length = 60_000 } } };
    var strip: jd.Strip = undefined;
    try testing.expect(deck.control.jog_view.stripOf(&overview, &strip));
    var sender: jd.Sender = .{};
    var buf: [links.of(.jog_l).write]u8 = undefined;
    var k: u16 = 0;
    var fragments: u32 = 0;
    while (fragments < jd.strip_fragments) : (k += 1) {
        const record = sender.next(shown, .{ .strip = &strip });
        if (record.body == .strip) fragments += 1;
        jd.frame(record, .left, mode, k, &buf);
        far.sent(.jog_l, &buf);
    }
}

test "a deck whose loaded file holds a picture of the jog's form has its jog sent it as artwork, after the load's records, between the statuses" {
    var running: Running = .{};
    // the left deck holds a track, and its lane's slot holds the picture found in its file:
    // the head of a baseline JPEG of 240 x 240, YCbCr 4:2:0, then a few bytes of scan and its
    // end. The jog never decodes it; what is judged is that its bytes are what was sent
    const load: deck.arena.Loaded = .{ .lane = 0, .load = 7 };
    var held = reportAt(.running);
    held.of = load;
    held.frames = 30 * deck.config.arena.rate;
    running.reports[@backingInt(board.Deck.left)].publish(&held);
    const head = [_]u8{
        0xff, 0xd8, 0xff, 0xc0, 0x00, 17, 8, 0x00, 240,  0x00, 240,  3, 1,    0x22, 0,    2,    0x11, 1,    3,    0x11, 1,
        0xff, 0xda, 0x00, 0x0c, 3,    1,  0, 2,    0x11, 3,    0x11, 0, 0x3f, 0,    0x12, 0x34, 0x56, 0xff, 0xd9,
    };
    var slot: deck.disk.lane.Artwork = .{ .of = load, .len = head.len };
    @memcpy(slot.bytes[0..head.len], &head);
    running.artworks[deck.disk.lane.of(.left, 0)].publish(&slot);
    try running.begin();
    defer {
        running.controls.stop();
        running.shared.deinit();
        os.sys.close(running.disk_wake);
    }
    var period: u16 = 4000;
    for (0..6) |_| {
        for (0..4) |_| {
            far.reply(.jog_l, &periodReply(.jog_l, period));
            period += 1;
        }
        far.sleepMs(20);
    }
    // the records the sender gives with that picture, the first taken (its number 1), up to
    // and with its one fragment, in the default mode
    const jd = deck.links.jog_display;
    const shown: jd.View = .{ .track = .{ .loaded = .{ .id = @bitCast(load), .transport = .paused, .playhead = 0, .length = 30_000 } } };
    const picture: jd.Picture = .{ .of = @bitCast(load), .serial = 1, .jpeg = &head };
    try testing.expect(jd.pictureFits(picture.jpeg));
    var sender: jd.Sender = .{};
    var buf: [links.of(.jog_l).write]u8 = undefined;
    var k: u16 = 0;
    while (true) : (k += 1) {
        const record = sender.next(shown, .{ .picture = picture });
        jd.frame(record, .left, .simple, k, &buf);
        far.sent(.jog_l, &buf);
        if (record.body == .artwork) break;
    }
}

test "the right jog's device removed while its display's frame waits to go out, and added again: the thread opens its link again, reads it and writes it its display" {
    var running: Running = .{};
    try running.begin();
    defer {
        running.controls.stop();
        running.shared.deinit();
        os.sys.close(running.disk_wake);
    }
    const jog_r = @backingInt(links.Id.jog_r);
    // the thread writes the right jog once the node takes a frame: once a frame an earlier
    // case's thread wrote, which stands across opens, has gone out with a transfer, which a
    // reply at the far end asks for. Then the frame it writes waits, nothing at the far end
    // asking for another transfer, and the poll for the next stays armed
    const until = os.sys.monotonicNs() + 15 * std.time.ns_per_s;
    var period: u16 = 1500;
    while ((try running.said()).written[jog_r] == 0) : (period += 1) {
        if (os.sys.monotonicNs() >= until) return error.TestUnexpectedResult;
        far.reply(.jog_r, &periodReply(.jog_r, period));
        far.sleepMs(50);
    }
    far.sleepMs(50);
    const before = try running.said();

    // the device goes, under both of the thread's polls, and comes back. A poll that held
    // the node would keep the driver from giving it to the thread's next open
    try far.unbind(.jog_r);
    far.sleepMs(100);
    try far.bind(.jog_r);
    // opened again on a tick, it reads what its far end sends and is written again
    var i: u16 = 0;
    while (true) : (i += 1) {
        const now = try running.said();
        if (now.replies[jog_r] > before.replies[jog_r] and now.written[jog_r] > before.written[jog_r]) break;
        if (os.sys.monotonicNs() >= until + 15 * std.time.ns_per_s) {
            std.debug.print("the right jog after its device came back: replies {d} (were {d}), frames written {d} (were {d})\n", .{ now.replies[jog_r], before.replies[jog_r], now.written[jog_r], before.written[jog_r] });
            return error.TestUnexpectedResult;
        }
        far.reply(.jog_r, &periodReply(.jog_r, 2000 + i));
        far.sleepMs(50);
    }
}

/// The power controller's reply with the left deck's VINYL SPEED ADJUST at `reading`, its
/// switch on, the rest at 0.
fn knobReply(reading: u16) [links.of(.power).read]u8 {
    var frame: [links.of(.power).read]u8 = @splat(0);
    std.mem.writeInt(u16, frame[0..2], reading, .big);
    frame[links.power_switch_byte] = 1;
    links.stamp(&frame);
    return frame;
}

/// The touch controller's raw X and Y for a pixel of the panel: the measured line run
/// backwards. Held to what the pixel is: the line forwards gives it back.
fn rawOf(x: i32, y: i32) struct { u16, u16 } {
    const t = deck.config.touch;
    const raw_x: u16 = @intFromFloat(@round((@as(f32, @floatFromInt(x)) - t.x_at_zero) / t.x_per_raw));
    const raw_y: u16 = @intFromFloat(@round((@as(f32, @floatFromInt(y)) - t.y_at_zero) / t.y_per_raw));
    return .{ raw_x, raw_y };
}

fn menuOpened(running: *Running, _: board.Deck) bool {
    const said = running.said() catch return false;
    return said.menu != null;
}

fn browserOpened(running: *Running, _: board.Deck) bool {
    const said = running.said() catch return false;
    return said.browser != null and said.menu == null;
}

fn selectedLoadAsked(running: *Running, of: board.Deck) bool {
    var request: deck.disk.Request = undefined;
    while (running.requests.pop(&request)) {
        if (request != .load or request.load.deck != of) continue;
        const choice = request.load.choice orelse return false;
        return choice.generation == 17 and choice.row == 2 and os.sys.taken(running.disk_wake) != 0;
    }
    return false;
}

fn awaitSelection(running: *Running, row: u8) !void {
    const until = os.sys.monotonicNs() + 5 * std.time.ns_per_s;
    while (os.sys.monotonicNs() < until) {
        if ((try running.said()).browser) |browser| {
            if (browser.generation == 17 and browser.selected == row) return;
        }
        far.sleepMs(2);
    }
    return error.TestUnexpectedResult;
}

test "MENU and BROWSE at the mixer open their screens; selector and pressure-bearing touch select the file that LOAD asks for" {
    var running: Running = .{};
    var page: deck.disk.browser.View = .{ .generation = 17, .state = .ready, .count = 3 };
    for (page.rows[0..page.count]) |*row| row.* = .{ .name = .of("track.wav"), .directory = false, .bytes = 100 };
    running.browser.publish(&page);
    try running.begin();
    defer {
        far.touchUp();
        running.controls.stop();
        running.shared.deinit();
        os.sys.close(running.disk_wake);
    }
    for (deck.links.control_map.map) |row| {
        if (row.reads == .control and row.reads.control == .menu) try press(&running, row, &menuOpened, .left);
    }
    for (deck.links.control_map.map) |row| {
        if (row.reads == .control and row.reads.control == .browse_open) try press(&running, row, &browserOpened, .left);
    }
    try awaitSelection(&running, 0);
    // The rotary selector's count, big endian, increases by one clockwise.
    var mixer: [links.of(.mixer).read]u8 = @splat(0);
    std.mem.writeInt(u16, mixer[20..22], 1, .big);
    links.stamp(&mixer);
    far.reply(.mixer, &mixer);
    try awaitSelection(&running, 1);
    try testing.expect((try running.said()).touch);
    const target = deck.scene.targets.browserRow(2);
    const raw = rawOf(target.x + @as(i32, target.w / 2), target.y + @as(i32, target.h / 2));
    far.touch(raw[0], raw[1], 300);
    try awaitSelection(&running, 2);
    far.touchUp();
    // Keep the selector's count at one while pressing LOAD: a button must not
    // fabricate a reverse turn of the independent counter.
    mixer[17] = 0x10;
    links.stamp(&mixer);
    far.reply(.mixer, &mixer);
    const until = os.sys.monotonicNs() + 5 * std.time.ns_per_s;
    while (!selectedLoadAsked(&running, .left)) {
        if (os.sys.monotonicNs() >= until) return error.TestUnexpectedResult;
        far.sleepMs(2);
    }
}

test "the left deck's knob turned at the power controller's far end shows its overlay; a touch on its lock at the touch controller locks it" {
    const targets = deck.scene.targets;
    var running: Running = .{};
    try running.begin();
    defer {
        running.controls.stop();
        running.shared.deinit();
        os.sys.close(running.disk_wake);
    }
    // the knob at 1, and turned to 512: the overlay up. Neither is the all-zero frame the jog's
    // case leaves standing (`powerRead`)
    try powerRead(&running, &knobReply(1));
    try powerRead(&running, &knobReply(512));
    const until = os.sys.monotonicNs() + 15 * std.time.ns_per_s;
    while ((try running.said()).brakes[0].overlay.adjusted_ns == 0) {
        if (os.sys.monotonicNs() >= until) return error.TestUnexpectedResult;
        far.sleepMs(2);
    }
    try testing.expectEqual(deck.control.brakes.Knob.brake, (try running.said()).knob[0]);
    // the emulator's machine has the touch controller: the thread says its device is open
    try testing.expect((try running.said()).touch);

    const lock = targets.box(.left, .lock);
    const cx = lock.x + @as(i32, lock.w / 2);
    const cy = lock.y + @as(i32, lock.h / 2);
    const raw = rawOf(cx, cy);
    try testing.expectEqual(deck.links.touch.Point{ .x = cx, .y = cy }, deck.links.touch.calibrate(raw[0], raw[1]));
    // The panel whole when the finger goes down: a pop's time after the last turn, well
    // before it hides. A machine slowed past that by its host is turned once more first
    var times = (try running.said()).brakes[0].overlay;
    if (os.sys.monotonicNs() + 500 * std.time.ns_per_ms > times.adjusted_ns + targets.hide_ns) {
        try powerRead(&running, &knobReply(513));
        while ((try running.said()).brakes[0].overlay.adjusted_ns == times.adjusted_ns) far.sleepMs(2);
        times = (try running.said()).brakes[0].overlay;
    }
    while (os.sys.monotonicNs() < times.adjusted_ns + targets.pop_ns) far.sleepMs(2);
    far.touch(raw[0], raw[1], 300);
    const press_until = os.sys.monotonicNs() + 5 * std.time.ns_per_s;
    while (os.sys.monotonicNs() < press_until and !(try running.said()).brakes[0].locked) far.sleepMs(5);
    far.touchUp();
    if (!(try running.said()).brakes[0].locked) {
        std.debug.print("a touch at the left deck's lock did not lock it\n", .{});
        return error.TestUnexpectedResult;
    }
    try testing.expect(!(try running.said()).brakes[1].locked);
}
