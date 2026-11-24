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
//! The speed a block is made at moves as a record's does. What the deck's own motor wants
//! is the tempo's step while it plays and nothing while it is stopped, and the step goes
//! there over the brake or start time a level of the deck's (`Vinyl`), or at once when
//! that is 0: an exact cut (Colin, 2026-11-23: a cue "starts playing from there"; a cut
//! stays exact, "count them, decide by ear"). The jog wheel acts on it as the surface says
//! (`command.Meaning`): a held platter is the position itself, the rim bends the step, and
//! SHIFT with the wheel scrubs. Each block's step runs in a straight line from the last
//! block's to its own (the sinc engine's line across a block), so a hand and a brake are
//! heard as a slide, not as a stair of pitch.
const std = @import("std");
const config = @import("../config.zig");
const sinc = @import("../sinc/root.zig");
const block = @import("block.zig");
const command = @import("command.zig");

const Position = sinc.position.Position;
const Step = sinc.position.Step;
const unit = sinc.position.unit;
const Command = command.Command;

/// What a deck that holds a track has been asked to do. One union for the report, the
/// screen and, when it has a reader, the timing report (R4). A deck asked to stop may still
/// sound while its brake runs: what is heard is the step, not the transport.
pub const Transport = union(enum) {
    /// Still, the playhead kept: the motor wants no speed.
    stopped,
    /// The motor wants the tempo's step.
    playing,
};

/// A track on a deck: what a block is made from. The hot part, read every block.
pub const Playing = struct {
    /// The set's stems: `config.deck.stems` of them, one for a stereo file.
    stems: [config.deck.stems]block.Stem,
    /// The set's length, in the arena's frames.
    frames: u32,
    /// Where the next block starts. The block's own answer, always (`block.Made.at`), or a
    /// jump the wheel asked for: the deck works out no position of its own.
    at: Position,
    transport: Transport,
    /// The step the deck's motor is at: going to the tempo's step, or to nothing, over the
    /// start or brake time. What a platter let go resumes from.
    motor: Step = 0,
    /// The step the last block ended at: where the next block's line begins, when it slides.
    step: Step = 0,
    /// The last block's step was moved by the wheel or the motor's brake or start: the next
    /// block slides on from it, even if nothing moves it any more, so that what was moving
    /// comes back in a line and not in a jump.
    slid: bool = false,
};

pub const Track = union(enum) {
    empty,
    loaded: Playing,
};

/// The jog wheel as the deck knows it: its last count, what its movement means now with
/// what that meaning keeps, and the two things that outlive a meaning, CDJ's built-up
/// speed and the nudge's window as it empties.
pub const Wheel = struct {
    /// The count the last jog command carried, once one has.
    count: ?u16 = null,
    hand: Hand = .free,
    /// The counts CDJ's wheel has turned since the last `unbend` or load, summed and held
    /// to what makes the tempo's limit: the speed it has built up.
    bent: i32 = 0,
    nudge: Nudge = .{},
};

/// What the wheel's movement means now (`command.Meaning`), and what each meaning keeps:
/// nothing is read in a meaning it does not belong to. Each meaning starts afresh when it
/// is entered (`next`).
pub const Hand = union(command.Meaning) {
    free,
    hold: Held,
    /// The counts the rim moved since the last block.
    nudge: i32,
    /// The counts the top turned since the last block: while not 0 the wheel moves the speed.
    cdj: i32,
    scrub,
};

/// A held platter: where it took the track, and the counts moved since, summed whole, so
/// that the place it gives is exact and never drifts.
pub const Held = struct {
    anchor: u64,
    held: i32 = 0,
    /// `held` as the last block found it: what the platter moved since is its speed.
    seen: i32 = 0,
};

/// The counts a nudging rim moved in each of the last `config.deck.jog.nudge_window_blocks`
/// blocks, and their sum: the rim's speed over the window, so that a slow rim, whose counts
/// come less often than a block, bends the speed steadily.
/// A block's counts are held to a byte: a fast spin gives some sixty a block, and a nudge
/// reaches its most long before that.
pub const Nudge = struct {
    blocks: [config.deck.jog.nudge_window_blocks]i8 = @splat(0),
    sum: i32 = 0,
    /// The oldest block's place in `blocks`, the next to be replaced.
    oldest: u8 = 0,

    /// The window a block later, `counts` the block's own. An empty window given nothing
    /// stays as it is: a deck the wheel does not move is the same deck a block on.
    fn after(window: Nudge, counts: i32) Nudge {
        if (counts == 0 and std.mem.allEqual(i8, &window.blocks, 0)) return window;
        var next_ = window;
        const these: i8 = @intCast(std.math.clamp(counts, std.math.minInt(i8), std.math.maxInt(i8)));
        next_.sum += these - window.blocks[window.oldest];
        next_.blocks[window.oldest] = these;
        next_.oldest = @intCast((@as(usize, window.oldest) + 1) % next_.blocks.len);
        return next_;
    }
};

pub const Deck = struct {
    /// The tempo last sent, in parts a million: the deck's, whatever it holds.
    tempo: i32 = 0,
    vinyl: command.Vinyl = .{},
    wheel: Wheel = .{},
    track: Track = .empty,
};

comptime {
    // the whole of what a deck's thread reads of its deck every block: two lines
    std.debug.assert(@sizeOf(Deck) <= 128);
}

/// The step of a tempo: the track's own step and the tempo's part of it, in whole numbers.
/// A tempo is held to `config.deck.tempo_limit_ppm` either way first, so the arithmetic
/// has a bound whatever was sent. A tempo of 0 is exactly `sinc.position.unit`: a deck at
/// that step from a whole frame plays its track's frames as they are, with no filter.
///
/// The one place a deck's speed is made from its tempo. The wheel's bend is added to it in
/// `render`, exactly nothing when the wheel is not bending.
pub fn stepOf(tempo_ppm: i32) Step {
    const limit: i64 = config.deck.tempo_limit_ppm;
    const ppm = std.math.clamp(@as(i64, tempo_ppm), -limit, limit);
    return sinc.position.unit + @divTrunc(sinc.position.unit * ppm, 1_000_000);
}

/// A cut a command made in what is heard: for the deck's thread to count (Colin,
/// 2026-11-23, of the click a hard cut can leave: cuts stay exact, are counted, and a
/// filter is added only where one is heard on the unit).
pub const Cut = enum {
    /// A stopped deck began to play at once: a start with no start time.
    start,
    /// A playing deck was stopped at once: a stop with no brake time.
    stop,
    /// A playing deck's track was taken from under it: by a load, or an unload.
    replaced,
    /// The wheel scrubbed the position on.
    jump,
};

pub const Next = struct {
    deck: Deck,
    cut: ?Cut = null,
};

/// How far the wheel's count moved from `from` to `to`: the nearer way round its 16 bits.
fn moved(from: u16, to: u16) i32 {
    return @as(i16, @bitCast(to -% from));
}

/// The frames, in 2^-32 of a frame, that `counts` of the wheel's turn as `turn_frames` a
/// turn: whole numbers, so a count is always the same distance.
fn framesOf(counts: i64, comptime turn_frames: u64) i64 {
    return @intCast(@divTrunc(@as(i128, counts) * (turn_frames << 32), config.deck.jog.counts_a_turn));
}

/// A place held to a track of `frames`: its first frame to just past its last.
fn within(at: i64, frames: u32) u64 {
    return @intCast(std.math.clamp(at, 0, @as(i64, frames) << 32));
}

/// One command applied. What it returns is the whole of what changed.
///
/// | Command | With the deck | Does |
/// | `load` | any | holds the track from its first frame, stopped, its speed nothing |
/// | `unload` | any | holds nothing |
/// | `press` PLAY | stopped | plays from the playhead: the motor goes to the tempo's step |
/// | `press` PLAY | playing | stops, the playhead kept: the motor goes to nothing |
/// | `press` | empty | nothing |
/// | `tempo` | any | the deck's tempo from the next block |
/// | `vinyl` | any | the deck's brake and start times from the next block |
/// | `jog` | any | the wheel's count and meaning; held, the platter's place; scrubbing, a jump |
pub fn next(deck: Deck, sent: Command) Next {
    const sounding = switch (deck.track) {
        .empty => false,
        .loaded => |playing| playing.transport == .playing,
    };
    var to = deck;
    switch (sent) {
        .load => |load| {
            to.track = .{ .loaded = .{
                .stems = @splat(.{ .of = load.of }),
                .frames = load.frames,
                .at = .{ .frame = 0 },
                .transport = .stopped,
            } };
            // a platter held as the track arrives holds it from its first frame
            if (deck.wheel.hand == .hold) to.wheel.hand = .{ .hold = .{ .anchor = 0 } };
            // a new track starts at its tempo
            to.wheel.bent = 0;
            return .{ .deck = to, .cut = if (sounding) .replaced else null };
        },
        .unload => {
            to.track = .empty;
            return .{ .deck = to, .cut = if (sounding) .replaced else null };
        },
        .press => |button| switch (button) {
            .play => switch (deck.track) {
                .empty => return .{ .deck = deck },
                .loaded => {
                    to.track.loaded.transport = if (sounding) .stopped else .playing;
                    // a cut when there is no time to come and go in
                    const time = if (sounding) deck.vinyl.brake_ms else deck.vinyl.start_ms;
                    return .{ .deck = to, .cut = if (time != 0) null else if (sounding) .stop else .start };
                },
            },
        },
        .tempo => |ppm| {
            to.tempo = ppm;
            return .{ .deck = to };
        },
        .vinyl => |vinyl| {
            to.vinyl = vinyl;
            return .{ .deck = to };
        },
        .unbend => {
            to.wheel.bent = 0;
            return .{ .deck = to };
        },
        .jog => |jog| {
            const delta: i32 = if (deck.wheel.count) |count| moved(count, jog.count) else 0;
            to.wheel.count = jog.count;
            if (jog.as != std.meta.activeTag(deck.wheel.hand)) {
                // let go: the motor takes the platter's speed and goes on from it
                if (deck.wheel.hand == .hold) switch (deck.track) {
                    .empty => {},
                    .loaded => |playing| to.track.loaded.motor = playing.step,
                };
                // each meaning entered starts afresh; taken hold of, the platter is where
                // the track is
                to.wheel.hand = switch (jog.as) {
                    .free => .free,
                    .hold => .{ .hold = .{ .anchor = switch (deck.track) {
                        .empty => 0,
                        .loaded => |playing| playing.at.fixed(),
                    } } },
                    .nudge => .{ .nudge = 0 },
                    .cdj => .{ .cdj = 0 },
                    .scrub => .scrub,
                };
            }
            switch (to.wheel.hand) {
                .free => {},
                .hold => |*held| held.held +|= delta,
                .nudge => |*turned| turned.* +|= delta,
                .cdj => |*turned| {
                    turned.* +|= delta;
                    to.wheel.bent = std.math.clamp(deck.wheel.bent +| delta, -bent_most, bent_most);
                },
                .scrub => switch (deck.track) {
                    .empty => {},
                    .loaded => |playing| if (delta != 0) {
                        const at = @as(i64, @intCast(playing.at.fixed())) + framesOf(delta, config.deck.jog.scrub_turn_frames);
                        to.track.loaded.at = .of(within(at, playing.frames));
                        return .{ .deck = to, .cut = .jump };
                    },
                },
            }
            return .{ .deck = to };
        },
    }
}

/// `motor` gone towards `target` by one block of a change that takes `time_ms` from the
/// track's own speed to nothing; at once when the time is 0.
fn approach(motor: Step, target: Step, time_ms: u16) Step {
    if (time_ms == 0) return target;
    const most: Step = @divTrunc(unit * block.block_frames * 1000, @as(i64, config.arena.rate) * time_ms);
    return if (target > motor) @min(target, motor + most) else @max(target, motor - most);
}

/// The counts CDJ's wheel builds up to at most, either way: those that make the tempo's limit.
const bent_most: i32 = config.deck.tempo_limit_ppm / config.deck.jog.cdj_ppm_a_turn * config.deck.jog.counts_a_turn;

/// The parts a million the wheel bends the deck's speed by: a nudge of `nudged` counts over
/// the nudge's window, a turn a second `config.deck.jog.nudge_ppm_a_turn_a_second` and held
/// to `nudge_most_ppm`; and CDJ's `bent` counts, `cdj_ppm_a_turn` a turn.
fn bendOf(nudged: i32, bent: i32) i64 {
    const jog = config.deck.jog;
    const nudge: i64 = std.math.clamp(
        @divTrunc(@as(i64, nudged) * config.arena.rate * jog.nudge_ppm_a_turn_a_second, @as(i64, jog.counts_a_turn) * block.block_frames * jog.nudge_window_blocks),
        -jog.nudge_most_ppm,
        jog.nudge_most_ppm,
    );
    return nudge + @divTrunc(@as(i64, bent) * jog.cdj_ppm_a_turn, jog.counts_a_turn);
}

/// `motor` bent by `ppm` parts a million of itself: a still deck is not bent into moving.
fn bend(motor: Step, ppm: i64) Step {
    return motor + @as(Step, @intCast(@divTrunc(@as(i128, motor) * ppm, 1_000_000)));
}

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
};

/// Make `out`, the deck's block, from its track in `arena`, and say what the deck is after
/// it. A hot path, and one path: a deck that is empty or stopped makes its block of
/// silence by this same call, at a step of 0 with its position held.
///
/// The block's step runs from the step the last block ended at to this one's: the platter's
/// where it is held (the step that takes the track to the place the platter gives, whatever
/// the last block missed taken up by this one, since the place is absolute), else the
/// motor's, gone a block towards what it wants, with the wheel's bend.
pub fn render(comptime A: type, arena: *A, out: *[block.block_frames][2]f32, deck: Deck) Rendered {
    var after = deck;
    // the rim's counts in this block join the window it is read over
    after.wheel.nudge = deck.wheel.nudge.after(switch (deck.wheel.hand) {
        .nudge => |counts| counts,
        .free, .hold, .cdj, .scrub => 0,
    });
    const nudging = after.wheel.nudge.sum != 0 or deck.wheel.nudge.sum != 0;
    // the wheel turned in this block, and what it turned is spent by it
    const turned = switch (deck.wheel.hand) {
        .nudge, .cdj => |counts| counts != 0,
        .free, .hold, .scrub => false,
    };
    switch (after.wheel.hand) {
        .hold => |*held| held.seen = held.held,
        .nudge, .cdj => |*counts| counts.* = 0,
        .free, .scrub => {},
    }
    switch (deck.track) {
        .empty => {
            // no stem: silence, and nothing is read
            const made = block.make(A, arena, out, &.{}, 0, .{ .frame = 0 }, 0, 0, null, 0);
            return .{ .deck = after, .made = made, .step = 0, .ended = false };
        },
        .loaded => |playing| {
            const wants: Step = if (playing.transport == .playing) stepOf(deck.tempo) else 0;
            const time = if (playing.transport == .playing) deck.vinyl.start_ms else deck.vinyl.brake_ms;
            var motor = approach(playing.motor, wants, time);
            const asked: Step = switch (deck.wheel.hand) {
                // the platter's own speed, and a share of the way still to its place: a
                // block's step runs in a line from the last one's, so the whole way at once
                // would overshoot, and the share is the one that settles fastest without
                // (`config.deck.jog.follow`)
                .hold => |held| held: {
                    const platter = within(@as(i64, @intCast(held.anchor)) + framesOf(held.held, config.deck.jog.turn_frames), playing.frames);
                    const left = @as(i64, @intCast(platter)) - @as(i64, @intCast(playing.at.fixed()));
                    const speed = framesOf(@as(i64, held.held) - held.seen, config.deck.jog.turn_frames);
                    const follow = config.deck.jog.follow;
                    break :held @divTrunc(speed + @divTrunc(left * follow.parts, follow.whole), block.block_frames);
                },
                .free, .nudge, .cdj, .scrub => bend(motor, bendOf(after.wheel.nudge.sum, deck.wheel.bent)),
            };
            // the block holds a step past the greatest and says so; the deck keeps it held
            const to = sinc.resample.held(asked);
            // the platter held is the speed: the motor goes on from it when let go
            if (deck.wheel.hand == .hold) motor = to;
            // a block slides from the last block's step only while the wheel or the motor moves
            // the speed (Colin, 2026-11-23: the line across a block "only applies while speed is
            // being moved by the wheel or a brake"), and the one block after; a start, a stop, a
            // tempo with no time to come in is a step that is the same at both ends of its block
            const slides = deck.wheel.hand == .hold or turned or nudging or motor != wants or (time != 0 and playing.motor != wants);
            const from: Step = if (slides or playing.slid) playing.step else to;
            const made = block.make(A, arena, out, &playing.stems, 0, playing.at, from, asked, null, playing.frames);
            var now = playing;
            // run back off the track's start, the deck rests on its first frame
            const off_start = std.meta.eql(made.at, Position.before_start);
            now.at = if (off_start) .{ .frame = 0 } else made.at;
            now.motor = motor;
            now.step = to;
            now.slid = slides;
            // an end of the track stops the deck there, whatever was moving it; its start
            // only holds it, as a record's lead-in holds the needle
            const ended = made.ended and !off_start and (playing.transport == .playing or to != 0);
            if (ended) {
                now.transport = .stopped;
                now.motor = 0;
                now.step = 0;
                now.slid = false;
            }
            after.track = .{ .loaded = now };
            return .{ .deck = after, .made = made, .step = to, .ended = ended };
        },
    }
}

const testing = std.testing;
const arena_mod = @import("../arena/arena.zig");
const sample = @import("../arena/sample.zig");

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

/// The deck rendered `n` blocks, and what the last one said.
fn renderBlocks(a: *Small, deck: *Deck, n: usize) Rendered {
    var out: [block.block_frames][2]f32 = undefined;
    var last: Rendered = undefined;
    for (0..n) |_| {
        last = render(Small, a, &out, deck.*);
        deck.* = last.deck;
    }
    return last;
}

/// What one block of a change of `time_ms` moves the motor by.
fn perBlock(time_ms: u16) Step {
    return @divTrunc(unit * block.block_frames * 1000, @as(i64, config.arena.rate) * time_ms);
}

test "with a brake time PLAY again is no cut: the step falls in a line to nothing over that time, then the deck is still" {
    var a: Small = undefined;
    a.init(&memory);
    const track = counting();
    place(&a, &track);
    var deck = next(next(loadedDeck(&a), .{ .vinyl = .{ .brake_ms = 50, .start_ms = 0 } }).deck, .{ .press = .play }).deck;
    _ = renderBlocks(&a, &deck, 2);
    const paused = next(deck, .{ .press = .play });
    try testing.expectEqual(@as(?Cut, null), paused.cut);
    deck = paused.deck;
    // each block a brake's step lower than the one before, down to nothing
    var last_step: Step = unit;
    var blocks: u32 = 0;
    while (true) : (blocks += 1) {
        const r = renderBlocks(&a, &deck, 1);
        try testing.expectEqual(Transport.stopped, r.deck.track.loaded.transport);
        if (r.step == 0) break;
        try testing.expectEqual(@max(0, last_step - perBlock(50)), r.step);
        last_step = r.step;
        try testing.expect(blocks < 100);
    }
    // 50 ms is 17.2 blocks of 2.9 ms: the eighteenth reaches nothing
    try testing.expectEqual(@as(u32, 17), blocks);
    // and from then the deck is still: silence, its playhead kept
    const at = deck.track.loaded.at;
    const still = renderBlocks(&a, &deck, 3);
    try testing.expect(still.made.still);
    try testing.expectEqual(at, still.deck.track.loaded.at);
}

test "with a start time PLAY is no cut: the step rises in a line from nothing to the tempo's over that time, then holds" {
    var a: Small = undefined;
    a.init(&memory);
    const track = counting();
    place(&a, &track);
    var deck = next(next(loadedDeck(&a), .{ .vinyl = .{ .brake_ms = 0, .start_ms = 50 } }).deck, .{ .tempo = 100_000 }).deck;
    const started = next(deck, .{ .press = .play });
    try testing.expectEqual(@as(?Cut, null), started.cut);
    deck = started.deck;
    var last_step: Step = 0;
    var blocks: u32 = 0;
    while (true) : (blocks += 1) {
        const r = renderBlocks(&a, &deck, 1);
        try testing.expectEqual(@min(stepOf(100_000), last_step + perBlock(50)), r.step);
        last_step = r.step;
        if (r.step == stepOf(100_000)) break;
        try testing.expect(blocks < 100);
    }
    // the tempo's step is 1.1 of the track's own: 55 ms of a start's 50 ms a speed of 1
    try testing.expectEqual(@as(u32, 18), blocks);
    try testing.expectEqual(stepOf(100_000), renderBlocks(&a, &deck, 2).step);
}

test "the platter held is the position: an anchor and the counts summed whole, so irregular counts and the wrap round 16 bits leave no drift" {
    var a: Small = undefined;
    a.init(&memory);
    const track = counting();
    place(&a, &track);
    var deck = loadedDeck(&a);
    deck.track.loaded.at = .{ .frame = 100 };
    // the platter's count known, then taken hold of just below its wrap
    deck = next(deck, .{ .jog = .{ .count = 65_400, .as = .free } }).deck;
    deck = next(deck, .{ .jog = .{ .count = 65_400, .as = .hold } }).deck;
    try testing.expectEqual(@as(u64, 100) << 32, deck.wheel.hand.hold.anchor);
    // moved forwards 300 counts across the wrap, in uneven steps between blocks
    var count: u16 = 65_400;
    for ([_]u16{ 7, 40, 1, 90, 2, 60, 100 }) |step| {
        count +%= step;
        deck = next(deck, .{ .jog = .{ .count = count, .as = .hold } }).deck;
        _ = renderBlocks(&a, &deck, 1);
    }
    try testing.expectEqual(@as(u16, 164), count);
    try testing.expectEqual(@as(i32, 300), deck.wheel.hand.hold.held);
    // held still there: the deck settles on the place the platter gives, 300 counts of a
    // turn's 79,380 frames past the anchor, and is silent at rest
    const place_at = (@as(u64, 100) << 32) + @as(u64, @intCast(framesOf(300, config.deck.jog.turn_frames)));
    const rest = renderBlocks(&a, &deck, 60);
    const off = @as(i64, @intCast(rest.deck.track.loaded.at.fixed())) - @as(i64, @intCast(place_at));
    try testing.expect(@abs(off) < 1 << 32);
    try testing.expect(rest.made.still);
    // and back the same 300 counts: where it began, to the frame
    for (0..3) |_| {
        count -%= 100;
        deck = next(deck, .{ .jog = .{ .count = count, .as = .hold } }).deck;
        _ = renderBlocks(&a, &deck, 1);
    }
    const back = renderBlocks(&a, &deck, 60);
    try testing.expect(@abs(@as(i64, @intCast(back.deck.track.loaded.at.fixed())) - (@as(i64, 100) << 32)) < 1 << 32);
}

test "a platter spun past the greatest step is held to it and said; let go, the motor goes on from the hand's speed to the deck's" {
    var a: Small = undefined;
    a.init(&memory);
    const track = counting();
    place(&a, &track);
    var deck = next(loadedDeck(&a), .{ .press = .play }).deck;
    deck.track.loaded.at = .{ .frame = 200 };
    deck = next(deck, .{ .jog = .{ .count = 0, .as = .hold } }).deck;
    // a whole turn in one block: far past the greatest step
    deck = next(deck, .{ .jog = .{ .count = 7_000, .as = .hold } }).deck;
    const spun = renderBlocks(&a, &deck, 1);
    try testing.expect(spun.made.held);
    try testing.expectEqual(sinc.resample.greatest, spun.step);
    // let go (no start time): the motor takes the hand's step, and the block slides from it
    // to the tempo's, as the block after a hold does; the one after that is the tempo's
    // step at both ends
    deck = next(deck, .{ .jog = .{ .count = 7_000, .as = .free } }).deck;
    try testing.expectEqual(sinc.resample.greatest, deck.track.loaded.motor);
    try testing.expect(deck.track.loaded.slid);
    const let_go = renderBlocks(&a, &deck, 1);
    try testing.expectEqual(unit, let_go.step);
    try testing.expect(!deck.track.loaded.slid);
    try testing.expectEqual(unit, renderBlocks(&a, &deck, 1).step);
}

test "the rim nudges the speed by how fast it turns over a window, steady when its counts come slower than a block, within a few percent, and gone a window after it stops" {
    var a: Small = undefined;
    a.init(&memory);
    const track = counting();
    place(&a, &track);
    const window = config.deck.jog.nudge_window_blocks;
    var deck = next(loadedDeck(&a), .{ .press = .play }).deck;
    var count: u16 = 1000;
    deck = next(deck, .{ .jog = .{ .count = count, .as = .nudge } }).deck;
    // a slow rim: a count every other block, as the sitting's slow turn gave them
    var steps: [3 * window]Step = undefined;
    for (&steps, 0..) |*step, n| {
        if (n % 2 == 0) {
            count +%= 1;
            deck = next(deck, .{ .jog = .{ .count = count, .as = .nudge } }).deck;
        }
        step.* = renderBlocks(&a, &deck, 1).step;
    }
    // once the window is full, the same bend every block: half a count a block
    const ppm = bendOf(window / 2, 0);
    try testing.expect(ppm > 0 and ppm < config.deck.jog.nudge_most_ppm);
    for (steps[window..]) |step| try testing.expectEqual(bend(unit, ppm), step);
    // stopped: still bent the block after, less, and the deck's own step once the last
    // count has left the window
    try testing.expect(renderBlocks(&a, &deck, 1).step > unit);
    try testing.expectEqual(unit, renderBlocks(&a, &deck, window - 1).step);
    // backwards, the other way
    count -%= 4;
    deck = next(deck, .{ .jog = .{ .count = count, .as = .nudge } }).deck;
    try testing.expectEqual(bend(unit, bendOf(-4, 0)), renderBlocks(&a, &deck, 1).step);
    _ = renderBlocks(&a, &deck, window);
    // a fast turn nudges no more than the most: from the track's start again, played, since
    // the test's short track has run out by now
    try testing.expectEqual(Transport.stopped, deck.track.loaded.transport);
    deck.track.loaded.at = .{ .frame = 0 };
    deck = next(deck, .{ .press = .play }).deck;
    count +%= 500;
    deck = next(deck, .{ .jog = .{ .count = count, .as = .nudge } }).deck;
    try testing.expectEqual(bend(unit, config.deck.jog.nudge_most_ppm), renderBlocks(&a, &deck, 1).step);
}

test "CDJ's wheel builds the speed up with the counts turned, holds it when the wheel stops, to the tempo's limit, until unbend" {
    var a: Small = undefined;
    a.init(&memory);
    const track = counting();
    place(&a, &track);
    var deck = next(loadedDeck(&a), .{ .press = .play }).deck;
    deck = next(deck, .{ .jog = .{ .count = 0, .as = .cdj } }).deck;
    // a tenth of a turn, in two goes a block apart: half a percent faster
    var count: u16 = 0;
    for (0..2) |_| {
        count +%= 350;
        deck = next(deck, .{ .jog = .{ .count = count, .as = .cdj } }).deck;
        _ = renderBlocks(&a, &deck, 1);
    }
    try testing.expectEqual(@as(i64, 5_000), bendOf(0, deck.wheel.bent));
    // the wheel stopped, and let go: still faster, block after block
    deck = next(deck, .{ .jog = .{ .count = count, .as = .free } }).deck;
    try testing.expectEqual(bend(unit, 5_000), renderBlocks(&a, &deck, 3).step);
    // turned back past where it began: slower
    count -%= 1_400;
    deck = next(deck, .{ .jog = .{ .count = count, .as = .cdj } }).deck;
    try testing.expectEqual(bend(unit, -5_000), renderBlocks(&a, &deck, 2).step);
    // turned on and on, far past the tempo's limit, a few counts at a time: held there
    for (0..30) |_| {
        count +%= 10_000;
        deck = next(deck, .{ .jog = .{ .count = count, .as = .cdj } }).deck;
    }
    try testing.expectEqual(bend(unit, config.deck.tempo_limit_ppm), renderBlocks(&a, &deck, 2).step);
    // a pause stops it all the same: the bend is of the motor's speed
    deck = next(deck, .{ .press = .play }).deck;
    try testing.expectEqual(@as(Step, 0), renderBlocks(&a, &deck, 1).step);
    deck = next(deck, .{ .press = .play }).deck;
    // unbend: the tempo's step again
    deck = next(deck, .unbend).deck;
    try testing.expectEqual(unit, renderBlocks(&a, &deck, 2).step);
}

test "SHIFT and the wheel scrub: the position jumps by the counts at many frames a count, held to the track, and each jump is a cut" {
    var a: Small = undefined;
    a.init(&memory);
    var deck = loadedDeck(&a);
    deck.track.loaded.at = .{ .frame = 1000 };
    deck = next(deck, .{ .jog = .{ .count = 500, .as = .scrub } }).deck;
    // seven counts: a thousandth of a turn's 30 s, 1,323 frames
    const on = next(deck, .{ .jog = .{ .count = 507, .as = .scrub } });
    try testing.expectEqual(@as(?Cut, .jump), on.cut);
    try testing.expectEqual(Position{ .frame = 2323 }, on.deck.track.loaded.at);
    // back past the track's first frame: held there
    const back = next(on.deck, .{ .jog = .{ .count = 400, .as = .scrub } });
    try testing.expectEqual(Position{ .frame = 0 }, back.deck.track.loaded.at);
    // and on past its end: held just past its last frame
    const far = next(back.deck, .{ .jog = .{ .count = 700, .as = .scrub } });
    try testing.expectEqual(Position{ .frame = track_frames }, far.deck.track.loaded.at);
    // no count moved: no jump, no cut
    try testing.expectEqual(@as(?Cut, null), next(far.deck, .{ .jog = .{ .count = 700, .as = .scrub } }).cut);
}

test "the wheel on an empty deck notes its count and moves nothing" {
    const deck = next(.{}, .{ .jog = .{ .count = 9, .as = .hold } }).deck;
    try testing.expectEqual(@as(?u16, 9), deck.wheel.count);
    try testing.expectEqual(Track.empty, deck.track);
    try testing.expectEqual(@as(?Cut, null), next(deck, .{ .jog = .{ .count = 90, .as = .scrub } }).cut);
}
