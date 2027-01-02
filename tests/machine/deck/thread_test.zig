//! A deck's thread on the machine, started as the program will start it, with the test in
//! the two places other threads have: it puts a track in the arena, as the disk thread
//! will, and sends the deck its commands on its ring, as the controls thread does. The
//! runner listens at the far end of the deck's link.
//!
//! The arena is one of a few pages, so that a test can fill it; the thread, the device, the
//! block and the sinc engine are the program's own. How a case starts a deck, waits for it and
//! judges a take: tests/emulator/seat.zig.
const std = @import("std");
const os = @import("os");
const board = @import("board");
const deck = @import("deck");
const far = @import("far");

const testing = std.testing;
const engine = deck.engine;
const arena = deck.arena;
const rate = deck.config.arena.rate;

/// An arena of 432 pages of 4,096 frames, one lane: a track of forty seconds, longer than
/// a case plays it for on an emulator that stalls (a case waits up to twenty seconds for
/// a run with no stall). A track that ran out under a case would be silence, and the
/// sinc engine's ringing where the track is cut off, in a take that is to be the tone.
const page_frames = 4096;
const Small = arena.Arena(.{ .pages = 432, .page_bytes = page_frames * arena.sample.frame_bytes, .lanes = 1, .max_track_pages = 432, .filling = 1 });
const Seat = far.seat.Seat(Small);

const track_frames = 432 * page_frames;
/// The track's tone: 1 kHz at half of full scale, on both channels. Ten of its cycles are
/// 441 frames exactly, so the track is one stretch of them over and over.
const tone_hertz = 1000;
const tone_period = 441;

/// Each deck's arena's memory.
var memory: [board.decks][Small.memory_bytes]u8 = undefined;

/// A deck's thread over an arena of its own, and the test in the disk thread's place.
const Running = struct {
    cache: Small = undefined,
    shared: deck.threads.deck.Shared = .{},
    /// What the disk thread would say of the deck's lane: nothing held until `load`.
    lane: deck.core.rt.Published(deck.disk.lane.Said) = .{},
    /// The track's marks as the loader would publish them: none is, so the deck's are empty.
    marks: deck.core.rt.Published(deck.disk.lane.Marks) = .{},
    seat: Seat = undefined,

    /// `self` stays where it is from here: the seat has its `shared`.
    fn begin(self: *Running, which: board.Deck) !*Seat {
        self.* = .{};
        self.seat = .init(which, &self.shared);
        errdefer self.seat.end();
        try self.seat.atRest();
        self.cache.init(&memory[@backingInt(which)]);
        try self.seat.begin(&self.cache, &self.lane, &self.marks);
        return &self.seat;
    }

    /// What the disk thread does for a track: every page of a 1 kHz tone placed in lane 0,
    /// and the lane said to hold it, which the deck then does.
    fn load(self: *Running) void {
        self.lane.publish(&.{ .held = .{ .ready = self.place(track_frames / page_frames) } });
    }

    /// As `load`, of a track whose drive was pulled with its first `pages` read.
    fn loadGone(self: *Running, pages: u32) void {
        const track = self.place(pages);
        self.lane.publish(&.{ .held = .{ .gone = track }, .there = arena.read.there(Small, &self.cache, 0, track.frames, 0) });
    }

    fn place(self: *Running, pages: u32) deck.disk.lane.Track {
        var cycle: [tone_period][2]i32 = undefined;
        for (&cycle, 0..) |*f, n| {
            const value: i32 = @intFromFloat(@round(far.tone.level * @sin(2 * std.math.pi * tone_hertz * @as(f64, @floatFromInt(n)) / rate)));
            f.* = .{ value, value };
        }
        var page: u32 = 0;
        var frames: [page_frames][2]i32 = undefined;
        std.debug.assert(self.cache.reserve(0, pages) == .reserved);
        while (page < pages) : (page += 1) {
            for (&frames, 0..) |*f, i| f.* = cycle[(@as(usize, page) * page_frames + i) % tone_period];
            const ticket = self.cache.take(0, page).fresh;
            arena.sample.store(self.cache.bytes(ticket).?, &frames);
            std.debug.assert(self.cache.publish(ticket) == .done);
        }
        return .{ .loaded = self.cache.loaded(0), .frames = track_frames, .name = .cut("a tone") };
    }
};

fn written(d: *const Seat) bool {
    return d.report.written != 0;
}

fn suspended(d: *const Seat) bool {
    return d.report.phase == .suspended;
}

fn running(d: *const Seat) bool {
    return d.report.phase == .running;
}

/// A tenth of a second with no stall, and the half of it the far end is to find: what
/// the card plays beside a stream's edge is not judged.
const clean_frames = rate / 10;
const judged_frames = clean_frames / 2;

/// The track's tone as the far end is to find it at a tempo, in parts a million.
fn heard(tempo_ppm: i32) far.Tone {
    return far.tone.heard(tone_hertz, tempo_ppm);
}

test "an empty deck's thread writes its link silence, a block a period, and says where its device is; stopped, it fades and is done" {
    var running_deck: Running = undefined;
    const d = try running_deck.begin(.left);
    defer d.end();
    try far.soundTake(.left);
    try d.until(written, .{}, "that it had written a block");
    try d.cleanRun(clean_frames, .stopped);
    // an empty deck: no load, stopped, a step of nothing, and a device that runs
    try testing.expectEqual(@as(?arena.Loaded, null), d.report.view.of);
    try testing.expectEqual(deck.core.deck.model.Transport.stopped, d.report.view.transport);
    try testing.expectEqual(@as(i64, 0), d.report.step);
    try testing.expectEqual(engine.report.Phase.running, d.report.phase);
    try testing.expect(d.report.clock.edge_frames <= d.report.written);
    try far.soundSilence(.left, judged_frames);
    // told to stop: it ends as asked, and its last report says done
    d.end();
    try testing.expectEqual(os.Thread.State{ .ended = .requested }, d.thread.thread.current());
    try testing.expectEqual(engine.report.Phase.done, d.report.phase);
    // nothing was cut and nothing clipped in a deck that made no sound
    try testing.expectEqual(@as(u32, 0), d.counts.starts + d.counts.clipped + d.counts.starved);
}

test "a track in the arena, loaded and played, is heard at its pitch; the tempo moves the pitch; PLAY again pauses it where it was" {
    var running_deck: Running = undefined;
    const d = try running_deck.begin(.left);
    defer d.end();
    running_deck.load();
    try d.play();
    try d.until(Seat.playing, .{}, "that it was playing");
    try testing.expectEqual(@as(?arena.Loaded, running_deck.cache.loaded(0)), d.report.view.of);
    try testing.expectEqual(@as(u32, track_frames), d.report.view.frames);
    // at the track's own speed: 1 kHz, at its level
    try far.soundTake(.left);
    try d.cleanRun(clean_frames, .playing);
    try testing.expectEqual(engine.deck.stepOf(0), d.report.step);
    try far.soundTone(.left, judged_frames, heard(0));
    // the tempo 8% up: 1,080 Hz
    try d.tempo(80_000);
    try far.soundTake(.left);
    try d.cleanRun(clean_frames, .playing);
    try testing.expectEqual(engine.deck.stepOf(80_000), d.report.step);
    try testing.expectEqual(@as(i32, 80_000), d.report.view.tempo);
    try far.soundTone(.left, judged_frames, heard(80_000));
    // 8% down: 920 Hz
    try d.tempo(-80_000);
    try far.soundTake(.left);
    try d.cleanRun(clean_frames, .playing);
    try far.soundTone(.left, judged_frames, heard(-80_000));
    // PLAY again: paused, silent, the playhead where it was
    try d.play();
    try d.until(Seat.stopped, .{}, "that it had stopped");
    const paused_at = d.report.view.at;
    try far.soundTake(.left);
    try d.cleanRun(clean_frames, .stopped);
    try testing.expectEqual(paused_at, d.report.view.at);
    try far.soundSilence(.left, judged_frames);
    // and PLAY once more: on from there
    try d.play();
    try d.until(Seat.playing, .{}, "that it was playing again");
    try testing.expect(d.report.view.at.frame >= paused_at.frame);
    // every sample of it was resident, and each cut was counted by its kind
    d.end();
    try testing.expectEqual(os.Thread.State{ .ended = .requested }, d.thread.thread.current());
    try testing.expectEqual(@as(u32, 2), d.counts.starts);
    try testing.expectEqual(@as(u32, 1), d.counts.stops);
    try testing.expectEqual(@as(u32, 0), d.counts.starved);
    try testing.expectEqual(@as(u32, 0), d.counts.clipped);
}

fn looping(d: *const Seat) bool {
    return d.report.view.loop.state == .looping;
}

fn heardFrames(d: *const Seat, from: u64, frames: u64) bool {
    return d.report.written >= from + frames;
}

test "a track whose drive was pulled with its first pages read: the deck plays it, loops the last of them by itself and is heard going on, with no frame asked for that is not there" {
    var running_deck: Running = undefined;
    const d = try running_deck.begin(.left);
    defer d.end();
    // a little longer than the loop a deck makes of a track with no beats, which is 2 s: a
    // whole count of the tone's cycles, so that the tone goes on through its seam
    const loop_frames = 2 * rate;
    comptime std.debug.assert(loop_frames % tone_period == 0);
    const pages = loop_frames / page_frames + 4;
    running_deck.loadGone(pages);
    // faster than its own speed, where a block reads past its last place
    try d.tempo(80_000);
    try d.play();
    try d.until(looping, .{}, "that it looped");
    const out = pages * page_frames - arena.read.reach;
    try testing.expectEqual(out - loop_frames, d.report.view.loop.in);
    try testing.expectEqual(out, d.report.view.loop.out);
    // round it once more
    try d.until(heardFrames, .{ d.report.written, loop_frames }, "that it went round its loop");
    try far.soundTake(.left);
    try d.cleanRun(clean_frames, .playing);
    try testing.expect(d.report.view.at.frame >= out - loop_frames and d.report.view.at.frame < out);
    try far.soundTone(.left, judged_frames, heard(80_000));
    d.end();
    try testing.expectEqual(os.Thread.State{ .ended = .requested }, d.thread.thread.current());
    try testing.expectEqual(@as(u32, 0), d.counts.starved);
    try testing.expectEqual(@as(u32, 1), d.counts.starts);
}

test "a link whose clock is held: the deck says it is suspended and holds its place; the clock back, it runs and plays on" {
    var running_deck: Running = undefined;
    const d = try running_deck.begin(.left);
    defer d.end();
    running_deck.load();
    try d.play();
    try d.until(Seat.playing, .{}, "that it was playing");
    far.soundClock(.left, .stop);
    try d.until(suspended, .{}, "that its stream was suspended");
    // held: tried again and again, never running, and the deck's place does not move
    const held_at = d.report.view.at;
    far.sleepMs(200);
    d.look();
    try testing.expect(d.report.phase == .suspended or d.report.phase == .trying);
    try testing.expectEqual(held_at, d.report.view.at);
    try testing.expect(d.counts.suspensions != 0);
    // the clock back: running, and the track goes on from where it was held
    far.soundClock(.left, .run);
    try d.until(running, .{}, "that it was running again");
    try far.soundTake(.left);
    try d.cleanRun(clean_frames, .playing);
    try testing.expect(d.report.view.at.frame > held_at.frame);
    try far.soundTone(.left, judged_frames, heard(0));
    d.end();
    try testing.expectEqual(os.Thread.State{ .ended = .requested }, d.thread.thread.current());
}

test "both decks' threads at once, each on its own link: deck 2 plays while deck 1 is silent" {
    var left_deck: Running = undefined;
    const left = try left_deck.begin(.left);
    defer left.end();
    var right_deck: Running = undefined;
    const right = try right_deck.begin(.right);
    defer right.end();
    right_deck.load();
    try right.tempo(80_000);
    try right.play();
    try right.until(Seat.playing, .{}, "that it was playing");
    try far.soundTake(.left);
    try far.soundTake(.right);
    try left.cleanRun(clean_frames, .stopped);
    try right.cleanRun(clean_frames, .playing);
    try far.soundSilence(.left, judged_frames);
    try far.soundTone(.right, judged_frames, heard(80_000));
    right.end();
    try testing.expectEqual(os.Thread.State{ .ended = .requested }, right.thread.thread.current());
    left.end();
    try testing.expectEqual(os.Thread.State{ .ended = .requested }, left.thread.thread.current());
}
