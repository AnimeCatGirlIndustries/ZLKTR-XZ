//! A deck's state, and the three things done to it: a command applied (`next`), a tempo
//! made a step (`stepOf`), and a block made of it (`render`). All pure: the state is a
//! value, each function returns the whole of what changed, and nothing here is shared,
//! stored atomically or read from a clock. The deck's thread holds the one `Deck`, and
//! nobody else reads it: others read the report made from it (`report.zig`).
//!
//! A state is a union (zlktr-core's review, R4 and R15): a deck is empty or holds a track,
//! and only a deck that holds one has a position, a length and a transport. The position
//! is a fact and not a case: "at its end" is found by comparing.
//!
//! Every edge of the transport is a cut on the frame: a start begins at its speed and its
//! level, a stop ends there, and nothing shapes the sound that was not asked for (xzii
//! docs/components/deck/spec/audio.md, Decisions; Colin, 2026-11-23, of a cue: "no ramp,
//! if something is a cue, it starts playing from there"). So every block here is made at
//! one step, the same at its start and its end: a step that moves in a line inside a block
//! is the wheel's and a brake's, and arrives with them.
const std = @import("std");
const config = @import("../config.zig");
const sinc = @import("../sinc/root.zig");
const block = @import("block.zig");
const command = @import("command.zig");

const Position = sinc.position.Position;
const Step = sinc.position.Step;
const Command = command.Command;

/// What a deck that holds a track is doing. One union for the report, the screen and, when
/// it has a reader, the timing report (R4). A case is here when something makes it: a deck
/// held sounding by a button arrives with CUE.
pub const Transport = union(enum) {
    /// Still, the playhead kept.
    stopped,
    playing,
};

/// A track on a deck: what a block is made from. The hot part, read every block.
pub const Playing = struct {
    /// The set's stems: `config.deck.stems` of them, one for a stereo file.
    stems: [config.deck.stems]block.Stem,
    /// The set's length, in the arena's frames.
    frames: u32,
    /// Where the next block starts. The block's own answer, always (`block.Made.at`): the
    /// deck works out no position of its own.
    at: Position,
    transport: Transport,
};

pub const Track = union(enum) {
    empty,
    loaded: Playing,
};

pub const Deck = struct {
    /// The tempo last sent, in parts a million: the deck's, whatever it holds.
    tempo: i32 = 0,
    track: Track = .empty,
};

comptime {
    // the whole of what a deck's thread reads of its deck every block
    std.debug.assert(@sizeOf(Deck) <= 64);
}

/// The step of a tempo: the track's own step and the tempo's part of it, in whole numbers.
/// A tempo is held to `config.deck.tempo_limit_ppm` either way first, so the arithmetic
/// has a bound whatever was sent. A tempo of 0 is exactly `sinc.position.unit`: a deck at
/// that step from a whole frame plays its track's frames as they are, with no filter.
///
/// The one place a deck's speed is made. It is a sum, and the slider's part is the whole
/// of it today: the wheel's and a followed clock's are added terms, each exactly nothing
/// when it is not acting.
pub fn stepOf(tempo_ppm: i32) Step {
    const limit: i64 = config.deck.tempo_limit_ppm;
    const ppm = std.math.clamp(@as(i64, tempo_ppm), -limit, limit);
    return sinc.position.unit + @divTrunc(sinc.position.unit * ppm, 1_000_000);
}

/// A cut a command made in what is heard: for the deck's thread to count (Colin,
/// 2026-11-23, of the click a hard cut can leave: cuts stay exact, are counted, and a
/// filter is added only where one is heard on the unit).
pub const Cut = enum {
    /// A stopped deck began to play.
    start,
    /// A playing deck was stopped.
    stop,
    /// A playing deck's track was taken from under it: by a load, or an unload.
    replaced,
};

pub const Next = struct {
    deck: Deck,
    cut: ?Cut = null,
};

/// One command applied. What it returns is the whole of what changed.
///
/// | Command | With the deck | Does |
/// | `load` | any | holds the track from its first frame, stopped |
/// | `unload` | any | holds nothing |
/// | `press` PLAY | stopped | plays from the playhead |
/// | `press` PLAY | playing | stops, the playhead kept |
/// | `press` | empty | nothing |
/// | `tempo` | any | the deck's tempo from the next block |
pub fn next(deck: Deck, sent: Command) Next {
    const sounding = switch (deck.track) {
        .empty => false,
        .loaded => |playing| playing.transport == .playing,
    };
    switch (sent) {
        .load => |load| return .{
            .deck = .{ .tempo = deck.tempo, .track = .{ .loaded = .{
                .stems = @splat(.{ .of = load.of }),
                .frames = load.frames,
                .at = .{ .frame = 0 },
                .transport = .stopped,
            } } },
            .cut = if (sounding) .replaced else null,
        },
        .unload => return .{
            .deck = .{ .tempo = deck.tempo, .track = .empty },
            .cut = if (sounding) .replaced else null,
        },
        .press => |button| switch (button) {
            .play => switch (deck.track) {
                .empty => return .{ .deck = deck },
                .loaded => |playing| {
                    var to = playing;
                    to.transport = if (sounding) .stopped else .playing;
                    return .{
                        .deck = .{ .tempo = deck.tempo, .track = .{ .loaded = to } },
                        .cut = if (sounding) .stop else .start,
                    };
                },
            },
        },
        .tempo => |ppm| return .{ .deck = .{ .tempo = ppm, .track = deck.track } },
    }
}

/// What a block was and what it left.
pub const Rendered = struct {
    /// The deck after the block.
    deck: Deck,
    /// What the block found (`block.make`).
    made: block.Made,
    /// The step the block was made at, as it was held: 0 for a deck that is not playing.
    step: Step,
    /// A playing deck ran off an end of its track in this block, and is stopped there.
    ended: bool,
};

/// Make `out`, the deck's block, from its track in `arena`, and say what the deck is after
/// it. A hot path, and one path: a deck that is empty or stopped makes its block of
/// silence by this same call, at a step of 0 with its position held.
pub fn render(comptime A: type, arena: *A, out: *[block.block_frames][2]f32, deck: Deck) Rendered {
    switch (deck.track) {
        .empty => {
            // no stem: silence, and nothing is read
            const made = block.make(A, arena, out, &.{}, 0, .{ .frame = 0 }, 0, 0, null, 0);
            return .{ .deck = deck, .made = made, .step = 0, .ended = false };
        },
        .loaded => |playing| {
            const was_playing = playing.transport == .playing;
            const step: Step = if (was_playing) sinc.resample.held(stepOf(deck.tempo)) else 0;
            // one step for the whole block: an edge of the transport is a cut
            const made = block.make(A, arena, out, &playing.stems, 0, playing.at, step, step, null, playing.frames);
            var after = playing;
            after.at = made.at;
            const ended = was_playing and made.ended;
            if (ended) after.transport = .stopped;
            return .{
                .deck = .{ .tempo = deck.tempo, .track = .{ .loaded = after } },
                .made = made,
                .step = step,
                .ended = ended,
            };
        },
    }
}

const testing = std.testing;
const arena_mod = @import("../arena/arena.zig");
const sample = @import("../arena/sample.zig");
const unit = sinc.position.unit;

/// An arena of 64 pages of 256 frames, for two lanes.
const Small = arena_mod.Arena(.{ .pages = 64, .page_bytes = 256 * sample.frame_bytes, .lanes = 2, .max_track_pages = 64, .filling = 2 });
const page_frames = 256;
var memory: [Small.memory_bytes]u8 = undefined;

const track_frames = 4096;

/// A track whose every sample says which frame it is: frame i is (i, -i), in words.
fn counting() [track_frames][2]i32 {
    @setEvalBranchQuota(10 * track_frames);
    var track: [track_frames][2]i32 = undefined;
    for (&track, 0..) |*f, i| f.* = .{ @intCast(i), -@as(i32, @intCast(i)) };
    return track;
}

/// What the loader does: the whole track placed in lane 0.
fn place(a: *Small, track: []const [2]i32) void {
    var page: u32 = 0;
    while (page < track.len / page_frames) : (page += 1) {
        const ticket = a.take(0, page, .spare).fresh;
        sample.store(a.bytes(ticket).?, track[page * page_frames ..][0..page_frames]);
        std.debug.assert(a.publish(ticket) == .done);
    }
}

/// The frame a sample of the counting track says it is.
fn frameOf(heard: [2]f32) i32 {
    return @intFromFloat(@round(heard[0] / sample.scale));
}

fn loadedDeck(a: *Small) Deck {
    return next(.{}, .{ .load = .{ .of = a.loaded(0), .frames = track_frames } }).deck;
}

test "a tempo of 0 is exactly the track's own step; a tempo is its part in a million; one past the limit is held to it" {
    try testing.expectEqual(unit, stepOf(0));
    // a tenth up and a tenth down: the slider's range
    try testing.expectEqual(unit + @divTrunc(unit, 10), stepOf(100_000));
    try testing.expectEqual(unit - @divTrunc(unit, 10), stepOf(-100_000));
    // one part in a million is 4,294 parts of a step's 2^32, rounded towards the track's own
    try testing.expectEqual(unit + 4_294, stepOf(1));
    try testing.expectEqual(unit - 4_294, stepOf(-1));
    // the limit is the whole of the track's speed either way: stopped, and twice
    try testing.expectEqual(1_000_000, config.deck.tempo_limit_ppm);
    try testing.expectEqual(@as(Step, 0), stepOf(-1_000_000));
    try testing.expectEqual(2 * unit, stepOf(1_000_000));
    // anything an i32 can hold is held to it: nothing overflows
    try testing.expectEqual(2 * unit, stepOf(std.math.maxInt(i32)));
    try testing.expectEqual(@as(Step, 0), stepOf(std.math.minInt(i32)));
}

test "a load holds the track from its first frame, stopped, at the deck's tempo; an unload holds nothing" {
    var a: Small = undefined;
    a.init(&memory);
    const of = a.loaded(0);
    // the tempo was sent before any track: it is the deck's
    const empty = next(.{}, .{ .tempo = 30_000 });
    try testing.expectEqual(Deck{ .tempo = 30_000, .track = .empty }, empty.deck);
    try testing.expectEqual(@as(?Cut, null), empty.cut);
    const loaded = next(empty.deck, .{ .load = .{ .of = of, .frames = 1234 } });
    try testing.expectEqual(@as(?Cut, null), loaded.cut);
    try testing.expectEqual(@as(i32, 30_000), loaded.deck.tempo);
    const playing = loaded.deck.track.loaded;
    try testing.expectEqual(of, playing.stems[0].of);
    try testing.expectEqual(@as(f32, 1), playing.stems[0].level);
    try testing.expectEqual(@as(u32, 1234), playing.frames);
    try testing.expectEqual(Position{ .frame = 0 }, playing.at);
    try testing.expectEqual(Transport.stopped, playing.transport);
    // unloaded while stopped: nothing was heard, so nothing was cut
    const unloaded = next(loaded.deck, .unload);
    try testing.expectEqual(Deck{ .tempo = 30_000, .track = .empty }, unloaded.deck);
    try testing.expectEqual(@as(?Cut, null), unloaded.cut);
}

test "PLAY plays a stopped deck from its playhead; PLAY again pauses it there; on an empty deck it does nothing" {
    var a: Small = undefined;
    a.init(&memory);
    var deck = loadedDeck(&a);
    deck.track.loaded.at = .{ .frame = 700, .part = 9 };
    // stopped: plays, and the start is a cut
    const started = next(deck, .{ .press = .play });
    try testing.expectEqual(Transport.playing, started.deck.track.loaded.transport);
    try testing.expectEqual(Position{ .frame = 700, .part = 9 }, started.deck.track.loaded.at);
    try testing.expectEqual(@as(?Cut, .start), started.cut);
    // playing: stops, the playhead kept
    const paused = next(started.deck, .{ .press = .play });
    try testing.expectEqual(Transport.stopped, paused.deck.track.loaded.transport);
    try testing.expectEqual(Position{ .frame = 700, .part = 9 }, paused.deck.track.loaded.at);
    try testing.expectEqual(@as(?Cut, .stop), paused.cut);
    // and plays again from there
    try testing.expectEqual(Transport.playing, next(paused.deck, .{ .press = .play }).deck.track.loaded.transport);
    // an empty deck
    const nothing = next(.{ .tempo = 5 }, .{ .press = .play });
    try testing.expectEqual(Deck{ .tempo = 5, .track = .empty }, nothing.deck);
    try testing.expectEqual(@as(?Cut, null), nothing.cut);
}

test "a tempo is the deck's from when it is sent and changes nothing else; a track taken from a playing deck is a cut" {
    var a: Small = undefined;
    a.init(&memory);
    const playing = next(loadedDeck(&a), .{ .press = .play }).deck;
    const faster = next(playing, .{ .tempo = 80_000 });
    try testing.expectEqual(@as(i32, 80_000), faster.deck.tempo);
    try testing.expectEqual(playing.track, faster.deck.track);
    try testing.expectEqual(@as(?Cut, null), faster.cut);
    // another track loaded over the one that sounds, and the one that sounds unloaded
    const over = next(faster.deck, .{ .load = .{ .of = a.loaded(1), .frames = 99 } });
    try testing.expectEqual(@as(?Cut, .replaced), over.cut);
    try testing.expectEqual(Transport.stopped, over.deck.track.loaded.transport);
    try testing.expectEqual(@as(i32, 80_000), over.deck.tempo);
    try testing.expectEqual(@as(?Cut, .replaced), next(faster.deck, .unload).cut);
}

test "an empty deck and a stopped deck make silence by the same call, and a stopped deck's playhead stays" {
    var a: Small = undefined;
    a.init(&memory);
    const track = counting();
    place(&a, &track);
    var out: [block.block_frames][2]f32 = undefined;
    // empty
    out[5] = .{ 1, 1 };
    const none = render(Small, &a, &out, .{ .tempo = 12 });
    for (out) |frame| try testing.expectEqual([2]f32{ 0, 0 }, frame);
    try testing.expectEqual(Deck{ .tempo = 12, .track = .empty }, none.deck);
    try testing.expectEqual(@as(Step, 0), none.step);
    try testing.expectEqual(false, none.ended);
    try testing.expectEqual(@as(u32, 0), none.made.missing);
    // stopped, at a place between two frames: silence, the place kept, nothing read
    var deck = loadedDeck(&a);
    deck.track.loaded.at = .{ .frame = 300, .part = 77 };
    out[5] = .{ 1, 1 };
    const stopped = render(Small, &a, &out, deck);
    for (out) |frame| try testing.expectEqual([2]f32{ 0, 0 }, frame);
    try testing.expectEqual(deck, stopped.deck);
    try testing.expectEqual(@as(Step, 0), stopped.step);
    try testing.expectEqual(true, stopped.made.still);
    try testing.expectEqual(@as(u32, 0), stopped.made.missing);
}

test "a playing deck at a tempo of 0 plays its track's frames as they are, block after block, from the frame PLAY was pressed at" {
    var a: Small = undefined;
    a.init(&memory);
    const track = counting();
    place(&a, &track);
    var deck = next(loadedDeck(&a), .{ .press = .play }).deck;
    var out: [block.block_frames][2]f32 = undefined;
    // the start is a cut: the first block's first frame is the track's first, at its level
    var expected: i32 = 0;
    for (0..3) |_| {
        const made = render(Small, &a, &out, deck);
        for (out) |frame| {
            try testing.expectEqual(expected, frameOf(frame));
            try testing.expectEqual(@as(f32, @floatFromInt(-expected)) * sample.scale, frame[1]);
            expected += 1;
        }
        try testing.expectEqual(unit, made.step);
        try testing.expectEqual(Position{ .frame = @intCast(expected) }, made.deck.track.loaded.at);
        try testing.expectEqual(@as(u32, 0), made.made.missing);
        deck = made.deck;
    }
    // paused: silence, the playhead where the last block left it; played again: on from there
    deck = next(deck, .{ .press = .play }).deck;
    const paused = render(Small, &a, &out, deck);
    for (out) |frame| try testing.expectEqual([2]f32{ 0, 0 }, frame);
    try testing.expectEqual(Position{ .frame = 384 }, paused.deck.track.loaded.at);
    deck = next(paused.deck, .{ .press = .play }).deck;
    _ = render(Small, &a, &out, deck);
    try testing.expectEqual(@as(i32, 384), frameOf(out[0]));
    try testing.expectEqual(@as(i32, 511), frameOf(out[block.block_frames - 1]));
}

test "a tempo moves the playhead by its step a frame: a tenth up, a block is 140.8 of the track's frames" {
    var a: Small = undefined;
    a.init(&memory);
    const track = counting();
    place(&a, &track);
    var deck = next(loadedDeck(&a), .{ .press = .play }).deck;
    deck.track.loaded.at = .{ .frame = 1000 };
    deck = next(deck, .{ .tempo = 100_000 }).deck;
    var out: [block.block_frames][2]f32 = undefined;
    const up = render(Small, &a, &out, deck);
    try testing.expectEqual(stepOf(100_000), up.step);
    try testing.expectEqual(Position.of((@as(u64, 1000) << 32) + block.block_frames * @as(u64, @intCast(stepOf(100_000)))), up.deck.track.loaded.at);
    try testing.expectEqual(@as(u32, 1140), up.deck.track.loaded.at.frame);
    // a tenth down from the same place: 115.2 frames
    deck = next(deck, .{ .tempo = -100_000 }).deck;
    const down = render(Small, &a, &out, deck);
    try testing.expectEqual(@as(u32, 1115), down.deck.track.loaded.at.frame);
    // the tempo's change took nothing else with it: still playing
    try testing.expectEqual(Transport.playing, down.deck.track.loaded.transport);
    try testing.expectEqual(false, down.ended);
}

test "a deck that plays off its track's end is stopped there and says so once; PLAY at the end stays at the end" {
    var a: Small = undefined;
    a.init(&memory);
    const track = counting();
    place(&a, &track);
    var deck = next(loadedDeck(&a), .{ .press = .play }).deck;
    deck.track.loaded.at = .{ .frame = track_frames - 26 };
    var out: [block.block_frames][2]f32 = undefined;
    const last = render(Small, &a, &out, deck);
    // 26 frames of the track, then silence
    try testing.expectEqual(@as(u32, 26), last.made.made);
    try testing.expectEqual(@as(i32, track_frames - 1), frameOf(out[25]));
    for (out[26..]) |frame| try testing.expectEqual([2]f32{ 0, 0 }, frame);
    try testing.expectEqual(true, last.ended);
    try testing.expectEqual(Transport.stopped, last.deck.track.loaded.transport);
    try testing.expectEqual(Position{ .frame = track_frames }, last.deck.track.loaded.at);
    // stopped at the end: silence, and no second end
    const rest = render(Small, &a, &out, last.deck);
    try testing.expectEqual(false, rest.ended);
    try testing.expectEqual(last.deck, rest.deck);
    // PLAY there: the block has nothing to make, and the deck is stopped at the end again
    const again = render(Small, &a, &out, next(last.deck, .{ .press = .play }).deck);
    for (out) |frame| try testing.expectEqual([2]f32{ 0, 0 }, frame);
    try testing.expectEqual(true, again.ended);
    try testing.expectEqual(last.deck, again.deck);
}

test "a deck whose lane was unloaded under it plays silence, counted, and its playhead still moves" {
    var a: Small = undefined;
    a.init(&memory);
    const track = counting();
    place(&a, &track);
    const deck = next(loadedDeck(&a), .{ .press = .play }).deck;
    // the disk thread lets the lane go; the deck has not been told
    a.release(0);
    var out: [block.block_frames][2]f32 = undefined;
    const made = render(Small, &a, &out, deck);
    for (out) |frame| try testing.expectEqual([2]f32{ 0, 0 }, frame);
    try testing.expectEqual(@as(u32, block.block_frames), made.made.missing);
    try testing.expectEqual(@as(u8, 1), made.made.starved);
    try testing.expectEqual(Position{ .frame = block.block_frames }, made.deck.track.loaded.at);
}
