//! The draw thread whole, on the emulator's machine: started on its core in its class, its
//! first frame on the panel before it says it is in place, then a frame each time the last
//! was shown, made from what a deck and the disk thread publish; stopped when asked.
//!
//! The decks and the disk thread are not started: the case publishes as they would, a
//! report for the left deck, its lane's state and its overview, and changes them while the
//! thread runs.
//! The picture says the panel follows.
const std = @import("std");
const os = @import("os");
const board = @import("board");
const deck = @import("deck");
const draw = @import("draw");
const far = @import("far");
const rt = deck.core.rt;
const Step = @import("step.zig");

const testing = std.testing;
const Draw = deck.threads.Draw;
const engine = deck.engine;
const lane = deck.disk.lane;
const Loaded = deck.arena.Loaded;

/// What the case publishes in place of the decks' threads and the disk thread.
var reports: [board.decks]rt.Published(engine.Report) = @splat(.{});
var lanes: [Draw.Disk.lane_count]rt.Published(lane.Said) = @splat(.{});
var overviews: [Draw.Disk.lane_count]rt.Published(deck.waveform.Overview) = @splat(.{});
var shared: Draw.Shared = .{};
var thread: Draw = undefined;

/// A deck's report with this load, transport and tempo: what the case says a deck is.
fn reported(loaded: ?Loaded, transport: engine.deck.Transport, tempo: i32) engine.Report {
    return .{ .clock = std.mem.zeroes(@FieldType(engine.Report, "clock")), .written = 0, .at = .{ .frame = 0 }, .step = 0, .of = loaded, .frames = 44_100, .tempo = tempo, .transport = transport, .starved = 0, .phase = .running };
}

/// The draw thread's frames shown since `from`, waited for until there are `more`.
fn awaitFrames(from: u32, more: u32) !void {
    const until = os.sys.monotonicNs() + 5 * std.time.ns_per_s;
    while (os.sys.monotonicNs() < until) {
        var said: Draw.Said = undefined;
        if (shared.said.read(&said) != null and said.frames >= from + more) return;
        far.sleepMs(5);
    }
    return error.TooFewFrames;
}

fn frames() u32 {
    var said: Draw.Said = undefined;
    while (shared.said.read(&said) == null) far.sleepMs(1);
    return said.frames;
}

test "the draw thread: in place with its first frame shown, a frame each refresh from what the decks say, stopped when asked" {
    var step = try Step.open();
    defer step.close();
    try os.sched.lockAllMemory();

    const left = lane.of(.left, 0);
    const first: Loaded = .{ .lane = left, .load = 1 };
    // the left deck holds a track and does not play; its lane says the same load
    reports[0].publish(&reported(first, .stopped, 0));
    lanes[left].publish(&.{ .ready = .{ .request = 1, .loaded = first, .frames = 44_100, .name = .of("TONE.WAV") } });
    // and its overview, every column made and loud: a full bar the strip's whole height
    var overview: deck.waveform.Overview = .{ .of = first, .filled = deck.waveform.overview.columns };
    for (&overview.columns) |*c| c.* = .{ .peak = 255, .low = 0, .mid = 0, .high = 255 };
    overviews[left].publish(&overview);

    thread.init(&shared, .{ .{ .report = &reports[0] }, .{ .report = &reports[1] } }, .{ .lanes = &lanes, .overviews = &overviews });
    try thread.start();
    defer if (thread.thread.current() != .ended) thread.stop();
    try testing.expectEqual(deck.Thread.Placed.in_place, thread.thread.awaitInPlace(5 * std.time.ns_per_s));

    // frames go on, each after the last was shown
    try awaitFrames(frames(), 4);
    const label = 0xE0E0E0;
    const column = 0x202020;
    // the band's second line says PAUSE: the second letter's top left, an A's, is not lit.
    // (A glyph sits two pixels in from the band's corner and a pixel's margin, its five by
    // seven drawn twice, the pen a cell of 12 on: the second letter is at 135, 21.)
    far.picture();
    far.pixel(123, 21, label);
    far.pixel(135, 21, column);
    try step.caughtUp();

    // the deck plays now, a little fast: the panel follows within a few frames
    reports[0].publish(&reported(first, .playing, 25_000));
    try awaitFrames(frames(), 3);
    far.picture();
    // the band's first line: the name's T, two pixels in from the band's corner and a
    // pixel's margin: its top row is all five, drawn twice
    far.pixel(123, 3, label);
    far.pixel(131, 4, label);
    // the second line says PLAY now: the second letter's top left, an L's, is lit
    far.pixel(123, 21, label);
    far.pixel(135, 21, label);
    far.pixel(135, 33, label);
    // and the right deck, which holds nothing, has no text in its band
    far.pixel(403, 3, column);
    far.pixel(403, 21, column);
    // the left deck's overview down its strip, 120 to 139 under the band, in its ink; the
    // playhead's mark at its top, the playhead being at the track's start; nothing of a
    // strip on the right deck
    const overview_ink = 0x909090;
    const position = 0xFFB300;
    far.pixel(120, 300, overview_ink);
    far.pixel(139, 479, overview_ink);
    far.pixel(140, 300, 0x101010);
    far.pixel(130, 56, position);
    far.pixel(130, 57, position);
    far.pixel(130, 58, overview_ink);
    far.pixel(670, 300, 0x101010);
    try step.caughtUp();

    // the lane is loading another track: the deck still plays the first, whose name the
    // lane no longer says, so no name is shown over it
    lanes[left].publish(&.{ .loading = .{ .request = 2 } });
    try awaitFrames(frames(), 3);
    far.picture();
    far.pixel(123, 3, column);
    far.pixel(131, 4, column);
    try step.caughtUp();

    thread.stop();
    try testing.expectEqual(deck.Thread.State{ .ended = .requested }, thread.thread.current());
    var said: Draw.Said = undefined;
    try testing.expect(shared.said.read(&said) != null);
    try testing.expectEqual(@as(u32, 0), said.dropped);
}
