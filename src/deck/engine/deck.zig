//! A deck's state, and the block made of it. The state, an event applied (`next`), a tempo
//! made a step (`stepOf`), a block's step (`step`) and what a block leaves of the deck are
//! zlktr-core's model of a deck (`zlktr_core.deck`), named here at this deck's numbers. What
//! is this program's is `make`: the block read from the arena at the model's step
//! (`block.zig`), and the deck after it. All pure: the state is a value, each function
//! returns the whole of what changed, and nothing here is shared, stored atomically or read
//! from a clock. The deck's thread holds the one `Deck`, and its jog tracker beside it, and
//! nobody else reads them: others read the report made from them (`report.zig`).
//! spec/deck.md and spec/controls.md.
//!
//! The model's cases are core's, beside it. The cases here are of what is heard: the block
//! the arena gives at the model's step.
const std = @import("std");
const config = @import("config");
const core = @import("zlktr_core");
const sinc = core.sinc;
const block = @import("block.zig");
const platter = core.jog.platter;
const tracker = core.jog.tracker;
const Loaded = @import("../arena/arena.zig").Loaded;

const Step = sinc.position.Step;

/// Core's model of a deck at this deck's numbers: a track named by the arena's load, the
/// deck's jog, the arena's rate, the block's frames, the tempo's limit, the scrub's turn,
/// and the resampler's shape both programs play with.
const model = core.deck.Of(.{
    .Loaded = Loaded,
    .jog = @import("../jog/root.zig").jog,
    .rate = config.arena.rate,
    .block_frames = block.block_frames,
    .tempo_limit_ppm = config.deck.tempo_limit_ppm,
    .scrub_turn_frames = config.deck.jog.scrub_turn_frames,
    .loop_hold_ms = config.deck.loop_hold_ms,
    .shape = sinc.shape.shared,
});

/// A deck: its tempo, its settings, its platter's state and its track, if it holds one.
pub const Deck = model.Deck;
/// What a deck that holds a track is: the load, its length, its place, its transport, its
/// cue point and its loop.
pub const Playing = model.Playing;
/// What a deck that holds a track has been asked to do.
pub const Transport = core.deck.model.Transport;
/// A deck's loop: none, its start alone, set, or looping.
pub const Loop = core.deck.model.Loop;
/// The deck as it is shown and reported, and its loop there: Core's, the one definition.
pub const View = model.View;
pub const view = model.view;
pub const LoopView = core.deck.model.LoopView;
/// A change that is heard at once, with no slide: counted.
pub const Cut = core.deck.model.Cut;
/// A track's marks, its stored points and its beat grid in the arena's frames: what the
/// deck's thread holds beside its deck and gives `next` to read.
pub const Marks = core.deck.model.Marks;
/// A deck's track's marks with what the deck has set or cleared since the load: what the
/// deck's thread holds beside its deck and gives `next` to change.
pub const TrackMarks = core.deck.model.TrackMarks;
/// What a deck is given: an event off its ring, or a reply of its jog.
pub const Event = model.Event;
/// The deck after an event, and what the event was that is counted.
pub const Next = model.Next;
/// What a block is to be, as the step gives it: the deck as the block begins, and how the
/// block moves it.
pub const Stepped = model.Stepped;

/// An event applied to a deck (spec/deck.md, "What a deck is sent, and what it reads").
pub const next = model.next;
/// The step of the deck's next block, and the deck as it begins (spec/deck.md, "A block's
/// step"). A deck that is empty or stopped has its step of 0 by this same call.
pub const step = model.step;
/// A tempo, in parts a million of the track's own speed, as a step.
pub const stepOf = model.stepOf;

/// What a block was and what it left.
pub const Rendered = struct {
    /// The deck after the block.
    deck: Deck,
    /// What the block found (`block.make`).
    made: block.Made,
    /// The step the block ended at, as it was held: 0 for a deck that is still.
    step: Step,
    /// The deck ran off an end of its track in this block, and is stopped there.
    ended: bool,
    /// A scrub jumped the playhead at the block's start: a cut.
    jumped: bool = false,
    /// A cut made at the block's start: a jump that waited for its beat taken, or a scan's
    /// skip.
    taken: ?Cut = null,
    /// The frames a held platter ran ahead of the deck past the greatest step, given up.
    given_up: u32 = 0,
    /// The block's time on the platter fell past the newest reply while the platter moved.
    past_newest: bool = false,
    /// What the clock alone moved in the platter's state machine that is counted.
    noted: ?platter.Noted = null,
    /// A held platter's correction in this block's step: what kept the deck on its place.
    correction: Step = 0,
    /// The tracker's answer at the block's time on the platter: its place, in counts in
    /// 2^-16, and its speed.
    platter_at: tracker.At = .{ .place = 0, .speed = 0 },
};

/// Make `out`, the deck's block, from its track in `arena` at the step `stepped`, and say
/// what the deck is after it: where the block left it, a place past the greatest step given
/// up, and an end of the track met (the model's `after`). `deck` is the deck before the
/// step. A hot path, and one path: a deck that is empty or stopped makes its block of
/// silence by this same call.
pub fn make(comptime A: type, arena: *A, out: *[block.block_frames][2]f32, deck: Deck, stepped: Stepped) Rendered {
    const made = switch (stepped.deck.track) {
        .empty => block.make(A, arena, out, null, .{ .frame = 0 }, 0, 0, null, 0),
        .loaded => |now| block.make(A, arena, out, now.of, now.at, stepped.from, stepped.asked, now.loop.played(), now.frames),
    };
    const left = model.after(deck, stepped, .{ .at = made.at, .held = made.held, .ended = made.ended });
    return .{ .deck = left.deck, .made = made, .step = left.step, .ended = left.ended, .jumped = stepped.jumped, .taken = stepped.taken, .given_up = left.given_up, .past_newest = stepped.past_newest, .noted = stepped.noted, .correction = stepped.correction, .platter_at = stepped.platter_at };
}

const testing = std.testing;
const Position = sinc.position.Position;
const unit = sinc.position.unit;
const command = @import("command.zig");
const Tracker = @import("../jog/root.zig").Tracker;
const deck_limits = &@import("../jog/root.zig").limits;

/// A block as the deck's thread makes it: the step, then the making.
fn render(comptime A: type, arena: *A, out: *[block.block_frames][2]f32, deck: Deck, jog_: *const Tracker, limits: *const platter.Limits, wake_ns: u64) Rendered {
    return make(A, arena, out, deck, step(deck, jog_, limits, wake_ns));
}

const arena_mod = @import("../arena/arena.zig");
const sample = @import("../arena/sample.zig");
const Sample = tracker.Sample;

/// An arena of 64 pages of 256 frames, for two lanes.
const Small = arena_mod.Arena(.{ .pages = 64, .page_bytes = 256 * sample.frame_bytes, .lanes = 2, .max_track_pages = 64, .filling = 2 });
const page_frames = 256;
var memory: [Small.memory_bytes]u8 = undefined;

const track_frames = 4096;

/// A block's time, in nanoseconds: 128 frames at 44,100 a second.
const block_ns: u64 = block.block_frames * std.time.ns_per_s / config.arena.rate;
const ms = std.time.ns_per_ms;

/// A jog never heard: the tracker of a link that has not answered.
const idle: Tracker = .{};

/// `next` for a track with no marks: each call's marks are its own.
fn nextBare(deck: Deck, jog_: *const Tracker, platter_limits: *const platter.Limits, event: Event, wake_ns: u64) Next {
    var no_marks: TrackMarks = .{};
    return next(deck, &no_marks, jog_, platter_limits, event, wake_ns);
}

/// A track whose every sample says which frame it is: frame i is (i, -i), in words.
fn counting() [track_frames][2]i32 {
    @setEvalBranchQuota(10 * track_frames);
    var track: [track_frames][2]i32 = undefined;
    for (&track, 0..) |*f, i| f.* = .{ @intCast(i), -@as(i32, @intCast(i)) };
    return track;
}

/// What the loader does: the whole track placed in lane 0.
fn place(a: *Small, track: []const [2]i32) void {
    _ = a.reserve(0, @intCast(track.len / page_frames));
    var page: u32 = 0;
    while (page < track.len / page_frames) : (page += 1) {
        const ticket = a.take(0, page).fresh;
        sample.store(a.bytes(ticket).?, track[page * page_frames ..][0..page_frames]);
        std.debug.assert(a.publish(ticket) == .done);
    }
}

/// The frame a sample of the counting track says it is.
fn frameOf(heard: [2]f32) i32 {
    return @intFromFloat(@round(heard[0] / sample.scale));
}

fn command_(deck: Deck, sent: command.Command) Next {
    return nextBare(deck, &idle, deck_limits, .{ .command = sent }, 0);
}

fn loadedDeck(a: *Small) Deck {
    return command_(.{}, .{ .load = .{ .of = a.loaded(0), .frames = track_frames } }).deck;
}

/// PLAY pressed, as an edge of the jog's reply.
fn play(deck: Deck) Next {
    return nextBare(deck, &idle, deck_limits, .{ .reply = .{ .pressed = .{ .play = true }, .ns = 0 } }, 0);
}

/// CUE pressed, as an edge of the jog's reply.
fn cueDown(deck: Deck) Next {
    return nextBare(deck, &idle, deck_limits, .{ .reply = .{ .pressed = .{ .cue = true }, .ns = 0 } }, 0);
}

/// The deck rendered `n` blocks with no jog, and what the last one said.
fn renderBlocks(a: *Small, deck: *Deck, n: usize) Rendered {
    var out: [block.block_frames][2]f32 = undefined;
    var last: Rendered = undefined;
    for (0..n) |_| {
        last = render(Small, a, &out, deck.*, &idle, deck_limits, 0);
        deck.* = last.deck;
    }
    return last;
}

test "an empty deck and a stopped deck make silence by the same call, and a stopped deck's playhead stays" {
    var a: Small = undefined;
    a.init(&memory);
    const track = counting();
    place(&a, &track);
    var out: [block.block_frames][2]f32 = undefined;
    out[5] = .{ 1, 1 };
    const none = render(Small, &a, &out, .{}, &idle, deck_limits, 0);
    for (out) |frame| try testing.expectEqual([2]f32{ 0, 0 }, frame);
    try testing.expect(none.deck.track == .empty);
    try testing.expectEqual(@as(Step, 0), none.step);
    var deck = loadedDeck(&a);
    deck.track.loaded.at = .{ .frame = 300, .part = 77 };
    out[5] = .{ 1, 1 };
    const stopped = render(Small, &a, &out, deck, &idle, deck_limits, 0);
    for (out) |frame| try testing.expectEqual([2]f32{ 0, 0 }, frame);
    try testing.expectEqual(deck, stopped.deck);
    try testing.expect(stopped.made.still);
    try testing.expectEqual(@as(u32, 0), stopped.made.missing);
}

test "a playing deck at a tempo of 0 plays its track's frames as they are, block after block; paused and played again it goes on from there" {
    var a: Small = undefined;
    a.init(&memory);
    const track = counting();
    place(&a, &track);
    var deck = play(loadedDeck(&a)).deck;
    var out: [block.block_frames][2]f32 = undefined;
    var expected: i32 = 0;
    for (0..3) |_| {
        const made = render(Small, &a, &out, deck, &idle, deck_limits, 0);
        for (out) |frame| {
            try testing.expectEqual(expected, frameOf(frame));
            expected += 1;
        }
        deck = made.deck;
    }
    deck = play(deck).deck;
    _ = render(Small, &a, &out, deck, &idle, deck_limits, 0);
    deck = play(deck).deck;
    _ = render(Small, &a, &out, deck, &idle, deck_limits, 0);
    try testing.expectEqual(expected, frameOf(out[0]));
}

test "a deck whose lane was unloaded under it plays silence, counted, and its playhead still moves" {
    var a: Small = undefined;
    a.init(&memory);
    const track = counting();
    place(&a, &track);
    const deck = play(loadedDeck(&a)).deck;
    a.release(0);
    var out: [block.block_frames][2]f32 = undefined;
    const made = render(Small, &a, &out, deck, &idle, deck_limits, 0);
    for (out) |frame| try testing.expectEqual([2]f32{ 0, 0 }, frame);
    try testing.expectEqual(@as(u32, block.block_frames), made.made.missing);
    try testing.expectEqual(Position{ .frame = block.block_frames }, made.deck.track.loaded.at);
}

test "a deck braked to nothing by PLAY again is still: its blocks are silence by rule, and its place is kept" {
    var a: Small = undefined;
    a.init(&memory);
    const track = counting();
    place(&a, &track);
    var deck = play(nextBare(loadedDeck(&a), &idle, deck_limits, .{ .command = .{ .brake_ms = 50 } }, 0).deck).deck;
    _ = renderBlocks(&a, &deck, 2);
    deck = play(deck).deck;
    // the brake's line, a block at a time, down to a step of nothing
    var blocks: u32 = 0;
    while (renderBlocks(&a, &deck, 1).step != 0) : (blocks += 1) try testing.expect(blocks < 100);
    const at = deck.track.loaded.at;
    const still = renderBlocks(&a, &deck, 3);
    try testing.expect(still.made.still);
    try testing.expectEqual(at, still.deck.track.loaded.at);
}

/// A hand at the jog: the replies it makes, each through the deck's tracker and applied to
/// the deck, as the deck's thread does.
const Hand = struct {
    jog: Tracker = .{},
    raw: u16 = 1000,
    seq: u32 = 0,
    touch: bool = false,
    /// The period the last reply carried: a reply that changes only the touch carries it
    /// still, as the jog's microcontroller does.
    period: ?u16 = null,

    /// A reply at `ns`, the count moved by `moved` with the period `period`.
    fn reply(h: *Hand, deck: *Deck, ns: u64, moved: i32, period: ?u16) void {
        h.raw = @bitCast(@as(i16, @bitCast(h.raw)) +% @as(i16, @intCast(moved)));
        h.period = period;
        const r: Sample = .{ .down = moved < 0, .touch = h.touch, .count = h.raw, .period = period };
        const edges = h.jog.feed(r, .from(ns), h.seq);
        h.seq +%= 1;
        deck.* = nextBare(deck.*, &h.jog, deck_limits, .{ .reply = .{ .edges = edges, .ns = ns } }, ns).deck;
    }

    /// The touch put on or taken off, at `ns`, the count where it is and the period as it was.
    fn press(h: *Hand, deck: *Deck, ns: u64, on: bool) void {
        h.touch = on;
        h.reply(deck, ns, 0, h.period);
    }

    /// One block made at `ns`.
    fn block_(h: *Hand, a: *Small, deck: *Deck, ns: u64) Rendered {
        var out: [block.block_frames][2]f32 = undefined;
        const r = render(Small, a, &out, deck.*, &h.jog, deck_limits, ns);
        deck.* = r.deck;
        return r;
    }
};

/// The jog's period for a speed of `thousandths` of the record's: 289.35 / speed.
fn periodFor(thousandths: u32) u16 {
    return @intCast(289_352 / thousandths);
}

/// A track long enough for a hand to scratch on: lane 0, its 64 pages, a level that would be
/// heard.
fn longTrack(a: *Small) Deck {
    a.init(&memory);
    var page: u32 = 0;
    const level: [page_frames][2]i32 = @splat(.{ 1000, 1000 });
    _ = a.reserve(0, 64);
    while (page < 64) : (page += 1) {
        const ticket = a.take(0, page).fresh;
        sample.store(a.bytes(ticket).?, &level);
        std.debug.assert(a.publish(ticket) == .done);
    }
    return command_(.{}, .{ .load = .{ .of = a.loaded(0), .frames = 64 * page_frames } }).deck;
}

/// The hand starts: its first reply heard, at count 1000, at `ns`.
fn handAt(deck: *Deck, ns: u64) Hand {
    var h: Hand = .{};
    h.reply(deck, ns, 0, null);
    return h;
}

test "a resting hand rocking the count within the band: every block is silence by rule" {
    var a: Small = undefined;
    var deck = longTrack(&a);
    deck.track.loaded.at = .{ .frame = 5000 };
    var h = handAt(&deck, 0);
    h.press(&deck, 1 * ms, true);
    var t: u64 = 1 * ms;
    var wake: u64 = 4 * ms;
    const rock = [_]i32{ 3, 5, -2, 4, -6, -3, 2, 1, -4 };
    for (0..400) |n| {
        t += 3 * ms;
        while (wake < t) : (wake += block_ns) {
            const r = h.block_(&a, &deck, wake);
            try testing.expect(r.made.still);
        }
        h.reply(&deck, t, rock[n % rock.len], null);
    }
}

test "a platter under the hand stopped dead from 5.6 times the record's speed: the first block that knows of the stop is silence by rule, and so is every block while the hand rests there" {
    for ([_]u32{ 1, 10 }) |cadence_ms| {
        var a: Small = undefined;
        var deck = longTrack(&a);
        deck.track.loaded.at = .{ .frame = 1000 };
        var h = handAt(&deck, 0);
        h.press(&deck, 1 * ms, true);
        var t: u64 = 1 * ms;
        var wake: u64 = 4 * ms;
        // 20 counts a millisecond, 5.56 times the record's speed, the period from that rate
        const each: i32 = @intCast(20 * cadence_ms);
        var heard = false;
        for (0..@divTrunc(60, cadence_ms)) |_| {
            t += @as(u64, cadence_ms) * ms;
            while (wake < t) : (wake += block_ns) heard = !h.block_(&a, &deck, wake).made.still or heard;
            h.reply(&deck, t, each, periodFor(5556));
        }
        // the platter was heard while it turned
        try testing.expect(heard);
        // the hand stops it dead: the next reply has the count where it was and no period
        t += @as(u64, cadence_ms) * ms;
        while (wake < t) : (wake += block_ns) _ = h.block_(&a, &deck, wake);
        h.reply(&deck, t, 0, null);
        // the first block that knows of it, and each after with the hand still on it
        for (0..31) |_| {
            const r = h.block_(&a, &deck, wake);
            wake += block_ns;
            try testing.expect(r.made.still);
        }
    }
}

test "a load and PLAY during a hold: the motor starts underneath and nothing is heard, each block silence by rule" {
    var a: Small = undefined;
    var deck = longTrack(&a);
    deck.track.loaded.at = .{ .frame = 4000 };
    var h = handAt(&deck, 0);
    h.press(&deck, 1 * ms, true);
    deck = nextBare(deck, &h.jog, deck_limits, .{ .command = .{ .load = .{ .of = a.loaded(0), .frames = 64 * page_frames } } }, 2 * ms).deck;
    // PLAY under the hand: the motor rises, but the deck is the platter's, still
    deck = play(deck).deck;
    var wake: u64 = 4 * ms;
    for (0..10) |_| {
        const r = h.block_(&a, &deck, wake);
        wake += block_ns;
        try testing.expect(r.made.still);
    }
    try testing.expectEqual(unit, deck.track.loaded.motor);
}

test "CUE on a playing deck: the next block is silence, on the cue point" {
    var a: Small = undefined;
    a.init(&memory);
    place(&a, &counting());
    var deck = play(loadedDeck(&a)).deck;
    _ = renderBlocks(&a, &deck, 4);
    deck = cueDown(deck).deck;
    // the block after is on the cue point: nothing slides from the speed it had
    var out: [block.block_frames][2]f32 = undefined;
    out[5] = .{ 1, 1 };
    const r = render(Small, &a, &out, deck, &idle, deck_limits, 0);
    for (out) |f| try testing.expectEqual([2]f32{ 0, 0 }, f);
    try testing.expectEqual(Position{ .frame = 0 }, r.deck.track.loaded.at);
}
