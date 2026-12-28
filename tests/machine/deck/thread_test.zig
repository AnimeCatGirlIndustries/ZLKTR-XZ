//! A deck's thread on the machine, started as the program will start it, with the test in
//! the two places other threads have: it puts a track in the arena, as the disk thread
//! will, and sends the deck its commands on its ring, as the controls thread does. The
//! runner listens at the far end of the deck's link.
//!
//! The arena is one of a few pages, so that a test can fill it; the thread, the device, the
//! block and the sinc engine are the program's own.
//!
//! A jog takes its far end's inputs only with a frame that passes its check, and its link
//! sends zeros until a frame is written (xz-linux jog.md, "The transfer"): in the program the
//! controls thread writes the jog's display, so each case writes its first frame, as that
//! thread does, before the deck reads its jog.
//!
//! The emulator's machine stands still for tens of milliseconds, more on a loaded host,
//! and then the card underruns or its driver suspends the stream. So no case says that
//! neither happened, and none waits for a time but a take's beginning: each waits for the
//! runner to have acted (`far.caughtUp`, `far.replied`) and for what the deck says of itself,
//! and a take is judged over a run of blocks the deck's own counts say no stall fell in.
const std = @import("std");
const os = @import("os");
const board = @import("board");
const deck = @import("deck");
const far = @import("far");

const testing = std.testing;
const engine = deck.engine;
const arena = deck.arena;
const words = deck.audio.words;
const rate = deck.config.arena.rate;

/// An arena of 432 pages of 4,096 frames, one lane: a track of forty seconds, longer than
/// a case plays it for on an emulator that stalls (a case waits up to twenty seconds for
/// a run with no stall). A track that ran out under a case would be silence, and the
/// sinc engine's ringing where the track is cut off, in a take that is to be the tone.
const page_frames = 4096;
const Small = arena.Arena(.{ .pages = 432, .page_bytes = page_frames * arena.sample.frame_bytes, .lanes = 1, .max_track_pages = 432, .filling = 1 });
const DeckThread = deck.threads.deck.Of(Small);

const track_frames = 432 * page_frames;
/// The track's tone: 1 kHz at half of full scale, on both channels. Ten of its cycles are
/// 441 frames exactly, so the track is one stretch of them over and over.
const tone_hertz = 1000;
const tone_level = 4_194_304;
const tone_period = 441;

/// Each deck's arena's memory.
var memory: [board.decks][Small.memory_bytes]u8 = undefined;

/// How long a deck is given to say something: only what a machine that stalls under a busy
/// host needs. What is waited for is what the deck says, never the time.
const patience_ns = 20 * std.time.ns_per_s;

/// A deck's thread with what its starter places for it, and the test at both its ends.
/// The deck's jog answering at its far end with PLAY down or up, its platter still at one
/// count and untouched: what a hand on PLAY makes the jog's link say (spec/controls.md, "The
/// jog's reply"). The deck's thread reads its own jog.
fn jogPlay(link: board.links.Id, down: bool) void {
    var frame: [deck.jog.reply.len]u8 = @splat(0);
    frame[4] = @intFromBool(down);
    std.mem.writeInt(u16, frame[8..10], 1000, .big);
    board.links.stamp(&frame);
    far.reply(link, &frame);
}

/// PLAY pressed and let go at the deck's jog: up first, so that the press is an edge and not
/// a key found down at the link's first reply.
fn pressPlay(link: board.links.Id) !void {
    for ([_]bool{ false, true, false }) |down| {
        jogPlay(link, down);
        try far.replied(link);
    }
}

/// The jog's link of a deck.
fn jogOf(which: board.Deck) board.links.Id {
    return switch (which) {
        .left => .jog_l,
        .right => .jog_r,
    };
}

const Running = struct {
    cache: Small = undefined,
    shared: deck.threads.deck.Shared = .{},
    /// The track's marks as the loader would publish them: none is, so the deck's are empty.
    marks: deck.core.rt.Published(deck.disk.lane.Marks) = .{},
    thread: DeckThread = undefined,
    report: engine.Report = undefined,
    counts: engine.report.Counts = .{},
    /// The thread was started, and has not yet been stopped and waited for.
    going: bool = false,
    /// The thread was started at all.
    started: bool = false,
    /// Which deck it is, once begun.
    which: board.Deck = .left,
    /// The jog's display, written once as the controls thread first writes it.
    display: deck.links.Link = undefined,

    fn begin(self: *Running, which: board.Deck) !void {
        self.which = which;
        try self.show();
        // the jog's far end from a known reply, untouched at count 1000, before the deck opens
        // it: what an earlier binary left there is not this case's
        jogPlay(jogOf(which), false);
        try far.replied(jogOf(which));
        self.cache.init(&memory[@backingInt(which)]);
        self.thread.init(which, &self.shared, &self.cache, &self.marks);
        try self.thread.start();
        self.going = true;
        self.started = true;
        try testing.expectEqual(deck.Thread.Placed.in_place, self.thread.thread.awaitInPlace(5 * std.time.ns_per_s));
        // its stream begun, as the owner of the machine's state begins it in the program
        self.shared.told.start();
    }

    /// What the disk thread does for a track: every page of a 1 kHz tone placed in lane 0.
    /// The load to send the deck with it.
    fn place(self: *Running) @FieldType(engine.Command, "load") {
        var cycle: [tone_period][2]i32 = undefined;
        for (&cycle, 0..) |*f, n| {
            const value: i32 = @intFromFloat(@round(tone_level * @sin(2 * std.math.pi * tone_hertz * @as(f64, @floatFromInt(n)) / rate)));
            f.* = .{ value, value };
        }
        var page: u32 = 0;
        var frames: [page_frames][2]i32 = undefined;
        std.debug.assert(self.cache.reserve(0, track_frames / page_frames) == .reserved);
        while (page < track_frames / page_frames) : (page += 1) {
            for (&frames, 0..) |*f, i| f.* = cycle[(@as(usize, page) * page_frames + i) % tone_period];
            const ticket = self.cache.take(0, page).fresh;
            arena.sample.store(self.cache.bytes(ticket).?, &frames);
            std.debug.assert(self.cache.publish(ticket) == .done);
        }
        return .{ .of = self.cache.loaded(0), .frames = track_frames };
    }

    /// The jog's display opened and written its first frame with nothing loaded, as the
    /// controls thread does at the start.
    fn show(self: *Running) !void {
        self.display = deck.links.Link.init(jogOf(self.which), .write);
        try testing.expect(self.display.open());
        var shown: [board.links.of(.jog_l).write]u8 = undefined;
        deck.links.jog_display.frame(.{ .number = 0, .held = false, .body = .{ .status = .{} } }, self.which, .simple, deck.control.jog_view.lightsAt(&.{}, 0), false, &shown);
        // refused as busy where a display's frame written before still waits: the emulator's
        // locked model clocks a jog only when its far end has a reply for it. That frame is
        // a display's too, and goes first
        switch (self.display.write(&shown)) {
            .wrote, .busy => {},
            .failed => return error.TestUnexpectedResult,
        }
    }

    fn send(self: *Running, command: engine.Command) !void {
        try testing.expect(self.shared.commands.push(&.at(os.sys.monotonicNs(), command)));
    }

    /// PLAY pressed at the deck's jog.
    fn play(self: *Running) !void {
        try pressPlay(jogOf(self.which));
    }

    /// The tempo slider read where it asks `ppm` over the range a deck begins at, a tenth,
    /// sent as the controls send it.
    fn tempo(self: *Running, ppm: i32) void {
        std.debug.assert(self.shared.commands.push(&.at(os.sys.monotonicNs(), .{ .slide = ppm * 10 })));
    }

    /// The deck's report and counts as they now stand: a read that met a write keeps the
    /// one before.
    fn look(self: *Running) void {
        var report: engine.Report = undefined;
        if (self.shared.report.read(&report) != null) self.report = report;
        var counts: engine.report.Counts = undefined;
        if (self.shared.counts.read(&counts) != null) self.counts = counts;
    }

    /// Wait until the deck's report is one `is` holds for.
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

    /// On every way out of a case, a failed one too: the thread stopped and waited for,
    /// so that it never runs on into what the case has let go.
    fn stop(self: *Running) void {
        _ = self.end();
    }

    /// The stalls the deck has counted: an underrun, a suspension, a block with no room.
    fn stalls(self: *const Running) u32 {
        return self.counts.underruns +% self.counts.suspensions +% self.counts.no_room;
    }

    /// Wait until the device has been written `frames` frames in one stream with no stall
    /// counted, the deck running throughout and its transport `transport`: a stretch the far
    /// end can judge, gathered over as long as it takes. A deck whose track has run out fails
    /// it by name: what it plays from then is not the track.
    fn cleanRun(self: *Running, frames: u64, transport: engine.deck.Transport) !void {
        const limit = os.sys.monotonicNs() + patience_ns;
        self.look();
        var stream = self.report.clock.stream;
        var from = self.report.written;
        var stalled = self.stalls();
        while (true) {
            far.sleepMs(2);
            self.look();
            if (self.report.view.of != null and self.report.view.at.frame >= self.report.view.frames) {
                std.debug.print("the deck's track ran out before it wrote {d} frames with no stall: its report is {any}, its counts {any}\n", .{ frames, self.report, self.counts });
                return error.TestUnexpectedResult;
            }
            if (self.report.clock.stream != stream or self.stalls() != stalled or self.report.phase != .running or !std.meta.eql(self.report.view.transport, transport) or self.report.written < from) {
                stream = self.report.clock.stream;
                from = self.report.written;
                stalled = self.stalls();
            } else if (self.report.written - from >= frames) return;
            if (os.sys.monotonicNs() > limit) {
                std.debug.print("the deck never wrote {d} frames with no stall: its report is {any}, its counts {any}\n", .{ frames, self.report, self.counts });
                return error.TestUnexpectedResult;
            }
        }
    }

    /// Stop the thread as the program does, and say how it ended. Once: a second call says
    /// the same and stops nothing.
    fn end(self: *Running) deck.Thread.State {
        if (!self.started) return .not_started;
        if (self.going) self.thread.stop();
        self.going = false;
        self.display.close();
        self.look();
        return self.thread.thread.current();
    }
};

fn written(report: *const engine.Report) bool {
    return report.written != 0;
}

fn playing(report: *const engine.Report) bool {
    return report.view.transport == .playing and report.step != 0 and report.phase == .running;
}

fn stopped(report: *const engine.Report) bool {
    return report.view.transport == .stopped and report.step == 0;
}

fn suspended(report: *const engine.Report) bool {
    return report.phase == .suspended;
}

fn running(report: *const engine.Report) bool {
    return report.phase == .running;
}

/// A tenth of a second with no stall, and the half of it the far end is to find: what
/// the card plays beside a stream's edge is not judged.
const clean_frames = rate / 10;
const judged_frames = clean_frames / 2;

/// The track's tone as the far end is to find it at a tempo, in parts a million: its pitch
/// to within half a hertz, its greatest sample within three hundredths of its level (the
/// sinc engine's kernel moves a tone's level a little off the track's own speed).
fn heard(tempo_ppm: i32) far.Tone {
    return .{
        .millihertz = @intCast(@divTrunc(@as(i64, tone_hertz) * 1000 * (1_000_000 + tempo_ppm), 1_000_000)),
        .within = 500,
        .low = tone_level - tone_level * 3 / 100,
        .high = tone_level + tone_level * 3 / 100,
    };
}

test "an empty deck's thread writes its link silence, a block a period, and says where its device is; stopped, it fades and is done" {
    var run: Running = .{};
    defer run.stop();
    try run.begin(.left);
    try far.soundTake(.left);
    try run.until(written, "that it had written a block");
    try run.cleanRun(clean_frames, .stopped);
    // an empty deck: no load, stopped, a step of nothing, and a device that runs
    try testing.expectEqual(@as(?arena.Loaded, null), run.report.view.of);
    try testing.expectEqual(engine.deck.Transport.stopped, run.report.view.transport);
    try testing.expectEqual(@as(i64, 0), run.report.step);
    try testing.expectEqual(engine.report.Phase.running, run.report.phase);
    try testing.expect(run.report.clock.edge_frames <= run.report.written);
    try far.soundSilence(.left, judged_frames);
    // told to stop: it ends as asked, and its last report says done
    try testing.expectEqual(deck.Thread.State{ .ended = .requested }, run.end());
    try testing.expectEqual(engine.report.Phase.done, run.report.phase);
    // nothing was cut and nothing clipped in a deck that made no sound
    try testing.expectEqual(@as(u32, 0), run.counts.starts + run.counts.clipped + run.counts.starved);
}

test "a track in the arena, loaded and played, is heard at its pitch; the tempo moves the pitch; PLAY again pauses it where it was" {
    var run: Running = .{};
    defer run.stop();
    try run.begin(.left);
    try run.send(.{ .load = run.place() });
    try run.play();
    try run.until(playing, "that it was playing");
    try testing.expectEqual(@as(?arena.Loaded, run.cache.loaded(0)), run.report.view.of);
    try testing.expectEqual(@as(u32, track_frames), run.report.view.frames);
    // at the track's own speed: 1 kHz, at its level
    try far.soundTake(.left);
    try run.cleanRun(clean_frames, .playing);
    try testing.expectEqual(engine.deck.stepOf(0), run.report.step);
    try far.soundTone(.left, judged_frames, heard(0));
    // the tempo 8% up: 1,080 Hz
    run.tempo(80_000);
    try far.soundTake(.left);
    try run.cleanRun(clean_frames, .playing);
    try testing.expectEqual(engine.deck.stepOf(80_000), run.report.step);
    try testing.expectEqual(@as(i32, 80_000), run.report.view.tempo);
    try far.soundTone(.left, judged_frames, heard(80_000));
    // 8% down: 920 Hz
    run.tempo(-80_000);
    try far.soundTake(.left);
    try run.cleanRun(clean_frames, .playing);
    try far.soundTone(.left, judged_frames, heard(-80_000));
    // PLAY again: paused, silent, the playhead where it was
    try run.play();
    try run.until(stopped, "that it had stopped");
    const paused_at = run.report.view.at;
    try far.soundTake(.left);
    try run.cleanRun(clean_frames, .stopped);
    try testing.expectEqual(paused_at, run.report.view.at);
    try far.soundSilence(.left, judged_frames);
    // and PLAY once more: on from there
    try run.play();
    try run.until(playing, "that it was playing again");
    try testing.expect(run.report.view.at.frame >= paused_at.frame);
    // every sample of it was resident, and each cut was counted by its kind
    try testing.expectEqual(deck.Thread.State{ .ended = .requested }, run.end());
    try testing.expectEqual(@as(u32, 2), run.counts.starts);
    try testing.expectEqual(@as(u32, 1), run.counts.stops);
    try testing.expectEqual(@as(u32, 0), run.counts.starved);
    try testing.expectEqual(@as(u32, 0), run.counts.clipped);
}

test "a link whose clock is held: the deck says it is suspended and holds its place; the clock back, it runs and plays on" {
    var run: Running = .{};
    defer run.stop();
    try run.begin(.left);
    try run.send(.{ .load = run.place() });
    try run.play();
    try run.until(playing, "that it was playing");
    far.soundClock(.left, .stop);
    try run.until(suspended, "that its stream was suspended");
    // held: tried again and again, never running, and the deck's place does not move
    const held_at = run.report.view.at;
    far.sleepMs(200);
    run.look();
    try testing.expect(run.report.phase == .suspended or run.report.phase == .trying);
    try testing.expectEqual(held_at, run.report.view.at);
    try testing.expect(run.counts.suspensions != 0);
    // the clock back: running, and the track goes on from where it was held
    far.soundClock(.left, .run);
    try run.until(running, "that it was running again");
    try far.soundTake(.left);
    try run.cleanRun(clean_frames, .playing);
    try testing.expect(run.report.view.at.frame > held_at.frame);
    try far.soundTone(.left, judged_frames, heard(0));
    try testing.expectEqual(deck.Thread.State{ .ended = .requested }, run.end());
}

test "both decks' threads at once, each on its own link: deck 2 plays while deck 1 is silent" {
    var left: Running = .{};
    defer left.stop();
    var right: Running = .{};
    defer right.stop();
    try left.begin(.left);
    try right.begin(.right);
    try right.send(.{ .load = right.place() });
    right.tempo(80_000);
    try right.play();
    try right.until(playing, "that it was playing");
    try far.soundTake(.left);
    try far.soundTake(.right);
    try left.cleanRun(clean_frames, .stopped);
    try right.cleanRun(clean_frames, .playing);
    try far.soundSilence(.left, judged_frames);
    try far.soundTone(.right, judged_frames, heard(80_000));
    try testing.expectEqual(deck.Thread.State{ .ended = .requested }, right.end());
    try testing.expectEqual(deck.Thread.State{ .ended = .requested }, left.end());
}
