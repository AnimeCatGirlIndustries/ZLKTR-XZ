//! A deck's thread reading its own jog, with the jog's far end (spec/controls.md, "How it is
//! checked", On the emulator): the deck started as the program starts it, the test sending
//! the platter's replies at the jog's far end as its microcontroller would. Replies sent
//! turning and touching the platter show in the deck's report as held, at the place the
//! counts give; a let-go spins and comes to rest; PLAY in the reply moves the transport; the
//! controls thread writes the jog's display to the same node while the deck reads it.
//!
//! A jog takes its far end's inputs only with a frame that passes its check, and its link
//! sends zeros until a frame is written (xz-linux jog.md, "The transfer"): in the program the
//! controls thread writes the jog's display, so each case writes its first frame, as that
//! thread does, before the deck reads. A reply then comes two transfers after the frame it
//! answers: where a case needs one gone before the next, it waits for that (`far.replied`).
//!
//! The emulator's machine stands still for tens of milliseconds, and a reply reaches the far
//! end when the runner has read the console: no case waits a time for either, each waits for
//! the replies to have gone and for what the deck says of itself.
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
    /// The platter's state after the deck's last block, as its trace says it.
    platter: engine.platter.Tag = .free,
    /// A count the case waits for the deck to have read a reply at, and whether it has.
    awaited: ?u16 = null,
    reached: bool = false,
    going: bool = false,
    /// The jog's display, written once as the controls thread first writes it.
    display: deck.links.Link = deck.links.Link.init(.jog_l, .write),
    /// What the disk thread would say of the deck's lane.
    lane: deck.core.rt.Published(deck.disk.lane.Said) = .{},
    /// The track's marks as the loader would publish them: none is, so the deck's are empty.
    marks: deck.core.rt.Published(deck.disk.lane.Marks) = .{},

    /// The deck's thread started, its jog's far end first given its platter at rest and
    /// untouched at `count`, the count the case's platter starts at: what an earlier binary or
    /// case left there is not this case's, and the case's first reply moves nothing.
    fn begin(self: *Running, brake_ms: u16, count: u16) !void {
        self.cache.init(&memory);
        self.thread.init(.left, &self.shared, &self.cache, &self.lane, &self.marks);
        std.debug.assert(self.shared.commands.push(&.at(os.sys.monotonicNs(), .{ .brake_ms = brake_ms })));
        try self.show();
        (jog_far.Platter{ .count = count }).send(.jog_l);
        try self.thread.start();
        self.going = true;
        try testing.expectEqual(deck.Thread.Placed.in_place, self.thread.thread.awaitInPlace(5 * std.time.ns_per_s));
        // its stream begun, as the owner of the machine's state begins it in the program
        self.shared.told.start();
        // every page placed, silence: what the disk thread does for a track
        const silence: [page_frames][2]i32 = @splat(.{ 0, 0 });
        try testing.expectEqual(arena.Deck.Reserved.reserved, self.cache.reserve(0, pages));
        for (0..pages) |page| {
            const ticket = self.cache.take(0, @intCast(page)).fresh;
            arena.sample.store(self.cache.bytes(ticket).?, &silence);
            std.debug.assert(self.cache.publish(ticket) == .done);
        }
        try self.readAt(count);
        self.lane.publish(&.{ .held = .{ .ready = .{ .loaded = self.cache.loaded(0), .frames = track_frames, .name = .cut("silence") } } });
        try self.until(loaded, "its track loaded");
    }

    /// Until the deck has read a reply of its jog at `count`, the case's first platter, as its
    /// trace says: a jog takes its far end's replies one a frame, at its link's own pace, and
    /// answers two transfers later, so the deck can read what an earlier case left before
    /// it. The load waits for it: a load anchors the platter where the tracker's count is.
    fn readAt(self: *Running, count: u16) !void {
        const limit = os.sys.monotonicNs() + patience_ns;
        self.awaited = count;
        self.reached = false;
        defer self.awaited = null;
        while (true) {
            self.look();
            if (self.reached) return;
            if (os.sys.monotonicNs() > limit) {
                std.debug.print("the deck never read its jog's reply at count {d}\n", .{count});
                return error.TestUnexpectedResult;
            }
            far.sleepMs(2);
        }
    }

    /// The jog's display opened, if it is not, and written its first frame with nothing
    /// loaded, as the controls thread does at the start and when the node comes back. The
    /// open is tried again until the node is there, as that thread tries at its tick: a
    /// driver told to bind adds its node when it gets to it.
    fn show(self: *Running) !void {
        const limit = os.sys.monotonicNs() + patience_ns;
        while (!self.display.open()) {
            if (os.sys.monotonicNs() > limit) {
                std.debug.print("the jog's display never opened\n", .{});
                return error.TestUnexpectedResult;
            }
            far.sleepMs(10);
        }
        var shown: [board.links.of(.jog_l).write]u8 = undefined;
        deck.links.jog_display.frame(.{ .number = 0, .held = false, .body = .{ .status = .{} } }, .left, .simple, (deck.lights.Lights{}).jogAt(.left, 0), false, &shown);
        // refused as busy where a display's frame written before still waits: the emulator's
        // locked model clocks a jog only when its far end has a reply for it. That frame is
        // a display's too, and goes first
        switch (self.display.write(&shown)) {
            .wrote, .busy => {},
            .failed => return error.TestUnexpectedResult,
        }
    }

    /// What the deck says: its report and its counts, and from its trace the platter's state
    /// after each block, in the order the deck's thread pushed them.
    fn look(self: *Running) void {
        var line: engine.report.Trace = undefined;
        while (self.shared.trace.pop(&line)) switch (line) {
            .reply => |reply| if (self.awaited) |count| if (reply.count == count) {
                self.reached = true;
            },
            .block => |block| self.platter = block.state,
            else => {},
        };
        var report: engine.Report = undefined;
        if (self.shared.report.read(&report) != null) self.report = report;
        var counts: engine.report.Counts = undefined;
        if (self.shared.counts.read(&counts) != null) self.counts = counts;
    }

    fn until(self: *Running, comptime is: fn (*const Running) bool, what: []const u8) !void {
        const limit = os.sys.monotonicNs() + patience_ns;
        while (true) {
            self.look();
            if (self.shared.report.generation() != 0 and is(self)) return;
            if (os.sys.monotonicNs() > limit) {
                std.debug.print("the deck never said {s}: the platter {t}, its report {any}, its counts {any}\n", .{ what, self.platter, self.report, self.counts });
                return error.TestUnexpectedResult;
            }
            far.sleepMs(2);
        }
    }

    /// Until the deck has taken in its jog's `replies`th reply since its start: a case's
    /// replies reach the deck when the machine gets to them, and what the deck says before it
    /// has the last is not what the case asks of it.
    fn taken(self: *Running, replies: u32) !void {
        const limit = os.sys.monotonicNs() + patience_ns;
        while (true) {
            self.look();
            if (@as(i32, @bitCast(self.counts.jog_replies -% replies)) >= 0) return;
            if (os.sys.monotonicNs() > limit) {
                std.debug.print("the deck never took in its jog's reply {d}: its counts {any}\n", .{ replies, self.counts });
                return error.TestUnexpectedResult;
            }
            far.sleepMs(2);
        }
    }

    /// The deck's playhead, in whole frames.
    fn at(self: *Running) i64 {
        self.look();
        return self.report.view.at.frame;
    }

    fn stop(self: *Running) void {
        if (self.going) self.thread.stop();
        self.going = false;
        self.display.close();
    }
};

fn loaded(r: *const Running) bool {
    return r.report.view.of != null and r.platter == .free and r.report.view.transport == .stopped;
}

fn held(r: *const Running) bool {
    return r.platter == .held and r.report.touch;
}

fn untouched(r: *const Running) bool {
    return !r.report.touch;
}

fn atRest(r: *const Running) bool {
    return r.platter == .free and r.report.step == 0;
}

fn playing(r: *const Running) bool {
    return r.report.view.transport == .playing;
}

fn stopped(r: *const Running) bool {
    return r.report.view.transport == .stopped;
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
    try running.begin(2000, 0xff00);
    defer running.stop();

    // the platter at rest and untouched, its count just short of the wrap: the link's first
    // reply, whose touch is a level and not an edge; then a hand on it
    var platter: jog_far.Platter = .{ .count = 0xff00 };
    platter.send(.jog_l);
    try far.replied(.jog_l);
    platter.touched = true;
    platter.send(.jog_l);
    try running.until(held, "the platter held");
    const anchor = running.at();
    const anchor_place = placeOf(&running.report);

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
    while (@abs(running.at() - want) > count_frames or !held(&running)) {
        if (os.sys.monotonicNs() > limit) {
            std.debug.print("the held platter's place: the deck at {d}, the counts at {d}; its report {any}\n", .{ running.report.view.at.frame, want, running.report });
            return error.TestUnexpectedResult;
        }
        far.sleepMs(2);
    }

    // a gap in the replies, the hand still on it: the place stands
    jog_far.gap(100);
    try testing.expect(held(&running));
    try testing.expect(@abs(running.at() - want) <= count_frames);

    // let go while turning: on a stopped deck the record is the platter's still, the hand's
    // spin carried on: the deck follows the turning jog, untouched, place and speed
    platter.touched = false;
    var counted: i64 = 1600;
    // the deck has every reply before these: its held place was reached
    running.look();
    var sent = running.counts.jog_replies;
    // 20 counts every 5 ms: 4 a millisecond, 1.11 of the record's speed, its period so
    for (0..20) |_| {
        platter.turn(20, jog_far.rate(20, 5));
        counted += 20;
        platter.send(.jog_l);
        sent +%= 1;
        far.sleepMs(5);
    }
    // the let-go taken in, whenever the machine gets to it: that the deck followed the jog
    // is said by where it comes to rest, 420 counts on, below
    try running.until(untouched, "the hand let go");
    // the jog still: Free and stopped, where every count, the let-go's included, put the track
    platter.rest();
    platter.send(.jog_l);
    sent +%= 1;
    try running.taken(sent);
    try running.until(atRest, "the platter at rest after its let-go");
    const followed = anchor_place + deck.jog.Platter.framesOfPlace(counted * deck.jog.tracker.one);
    if (@abs(placeOf(&running.report) - followed) > deck.jog.Platter.count_frames) {
        std.debug.print("at rest after the let-go, the deck at {d}, the counts at {d}: its report {any}\n", .{ running.report.view.at.frame, followed >> 32, running.report });
        return error.TestUnexpectedResult;
    }
    try testing.expect(running.counts.jog_replies >= 11);
}

/// A reply of a coasting platter: `wait_ms` after the last, the count moved by `counts` in
/// that time, its period the rate they came at.
const Coasting = struct { wait_ms: u64, counts: i32 };

/// A let-go on a stopped deck, and the platter's coast after it as its replies are sent.
const Coast = struct {
    what: []const u8,
    /// The hand let go from rest: a hold by the switch on a still platter begins at rest in
    /// its band. Else it let go from a drag.
    rested: bool,
    replies: []const Coasting,
    /// After the last reply, how long nothing more is sent before a reply with no period: a
    /// jog's link sends only when something changed (the far end's gated link is one exchange
    /// a reply), so after a platter's last count nothing comes.
    silent_ms: u32 = 0,
};

/// `n` replies, each `r`.
fn repeat(comptime n: usize, comptime r: Coasting) [n]Coasting {
    return @splat(r);
}

/// Coasts slow and quick, either way, their replies late and stalled: the emulator's own
/// stalls come on top, and none of it may move where a coast ends. The deck starts at the
/// track's first frame, and the coasts keep it past it: forwards 192 counts, then 212, 24 and
/// 110, and back 326 last, which leaves 212 behind it.
const coasts = [_]Coast{
    .{ .what = "a light spin from a hand at rest, each reply less than the band", .rested = true, .replies = &repeat(12, .{ .wait_ms = 5, .counts = 16 }) },
    .{ .what = "a spin slowing hard before its last reply, 40 ms on and less than the band", .rested = false, .replies = &(repeat(8, .{ .wait_ms = 5, .counts = 20 }) ++ .{Coasting{ .wait_ms = 40, .counts = 12 }}) },
    .{ .what = "a coast from a hand at rest slowing to a tail under the still speed", .rested = true, .replies = &.{
        .{ .wait_ms = 3, .counts = 10 }, .{ .wait_ms = 3, .counts = 6 },  .{ .wait_ms = 5, .counts = 4 },
        .{ .wait_ms = 8, .counts = 2 },  .{ .wait_ms = 12, .counts = 1 }, .{ .wait_ms = 20, .counts = 1 },
    } },
    .{ .what = "a spin at the record's speed stopped dead, then silence until the hold has ended", .rested = false, .silent_ms = 600, .replies = &repeat(10, .{ .wait_ms = 2, .counts = 7 }) },
    .{ .what = "a backspin at 2, a reply 20 ms late in it", .rested = false, .replies = &(repeat(6, .{ .wait_ms = 3, .counts = -22 }) ++ .{ Coasting{ .wait_ms = 20, .counts = -144 }, Coasting{ .wait_ms = 10, .counts = -10 } }) },
};

/// Where the deck is, in 2^-32 of a frame.
fn placeOf(r: *const engine.Report) i64 {
    return @intCast(r.view.at.fixed());
}

test "let go on a stopped deck, at several speeds either way and however its replies come, the deck ends where every count put the track, within one count" {
    var running: Running = .{};
    // a long brake, which a let-go on a stopped deck does not use
    try running.begin(2000, 30_000);
    defer running.stop();
    var platter: jog_far.Platter = .{ .count = 30_000 };
    platter.send(.jog_l);
    try far.replied(.jog_l);
    var failed = false;
    for (coasts) |coast| {
        // a hand on the platter at rest: held where the deck is
        platter.rest();
        platter.touched = true;
        platter.send(.jog_l);
        try running.until(held, "the platter held");
        running.look();
        const anchor = placeOf(&running.report);
        // the replies the deck is to have taken in when the coast is over
        var sent = running.counts.jog_replies;
        var counted: i64 = 0;
        if (!coast.rested) {
            // a short drag the coast's way
            const way: i32 = if (coast.replies[0].counts < 0) -1 else 1;
            for (0..4) |_| {
                platter.turn(10 * way, jog_far.rate(10 * way, 5));
                counted += 10 * way;
                platter.send(.jog_l);
                sent +%= 1;
                far.sleepMs(5);
            }
        }
        platter.touched = false;
        for (coast.replies) |r| {
            // the counts of the time since the last reply, at the rate they came
            far.sleepMs(r.wait_ms);
            platter.turn(r.counts, jog_far.rate(r.counts, r.wait_ms));
            counted += r.counts;
            platter.send(.jog_l);
            sent +%= 1;
        }
        // nothing more sent: the platter's last count was the last reply
        far.sleepMs(coast.silent_ms);
        platter.rest();
        platter.send(.jog_l);
        sent +%= 1;
        // every reply taken in, then at rest: a hold over before a late reply came is not
        // where the coast ended
        try running.taken(sent);
        try running.until(atRest, "the platter at rest after its let-go");
        const want = anchor + deck.jog.Platter.framesOfPlace(counted * deck.jog.tracker.one);
        const at = placeOf(&running.report);
        if (@abs(at - want) > deck.jog.Platter.count_frames) {
            std.debug.print("{s}: at rest at frame {d}, the counts at {d}: its report {any}\n", .{ coast.what, at >> 32, want >> 32, running.report });
            failed = true;
        }
    }
    try testing.expect(!failed);
}

/// A platter that turns, a reply of it each time the case looks at the deck: however slowly
/// the machine runs, it has not stopped while the case waits.
const Turning = struct {
    running: *Running,
    platter: *jog_far.Platter,

    /// The deck's blocks it may take to be at a speed it goes to at once: half a second of
    /// them, for the replies on their way.
    const blocks = 170;

    /// 14 counts in 2 ms, about twice the record's speed.
    fn on(self: Turning) void {
        far.sleepMs(2);
        self.platter.turn(14, jog_far.rate(14, 2));
        self.platter.send(.jog_l);
        self.running.look();
    }

    /// Turned until the deck says `is`.
    fn until(self: Turning, comptime is: fn (*const Running) bool, what: []const u8) !void {
        const limit = os.sys.monotonicNs() + patience_ns;
        while (!is(self.running)) {
            if (os.sys.monotonicNs() > limit) {
                std.debug.print("the platter turning, the deck never said {s}: its report {any}\n", .{ what, self.running.report });
                return error.TestUnexpectedResult;
            }
            self.on();
        }
    }

    /// Whether the deck says `is` within `blocks` of its blocks, the platter turned throughout.
    fn soon(self: Turning, comptime is: fn (*const Running) bool) !bool {
        const from = self.running.report.written;
        const limit = os.sys.monotonicNs() + patience_ns;
        while (self.running.report.written - from < blocks * deck.config.audio.block_frames) {
            if (is(self.running)) return true;
            if (os.sys.monotonicNs() > limit) return error.TestUnexpectedResult;
            self.on();
        }
        return is(self.running);
    }

    /// PLAY pressed and let go of, its press taken in when the deck says `is`.
    fn press(self: Turning, comptime is: fn (*const Running) bool, what: []const u8) !void {
        self.platter.play = true;
        try self.until(is, what);
        self.platter.play = false;
        self.on();
    }
};

fn letGo(r: *const Running) bool {
    return !r.report.touch and r.platter != .free;
}

fn atTempo(r: *const Running) bool {
    return r.report.step == deck.core.sinc.position.unit;
}

fn silent(r: *const Running) bool {
    return r.report.step == 0;
}

// The expected contract, not yet the deck's: today the deck follows the platter until it is
// still, and neither press is heard before that.
test "PLAY and a pause pressed while a platter let go still turns are heard at once, with no start or brake time set: the deck is at its tempo, then silent, the platter turning on" {
    var running: Running = .{};
    try running.begin(0, 4000);
    defer running.stop();
    // a long lift, so the second let-go is still returning to the tempo at the pause
    std.debug.assert(running.shared.commands.push(&.at(os.sys.monotonicNs(), .{ .lift_ms = 2000 })));
    var platter: jog_far.Platter = .{ .count = 4000 };
    const turning: Turning = .{ .running = &running, .platter = &platter };

    // a stopped deck, spun and let go, then PLAY
    platter.touched = true;
    try turning.until(held, "the platter held");
    platter.touched = false;
    try turning.until(letGo, "the hand let go on a stopped deck");
    try turning.press(playing, "PLAY pressed");
    const started = try turning.soon(atTempo);
    if (!started) std.debug.print("PLAY not heard while the platter turned: the platter {t}, the deck's step {d}\n", .{ running.platter, running.report.step });

    // the same deck playing, spun and let go, then a pause
    platter.touched = true;
    try turning.until(held, "the platter held again");
    platter.touched = false;
    try turning.until(letGo, "the hand let go on a playing deck");
    try turning.press(stopped, "PLAY pressed again");
    const paused = try turning.soon(silent);
    if (!paused) std.debug.print("the pause not heard while the platter turned: the platter {t}, the deck's step {d}\n", .{ running.platter, running.report.step });

    try testing.expect(started and paused);
}

test "a platter under the hand stopped dead from 5.6 times the record's speed: the deck at step 0 on its place, and it stays there, no crawl back" {
    var running: Running = .{};
    try running.begin(0, 4000);
    defer running.stop();
    var platter: jog_far.Platter = .{ .count = 4000 };
    platter.send(.jog_l);
    try far.replied(.jog_l);
    platter.touched = true;
    platter.send(.jog_l);
    try running.until(held, "the platter held");
    running.look();
    const anchor = placeOf(&running.report);
    // 200 counts every 10 ms, its period from that rate, then stopped dead: the count where
    // it was and no period
    for (0..6) |_| {
        platter.turn(200, jog_far.rate(200, 10));
        platter.send(.jog_l);
        far.sleepMs(10);
    }
    platter.rest();
    platter.send(.jog_l);
    const want = anchor + deck.jog.Platter.framesOfPlace(1200 * deck.jog.tracker.one);
    // on its place within a block of the deck's taking the stop in: 500 ms holds the far end's
    // and the machine's own delays, where the correction's floor took over a second to crawl
    // back from the far end's cadence of run-on
    const limit = os.sys.monotonicNs() + 500 * std.time.ns_per_ms;
    while (true) {
        running.look();
        if (held(&running) and running.report.step == 0 and @abs(placeOf(&running.report) - want) <= deck.jog.Platter.count_frames) break;
        if (os.sys.monotonicNs() > limit) {
            std.debug.print("stopped dead, not on its place within 500 ms: the deck at {d}, the counts at {d}: its report {any}\n", .{ running.report.view.at.frame, want >> 32, running.report });
            return error.TestUnexpectedResult;
        }
        far.sleepMs(2);
    }
    // the hand still on it: the deck does not move again
    const at = placeOf(&running.report);
    for (0..10) |_| {
        far.sleepMs(10);
        running.look();
        if (placeOf(&running.report) != at or running.report.step != 0) {
            std.debug.print("stopped dead, the deck moved after it was on its place: from {d} to {d}, step {d}\n", .{ at >> 32, placeOf(&running.report) >> 32, running.report.step });
            return error.TestUnexpectedResult;
        }
    }
}

test "a hold whose jog's link drops and comes back with the hand still on the platter is held again at once, where the deck is" {
    var running: Running = .{};
    try running.begin(0, 2000);
    defer running.stop();
    var platter: jog_far.Platter = .{ .count = 2000 };
    platter.send(.jog_l);
    try far.replied(.jog_l);
    platter.touched = true;
    platter.send(.jog_l);
    try running.until(held, "the platter held");
    const opens = running.counts.jog_opens;
    // the link's driver unbound under the deck: its node gone, and the touch taken as off
    try far.unbind(.jog_l);
    try running.until(untouched, "the jog's link gone, the touch taken as off");
    try far.bind(.jog_l);
    // the display's node gone with it: opened again and written, as the controls thread does
    // (the driver sends zeros again until a frame is written)
    running.display.close();
    try running.show();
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

/// Sounding from its cue point while CUE is held: the deck's transport plays, as the model
/// has it while the key is down, with CUE's cut counted and no start; well short of the
/// track's end, so that it is the sound that is seen and not where it ran out.
fn soundingFromCue(r: *const Running) bool {
    return r.report.view.transport == .playing and r.report.step != 0 and r.report.view.at.frame > r.report.view.cue and r.report.view.at.frame < track_frames / 2 and r.counts.cues == 1 and r.counts.starts == 0;
}

fn onCue(r: *const Running) bool {
    return r.report.view.on_cue and r.report.step == 0;
}

fn onCueFirstFrame(r: *const Running) bool {
    return onCue(r) and r.report.view.cue == 0;
}

test "the jog's link lost while CUE is held is CUE let go: the deck is back on its cue point, stopped, and stays there when the link answers again with CUE up" {
    var running: Running = .{};
    try running.begin(0, 1000);
    defer running.stop();
    var platter: jog_far.Platter = .{ .count = 1000 };
    try running.until(onCueFirstFrame, "on its cue point, the first frame, at a load");
    for ([_]bool{ false, true }) |down| {
        platter.cue = down;
        platter.send(.jog_l);
        try far.replied(.jog_l);
    }
    try running.until(soundingFromCue, "sounding from its cue point while CUE is held");
    const opens = running.counts.jog_opens;
    // the link's driver unbound under the deck with CUE still down: its node gone
    try far.unbind(.jog_l);
    try running.until(onCueFirstFrame, "back on its cue point, its jog's link gone with CUE down");
    try testing.expectEqual(@as(u32, 0), running.counts.ended);
    // the link back, its reply CUE up: the deck opens the node again and stays on its cue
    platter.cue = false;
    try far.bind(.jog_l);
    running.display.close();
    try running.show();
    const limit = os.sys.monotonicNs() + patience_ns;
    while (running.counts.jog_opens == opens) {
        if (os.sys.monotonicNs() > limit) {
            std.debug.print("the deck never opened its jog again: its counts {any}\n", .{running.counts});
            return error.TestUnexpectedResult;
        }
        far.sleepMs(10);
        running.look();
    }
    const replies = running.counts.jog_replies;
    platter.send(.jog_l);
    try running.taken(replies +% 1);
    try running.until(onCueFirstFrame, "still on its cue point, the link back with CUE up");
    // two cuts of CUE's, its press and its let-go by the link's loss, and none since
    try testing.expectEqual(@as(u32, 2), running.counts.cues);
    try testing.expectEqual(@as(u32, 0), running.counts.starts);
}

/// The power controller's far end stood at a reply with nothing held, its switch on and its
/// `01 00` at 28 and 29 (the kernel's power-controller.md), and read back through the link
/// until it stands: no other opener holds the node while it is read.
fn erpAtRest() !void {
    var rest: [board.links.of(.erp).read]u8 = @splat(0);
    rest[board.links.power_switch_byte] = 1;
    rest[28] = 0x01;
    board.links.stamp(&rest);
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
    var running: Running = .{};
    try running.begin(0, 500);
    defer running.stop();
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
        .{ .commands = &running.shared.commands, .told = &running.shared.told, .report = &running.shared.report, .points = &running.shared.points },
        .{ .commands = &other.commands, .told = &other.told, .report = &other.report, .points = &other.points },
    }, .{ .requests = &disk.requests, .wake = disk_wake, .lanes = &disk.lanes, .read = &disk.read, .overviews = &disk.overviews, .artworks = &disk.artworks, .marks = &disk.marks, .browser = &disk.browser }, &screen);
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
    try far.replied(.jog_l);
    platter.touched = true;
    for (0..10) |_| {
        platter.turn(20, jog_far.rate(20, 20));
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
