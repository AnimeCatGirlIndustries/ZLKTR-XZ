//! A deck's thread reading its own jog, with the jog's far end (spec/controls.md, "How it is
//! checked", On the emulator): the deck started as the program starts it, the test sending
//! the platter's replies at the jog's far end as its microcontroller would. Replies sent
//! turning and touching the platter show in the deck's report as held, at the place the
//! counts give; a let-go spins and comes to rest; PLAY in the reply moves the transport; the
//! controls thread writes the jog's display to the same node while the deck reads it.
//!
//! The emulator's machine stands still for tens of milliseconds, and a reply reaches the far
//! end when the runner has read the console: no case waits for a time, each waits for what
//! the deck says of itself.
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
const DeckThread = deck.threads.deck.Of(Small);
const track_frames = pages * page_frames;

var memory: [Small.memory_bytes]u8 = undefined;

/// How long a deck is given to say something: only what a machine that stalls under a busy
/// host needs.
const patience_ns = 20 * std.time.ns_per_s;

/// The left deck's thread, its track loaded from frame 0 and stopped.
const Running = struct {
    cache: Small = undefined,
    shared: deck.threads.deck.Shared = .{},
    thread: DeckThread = undefined,
    report: engine.Report = undefined,
    counts: engine.report.Counts = .{},
    going: bool = false,

    /// The deck's thread started, its jog's far end first given its platter at rest and
    /// untouched at `count`, the count the case's platter starts at: what an earlier binary or
    /// case left there is not this case's, and the case's first reply moves nothing.
    fn begin(self: *Running, surface: engine.command.Surface, count: u16) !void {
        self.cache.init(&memory);
        self.thread.init(.left, &self.shared, &self.cache);
        self.shared.surface.publish(&surface);
        (jog_far.Platter{ .count = count }).send(.jog_l);
        far.sleepMs(30);
        try self.thread.start();
        self.going = true;
        try testing.expectEqual(deck.Thread.Placed.in_place, self.thread.thread.awaitInPlace(5 * std.time.ns_per_s));
        // every page placed, silence: what the disk thread does for a track
        const silence: [page_frames][2]i32 = @splat(.{ 0, 0 });
        for (0..pages) |page| {
            const ticket = self.cache.take(0, @intCast(page), .spare).fresh;
            arena.sample.store(self.cache.bytes(ticket).?, &silence);
            std.debug.assert(self.cache.publish(ticket) == .done);
        }
        try testing.expect(self.shared.commands.push(&.{ .load = .{ .of = self.cache.loaded(0), .frames = track_frames } }));
        try self.until(loaded, "its track loaded");
    }

    fn look(self: *Running) void {
        var report: engine.Report = undefined;
        if (self.shared.report.read(&report) != null) self.report = report;
        var counts: engine.report.Counts = undefined;
        if (self.shared.counts.read(&counts) != null) self.counts = counts;
    }

    fn until(self: *Running, comptime is: fn (*const engine.Report) bool, what: []const u8) !void {
        const limit = os.sys.monotonicNs() + patience_ns;
        while (true) {
            self.look();
            if (self.shared.report.generation() != 0 and is(&self.report)) return;
            if (os.sys.monotonicNs() > limit) {
                std.debug.print("the deck never said {s}: its report is {any}, its counts {any}\n", .{ what, self.report, self.counts });
                return error.TestUnexpectedResult;
            }
            far.sleepMs(2);
        }
    }

    /// The deck's playhead, in whole frames.
    fn at(self: *Running) i64 {
        self.look();
        return self.report.at.frame;
    }

    fn stop(self: *Running) void {
        if (self.going) self.thread.stop();
        self.going = false;
    }
};

fn loaded(r: *const engine.Report) bool {
    return r.of != null and r.platter == .free and r.transport == .stopped;
}

fn held(r: *const engine.Report) bool {
    return r.platter == .held and r.touch;
}

fn untouched(r: *const engine.Report) bool {
    return !r.touch;
}

fn atRest(r: *const engine.Report) bool {
    return r.platter == .free and r.step == 0;
}

fn playing(r: *const engine.Report) bool {
    return r.transport == .playing;
}

fn stopped(r: *const engine.Report) bool {
    return r.transport == .stopped;
}

/// The frames `counts` of the platter take the track: a turn is `turn_frames`.
fn framesOf(counts: i64) i64 {
    return @divTrunc(counts * jog_config.turn_frames, jog_config.counts_a_turn);
}

/// One count of the platter, in frames: what the deck's place may differ by from the counts'.
const count_frames: u64 = @intCast(framesOf(1) + 1);

test "a platter turned under a hand, through its count's wrap, is held where the counts put the track; a gap changes nothing; let go on a stopped deck, the turning jog is followed until it is still" {
    var running: Running = .{};
    // a long brake, which a let-go on a stopped deck does not use: the platter is followed
    try running.begin(.{ .brake_ms = 2000 }, 0xff00);
    defer running.stop();

    // the platter at rest and untouched, its count just short of the wrap: the link's first
    // reply, whose touch is a level and not an edge; then a hand on it
    var platter: jog_far.Platter = .{ .count = 0xff00 };
    platter.send(.jog_l);
    far.sleepMs(30);
    platter.touched = true;
    platter.send(.jog_l);
    try running.until(held, "the platter held");
    const anchor = running.at();

    // turned forwards at twice the record's speed, 1,600 counts in eight replies, through
    // the count's wrap at 0x10000; then still under the hand
    for (0..8) |_| {
        platter.turn(200, 2000);
        platter.send(.jog_l);
        far.sleepMs(10);
    }
    // 0xff00 and 1,600 round 16 bits
    try testing.expectEqual(@as(u16, 1344), platter.count);
    platter.rest();
    platter.send(.jog_l);
    // the held place is the anchor plus every count moved: exact, with no band behind it
    // after a move; the band holds only a rest's jitter (D38, "keep its position and not
    // drift"; spec/controls.md, "Still, and the band")
    const want = anchor + framesOf(1600);
    const limit = os.sys.monotonicNs() + patience_ns;
    while (@abs(running.at() - want) > count_frames or !held(&running.report)) {
        if (os.sys.monotonicNs() > limit) {
            std.debug.print("the held platter's place: the deck at {d}, the counts at {d}; its report {any}\n", .{ running.report.at.frame, want, running.report });
            return error.TestUnexpectedResult;
        }
        far.sleepMs(2);
    }

    // a gap in the replies, the hand still on it: the place stands
    jog_far.gap(300);
    try testing.expect(held(&running.report));
    try testing.expect(@abs(running.at() - want) <= count_frames);

    // let go while turning: on a stopped deck the record is the platter's still, the hand's
    // spin carried on (D115): the deck follows the turning jog, untouched, place and speed
    platter.touched = false;
    var counted: i64 = 1600;
    // 20 counts every 5 ms: 4 a millisecond, 1.11 of the record's speed, its period so
    for (0..20) |_| {
        platter.turn(20, 1111);
        counted += 20;
        platter.send(.jog_l);
        far.sleepMs(5);
    }
    running.look();
    if (running.report.platter != .held or running.report.touch) {
        std.debug.print("let go on a stopped deck, the deck did not follow the turning jog: its report {any}\n", .{running.report});
        return error.TestUnexpectedResult;
    }
    // the jog still: Free and stopped, where every count, the let-go's included, put the track
    platter.rest();
    platter.send(.jog_l);
    try running.until(atRest, "the platter at rest after its let-go");
    const followed = anchor + framesOf(counted);
    if (@abs(running.at() - followed) > 3 * count_frames) {
        std.debug.print("at rest after the let-go, the deck at {d}, the counts at {d}: its report {any}\n", .{ running.report.at.frame, followed, running.report });
        return error.TestUnexpectedResult;
    }
    try testing.expect(running.counts.jog_replies >= 11);
}

test "a hold whose jog's link drops and comes back with the hand still on the platter is held again at once, where the deck is" {
    var running: Running = .{};
    try running.begin(.{}, 2000);
    defer running.stop();
    var platter: jog_far.Platter = .{ .count = 2000 };
    platter.send(.jog_l);
    far.sleepMs(30);
    platter.touched = true;
    platter.send(.jog_l);
    try running.until(held, "the platter held");
    const opens = running.counts.jog_opens;
    // the link's driver unbound under the deck: its node gone, and the touch taken as off
    try far.unbind(.jog_l);
    try running.until(untouched, "the jog's link gone, the touch taken as off");
    try far.bind(.jog_l);
    // the deck opens the node again, tried every second
    const limit = os.sys.monotonicNs() + patience_ns;
    while (running.counts.jog_opens == opens) {
        if (os.sys.monotonicNs() > limit) {
            std.debug.print("the deck never opened its jog again: its counts {any}\n", .{running.counts});
            return error.TestUnexpectedResult;
        }
        far.sleepMs(10);
        running.look();
    }
    // the link answers again with the hand still on: its first reply holds at once
    const at = running.at();
    platter.send(.jog_l);
    try running.until(held, "held again at once, the hand still on");
    try testing.expect(@abs(running.at() - at) <= count_frames);
}

test "PLAY in the jog's reply moves the transport: pressed, the deck plays; pressed again, it stops" {
    var running: Running = .{};
    try running.begin(.{}, 1000);
    defer running.stop();
    var platter: jog_far.Platter = .{ .count = 1000 };
    // up first, so that the press is an edge and not a key found down at the first reply
    for ([_]bool{ false, true, false }) |down| {
        platter.play = down;
        platter.send(.jog_l);
        far.sleepMs(30);
    }
    try running.until(playing, "playing after PLAY");
    for ([_]bool{ true, false }) |down| {
        platter.play = down;
        platter.send(.jog_l);
        far.sleepMs(30);
    }
    try running.until(stopped, "stopped after PLAY again");
}

test "the deck reads its jog while the controls thread writes the jog's display to the same node" {
    var running: Running = .{};
    try running.begin(.{}, 500);
    defer running.stop();
    // the controls thread with the deck's own ring, surface and report, the disk's as stubs
    const Disk = struct {
        requests: deck.disk.request.Ring = .{},
        lanes: [Controls.Disk.lane_count]rt.Published(deck.disk.lane.Said) = @splat(.{}),
        read: rt.Published(deck.disk.preferences.Preferences) = .{},
        overviews: [Controls.Disk.lane_count]rt.Published(deck.waveform.overview.Overview) = @splat(.{}),
        artworks: [Controls.Disk.lane_count]rt.Published(deck.disk.lane.Artwork) = @splat(.{}),
    };
    var disk: Disk = .{};
    const disk_wake = os.sys.eventfd() orelse return error.TestUnexpectedResult;
    defer os.sys.close(disk_wake);
    var other: deck.threads.deck.Shared = .{};
    var shared: Controls.Shared = undefined;
    try shared.init();
    defer shared.deinit();
    var controls: Controls = undefined;
    controls.init(&shared, .{
        .{ .commands = &running.shared.commands, .surface = &running.shared.surface, .report = &running.shared.report },
        .{ .commands = &other.commands, .surface = &other.surface, .report = &other.report },
    }, .{ .requests = &disk.requests, .wake = disk_wake, .lanes = &disk.lanes, .read = &disk.read, .overviews = &disk.overviews, .artworks = &disk.artworks });
    try controls.start();
    defer controls.stop();
    try testing.expectEqual(deck.Thread.Placed.in_place, controls.thread.awaitInPlace(5 * std.time.ns_per_s));

    // the deck's replies read, and the display written, while both hold the node
    running.look();
    const replies_before = running.counts.jog_replies;
    var said: Controls.Said = undefined;
    while (shared.said.read(&said) == null) far.sleepMs(1);
    const written_before = said.written[@backingInt(board.links.Id.jog_l)];
    // untouched first: the link's first reply's touch is a level and not an edge
    var platter: jog_far.Platter = .{ .count = 500 };
    platter.send(.jog_l);
    far.sleepMs(30);
    platter.touched = true;
    for (0..10) |_| {
        platter.turn(20, 500);
        platter.send(.jog_l);
        far.sleepMs(20);
    }
    try running.until(held, "the platter held, read by the deck beside the display's writes");
    const limit = os.sys.monotonicNs() + patience_ns;
    while (true) {
        running.look();
        const now = if (shared.said.read(&said) != null) said.written[@backingInt(board.links.Id.jog_l)] else written_before;
        if (running.counts.jog_replies > replies_before and now > written_before) break;
        if (os.sys.monotonicNs() > limit) {
            std.debug.print("the deck read {d} replies (were {d}); the display was written {d} frames (were {d})\n", .{ running.counts.jog_replies, replies_before, now, written_before });
            return error.TestUnexpectedResult;
        }
        far.sleepMs(5);
    }
    // the controls read no jog
    try testing.expectEqual(@as(u32, 0), said.replies[@backingInt(board.links.Id.jog_l)]);
}
