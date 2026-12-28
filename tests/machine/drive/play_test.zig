//! A track loaded from a stick and played: the disk thread and a deck's thread, joined as
//! the program's start joins them (the deck's report where the disk thread reads it, both
//! over the one arena), with the test where the controls thread is: it asks the disk thread
//! for a load and sends the deck its commands. The runner plugs the stick and listens at
//! the far end of the deck's link.
//!
//! As the deck's own cases, nothing here waits for a time: each step waits for what a
//! thread says, and a take is judged over a run of blocks the deck's counts say no stall
//! fell in (tests/machine/deck/thread_test.zig).
//!
//! A jog takes its far end's inputs only with a frame that passes its check, and its link
//! sends zeros until a frame is written (xz-linux jog.md, "The transfer"): in the program the
//! controls thread writes the jog's display, so the case writes its first frame, as that
//! thread does, before the deck reads its jog.
const std = @import("std");
const os = @import("os");
const board = @import("board");
const deck = @import("deck");
const far = @import("far");
const bench = @import("bench.zig");

const linux = std.os.linux;
const testing = std.testing;
const engine = deck.engine;
const lane = deck.disk.lane;
const Arena = deck.arena.Deck;
const DeckThread = deck.threads.deck.Of(Arena);
const rate = deck.config.arena.rate;

/// The track's tone, as the deck's cases have it: 1 kHz at half of full scale on both
/// channels, ten cycles 441 frames; here as a 16-bit WAV, so half scale is 16,384.
const tone_hertz = 1000;
const tone_level = 4_194_304;
const tone_period = 441;
/// Forty seconds, as the deck's cases have it: longer than this case plays it for on an
/// emulator that stalls, where each of its waits may take twenty seconds and the deck plays
/// on through them. A track that ran out under it fails by name, never as a wrong tone.
const track_frames = 40 * rate;

/// Room after the tone for a tag: the marked track's.
const tag_room = 1024;

var file_bytes: [44 + track_frames * 4 + tag_room]u8 = undefined;

/// The tone's WAV: its header a field at a time, then its frames, each the tone's sample
/// rounded to 16 bits.
fn makeTone() []const u8 {
    const buf = &file_bytes;
    @memcpy(buf[0..4], "RIFF");
    std.mem.writeInt(u32, buf[4..8], 36 + track_frames * 4, .little);
    @memcpy(buf[8..16], "WAVEfmt ");
    std.mem.writeInt(u32, buf[16..20], 16, .little);
    std.mem.writeInt(u16, buf[20..22], 1, .little);
    std.mem.writeInt(u16, buf[22..24], 2, .little);
    std.mem.writeInt(u32, buf[24..28], rate, .little);
    std.mem.writeInt(u32, buf[28..32], rate * 4, .little);
    std.mem.writeInt(u16, buf[32..34], 4, .little);
    std.mem.writeInt(u16, buf[34..36], 16, .little);
    @memcpy(buf[36..40], "data");
    std.mem.writeInt(u32, buf[40..44], track_frames * 4, .little);
    var cycle: [tone_period]i16 = undefined;
    for (&cycle, 0..) |*s, n| s.* = @intFromFloat(@round(tone_level / 256 * @sin(2 * std.math.pi * tone_hertz * @as(f64, @floatFromInt(n)) / rate)));
    for (0..track_frames) |i| {
        std.mem.writeInt(i16, buf[44 + i * 4 ..][0..2], cycle[i % tone_period], .little);
        std.mem.writeInt(i16, buf[46 + i * 4 ..][0..2], cycle[i % tone_period], .little);
    }
    return buf[0 .. 44 + track_frames * 4];
}

/// The marked track's marks: its fourth hot cue ten seconds in, a stored loop, and a grid
/// whose first beat is half a second in at 120 beats a minute, a beat 22,050 frames.
const cue_pad = 3;
const cue_frame = 10 * rate;
const beat_frames = rate / 2;

var markers_bytes: [128]u8 = undefined;
var grid_bytes: [32]u8 = undefined;
var frames_bytes: [512]u8 = undefined;
var tag_bytes: [512]u8 = undefined;

/// The tone with its marks in a tag after its audio, as Serato writes them: an ID3 tag in a
/// chunk of the file's own, holding the markers and the beat grid.
fn makeMarkedTone() []const u8 {
    const tone = makeTone();
    var markers: bench.Made = .{ .buf = &markers_bytes };
    bench.seratoMarkers(&markers, cue_pad, 10_000, 0, 20_000, 22_000);
    var grid: bench.Made = .{ .buf = &grid_bytes };
    bench.seratoGrid(&grid, 0.5, 120.0);
    var frames: bench.Made = .{ .buf = &frames_bytes };
    bench.geobFrame(&frames, "Serato Markers2", markers.slice());
    bench.geobFrame(&frames, "Serato BeatGrid", grid.slice());
    var tag: bench.Made = .{ .buf = &tag_bytes };
    bench.id3Tag(&tag, frames.slice());
    var file: bench.Made = .{ .buf = &file_bytes, .len = tone.len };
    file.add("id3 ");
    file.word(@intCast(tag.len), .little);
    file.add(tag.slice());
    if (tag.len & 1 == 1) file.add(&.{0});
    std.mem.writeInt(u32, file_bytes[4..8], @intCast(file.len - 8), .little);
    return file.slice();
}

/// The decks' threads' shared values, and the left deck's thread.
var decks: [board.decks]deck.threads.deck.Shared = @splat(.{});
var left: DeckThread = undefined;

/// How long a thread is given to say something: only what a machine that stalls under a
/// busy host needs.
const patience_ns = 20 * std.time.ns_per_s;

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

/// `deck_of`'s jog's display opened, write-only, and written its first frame with nothing
/// loaded, as the controls thread does at the start. Closed by the caller.
fn show(deck_of: board.Deck) !deck.links.Link {
    var display = deck.links.Link.init(jogOf(deck_of), .write);
    try testing.expect(display.open());
    errdefer display.close();
    var shown: [board.links.of(.jog_l).write]u8 = undefined;
    deck.links.jog_display.frame(.{ .number = 0, .held = false, .body = .{ .status = .{} } }, deck_of, .simple, deck.control.jog_view.lightsAt(&.{}, 0), false, &shown);
    // refused as busy where a display's frame written before still waits: the emulator's
    // locked model clocks a jog only when its far end has a reply for it. That frame is
    // a display's too, and goes first
    switch (display.write(&shown)) {
        .wrote, .busy => {},
        .failed => return error.TestUnexpectedResult,
    }
    return display;
}

/// The jog's link of a deck.
fn jogOf(which: board.Deck) board.links.Id {
    return switch (which) {
        .left => .jog_l,
        .right => .jog_r,
    };
}

/// The left deck as the case sees it: its report and counts as last read whole.
const Deck = struct {
    report: engine.Report = undefined,
    counts: engine.report.Counts = .{},

    fn look(self: *Deck) void {
        var report: engine.Report = undefined;
        if (decks[0].report.read(&report) != null) self.report = report;
        var counts: engine.report.Counts = undefined;
        if (decks[0].counts.read(&counts) != null) self.counts = counts;
    }

    fn send(_: *Deck, command: engine.Command) !void {
        try testing.expect(decks[0].commands.push(&.at(os.sys.monotonicNs(), command)));
    }

    /// PLAY pressed at the left deck's jog.
    fn play(_: *Deck) !void {
        try pressPlay(.jog_l);
    }

    /// The tempo slider read where it asks `ppm` over the range a deck begins at, a tenth,
    /// sent as the controls send it.
    fn tempo(_: *Deck, ppm: i32) void {
        std.debug.assert(decks[0].commands.push(&.at(os.sys.monotonicNs(), .{ .slide = ppm * 10 })));
    }

    fn until(self: *Deck, comptime is: fn (*const engine.Report) bool, what: []const u8) !void {
        const limit = os.sys.monotonicNs() + patience_ns;
        while (true) {
            self.look();
            if (decks[0].report.generation() != 0 and is(&self.report)) return;
            if (os.sys.monotonicNs() > limit) {
                std.debug.print("the deck never said {s}: its report is {any}, its counts {any}\n", .{ what, self.report, self.counts });
                return error.TestUnexpectedResult;
            }
            far.sleepMs(2);
        }
    }

    fn stalls(self: *const Deck) u32 {
        return self.counts.underruns +% self.counts.suspensions +% self.counts.no_room;
    }

    /// Wait until the device has been written `frames` frames in one stream with no stall,
    /// the deck running and its transport `transport` throughout.
    fn cleanRun(self: *Deck, frames: u64, transport: engine.deck.Transport) !void {
        const limit = os.sys.monotonicNs() + patience_ns;
        self.look();
        var stream = self.report.clock.stream;
        var from = self.report.written;
        var stalled = self.stalls();
        while (true) {
            far.sleepMs(2);
            self.look();
            if (self.report.view.of != null and self.report.view.at.frame >= self.report.view.frames) {
                std.debug.print("the deck's track ran out before a clean run: its report is {any}\n", .{self.report});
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
};

/// The left deck's points, once they are of the load `of` and `is` holds of them.
fn awaitPoints(of: deck.arena.Loaded, comptime is: fn (*const engine.report.Points) bool, what: []const u8) !engine.report.Points {
    const limit = os.sys.monotonicNs() + patience_ns;
    var points: engine.report.Points = .{};
    while (os.sys.monotonicNs() < limit) : (far.sleepMs(2)) {
        var read: engine.report.Points = undefined;
        if (decks[0].points.read(&read) == null) continue;
        points = read;
        if (std.meta.eql(points.of, @as(?deck.arena.Loaded, of)) and is(&points)) return points;
    }
    std.debug.print("the deck's points never said {s}: they are {any}\n", .{ what, points });
    return error.TestUnexpectedResult;
}

/// The lane's track once it is ready of the load asked under `request`.
fn awaitReady(shared: *deck.threads.Disk.Shared, request: u32) !lane.Track {
    const limit = os.sys.monotonicNs() + patience_ns;
    while (os.sys.monotonicNs() < limit) : (far.sleepMs(5)) {
        var said: lane.Said = undefined;
        if (shared.lane[lane.of(.left)].read(&said) == null) continue;
        if (said.held == .ready and said.held.ready.request == request) return said.held.ready;
    }
    return error.TestUnexpectedResult;
}

fn playing(report: *const engine.Report) bool {
    return report.view.transport == .playing and report.step != 0 and report.phase == .running;
}

fn stopped(report: *const engine.Report) bool {
    return report.view.transport == .stopped and report.step == 0;
}

/// Past the pages a track is ready on: what is played from here was loaded while the deck
/// played.
fn pastReady(report: *const engine.Report) bool {
    return report.view.at.frame > (deck.config.load.ready_pages + 1) * 4096;
}

/// A tenth of a second with no stall, and the half of it the far end judges.
const clean_frames = rate / 10;
const judged_frames = clean_frames / 2;

/// The tone as the far end is to find it at a tempo, as the deck's cases judge it.
fn heard(tempo_ppm: i32) far.Tone {
    return .{
        .millihertz = @intCast(@divTrunc(@as(i64, tone_hertz) * 1000 * (1_000_000 + tempo_ppm), 1_000_000)),
        .within = 500,
        .low = tone_level - tone_level * 3 / 100,
        .high = tone_level + tone_level * 3 / 100,
    };
}

test "a WAV on a stick, loaded as LOAD asks and played: heard at its pitch past the pages it was ready on while the rest is still read, at a tempo 8% up, and PLAY again pauses it; nothing played was missing" {
    // the disk thread reading the decks' reports where their threads publish them, and the
    // left deck's thread over the arena the disk thread fills
    decks = @splat(.{});
    var running: bench.Running = undefined;
    try running.beginWith(.{ .decks = &decks });
    defer running.end();
    // the jog's display written, as the controls thread writes it; then the jog's far end
    // from a known reply, untouched, before the deck opens it
    var display = try show(.left);
    defer display.close();
    jogPlay(.jog_l, false);
    try far.replied(.jog_l);
    left.init(.left, &decks[0], running.arena(), &running.shared.marks[0]);
    try left.start();
    var deck_going = true;
    defer if (deck_going) left.stop();
    try testing.expectEqual(deck.Thread.Placed.in_place, left.thread.awaitInPlace(5 * std.time.ns_per_s));
    const shared = &running.shared;
    // its stream begun, as the owner of the machine's state begins it in the program
    decks[0].told.start();

    far.stickPlug(.usb_1);
    errdefer far.stickPull(.usb_1);
    _ = try bench.awaitState(shared, .usb_1, .present);
    try bench.putFile("/run/stick/1/a tone to play.wav", makeTone());
    // read from the stick at 400,000 bytes a second of the host's time: at least a little
    // over twice what the track plays at, since the machine's clock has not been read
    // faster than the host's, so the deck plays while its pages go on arriving
    try bench.slowStick(.usb_1, "/run/stick/1/a tone to play.wav", 400_000);

    // LOAD, as the controls thread asks it; the deck sent its load once its lane is ready
    try bench.loadNamed(shared, .left, 31, .{ .drive = .usb_1 }, "a tone to play.wav");
    const ready = try awaitReady(shared, 31);
    try testing.expectEqual(@as(u32, track_frames), ready.frames);
    // ready on its first pages, not on all of them
    try testing.expect(deck.arena.read.run(Arena, running.arena(), ready.loaded, 150 * 4096, &frame_of) != 0);

    var d: Deck = .{};
    try d.send(.{ .load = .{ .of = ready.loaded, .frames = ready.frames } });
    try d.play();
    try d.until(playing, "that it was playing");
    // past the pages it was ready on: heard at the tone's own pitch
    try d.until(pastReady, "that it had played past the pages its track was ready on");
    try far.soundTake(.left);
    try d.cleanRun(clean_frames, .playing);
    try far.soundTone(.left, judged_frames, heard(0));
    // the tempo 8% up: 1,080 Hz
    d.tempo(80_000);
    try far.soundTake(.left);
    try d.cleanRun(clean_frames, .playing);
    try testing.expectEqual(@as(i32, 80_000), d.report.view.tempo);
    try far.soundTone(.left, judged_frames, heard(80_000));
    // PLAY again: paused, silent
    try d.play();
    try d.until(stopped, "that it had stopped");
    try far.soundTake(.left);
    try d.cleanRun(clean_frames, .stopped);
    try far.soundSilence(.left, judged_frames);

    // every frame the deck played was in the arena when it was wanted, and none clipped
    left.stop();
    deck_going = false;
    d.look();
    try testing.expectEqual(@as(u32, 0), d.counts.starved);
    try testing.expectEqual(@as(u32, 0), d.counts.clipped);

    far.stickSlow(.usb_1, 0, 0);
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.unlink("/run/stick/1/a tone to play.wav")));
    linux.sync();
    far.stickPull(.usb_1);
    _ = try bench.awaitState(shared, .usb_1, .absent);
}

/// Bytes a second a stick writes in the case below while a save is to stay under way: a
/// sector takes a second of the host's time, and each of a save's nine syncs writes one at
/// least. An op of eight sectors is still inside its deadline.
const slow_write = 512;

/// Whether a save of the settings is under way: its copy is there.
fn saving() bool {
    var buf: [64]u8 = undefined;
    return switch (os.sys.readFile("/run/stick/1/deck.conf.copy", &buf)) {
        .err => false,
        else => true,
    };
}

fn awaitSaving(want: bool) !void {
    const limit = os.sys.monotonicNs() + 3 * patience_ns;
    while (saving() != want) : (far.sleepMs(5)) {
        if (os.sys.monotonicNs() < limit) continue;
        std.debug.print("a save was never {s}\n", .{if (want) "begun" else "over"});
        return error.TestUnexpectedResult;
    }
}

test "the settings saved to a stick slow at every sync while a deck plays from it: heard at its pitch with the save under way, nothing played missing; changes made meanwhile are one more save, of the last" {
    decks = @splat(.{});
    var held: deck.core.rt.Published(deck.disk.preferences.Preferences) = .{};
    held.publish(&.{});
    var running: bench.Running = undefined;
    try running.beginWith(.{ .decks = &decks, .held = &held });
    defer running.end();
    var display = try show(.left);
    defer display.close();
    jogPlay(.jog_l, false);
    try far.replied(.jog_l);
    left.init(.left, &decks[0], running.arena(), &running.shared.marks[0]);
    try left.start();
    var deck_going = true;
    defer if (deck_going) left.stop();
    try testing.expectEqual(deck.Thread.Placed.in_place, left.thread.awaitInPlace(5 * std.time.ns_per_s));
    const shared = &running.shared;
    decks[0].told.start();

    far.stickPlug(.usb_1);
    errdefer far.stickPull(.usb_1);
    _ = try bench.awaitState(shared, .usb_1, .present);
    try bench.putFile("/run/stick/1/a tone to play.wav", makeTone());
    try bench.loadNamed(shared, .left, 51, .{ .drive = .usb_1 }, "a tone to play.wav");
    const ready = try awaitReady(shared, 51);
    var d: Deck = .{};
    try d.send(.{ .load = .{ .of = ready.loaded, .frames = ready.frames } });

    try d.play();
    try d.until(playing, "that it was playing");

    // a hand's change, its save the wait after it
    far.stickSlow(.usb_1, 0, slow_write);
    try far.caughtUp();
    var changed: deck.disk.preferences.Preferences = .{};
    changed.deck[1].brake_ms = 700;
    held.publish(&changed);
    os.sys.signal(shared.wake);
    try awaitSaving(true);
    // a tenth of a second heard with no stall while it is written, much less than it takes
    try far.soundTake(.left);
    try d.cleanRun(clean_frames, .playing);
    if (!saving()) {
        std.debug.print("the deck had no tenth of a second without a stall while the save was under way\n", .{});
        return error.TestUnexpectedResult;
    }
    try far.soundTone(.left, judged_frames, heard(0));
    // more changes, close together, while it is written
    for ([_]u16{ 800, 900, 1000 }) |ms| {
        changed.deck[1].brake_ms = ms;
        held.publish(&changed);
        os.sys.signal(shared.wake);
        far.sleepMs(20);
    }
    try testing.expect(saving());
    // the save goes on, as it began, once the stick is let run
    far.stickSlow(.usb_1, 0, 0);
    try awaitSaving(false);
    d.look();
    try testing.expect(playing(&d.report));
    try testing.expectEqual(@as(u32, 0), d.counts.starved);
    var buf: [256]u8 = undefined;
    // the wait after the last change over: one more, of the last, too short now to be seen
    const limit = os.sys.monotonicNs() + 3 * patience_ns;
    while (true) : (far.sleepMs(20)) {
        switch (os.sys.readFile("/run/stick/1/deck.conf", &buf)) {
            .whole => |text| if (!saving() and std.mem.eql(u8, text, "deck2.vinyl.brake_ms = 1000\n")) break,
            else => {},
        }
        if (os.sys.monotonicNs() < limit) continue;
        std.debug.print("the last of the changes was not saved\n", .{});
        return error.TestUnexpectedResult;
    }
    left.stop();
    deck_going = false;
    d.look();
    try testing.expectEqual(@as(u32, 0), d.counts.starved);

    try bench.takeFile("/run/stick/1/a tone to play.wav");
    try bench.takeFile("/run/stick/1/deck.conf");
    far.stickPull(.usb_1);
    _ = try bench.awaitState(shared, .usb_1, .absent);
}

var frame_of: [1][2]f32 = undefined;

/// The file's hot cue and no other: the deck holds the marks its file's tag had.
fn fileCue(points: *const engine.report.Points) bool {
    for (points.hot, 0..) |hot, n| {
        if (hot != if (n == cue_pad) @as(?u32, cue_frame) else null) return false;
    }
    return true;
}

/// The pad the case sets a point on, and clears it from.
const set_pad = 5;

fn padSet(points: *const engine.report.Points) bool {
    return points.hot[set_pad] != null;
}

fn padCleared(points: *const engine.report.Points) bool {
    return points.hot[set_pad] == null and points.hot[cue_pad] != null;
}

fn fourBeats(points: *const engine.report.Points) bool {
    return points.loop_beats == 2;
}

fn noBeats(points: *const engine.report.Points) bool {
    return points.loop_beats == null;
}

/// The file's stored loop, in the arena's frames.
const file_loop: ?engine.report.Points.Span = .{ .in = 20 * 44_100, .out = 22 * 44_100 };

fn loopKept(points: *const engine.report.Points) bool {
    return points.loops[1] != null;
}

fn noLoopKept(points: *const engine.report.Points) bool {
    return points.loops[1] == null;
}

fn atCue(report: *const engine.Report) bool {
    return playing(report) and report.view.at.frame >= cue_frame and report.view.cue == cue_frame;
}

fn looping(report: *const engine.Report) bool {
    return report.view.loop.state == .looping;
}

/// The BEAT LOOP and SLIP LOOP pads of one beat and of four, from 0.
const one_beat_pad = 2;
const four_beats_pad = 4;

fn padsLoops(report: *const engine.Report) bool {
    return report.view.pads == .beat_loop;
}

fn eightBeats(report: *const engine.Report) bool {
    return report.view.loop.state == .looping and report.view.loop.out - report.view.loop.in == 8 * beat_frames;
}

fn loopLeft(report: *const engine.Report) bool {
    return report.view.loop.state == .set;
}

/// Looping with slip holding the deck away, its motor's place underneath gone on past the
/// loop's end while the deck is inside the loop.
fn slipPastLoop(report: *const engine.Report) bool {
    const under = report.view.slip orelse return false;
    return report.view.loop.state == .looping and under >= report.view.loop.out and report.view.at.frame >= report.view.loop.in and report.view.at.frame < report.view.loop.out;
}

/// Playing with nothing holding the deck away, its loop left.
fn slipOver(report: *const engine.Report) bool {
    return playing(report) and report.view.slip == null and report.view.loop.state != .looping;
}

/// Held at its hot cue's point by slip: playing from there, behind where its motor has gone
/// on to underneath.
fn slipAtCue(report: *const engine.Report) bool {
    const under = report.view.slip orelse return false;
    return playing(report) and report.view.at.frame >= cue_frame and report.view.at.frame < under;
}

test "a track with marks in its tag, loaded under a deck's thread: the deck says its file's hot cue once the tag is read; the cue's pad takes the playing deck there, heard; a pad with no point sets one where the deck is, and SHIFT with it clears it; 4 BEAT held its time is eight beats by the deck's own count; a loop of four beats is four of the grid's long and said so, and left by its length asked again; a slip loop's pad loops the deck while its motor's place goes on, and let go the deck is there, heard; with SLIP on a hot cue's pad held does the same" {
    decks = @splat(.{});
    var running: bench.Running = undefined;
    try running.beginWith(.{ .decks = &decks });
    defer running.end();
    var display = try show(.left);
    defer display.close();
    jogPlay(.jog_l, false);
    try far.replied(.jog_l);
    left.init(.left, &decks[0], running.arena(), &running.shared.marks[0]);
    try left.start();
    var deck_going = true;
    defer if (deck_going) left.stop();
    try testing.expectEqual(deck.Thread.Placed.in_place, left.thread.awaitInPlace(5 * std.time.ns_per_s));
    const shared = &running.shared;
    decks[0].told.start();

    far.stickPlug(.usb_1);
    errdefer far.stickPull(.usb_1);
    _ = try bench.awaitState(shared, .usb_1, .present);
    try bench.putFile("/run/stick/1/a marked tone.wav", makeMarkedTone());

    // LOAD, and the deck sent its load once its lane is ready: on its first pages, the tag
    // after the audio not yet read. The deck says the file's hot cue when the loader has read
    // the tag and the deck's thread has taken its marks: by then every page is in the arena
    try bench.loadNamed(shared, .left, 41, .{ .drive = .usb_1 }, "a marked tone.wav");
    const ready = try awaitReady(shared, 41);
    try testing.expectEqual(@as(u32, track_frames), ready.frames);
    var d: Deck = .{};
    // QUANTIZE off, where a deck begins with it on: a point is set where the deck is and a
    // loop begins there, not on the grid's nearest beat
    try d.send(.{ .quantize_kept = false });
    try d.send(.{ .load = .{ .of = ready.loaded, .frames = ready.frames } });
    var points = try awaitPoints(ready.loaded, fileCue, "the file's hot cue alone");
    // and the file's stored loop, from 20 s to 22 s, in its place, the first
    try testing.expectEqual(file_loop, points.loops[0]);
    try testing.expectEqual(@as(?engine.report.Points.Span, null), points.loops[1]);

    // playing from the track's start, the cue's pad pressed: the deck is at the point ten
    // seconds in and plays on from it, the cue point moved there, heard at the tone's pitch
    try d.play();
    try d.until(playing, "that it was playing");
    try testing.expect(d.report.view.at.frame < cue_frame);
    try d.send(.{ .pad = cue_pad });
    try d.until(atCue, "that it played from its hot cue, the cue point there");
    try d.send(.{ .pad_up = cue_pad });
    try far.soundTake(.left);
    try d.cleanRun(clean_frames, .playing);
    try far.soundTone(.left, judged_frames, heard(0));

    // a pad with no point: one is set where the deck is, between where it was seen before
    // the press and after the deck said the point, and the deck plays on
    d.look();
    const before = d.report.view.at.frame;
    try d.send(.{ .pad = set_pad });
    points = try awaitPoints(ready.loaded, padSet, "a point on the pad pressed");
    try d.send(.{ .pad_up = set_pad });
    far.sleepMs(20);
    d.look();
    try testing.expect(playing(&d.report));
    try testing.expect(points.hot[set_pad].? >= before and points.hot[set_pad].? <= d.report.view.at.frame);
    try testing.expectEqual(@as(?u32, cue_frame), points.hot[cue_pad]);

    // 4 BEAT down and held: four beats at the press and, held its time, eight. The hold is
    // the deck's own, timed from its turns' wakes: nothing more is sent it. Let go, the loop
    // stays; RELOOP/EXIT leaves it
    try d.send(.four_beat);
    try d.until(looping, "that it looped at 4 BEAT");
    try testing.expectEqual(@as(u32, 4 * beat_frames), d.report.view.loop.out - d.report.view.loop.in);
    try d.until(eightBeats, "that 4 BEAT held its time made eight beats");
    try d.send(.four_beat_up);
    far.sleepMs(50);
    d.look();
    try testing.expect(eightBeats(&d.report));
    try d.send(.reloop);
    try d.until(loopLeft, "that it had left 4 BEAT's loop");
    // let go before its time, 4 BEAT is four beats and no more, long after the time
    try d.send(.four_beat);
    try d.send(.four_beat_up);
    try d.until(looping, "that it looped at 4 BEAT let go at once");
    far.sleepMs(2 * deck.config.deck.loop_hold_ms);
    d.look();
    try testing.expectEqual(@as(u32, 4 * beat_frames), d.report.view.loop.out - d.report.view.loop.in);
    try d.send(.reloop);
    try d.until(loopLeft, "that it had left the loop");
    // LOOP IN down and held: a start at the press and, held its time, four beats from it
    try d.send(.loop_in);
    try d.until(looping, "that LOOP IN held its time made a loop");
    try testing.expectEqual(@as(u32, 4 * beat_frames), d.report.view.loop.out - d.report.view.loop.in);
    try d.send(.loop_in_up);
    try d.send(.reloop);
    try d.until(loopLeft, "that it had left LOOP IN's loop");

    // a loop of four beats (two to the power 2) from where the deck is: four of the grid's
    // beats long, said in beats, and the deck is inside it after more than its length
    // BEAT LOOP's key, then its pad of four beats, down and up
    try d.send(.{ .pad_mode = .beat_loop });
    try d.until(padsLoops, "that its report said its pads loops of beats");
    try d.send(.{ .pad = four_beats_pad });
    try d.send(.{ .pad_up = four_beats_pad });
    try d.until(looping, "that it looped");
    const loop = d.report.view.loop;
    try testing.expectEqual(@as(u32, 4 * beat_frames), loop.out - loop.in);
    try testing.expect(loop.in >= points.hot[set_pad].?);
    _ = try awaitPoints(ready.loaded, fourBeats, "a loop of four beats");
    far.sleepMs(2500);
    try d.until(playing, "that it played on in its loop");
    try testing.expect(d.report.view.at.frame >= loop.in and d.report.view.at.frame < loop.out);
    try testing.expectEqual(loop, d.report.view.loop);
    // its length asked again: the loop is left, set still, and no beats are said
    try d.send(.{ .pad = four_beats_pad });
    try d.send(.{ .pad_up = four_beats_pad });
    try d.until(loopLeft, "that it had left its loop");
    _ = try awaitPoints(ready.loaded, noBeats, "no loop's beats");

    // MEMORY: the deck's loop kept in the first place free, the second, and said with its
    // points; DELETE: the place it is kept in cleared, the file's kept
    try d.send(.loop_store);
    points = try awaitPoints(ready.loaded, loopKept, "the deck's loop stored");
    try testing.expectEqual(@as(?engine.report.Points.Span, .{ .in = loop.in, .out = loop.out }), points.loops[1]);
    try testing.expectEqual(file_loop, points.loops[0]);
    try d.send(.loop_delete);
    points = try awaitPoints(ready.loaded, noLoopKept, "the deck's stored loop deleted");
    try testing.expectEqual(file_loop, points.loops[0]);

    // HOT CUE's key, and SHIFT with the pad: its point cleared, the file's kept
    try d.send(.{ .pad_mode = .hot_cue });
    try d.send(.{ .shift = true });
    try d.send(.{ .pad = set_pad });
    try d.send(.{ .shift = false });
    points = try awaitPoints(ready.loaded, padCleared, "the pad's point cleared");
    try testing.expect(fileCue(&points));

    // a slip loop of one beat (two to the power 0), as its pad sends it, SLIP off: the deck
    // loops, a beat of the grid's long, and says where its motor has gone on to underneath,
    // which passes the loop's end while the deck stays inside
    try d.send(.{ .pad_mode = .slip_loop });
    try d.send(.{ .pad = one_beat_pad });
    try d.until(slipPastLoop, "that it looped with its motor's place gone on past the loop's end");
    try testing.expectEqual(@as(u32, beat_frames), d.report.view.loop.out - d.report.view.loop.in);
    var under = d.report.view.slip.?;
    // the pad let go: the deck is where its motor had gone on to, or past it, playing on, its
    // loop left; heard at the tone's pitch
    try d.send(.{ .pad_up = one_beat_pad });
    try d.until(slipOver, "that slip was over, the loop left");
    try testing.expect(d.report.view.at.frame >= under);
    try far.soundTake(.left);
    try d.cleanRun(clean_frames, .playing);
    try far.soundTone(.left, judged_frames, heard(0));

    // SLIP pressed, as the controls send it, and the file's hot cue's pad
    // held: the deck plays from the point, ten seconds in, while its motor's place goes on;
    // let go, the deck is there again
    try d.send(.slip);
    try d.send(.{ .pad_mode = .hot_cue });
    try d.send(.{ .pad = cue_pad });
    try d.until(slipAtCue, "that it played from its hot cue with slip holding it away");
    under = d.report.view.slip.?;
    try d.send(.{ .pad_up = cue_pad });
    try d.until(slipOver, "that slip was over");
    try testing.expect(d.report.view.at.frame >= under);

    // two jumps to a hot cue and two returns by slip, nothing refused, and every frame played
    // was in the arena
    left.stop();
    deck_going = false;
    d.look();
    try testing.expectEqual(@as(u32, 2), d.counts.hot_cues);
    try testing.expectEqual(@as(u32, 2), d.counts.slips);
    try testing.expectEqual(@as(u32, 0), d.counts.refused);
    try testing.expectEqual(@as(u32, 0), d.counts.starved);
    try testing.expectEqual(@as(u32, 0), d.counts.clipped);

    try testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.unlink("/run/stick/1/a marked tone.wav")));
    linux.sync();
    far.stickPull(.usb_1);
    _ = try bench.awaitState(shared, .usb_1, .absent);
}
