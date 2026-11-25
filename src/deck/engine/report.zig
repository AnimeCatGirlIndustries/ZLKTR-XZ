//! What a deck says of itself: one value, made once a block by the deck's thread and
//! published, which every other thread reads in place (zlktr-core's review, R20 and R26).
//! There is no second snapshot. And what a deck counts: its cuts and what its blocks found.
//!
//! Pure: a report is made here from the deck after a block and what the device said; the
//! thread that publishes it is not here yet (docs/components/deck/notes/deck-thread-plan.md,
//! DS5).
const std = @import("std");
const sinc = @import("../sinc/root.zig");
const timing = @import("../timing/report.zig");
const Loaded = @import("../arena/arena.zig").Loaded;
const block = @import("block.zig");
const deck = @import("deck.zig");
const platter = @import("platter.zig");

const Position = sinc.position.Position;
const Step = sinc.position.Step;

/// What a deck's thread is at with its device (R16).
pub const Phase = enum(u8) {
    /// Writing a block a period.
    running,
    /// The device's link has no clock: nothing is written, and the deck's position holds.
    suspended,
    /// The device prepared again after its clock went away: silence written until it moves.
    trying,
    /// Asked to stop: the last blocks, each quieter.
    fading,
    /// The fade written: the thread returns.
    done,
    /// The device said what the thread cannot go on from: the thread returns.
    failed,
};

/// What the deck's thread knows of its device after a block.
pub const Device = struct {
    /// The stream, and its last period's end.
    clock: timing.Report,
    /// Frames written to the device in this stream, this block included.
    written: u64,
    phase: Phase,
};

/// A deck, as of the block last written.
///
/// Where the deck is heard. `at` is where the next block starts, and `written` frames of
/// this stream have been handed to the device. The device had taken `clock.edge_frames` of
/// them at `clock.edge_ns`, and takes a frame every 1/44,100 s. So at a time t the frame
/// leaving the device is `written - (clock.edge_frames + frames from clock.edge_ns to t)`
/// output frames behind `at`, at `step` a frame. The count is signed: for a t ahead of
/// what is queued it is negative, and the place is past `at`. It is exact while the step
/// and the transport hold, and a reader's own reckoning beyond that.
pub const Report = struct {
    clock: timing.Report,
    written: u64,
    /// The playhead: where the next block starts.
    at: Position,
    /// The signed step the last block was made at: 0 for a deck that is not playing.
    step: Step,
    /// The load the playhead is of; absent when the deck is empty. It is the value the
    /// disk thread publishes with the lane's facts: equal means the same load.
    of: ?Loaded,
    /// The track's length, in the arena's frames; 0 when the deck is empty.
    frames: u32,
    /// The deck's tempo, in parts a million, whatever the transport makes of the step.
    tempo: i32,
    /// The tempo is locked: the slider moves nothing (D50, D51).
    tempo_locked: bool = false,
    /// The slider has caught the tempo since a reset or an unlock left it elsewhere (D53).
    slider_caught: bool = true,
    /// The jog's top touched, as its latest reply had it: the controls read it to set the
    /// lift ramp with the knob (D117).
    touch: bool = false,
    /// The platter's state, by its tag (spec/controls.md, "The states").
    platter: platter.Tag = .free,
    transport: deck.Transport,
    /// A bit a stem: it missed frames in the last block.
    starved: u8,
    phase: Phase,
};

comptime {
    // one copy a block, read in place: three lines of the deck's cache
    std.debug.assert(@sizeOf(Report) <= 96);
}

/// What the deck's last block was, for its report: nothing, after a turn that made none.
pub const Last = struct {
    /// The step the block was made at, as it was held.
    step: Step = 0,
    /// A bit a stem that missed frames in it.
    starved: u8 = 0,

    pub fn of(rendered: *const deck.Rendered) Last {
        return .{ .step = rendered.step, .starved = rendered.made.starved };
    }
};

/// The report of a deck as it stands after a turn, its jog's touch as its tracker has it.
pub fn of(d: *const deck.Deck, last: Last, device: Device, touch: bool) Report {
    const loaded: ?deck.Playing = switch (d.track) {
        .empty => null,
        .loaded => |playing| playing,
    };
    return .{
        .clock = device.clock,
        .written = device.written,
        .at = if (loaded) |playing| playing.at else .{ .frame = 0 },
        .step = last.step,
        .of = if (loaded) |playing| playing.stems[0].of else null,
        .frames = if (loaded) |playing| playing.frames else 0,
        .tempo = d.tempo.ppm,
        .tempo_locked = d.tempo.locked,
        .slider_caught = d.tempo.caught,
        .touch = touch,
        .platter = d.platter,
        .transport = if (loaded) |playing| playing.transport else .stopped,
        .starved = last.starved,
        .phase = device.phase,
    };
}

/// What a deck counts, each from the program's start and wrapping: published when one has
/// moved, and read by the main thread, which says it in the log.
///
/// The cuts are counted by kind so that a click heard on the unit can be put to its cause
/// (Colin, 2026-11-23: cuts stay exact; "count them, decide by ear").
pub const Counts = struct {
    /// A stopped deck began to play.
    starts: u32 = 0,
    /// A playing deck was stopped by a press.
    stops: u32 = 0,
    /// A playing deck's track was taken from under it.
    replaced: u32 = 0,
    /// The wheel scrubbed the position on.
    jumps: u32 = 0,
    /// A playing deck ran off an end of its track.
    ended: u32 = 0,
    /// A block put the position on a whole frame before it began.
    moved: u32 = 0,
    /// A block's step was past the greatest and was held to it.
    held: u32 = 0,
    /// Blocks that asked the arena for frames that were not resident, and those frames.
    starved: u32 = 0,
    missing: u32 = 0,
    /// Samples beyond full scale, held to it where a block became the device's words.
    clipped: u32 = 0,
    /// The device's buffer ran empty, and it was prepared over.
    underruns: u32 = 0,
    /// The card's driver suspended the stream: a link with no clock, or a machine that
    /// stood still.
    suspensions: u32 = 0,
    /// Blocks the device had no room for whole, and that were lost.
    no_room: u32 = 0,
    /// Turns that took longer than `config.audio.turn_budget_us`, from the thread's wake to
    /// its report published; and the longest, in microseconds.
    over_budget: u32 = 0,
    turn_us_most: u32 = 0,
    /// Turns made, and their time all told in microseconds: with the count, a turn's mean.
    turns: u32 = 0,
    turn_us_total: u64 = 0,
    /// The jog's replies read by the deck's thread from its own link, a running count: the
    /// screen's INFO shows their rate, the difference between two looks.
    jog_replies: u32 = 0,
    /// Replies the jog's link missed between two read: gaps in their numbers.
    jog_gaps: u32 = 0,
    /// Times the jog's link was found not answering, its node gone or unreadable.
    jog_lost: u32 = 0,
    /// Times the deck's thread opened its jog's node: at its start, and again after it went.
    jog_opens: u32 = 0,
    /// Blocks whose time on the platter fell past the newest reply while it moved: what the
    /// look-back is set by.
    jog_past_newest: u32 = 0,
    /// Holds begun by motion before any touch, and those no touch confirmed.
    holds_by_motion: u32 = 0,
    holds_unconfirmed: u32 = 0,
    /// Provisional let-gos taken back by a touch within the release time.
    letgos_taken_back: u32 = 0,
    /// Frames of a held platter's place given up past the greatest step.
    given_up: u32 = 0,

    /// A cut a command made.
    pub fn cut(self: *Counts, made: deck.Cut) void {
        switch (made) {
            .start => self.starts +%= 1,
            .stop => self.stops +%= 1,
            .replaced => self.replaced +%= 1,
            .jump => self.jumps +%= 1,
        }
    }

    /// What a block found.
    /// What the platter's state machine did that is counted.
    pub fn noted(self: *Counts, what: platter.Noted) void {
        switch (what) {
            .hold_by_motion => self.holds_by_motion +%= 1,
            .hold_unconfirmed => self.holds_unconfirmed +%= 1,
            .letgo_taken_back => self.letgos_taken_back +%= 1,
        }
    }

    pub fn rendered(self: *Counts, r: *const deck.Rendered) void {
        if (r.jumped) self.cut(.jump);
        self.given_up +%= r.given_up;
        self.jog_past_newest +%= @intFromBool(r.past_newest);
        if (r.noted) |what| self.noted(what);
        self.ended +%= @intFromBool(r.ended);
        self.moved +%= @intFromBool(r.made.moved);
        self.held +%= @intFromBool(r.made.held);
        self.starved +%= @intFromBool(r.made.missing != 0);
        self.missing +%= r.made.missing;
    }
};

const testing = std.testing;
const arena_mod = @import("../arena/arena.zig");
const sample = @import("../arena/sample.zig");

/// An arena of 16 pages of 256 frames, one lane: a track of up to 4,096 frames.
const Small = arena_mod.Arena(.{ .pages = 16, .page_bytes = 256 * sample.frame_bytes, .lanes = 1, .max_track_pages = 16, .filling = 1 });
var memory: [Small.memory_bytes]u8 = undefined;

/// The device as a deck's thread would say it after a block: stream 3, 4,096 frames taken
/// at the fifth second, 4,608 written.
const Tracker = @import("../jog/tracker.zig").Tracker;
const idle: Tracker = .{};

fn sent(d: deck.Deck, command: deck.Event) deck.Next {
    return deck.next(d, &idle, command, 0);
}

/// PLAY pressed: an edge of the jog's reply.
const play: deck.Event = .{ .reply = .{ .edges = .{ .play = true }, .ns = 0 } };

const said: Device = .{
    .clock = .{ .stream = 3, .edge_frames = 4096, .edge_ns = 5_000_000_000 },
    .written = 4608,
    .phase = .running,
};

test "a report is 72 bytes" {
    try testing.expectEqual(72, @sizeOf(Report));
}

test "an empty deck's report: no load, no length, stopped, its tempo and the device's clock all the same" {
    var a: Small = undefined;
    a.init(&memory);
    var out: [block.block_frames][2]f32 = undefined;
    const tempo = sent(.{}, .{ .surface = .{ .slider = .{ .ppm = -40_000, .readings = 1 } } }).deck;
    const r = deck.render(Small, &a, &out, tempo, &idle, 0);
    const report = of(&r.deck, .of(&r), said, false);
    try testing.expectEqual(@as(?Loaded, null), report.of);
    try testing.expectEqual(@as(u32, 0), report.frames);
    try testing.expectEqual(Position{ .frame = 0 }, report.at);
    try testing.expectEqual(@as(Step, 0), report.step);
    try testing.expectEqual(deck.Transport.stopped, report.transport);
    try testing.expectEqual(@as(i32, -40_000), report.tempo);
    try testing.expectEqual(said.clock, report.clock);
    try testing.expectEqual(@as(u64, 4608), report.written);
    try testing.expectEqual(Phase.running, report.phase);
}

test "a playing deck's report: its load, its length, where its next block starts and the step the last was made at" {
    var a: Small = undefined;
    a.init(&memory);
    // a track of 3,000 frames, its first page of silence resident: enough for one block
    const ticket = a.take(0, 0, .spare).fresh;
    sample.store(a.bytes(ticket).?, &@as([256][2]i32, @splat(.{ 0, 0 })));
    std.debug.assert(a.publish(ticket) == .done);
    var d = sent(.{}, .{ .command = .{ .load = .{ .of = a.loaded(0), .frames = 3000 } } }).deck;
    d = sent(d, .{ .surface = .{ .slider = .{ .ppm = 100_000, .readings = 1 } } }).deck;
    d = sent(d, play).deck;
    var out: [block.block_frames][2]f32 = undefined;
    const r = deck.render(Small, &a, &out, d, &idle, 0);
    const report = of(&r.deck, .of(&r), said, true);
    try testing.expect(report.touch);
    try testing.expect(!report.tempo_locked and report.slider_caught);
    try testing.expectEqual(@import("platter.zig").Tag.free, report.platter);
    try testing.expectEqual(@as(?Loaded, a.loaded(0)), report.of);
    try testing.expectEqual(@as(u32, 3000), report.frames);
    try testing.expectEqual(deck.stepOf(100_000), report.step);
    try testing.expectEqual(r.made.at, report.at);
    try testing.expectEqual(@as(u32, 140), report.at.frame);
    try testing.expectEqual(deck.Transport.playing, report.transport);
    try testing.expectEqual(@as(i32, 100_000), report.tempo);
    try testing.expectEqual(@as(u8, 0), report.starved);
    // stopped: the step is 0, the tempo still the deck's, the playhead kept
    const paused = deck.render(Small, &a, &out, sent(r.deck, play).deck, &idle, 0);
    const stopped = of(&paused.deck, .of(&paused), said, false);
    try testing.expectEqual(@as(Step, 0), stopped.step);
    try testing.expectEqual(@as(i32, 100_000), stopped.tempo);
    try testing.expectEqual(report.at, stopped.at);
    try testing.expectEqual(deck.Transport.stopped, stopped.transport);
}

test "a deck that missed frames says which stem; the counts take each cut by its kind and what each block found" {
    var a: Small = undefined;
    a.init(&memory);
    // a track of 200 frames with nothing of it resident
    var d = sent(.{}, .{ .command = .{ .load = .{ .of = a.loaded(0), .frames = 200 } } }).deck;
    var counts: Counts = .{};
    const started = sent(d, play);
    counts.cut(started.cut.?);
    d = started.deck;
    var out: [block.block_frames][2]f32 = undefined;
    // the first block: 128 frames asked and none there
    const first = deck.render(Small, &a, &out, d, &idle, 0);
    counts.rendered(&first);
    try testing.expectEqual(@as(u8, 1), of(&first.deck, .of(&first), said, false).starved);
    // the second runs off the track's end, 72 frames in
    const second = deck.render(Small, &a, &out, first.deck, &idle, 0);
    counts.rendered(&second);
    try testing.expectEqual(true, second.ended);
    // played again and paused, then a track loaded over a playing deck
    const again = sent(second.deck, play);
    counts.cut(again.cut.?);
    const paused = sent(again.deck, play);
    counts.cut(paused.cut.?);
    const over = sent(sent(paused.deck, play).deck, .{ .command = .{ .load = .{ .of = a.loaded(0), .frames = 9 } } });
    counts.cut(over.cut.?);
    try testing.expectEqual(Counts{ .starts = 2, .stops = 1, .replaced = 1, .ended = 1, .moved = 0, .held = 0, .starved = 2, .missing = 200 }, counts);
}
