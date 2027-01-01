//! A deck's thread reading its own jog, with the jog's far end (spec/controls.md, "How it is
//! checked", On the emulator): the deck started as the program starts it, the test sending
//! the platter's replies at the jog's far end as its microcontroller would. Replies sent
//! turning and touching the platter show in the deck's report as held, at the place the
//! counts give; a let-go spins and comes to rest; the jog's link is lost under a hold and under
//! CUE; the controls thread writes the jog's display to the same node while the deck reads it.
//!
//! A reply comes two transfers after the frame it answers: where a case needs one gone before
//! the next, it waits for that (`far.replied`). How a case starts a deck and waits for it:
//! tests/emulator/seat.zig.
const std = @import("std");
const os = @import("os");
const board = @import("board");
const deck = @import("deck");
const far = @import("far");
const jog_far = @import("jog_far.zig");

const testing = std.testing;
const engine = deck.engine;
const arena = deck.arena;
const rt = deck.core.rt;
const Controls = deck.threads.Controls;
const jog_config = deck.config.deck.jog;

/// An arena of 64 pages of 4,096 frames, one lane: six seconds of silence, more than a
/// quarter turn of the platter (1.8 s a turn) takes the track either way.
const page_frames = 4096;
const pages = 64;
const Small = arena.Arena(.{ .pages = pages, .page_bytes = page_frames * arena.sample.frame_bytes, .lanes = 1, .max_track_pages = pages, .filling = 1 });
const Seat = far.seat.Seat(Small);
const track_frames = pages * page_frames;

var memory: [Small.memory_bytes]u8 = undefined;

const patience_ns = far.seat.patience_ns;

/// The left deck's thread, its track loaded from frame 0 and stopped.
const Running = struct {
    cache: Small = undefined,
    shared: deck.threads.deck.Shared = .{},
    /// What the disk thread would say of the deck's lane.
    lane: rt.Published(deck.disk.lane.Said) = .{},
    /// The track's marks as the loader would publish them: none is, so the deck's are empty.
    marks: rt.Published(deck.disk.lane.Marks) = .{},
    seat: Seat = undefined,

    /// The deck's thread started, its jog's far end first given its platter at rest and
    /// untouched at `count`, the count the case's platter starts at: what an earlier binary or
    /// case left there is not this case's, and the case's first reply moves nothing. `self`
    /// stays where it is from here: the seat has its `shared`.
    fn begin(self: *Running, brake_ms: u16, count: u16) !*Seat {
        self.* = .{};
        self.cache.init(&memory);
        const seat = &self.seat;
        seat.* = .init(.left, &self.shared);
        errdefer seat.end();
        try seat.send(.{ .brake_ms = brake_ms });
        try seat.show();
        (jog_far.Platter{ .count = count }).send(.jog_l);
        try seat.begin(&self.cache, &self.lane, &self.marks);
        // every page placed, silence: what the disk thread does for a track
        const silence: [page_frames][2]i32 = @splat(.{ 0, 0 });
        try testing.expectEqual(arena.Deck.Reserved.reserved, self.cache.reserve(0, pages));
        for (0..pages) |page| {
            const ticket = self.cache.take(0, @intCast(page)).fresh;
            arena.sample.store(self.cache.bytes(ticket).?, &silence);
            std.debug.assert(self.cache.publish(ticket) == .done);
        }
        // a jog takes its far end's replies one a frame, at its link's own pace, and answers two
        // transfers later, so the deck can read what an earlier case left before this case's.
        // The load waits for it: a load anchors the platter where the tracker's count is
        try seat.until(readAt, .{count}, "that it read its jog's reply at count");
        self.lane.publish(&.{ .held = .{ .ready = .{ .loaded = self.cache.loaded(0), .frames = track_frames, .name = .cut("silence") } } });
        try seat.until(loaded, .{}, "its track loaded");
        return seat;
    }
};

fn readAt(d: *const Seat, count: u16) bool {
    return d.jog_count == count;
}

/// The deck has taken in its jog's `replies`th reply since its start: a case's replies reach
/// the deck when the machine gets to them, and what the deck says before it has the last is
/// not what the case asks of it.
fn taken(d: *const Seat, replies: u32) bool {
    return @as(i32, @bitCast(d.counts.jog_replies -% replies)) >= 0;
}

/// The deck has opened its jog again since it had opened it `opens` times: tried every second.
fn openedSince(d: *const Seat, opens: u32) bool {
    return d.counts.jog_opens != opens;
}

/// The deck's playhead, in whole frames.
fn placeNow(d: *Seat) i64 {
    d.look();
    return d.report.view.at.frame;
}

fn loaded(r: *const Seat) bool {
    return r.report.view.of != null and r.platter == .free and r.report.view.transport == .stopped;
}

fn held(r: *const Seat) bool {
    return r.platter == .held and r.touch;
}

fn heldStill(r: *const Seat) bool {
    return held(r) and r.report.step == 0;
}

fn untouched(r: *const Seat) bool {
    return !r.touch;
}

fn atRest(r: *const Seat) bool {
    return r.platter == .free and r.report.step == 0;
}

/// The frames `counts` of the platter take the track: a turn is `turn_frames`.
fn framesOf(counts: i64) i64 {
    return @divTrunc(counts * jog_config.turn_frames, jog_config.counts_a_turn);
}

/// One count of the platter, in frames: what the deck's place may differ by from the counts'.
const count_frames: u64 = @intCast(framesOf(1) + 1);

test "a platter turned under a hand, through its count's wrap, is held where the counts put the track; a gap changes nothing; let go on a stopped deck, the turning jog is followed until it is still, one of its replies late" {
    var running_deck: Running = undefined;
    // a long brake, which a let-go on a stopped deck does not use: the platter is followed
    const d = try running_deck.begin(2000, 0xff00);
    defer d.end();

    // the platter at rest and untouched, its count just short of the wrap: the link's first
    // reply, whose touch is a level and not an edge; then a hand on it
    var platter: jog_far.Platter = .{ .count = 0xff00 };
    platter.send(.jog_l);
    try far.replied(.jog_l);
    platter.touched = true;
    platter.send(.jog_l);
    try d.until(held, .{}, "the platter held");
    const anchor = placeNow(d);
    const anchor_place = placeOf(&d.report);

    // turned forwards, 1,600 counts in replies 10 ms apart: six at 5.6 times the record's
    // speed, then the hand slowing to a stop, through the count's wrap at 0x10000; then still
    // under the hand. Every reply moves more than the hold's band: a pause before one, which
    // the far end's cadence can make long enough to be a rest, then holds no movement in the
    // band, as a resting hand's jitter would be (spec/controls.md, "Still, and the band")
    for ([_]i32{ 200, 200, 200, 200, 200, 200, 150, 100, 75, 75 }) |counts| {
        platter.turn(counts, jog_far.rate(counts, 10));
        platter.send(.jog_l);
        far.sleepMs(10);
    }
    // 0xff00 and 1,600 round 16 bits
    try testing.expectEqual(@as(u16, 1344), platter.count);
    platter.rest();
    platter.send(.jog_l);
    // the held place is the anchor plus every count moved: exact, with no band behind it
    // after a move; the band holds only a rest's jitter ("keep its position and not drift";
    // spec/controls.md, "Still, and the band")
    const want = anchor + framesOf(1600);
    const limit = os.sys.monotonicNs() + patience_ns;
    while (@abs(placeNow(d) - want) > count_frames or !held(d)) {
        if (os.sys.monotonicNs() > limit) {
            std.debug.print("the held platter's place: the deck at {d}, the counts at {d}; its report {any}\n", .{ d.report.view.at.frame, want, d.report });
            return error.TestUnexpectedResult;
        }
        far.sleepMs(2);
    }

    // a gap in the replies, the hand still on it: the place stands
    jog_far.gap(100);
    try d.until(heldStill, .{}, "the platter held still");
    try testing.expect(@abs(placeNow(d) - want) <= count_frames);

    // let go while turning: on a stopped deck the record is the platter's still, the hand's
    // spin carried on: the deck follows the turning jog, untouched, place and speed
    platter.touched = false;
    var counted: i64 = 1600;
    // the deck has every reply before these: its held place was reached
    d.look();
    var sent = d.counts.jog_replies;
    // 4 counts a millisecond, 1.11 of the record's speed, its period so: a reply every 5 ms,
    // but for one that comes 40 ms after the one before it with all its counts
    for (0..20) |i| {
        const ms: u16 = if (i == 10) 40 else 5;
        far.sleepMs(ms);
        platter.turn(4 * ms, jog_far.rate(4 * ms, ms));
        counted += 4 * ms;
        platter.send(.jog_l);
        sent +%= 1;
    }
    // the let-go taken in, whenever the machine gets to it: that the deck followed the jog
    // is said by where it comes to rest, 540 counts on, below
    try d.until(untouched, .{}, "the hand let go");
    // the jog still: Free and stopped, where every count, the let-go's included, put the track
    platter.rest();
    platter.send(.jog_l);
    sent +%= 1;
    try d.until(taken, .{sent}, "that it took in its jog's reply");
    try d.until(atRest, .{}, "the platter at rest after its let-go");
    const followed = anchor_place + deck.jog.Platter.framesOfPlace(counted * deck.core.jog.tracker.one);
    if (@abs(placeOf(&d.report) - followed) > deck.jog.Platter.count_frames) {
        std.debug.print("at rest after the let-go, the deck at {d}, the counts at {d}: its report {any}\n", .{ d.report.view.at.frame, followed >> 32, d.report });
        return error.TestUnexpectedResult;
    }
    try testing.expect(d.counts.jog_replies >= 11);
}

/// Where the deck is, in 2^-32 of a frame.
fn placeOf(r: *const engine.Report) i64 {
    return @intCast(r.view.at.fixed());
}

test "a hold whose jog's link drops and comes back with the hand still on the platter is held again at once, where the deck is" {
    var running_deck: Running = undefined;
    const d = try running_deck.begin(0, 2000);
    defer d.end();
    var platter: jog_far.Platter = .{ .count = 2000 };
    platter.send(.jog_l);
    try far.replied(.jog_l);
    platter.touched = true;
    platter.send(.jog_l);
    try d.until(held, .{}, "the platter held");
    const opens = d.counts.jog_opens;
    // the link's driver unbound under the deck: its node gone, and the touch taken as off
    try far.unbind(.jog_l);
    try d.until(untouched, .{}, "the jog's link gone, the touch taken as off");
    // the hold let go by it: what is held below is held by the reply that comes back
    try d.until(atRest, .{}, "the hold let go, the link gone");
    try far.bind(.jog_l);
    // the display's node gone with it: opened again and written, as the controls thread does
    // (the driver sends zeros again until a frame is written)
    try d.show();
    try d.until(openedSince, .{opens}, "that it opened its jog again, opened before");
    // the link answers again with the hand still on: its first reply holds at once
    const at = placeNow(d);
    platter.send(.jog_l);
    try d.until(held, .{}, "held again at once, the hand still on");
    try testing.expect(@abs(placeNow(d) - at) <= count_frames);
}

/// Sounding from its cue point while CUE is held: the deck's transport plays, as the model
/// has it while the key is down, with CUE's cut counted and no start; well short of the
/// track's end, so that it is the sound that is seen and not where it ran out.
fn soundingFromCue(r: *const Seat) bool {
    return r.report.view.transport == .playing and r.report.step != 0 and r.report.view.at.frame > r.report.view.cue and r.report.view.at.frame < track_frames / 2 and r.counts.cues == 1 and r.counts.starts == 0;
}

fn onCue(r: *const Seat) bool {
    return r.report.view.on_cue and r.report.step == 0;
}

fn onCueFirstFrame(r: *const Seat) bool {
    return onCue(r) and r.report.view.cue == 0;
}

test "the jog's link lost while CUE is held is CUE let go: the deck is back on its cue point, stopped, and stays there when the link answers again with CUE up" {
    var running_deck: Running = undefined;
    const d = try running_deck.begin(0, 1000);
    defer d.end();
    var platter: jog_far.Platter = .{ .count = 1000 };
    try d.until(onCueFirstFrame, .{}, "on its cue point, the first frame, at a load");
    for ([_]bool{ false, true }) |down| {
        platter.cue = down;
        platter.send(.jog_l);
        try far.replied(.jog_l);
    }
    try d.until(soundingFromCue, .{}, "sounding from its cue point while CUE is held");
    const opens = d.counts.jog_opens;
    // the link's driver unbound under the deck with CUE still down: its node gone
    try far.unbind(.jog_l);
    try d.until(onCueFirstFrame, .{}, "back on its cue point, its jog's link gone with CUE down");
    try testing.expectEqual(@as(u32, 0), d.counts.ended);
    // the link back, its reply CUE up: the deck opens the node again and stays on its cue
    platter.cue = false;
    try far.bind(.jog_l);
    try d.show();
    try d.until(openedSince, .{opens}, "that it opened its jog again, opened before");
    const replies = d.counts.jog_replies;
    platter.send(.jog_l);
    try d.until(taken, .{replies +% 1}, "that it took in its jog's reply");
    try d.until(onCueFirstFrame, .{}, "still on its cue point, the link back with CUE up");
    // two cuts of CUE's, its press and its let-go by the link's loss, and none since
    try testing.expectEqual(@as(u32, 2), d.counts.cues);
    try testing.expectEqual(@as(u32, 0), d.counts.starts);
}

/// The power controller's far end stood at a reply with nothing held, its switch on and its
/// `01 00` at 28 and 29 (the kernel's power-controller.md), and read back through the link
/// until it stands: no other opener holds the node while it is read.
fn erpAtRest() !void {
    const rest = far.sliders(0, 0);
    far.reply(.erp, &rest);
    var link = deck.links.Link.init(.erp, .read_write);
    try testing.expect(link.open());
    defer link.close();
    const limit = os.sys.monotonicNs() + patience_ns;
    while (true) {
        switch (link.next()) {
            .record => |r| switch (r) {
                .frame => |frame| if (std.mem.eql(u8, frame.bytes, &rest)) return,
                .state => {},
            },
            .skipped => {},
            .nothing => far.sleepMs(2),
            .gone => return error.TestUnexpectedResult,
        }
        if (os.sys.monotonicNs() > limit) {
            std.debug.print("the power controller's reply never stood at rest\n", .{});
            return error.TestUnexpectedResult;
        }
    }
}

test "the deck reads its jog while the controls thread writes the jog's display to the same node" {
    var running_deck: Running = undefined;
    const d = try running_deck.begin(0, 500);
    defer d.end();
    // the controls thread with the deck's own ring and report, the disk's as stubs
    const Disk = struct {
        requests: deck.disk.request.Ring = .{},
        lanes: [deck.arena.Deck.lanes]rt.Published(deck.disk.lane.Said) = @splat(.{}),
        read: rt.Published(deck.disk.preferences.Preferences) = .{},
        overviews: [deck.arena.Deck.lanes]rt.Published(deck.waveform.overview.Overview) = @splat(.{}),
        artworks: [deck.arena.Deck.lanes]rt.Published(deck.disk.lane.Artwork) = @splat(.{}),
        marks: [deck.arena.Deck.lanes]rt.Published(deck.disk.lane.Marks) = @splat(.{}),
        browser: rt.Published(deck.disk.browser.View) = .{},
    };
    var disk: Disk = .{};
    const disk_wake = os.sys.eventfd() orelse return error.TestUnexpectedResult;
    defer os.sys.close(disk_wake);
    var other: deck.threads.deck.Shared = .{};
    var shared: Controls.Shared = undefined;
    try shared.init();
    defer shared.deinit();
    // the draw thread's state as the machine reads it: never published, there being no screen here
    var screen: rt.Published(deck.threads.Draw.Said) = .{};
    // the power controller's far end at rest, nothing held, before the controls thread reads
    // it: a key an earlier binary left down (SHIFT makes a touch a scrub) is not this case's
    try erpAtRest();
    var controls: Controls = undefined;
    controls.init(&shared, .{
        .{ .commands = &running_deck.shared.commands, .told = &running_deck.shared.told, .report = &running_deck.shared.report, .points = &running_deck.shared.points },
        .{ .commands = &other.commands, .told = &other.told, .report = &other.report, .points = &other.points },
    }, .{ .requests = &disk.requests, .wake = disk_wake, .lanes = &disk.lanes, .read = &disk.read, .overviews = &disk.overviews, .artworks = &disk.artworks, .marks = &disk.marks, .browser = &disk.browser }, &screen);
    try controls.start();
    defer controls.stop();
    try testing.expectEqual(deck.Thread.Placed.in_place, controls.thread.awaitInPlace(5 * std.time.ns_per_s));

    // the deck's replies read, and the display written, while both hold the node
    d.look();
    const replies_before = d.counts.jog_replies;
    var said: Controls.Said = undefined;
    while (shared.said.read(&said) == null) far.sleepMs(1);
    const written_before = said.written[@backingInt(board.links.Id.jog_l)];
    // untouched first: the link's first reply's touch is a level and not an edge
    var platter: jog_far.Platter = .{ .count = 500 };
    platter.send(.jog_l);
    try far.replied(.jog_l);
    platter.touched = true;
    for (0..10) |_| {
        platter.turn(20, jog_far.rate(20, 20));
        platter.send(.jog_l);
        far.sleepMs(20);
    }
    try d.until(held, .{}, "the platter held, read by the deck beside the display's writes");
    const limit = os.sys.monotonicNs() + patience_ns;
    while (true) {
        d.look();
        const now = if (shared.said.read(&said) != null) said.written[@backingInt(board.links.Id.jog_l)] else written_before;
        if (d.counts.jog_replies > replies_before and now > written_before) break;
        if (os.sys.monotonicNs() > limit) {
            std.debug.print("the deck read {d} replies (were {d}); the display was written {d} frames (were {d})\n", .{ d.counts.jog_replies, replies_before, now, written_before });
            return error.TestUnexpectedResult;
        }
        far.sleepMs(5);
    }
    // the controls read no jog
    try testing.expectEqual(@as(u32, 0), said.replies[@backingInt(board.links.Id.jog_l)]);
}
