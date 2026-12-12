//! A deck's state, and the three things done to it: an event applied (`next`), a tempo made
//! a step (`stepOf`), and a block made of it (`render`). All pure: the state is a value,
//! each function returns the whole of what changed, and nothing here is shared, stored
//! atomically or read from a clock. The deck's thread holds the one `Deck`, and its jog
//! tracker beside it, and nobody else reads them: others read the report made from them
//! (`report.zig`). spec/deck.md and spec/controls.md.
//!
//! A state is a union: a deck is empty or holds a track,
//! and only a deck that holds one has a position, a length and a transport. The position
//! is a fact and not a case: "at its end" is found by comparing.
//!
//! The deck learns of the world three ways: events on its ring (a load, an unload, TEMPO
//! RESET), the controls' levels on a published surface (SHIFT, the brake, start and lift
//! times, the slider), and its own jog's replies, which its tracker takes in and whose
//! edges come here. The platter's state machine (`zlktr_core.jog.platter`) gates them.
//!
//! What the deck's own motor wants is the tempo's step while it plays and nothing while it
//! is stopped, and it goes there over the start or brake time, or at once when that is 0:
//! an exact cut: cuts stay exact and are counted (`Cut`). What is
//! heard is the platter state's: the motor, bent by a nudge; the platter's own speed and
//! place, held; a spin's return to the motor; a scrub's jumps.
const std = @import("std");
const config = @import("config");
const sinc = @import("zlktr_core").sinc;
/// The resampler at the shape both programs play with (`zlktr_core.constants.sinc`).
const resample = sinc.Resampler(sinc.shape.shared);
const block = @import("block.zig");
const command = @import("command.zig");
const platter = @import("zlktr_core").jog.platter;
const tracker = @import("zlktr_core").jog.tracker;
const Tracker = @import("../jog/root.zig").Tracker;
const Platter = @import("../jog/root.zig").Platter;
const MonoNs = @import("zlktr_core").units.MonoNs;
const Loaded = @import("../arena/arena.zig").Loaded;

const Position = sinc.position.Position;
const Step = sinc.position.Step;
const unit = sinc.position.unit;
const Command = command.Command;
const jog = config.deck.jog;

/// What a deck that holds a track has been asked to do. One union for the report, the
/// screen and, when it has a reader, the timing report. A deck asked to stop may still
/// sound while its brake runs: what is heard is the step, not the transport.
pub const Transport = union(enum) {
    /// Still, the playhead kept: the motor wants no speed.
    stopped,
    /// The motor wants the tempo's step.
    playing,
};

/// A track on a deck: what a block is made from. The hot part, read every block.
pub const Playing = struct {
    /// The track's load of its lane: its audio, and no other track's, whatever the lane
    /// holds later. One stereo file; stems are the second alpha's.
    of: Loaded,
    /// The set's length, in the arena's frames.
    frames: u32,
    /// Where the next block starts. The block's own answer, always (`block.Made.at`), or a
    /// scrub's jump: the deck works out no position of its own.
    at: Position,
    transport: Transport,
    /// The step the deck's motor is at: going to the tempo's step, or to nothing, over the
    /// start or brake time. It goes on under every platter state.
    motor: Step = 0,
    /// The step the last block ended at: where the next block's line begins, when it slides.
    step: Step = 0,
    /// The last block's step was moved by the platter, the motor's brake or start, or a
    /// spin's ramp: the next block slides on from it, so that what was moving comes back in
    /// a line and not in a jump.
    slid: bool = false,
    /// The platter's state the last block was made in: a hold begins at the platter's own
    /// speed, never a line from what was heard before it.
    made_as: platter.Tag = .free,
    /// The cue point, a whole frame: the track's first frame at a load (stored cues are not
    /// read yet), moved by CUE on a stopped deck.
    cue: u32 = 0,
    /// CUE is down and the deck sounds from its cue point: `held`; and PLAY was pressed
    /// meanwhile, so it plays on when CUE is let go: `play_on`.
    preview: Preview = .none,
    loop: Loop = .none,
    /// The loop's end the jog is moving, while LOOP IN or LOOP OUT is held on a looping deck.
    adjusting: ?Adjusting = null,
};

pub const Preview = enum(u8) { none, held, play_on };

/// A loop's end moved by the jog (spec/deck.md, "IN and OUT ADJUST"): which, and where the
/// jog's counts have put it past that whole frame, in 2^-32 of a frame: within half a frame.
pub const Adjusting = struct {
    rest: i32 = 0,
    end: End,

    pub const End = enum(u8) { in, out };
};

/// A deck's loop (spec/deck.md, "Cues and loops"): its start set; a loop set and not
/// played round; a loop played round. Its ends are whole frames, `in < out <= frames`.
pub const Loop = union(enum) {
    none,
    started: u32,
    set: sinc.Loop,
    looping: sinc.Loop,

    /// The loop a block goes round, while the deck loops.
    pub fn played(self: Loop) ?sinc.Loop {
        return switch (self) {
            .looping => |l| l,
            .none, .started, .set => null,
        };
    }

    /// The loop's start, when one is set or started.
    fn start(self: Loop) ?u32 {
        return switch (self) {
            .none => null,
            .started => |in| in,
            .set, .looping => |l| l.in,
        };
    }
};

pub const Track = union(enum) {
    empty,
    loaded: Playing,
};

/// The deck's one tempo: its value, whether it is locked, and whether the slider has
/// caught it since a reset or an unlock left it elsewhere.
pub const Tempo = struct {
    /// Parts a million of the track's own speed: 0 is as recorded.
    ppm: i32 = 0,
    /// Locked: the slider moves nothing. A touch never locks it.
    locked: bool = false,
    /// The slider writes the tempo: it has caught it.
    caught: bool = true,
    /// The slider's last reading seen, to know a new one and when one crosses the tempo.
    slider: ?command.Slider = null,
};

/// The brake's and start's times and the lift ramp, from the surface: each a speed of one
/// in that time. The surface's own until it is read.
pub const Settings = struct {
    brake_ms: u16 = (command.Surface{}).brake_ms,
    start_ms: u16 = (command.Surface{}).start_ms,
    lift_ms: u16 = (command.Surface{}).lift_ms,
};

pub const Deck = struct {
    tempo: Tempo = .{},
    settings: Settings = .{},
    /// SHIFT held, from the surface: the jog scrubs while it is.
    shift: bool = false,
    /// LOOP IN or LOOP OUT held, from the surface: on a looping deck the jog moves that end.
    adjust: command.Adjust = .none,
    platter: platter.State = .{ .free = .{} },
    track: Track = .empty,
};

comptime {
    // the whole of what a deck's thread reads of its deck every block, measured as built
    // (spec/deck.md, "A deck's state")
    std.debug.assert(@sizeOf(Deck) <= 192);
}

/// The step of a tempo: the track's own step and the tempo's part of it, in whole numbers.
/// A tempo is held to `config.deck.tempo_limit_ppm` either way first, so the arithmetic
/// has a bound whatever was sent. A tempo of 0 is exactly `sinc.position.unit`: a deck at
/// that step from a whole frame plays its track's frames as they are, with no filter.
///
/// The one place a deck's speed is made from its tempo.
pub fn stepOf(tempo_ppm: i32) Step {
    const limit: i64 = config.deck.tempo_limit_ppm;
    const ppm = std.math.clamp(@as(i64, tempo_ppm), -limit, limit);
    return sinc.position.unit + tracker.partsOf(sinc.position.unit, ppm);
}

/// A cut an event made in what is heard: for the deck's thread to count. Of the click a
/// hard cut can leave: cuts stay exact, are counted, and a filter is added only where one
/// is heard on the unit.
pub const Cut = enum {
    /// A stopped deck began to play at once: a start with no start time.
    start,
    /// A playing deck was stopped at once: a stop with no brake time.
    stop,
    /// A playing deck's track was taken from under it: by a load, or an unload.
    replaced,
    /// A scrub jumped the playhead.
    jump,
    /// CUE took the deck back to its cue point, or started it there.
    cue,
    /// RELOOP took the deck back to its loop's start.
    reloop,
};

/// A press the deck's state refused: counted, and nothing changed.
pub const Refused = enum {
    /// OUT with no start set, or at or before the start.
    loop_out,
    /// RELOOP with no loop set.
    reloop,
};

/// What a deck learns, one at a time.
pub const Event = union(enum) {
    /// An event of its ring.
    command: Command,
    /// The controls' surface, read this turn and changed since the last.
    surface: command.Surface,
    /// A reply of its jog, just taken in by its tracker: what it changed of the platter,
    /// what its keys did, and its time.
    reply: Reply,
};

pub const Reply = struct {
    edges: tracker.Edges = .{},
    pressed: command.Pressed = .{},
    ns: u64,
};

pub const Next = struct {
    deck: Deck,
    cut: ?Cut = null,
    refused: ?Refused = null,
    /// What the platter's state machine did that is counted.
    noted: ?platter.Noted = null,
};

/// A place held to a track of `frames`: its first frame to just past its last.
fn within(at: i64, frames: u32) u64 {
    return @intCast(std.math.clamp(at, 0, @as(i64, frames) << 32));
}

/// What the platter's state machine needs of the deck at `wake_ns`, with its thresholds.
fn seenOf(deck: Deck, limits: *const platter.Limits, wake_ns: u64) platter.Seen {
    return switch (deck.track) {
        .empty => .{ .limits = limits.*, .at = 0, .step = 0, .motor = 0, .wake = .from(wake_ns), .shift = deck.shift },
        .loaded => |playing| .{ .limits = limits.*, .at = @intCast(playing.at.fixed()), .step = playing.step, .motor = playing.motor, .wake = .from(wake_ns), .shift = deck.shift, .frames = playing.frames },
    };
}

/// The deck's tempo set to `ppm` by any of its writers: at once, a playing motor at the
/// tempo's speed at the new one from the next block, an exact step; a start or a brake goes
/// on to the new speed at its own rate.
fn setTempo(deck: *Deck, ppm: i32) void {
    switch (deck.track) {
        .empty => {},
        .loaded => |*playing| if (playing.transport == .playing and playing.motor == stepOf(deck.tempo.ppm)) {
            playing.motor = stepOf(ppm);
        },
    }
    deck.tempo.ppm = ppm;
}

/// One event applied, the tracker as it stands after the reply it may carry. `wake_ns` is
/// the turn's wake, on the clock the jog's replies are stamped by. The gating table of
/// spec/controls.md is this function and the platter's state machine.
pub fn next(deck: Deck, jog_: *const Tracker, limits: *const platter.Limits, event: Event, wake_ns: u64) Next {
    var out = taken(deck, jog_, limits, event, wake_ns);
    settle(&out.deck, jog_, limits, wake_ns);
    return out;
}

/// An event applied, before an adjustment of the loop is begun or ended by what it changed.
fn taken(deck: Deck, jog_: *const Tracker, limits: *const platter.Limits, event: Event, wake_ns: u64) Next {
    const sounding = switch (deck.track) {
        .empty => false,
        .loaded => |playing| playing.transport == .playing,
    };
    var to = deck;
    switch (event) {
        .command => |sent| switch (sent) {
            .load => |load| {
                to.track = .{ .loaded = .{
                    .of = load.of,
                    .frames = load.frames,
                    .at = .{ .frame = 0 },
                    .transport = .stopped,
                } };
                to.platter = Platter.loaded(deck.platter, jog_, .from(wake_ns));
                return .{ .deck = to, .cut = if (sounding) .replaced else null };
            },
            .unload => {
                to.track = .empty;
                to.platter = Platter.loaded(deck.platter, jog_, .from(wake_ns));
                return .{ .deck = to, .cut = if (sounding) .replaced else null };
            },
            // locked, it unlocks and the slider catches up to the tempo; else with SHIFT
            // down it locks; else the tempo is 0 and the slider catches up from 0
            .tempo_reset => |reset| {
                if (deck.tempo.locked) {
                    to.tempo.locked = false;
                    to.tempo.caught = false;
                } else if (reset.shift) {
                    to.tempo.locked = true;
                } else {
                    setTempo(&to, 0);
                    to.tempo.caught = false;
                }
                return .{ .deck = to };
            },
            .loop_in => {
                switch (to.track) {
                    .empty => {},
                    .loaded => |*playing| switch (playing.loop) {
                        // SHIFT and IN while looping: back to the loop's start, as the stock
                        // software does (a cut)
                        .looping => |l| if (deck.shift) {
                            playing.at = .{ .frame = l.in };
                            return .{ .deck = to, .cut = .reloop };
                        } else {
                            // IN on a looping deck keeps the start, for the jog to move while
                            // it is held (IN ADJUST)
                        },
                        .none, .started, .set => playing.loop = .{ .started = here(playing.*) },
                    },
                }
                return .{ .deck = to };
            },
            .loop_out => return loopOut(to),
            .reloop => return reloop(to),
            .fade, .start => return .{ .deck = to },
        },
        .surface => |surface| {
            to.settings = .{ .brake_ms = surface.brake_ms, .start_ms = surface.start_ms, .lift_ms = surface.lift_ms };
            to.shift = surface.shift;
            to.adjust = surface.adjust;
            // SHIFT let go: a scrub ends (no cool-down for the jog)
            if (deck.shift and !surface.shift) to.platter = Platter.unshifted(deck.platter, jog_, seenOf(to, limits, wake_ns));
            if (surface.slider) |slider| slid(&to, slider);
            return .{ .deck = to };
        },
        .reply => |reply| {
            var out: Next = .{ .deck = to };
            if (adjustingOf(to)) |adjusting| {
                // the platter has nothing of the jog while it moves a loop's end: the tracker
                // keeps the touch for after. PLAY and CUE are the deck's still
                if (reply.pressed.play) out.cut = pressPlay(&out.deck);
                if (reply.pressed.cue) out.cut = pressCue(&out.deck, jog_) orelse out.cut;
                if (reply.pressed.cue_up) out.cut = letGoCue(&out.deck, jog_) orelse out.cut;
                if (reply.edges.moved != 0) out.cut = moveEnd(&out.deck, adjusting, reply.edges.moved) orelse out.cut;
                return out;
            }
            const seen = seenOf(to, limits, wake_ns);
            if (reply.edges.touch) |on| {
                const moved = Platter.touched(to.platter, jog_, seen, on);
                out.deck.platter = moved.state;
                out.noted = moved.noted;
            }
            if (reply.pressed.play) out.cut = pressPlay(&out.deck);
            if (reply.pressed.cue) out.cut = pressCue(&out.deck, jog_) orelse out.cut;
            if (reply.pressed.cue_up) out.cut = letGoCue(&out.deck, jog_) orelse out.cut;
            if (reply.edges.moved != 0) {
                const moved = Platter.turned(out.deck.platter, jog_, seenOf(out.deck, limits, wake_ns), reply.edges.moved, .from(reply.ns));
                out.deck.platter = moved.state;
                out.noted = moved.noted orelse out.noted;
            }
            return out;
        },
    }
}

/// PLAY pressed: a stopped deck plays from its playhead, a playing one stops there, an empty
/// one does nothing. A cut when there is no time to come and go in and the motor is heard.
fn pressPlay(deck: *Deck) ?Cut {
    switch (deck.track) {
        .empty => return null,
        .loaded => |*playing| {
            // sounding from the cue with CUE held: it plays on when CUE is let go
            if (playing.preview == .held) {
                playing.preview = .play_on;
                return null;
            }
            const sounding = playing.transport == .playing;
            playing.transport = if (sounding) .stopped else .playing;
            const time = if (sounding) deck.settings.brake_ms else deck.settings.start_ms;
            const motor_heard = deck.platter == .free or deck.platter == .nudge;
            return if (time != 0 or !motor_heard) null else if (sounding) .stop else .start;
        },
    }
}

/// The whole frame nearest where a deck's next block starts, within its track: where a
/// press finds it.
fn here(playing: Playing) u32 {
    const at = playing.at;
    const frame = at.frame +| @intFromBool(at.part >= 1 << 31);
    return @min(frame, playing.frames -| 1);
}

/// The deck put at a frame and still there, at once: no motor, no step, nothing to slide
/// from, so its next block is a cut on that frame.
fn stopAt(playing: *Playing, frame: u32) void {
    playing.at = .{ .frame = frame };
    playing.transport = .stopped;
    playing.motor = 0;
    playing.step = 0;
    playing.slid = false;
    playing.preview = .none;
}

/// CUE pressed (spec/deck.md, "Proposed: cues and loops"). On a playing deck: back to the
/// cue point and stopped, at once, whatever the platter does (a hold goes on from the cue, a
/// spin ends). On a stopped deck standing on its cue point, with the platter free or nudged:
/// it sounds from there at the tempo's speed, at once, while CUE is held. On any other
/// stopped deck: the cue point moves to where it stands. A scrub takes no CUE.
fn pressCue(deck: *Deck, jog_: *const Tracker) ?Cut {
    const playing = switch (deck.track) {
        .empty => return null,
        .loaded => |*p| p,
    };
    if (deck.platter == .scrub) return null;
    if (playing.transport == .playing) {
        stopAt(playing, playing.cue);
        deck.platter = Platter.cued(deck.platter, jog_, playing.cue);
        return .cue;
    }
    const on_cue = playing.at.part == 0 and playing.at.frame == playing.cue;
    const motor_heard = switch (deck.platter) {
        .free => |free| !free.coasting,
        .nudge => true,
        .held, .spin, .scrub => false,
    };
    if (on_cue and motor_heard) {
        const tempo_step = stepOf(deck.tempo.ppm);
        playing.transport = .playing;
        playing.motor = tempo_step;
        playing.step = tempo_step;
        playing.slid = false;
        playing.preview = .held;
        return .cue;
    }
    const frame = here(playing.*);
    playing.cue = frame;
    playing.at = .{ .frame = frame };
    // a hold keeps the record on the mark, so the next press finds the deck on its cue
    deck.platter = Platter.cued(deck.platter, jog_, frame);
    return null;
}

/// CUE let go: a deck sounding from its cue point goes back to it and stops, at once; one
/// whose PLAY was pressed meanwhile plays on.
fn letGoCue(deck: *Deck, jog_: *const Tracker) ?Cut {
    const playing = switch (deck.track) {
        .empty => return null,
        .loaded => |*p| p,
    };
    switch (playing.preview) {
        .none => return null,
        .play_on => {
            playing.preview = .none;
            return null;
        },
        .held => {
            stopAt(playing, playing.cue);
            deck.platter = Platter.cued(deck.platter, jog_, playing.cue);
            return .cue;
        },
    }
}

/// OUT pressed: with a start set and the deck past it, the loop's end where the deck is,
/// and the deck loops at once. Refused with no start, or at or before it.
fn loopOut(deck: Deck) Next {
    var to = deck;
    const playing = switch (to.track) {
        .empty => return .{ .deck = deck, .refused = .loop_out },
        .loaded => |*p| p,
    };
    // OUT on a looping deck keeps the end, for the jog to move while it is held (OUT ADJUST)
    if (playing.loop == .looping) return .{ .deck = deck };
    const in = playing.loop.start() orelse return .{ .deck = deck, .refused = .loop_out };
    const out = here(playing.*);
    if (out <= in) return .{ .deck = deck, .refused = .loop_out };
    playing.loop = .{ .looping = .{ .in = in, .out = out } };
    return .{ .deck = to };
}

/// RELOOP/EXIT pressed: a looping deck leaves its loop and plays on, the loop kept; a deck
/// with a loop set goes to its start and loops (a cut). Refused with no loop set.
fn reloop(deck: Deck) Next {
    var to = deck;
    const playing = switch (to.track) {
        .empty => return .{ .deck = deck, .refused = .reloop },
        .loaded => |*p| p,
    };
    switch (playing.loop) {
        .none, .started => return .{ .deck = deck, .refused = .reloop },
        .looping => |l| {
            playing.loop = .{ .set = l };
            return .{ .deck = to };
        },
        .set => |l| {
            playing.loop = .{ .looping = l };
            playing.at = .{ .frame = l.in };
            return .{ .deck = to, .cut = .reloop };
        },
    }
}

/// The end of the loop the jog is moving, if it is: LOOP IN or LOOP OUT held on a looping
/// deck (spec/deck.md, "IN and OUT ADJUST").
fn adjustingOf(deck: Deck) ?Adjusting {
    return switch (deck.track) {
        .empty => null,
        .loaded => |playing| playing.adjusting,
    };
}

/// An adjustment begun or ended by what an event changed: begun when LOOP IN or LOOP OUT is
/// held on a looping deck, the jog taken from the platter; ended when the key is let go or
/// the deck no longer loops, the jog given back to the platter as a scrub's end gives it.
fn settle(deck: *Deck, jog_: *const Tracker, limits: *const platter.Limits, wake_ns: u64) void {
    const playing = switch (deck.track) {
        .empty => return,
        .loaded => |*p| p,
    };
    const wanted: ?Adjusting = switch (playing.loop) {
        .looping => switch (deck.adjust) {
            .none => null,
            .in => .{ .end = .in },
            .out => .{ .end = .out },
        },
        .none, .started, .set => null,
    };
    if (wanted) |w| {
        if (playing.adjusting) |a| if (a.end == w.end) return;
        if (playing.adjusting == null) deck.platter = .{ .free = .{ .coasting = true } };
        playing.adjusting = w;
    } else if (playing.adjusting != null) {
        playing.adjusting = null;
        deck.platter = Platter.resumed(jog_, seenOf(deck.*, limits, wake_ns));
    }
}

/// The jog turned by `moved` counts while a loop's end is held: the end moves at the
/// platter's own rate, a count 12.25 frames, to the nearest whole frame, within the track
/// and at least a frame from the other end. The deck loops on; past an end moved before
/// it, it goes to the loop's start (a cut).
fn moveEnd(deck: *Deck, adjusting: Adjusting, moved: i32) ?Cut {
    const playing = &deck.track.loaded;
    const l = playing.loop.looping;
    const end: i64 = switch (adjusting.end) {
        .in => l.in,
        .out => l.out,
    };
    // where the counts put the end, and the whole frame nearest it, held to where the end
    // can go: a held end keeps nothing past it, so that a turn back moves it at once
    const put = (end << 32) + adjusting.rest + @as(i64, moved) * Platter.count_frames;
    const lowest: i64, const highest: i64 = switch (adjusting.end) {
        .in => .{ 0, @as(i64, l.out) - 1 },
        .out => .{ @as(i64, l.in) + 1, playing.frames },
    };
    const nearest = std.math.clamp((put + (1 << 31)) >> 32, lowest, highest);
    const rest = std.math.clamp(put - (nearest << 32), @as(i64, if (nearest == lowest) 0 else -(1 << 31)), @as(i64, if (nearest == highest) 0 else (1 << 31) - 1));
    var to = l;
    switch (adjusting.end) {
        .in => to.in = @intCast(nearest),
        .out => to.out = @intCast(nearest),
    }
    playing.loop = .{ .looping = to };
    playing.adjusting = .{ .end = adjusting.end, .rest = @intCast(rest) };
    if (playing.at.frame >= to.out) {
        playing.at = .{ .frame = to.in };
        return .reloop;
    }
    return null;
}

/// The slider read: it writes the tempo once it has caught it, unless the tempo is locked.
/// It catches the tempo when a reading reaches it or passes it.
fn slid(deck: *Deck, slider: command.Slider) void {
    const was = deck.tempo.slider;
    if (was) |w| if (w.readings == slider.readings) return;
    deck.tempo.slider = slider;
    if (deck.tempo.locked) return;
    if (!deck.tempo.caught) {
        const tempo = deck.tempo.ppm;
        const reached = slider.ppm == tempo or if (was) |w| (w.ppm < tempo) != (slider.ppm < tempo) else false;
        if (!reached) return;
        deck.tempo.caught = true;
    }
    setTempo(deck, slider.ppm);
}

/// `motor` gone towards `target` by one block of a change of a speed of one in `time_ms`;
/// at once when the time is 0.
fn approach(motor: Step, target: Step, time_ms: u16) Step {
    if (time_ms == 0) return target;
    const most: Step = @divTrunc(unit * block.block_frames * 1000, @as(i64, config.arena.rate) * time_ms);
    return if (target > motor) @min(target, motor + most) else @max(target, motor - most);
}

/// `motor` bent by `ppm` parts a million of itself: a still motor is not bent.
fn bend(motor: Step, ppm: i64) Step {
    return motor + tracker.partsOf(motor, ppm);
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
    /// A scrub jumped the playhead at the block's start: a cut.
    jumped: bool = false,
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

/// What a block is to be, as the step gives it: the deck as the block begins, and how the
/// block moves it.
pub const Stepped = struct {
    /// The deck as the block begins: its platter after what the clock moved, and a loaded
    /// deck's place where a rest or a scrub put it, its motor, step and slide the block's.
    deck: Deck,
    /// The step the block slides from, and the step it asks.
    from: Step = 0,
    asked: Step = 0,
    /// A held platter's place, in 2^-32 of a frame: what a block held at the greatest step
    /// gives up is measured from it.
    held_place: ?i64 = null,
    /// A scrub jumped the playhead.
    jumped: bool = false,
    /// A held platter's correction in the step.
    correction: Step = 0,
    /// The platter was read past the newest reply while it moved.
    past_newest: bool = false,
    /// What the clock alone moved in the platter's state machine that is counted.
    noted: ?platter.Noted = null,
    /// The tracker's answer at the block's time on the platter.
    platter_at: tracker.At,
};

/// The step of the deck's next block, and the deck as it begins (spec/deck.md, "A block's
/// step"). Pure: the deck, its tracker and the turn's wake give it, and nothing is read of a
/// track. A deck that is empty or stopped has its step of 0 by this same call. The platter
/// is read `look_back_ms` before `wake_ns`, or at a reply that showed it stopped.
pub fn step(deck: Deck, jog_: *const Tracker, limits: *const platter.Limits, wake_ns: u64) Stepped {
    var after = deck;
    const t = jog_.readAt(.from(wake_ns));
    const ticked = Platter.tick(deck.platter, jog_, seenOf(deck, limits, wake_ns), t);
    after.platter = ticked.state;
    const a = jog_.at(t);
    const past_newest = a.speed != 0 and jog_.pastNewest(t);
    switch (deck.track) {
        .empty => {
            // no stem: the platter tracked
            switch (after.platter) {
                .scrub => |*scrub| scrub.last = jog_.count,
                .free, .nudge, .held, .spin => {},
            }
            return .{ .deck = after, .past_newest = past_newest, .noted = ticked.noted, .platter_at = a };
        },
        .loaded => |playing| {
            var now = playing;
            const wants: Step = if (playing.transport == .playing) stepOf(deck.tempo.ppm) else 0;
            const time = if (playing.transport == .playing) deck.settings.start_ms else deck.settings.brake_ms;
            const motor = approach(playing.motor, wants, time);
            var jumped = false;
            var held_place: ?i64 = null;
            var correction: Step = 0;
            // a held platter at rest: the record is where it is, heard at step 0
            var at_rest = false;
            // a spin whose deck has stopped is the platter followed until it is still, not a
            // wind-down of the deck's own
            if (after.platter == .spin and playing.transport == .stopped) after.platter = .{ .held = Platter.released(jog_, seenOf(deck, limits, wake_ns)) };
            const asked: Step = switch (after.platter) {
                .free => motor,
                .nudge => bend(motor, Platter.nudgePpm(limits.*, a.speed)),
                // the platter's speed and the correction that keeps the deck on its place;
                // the correction alone while the platter rests in its band
                .held => |*held| held: {
                    const resting = jog_.rested(t);
                    held.* = Platter.follow(limits.*, held.*, a.place, resting);
                    const moving = held.rest == null;
                    const f = held.follow;
                    const p: i64 = @intCast(within(held.anchor_frame + Platter.framesOfPlace(f - held.anchor_count), playing.frames));
                    held_place = p;
                    // at rest, under the hand or let go: the record stops where the platter
                    // stopped, so the deck is put on its place at once and silently, a still
                    // record heard at step 0, and never crawls back to it (a deck that ran on
                    // past a platter stopped under the hand and crawled back at the floor
                    // drifts)
                    if (resting) {
                        at_rest = true;
                        now.at = .of(@intCast(p));
                        break :held 0;
                    }
                    const c = Platter.correction(limits.*, p - @as(i64, @intCast(playing.at.fixed())), a.speed);
                    correction = c;
                    break :held if (moving) a.speed + c else c;
                },
                // a playing deck's let-go: from the last block's step to the tempo's at the lift
                // ramp, its own ramp. A stopped deck has no spin: its let-go is
                // the platter followed, above
                .spin => approach(playing.step, motor, deck.settings.lift_ms),
                // the motor, and the playhead jumped by the counts moved since the last block
                .scrub => |*scrub| scrub: {
                    const counts = jog_.count - scrub.last;
                    scrub.last = jog_.count;
                    if (counts != 0) {
                        const by: i64 = @intCast(@divTrunc(@as(i128, counts) * (@as(i128, jog.scrub_turn_frames) << 32), jog.counts_a_turn));
                        now.at = .of(within(@as(i64, @intCast(playing.at.fixed())) + by, playing.frames));
                        jumped = true;
                    }
                    break :scrub motor;
                },
            };
            // a spin that has reached the motor's step is free, its coast ignored
            if (after.platter == .spin and asked == motor) after.platter = .{ .free = .{ .coasting = a.speed != 0 } };
            // the block holds a step past the greatest and says so
            const to = resample.held(asked);
            // a block slides from the last block's step while the platter, the motor or a
            // spin moves the speed, and the one block after
            const moved_by_platter = switch (after.platter) {
                .free, .scrub => false,
                .nudge, .held, .spin => true,
            } or deck.platter == .spin;
            const slides = moved_by_platter or motor != wants or (time != 0 and playing.motor != wants);
            // a hand on the record is the platter's speed from its first block: a grab is never
            // a line from the spin or the motor it caught
            const grabbed = after.platter == .held and playing.made_as != .held;
            const from: Step = if (!grabbed and !at_rest and (slides or playing.slid)) playing.step else to;
            now.motor = motor;
            now.step = to;
            now.slid = slides;
            now.made_as = after.platter;
            after.track = .{ .loaded = now };
            return .{ .deck = after, .from = from, .asked = asked, .held_place = held_place, .jumped = jumped, .correction = correction, .past_newest = past_newest, .noted = ticked.noted, .platter_at = a };
        },
    }
}

/// Make `out`, the deck's block, from its track in `arena` at the step `stepped`, and say
/// what the deck is after it: where the block left it, a place past the greatest step given
/// up, and an end of the track met. `deck` is the deck before the step. A hot path, and one
/// path: a deck that is empty or stopped makes its block of silence by this same call.
pub fn make(comptime A: type, arena: *A, out: *[block.block_frames][2]f32, deck: Deck, stepped: Stepped) Rendered {
    var after = stepped.deck;
    switch (after.track) {
        .empty => {
            const made = block.make(A, arena, out, null, .{ .frame = 0 }, 0, 0, null, 0);
            return .{ .deck = after, .made = made, .step = 0, .ended = false, .past_newest = stepped.past_newest, .noted = stepped.noted, .platter_at = stepped.platter_at };
        },
        .loaded => |*now| {
            const was = deck.track.loaded;
            const made = block.make(A, arena, out, now.of, now.at, stepped.from, stepped.asked, now.loop.played(), now.frames);
            // run back off the track's start, the deck rests on its first frame
            const off_start = std.meta.eql(made.at, Position.before_start);
            now.at = if (off_start) .{ .frame = 0 } else made.at;
            // held past the greatest: the place the deck cannot reach is given up, the anchor
            // moved so that the deck is on it at the block's end
            var given_up: u32 = 0;
            if (made.held) switch (after.platter) {
                .held => |*held| if (stepped.held_place) |p| {
                    const e = p - @as(i64, @intCast(now.at.fixed()));
                    held.anchor_frame -= e;
                    given_up = @intCast(@min(std.math.maxInt(u32), @abs(e) >> 32));
                },
                .free, .nudge, .spin, .scrub => {},
            };
            // an end of the track stops the deck there, whatever was moving it; its start
            // only holds it, as a record's lead-in holds the needle
            const to = now.step;
            const at_end = made.ended and !off_start and (was.transport == .playing or to != 0);
            if (at_end) {
                now.transport = .stopped;
                now.motor = 0;
                now.step = 0;
                now.slid = false;
            }
            // an end is the block the end stopped playing, or that ran onto it: a hand pushing
            // the record on against it after is held there, block by block, and is not another
            const ended = at_end and (was.transport == .playing or !std.meta.eql(made.at, was.at));
            return .{ .deck = after, .made = made, .step = to, .ended = ended, .jumped = stepped.jumped, .given_up = given_up, .past_newest = stepped.past_newest, .noted = stepped.noted, .correction = stepped.correction, .platter_at = stepped.platter_at };
        },
    }
}

const testing = std.testing;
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

fn command_(deck: Deck, sent: Command) Next {
    return next(deck, &idle, deck_limits, .{ .command = sent }, 0);
}

fn loadedDeck(a: *Small) Deck {
    return command_(.{}, .{ .load = .{ .of = a.loaded(0), .frames = track_frames } }).deck;
}

/// PLAY pressed, as an edge of the jog's reply.
fn play(deck: Deck) Next {
    return next(deck, &idle, deck_limits, .{ .reply = .{ .pressed = .{ .play = true }, .ns = 0 } }, 0);
}

/// CUE pressed, and CUE let go, as edges of the jog's reply.
fn cueDown(deck: Deck) Next {
    return next(deck, &idle, deck_limits, .{ .reply = .{ .pressed = .{ .cue = true }, .ns = 0 } }, 0);
}
fn cueUp(deck: Deck) Next {
    return next(deck, &idle, deck_limits, .{ .reply = .{ .pressed = .{ .cue_up = true }, .ns = 0 } }, 0);
}

/// The frame a block began on, from the counting track.
fn firstHeard(a: *Small, deck: *Deck) i32 {
    var out: [block.block_frames][2]f32 = undefined;
    const r = render(Small, a, &out, deck.*, &idle, deck_limits, 0);
    deck.* = r.deck;
    return frameOf(out[0]);
}

/// The controls' surface with these times and SHIFT, and the slider where it is.
fn surfaced(deck: Deck, surface: command.Surface) Deck {
    return next(deck, &idle, deck_limits, .{ .surface = surface }, 0).deck;
}

/// The slider read at `ppm`, its `n`th reading.
fn sliderAt(deck: Deck, ppm: i32, n: u32) Deck {
    return surfaced(deck, .{ .brake_ms = deck.settings.brake_ms, .start_ms = deck.settings.start_ms, .lift_ms = deck.settings.lift_ms, .shift = deck.shift, .slider = .{ .ppm = ppm, .readings = n } });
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

/// What one block of a change of `time_ms` moves a step by.
fn perBlock(time_ms: u16) Step {
    return @divTrunc(unit * block.block_frames * 1000, @as(i64, config.arena.rate) * time_ms);
}

test "a tempo of 0 is exactly the track's own step; a tempo is its part in a million; one past the limit is held to it" {
    try testing.expectEqual(unit, stepOf(0));
    try testing.expectEqual(unit + @divTrunc(unit, 10), stepOf(100_000));
    try testing.expectEqual(unit - @divTrunc(unit, 10), stepOf(-100_000));
    try testing.expectEqual(2 * unit, stepOf(config.deck.tempo_limit_ppm));
    try testing.expectEqual(@as(Step, 0), stepOf(-config.deck.tempo_limit_ppm));
    try testing.expectEqual(2 * unit, stepOf(std.math.maxInt(i32)));
    try testing.expectEqual(@as(Step, 0), stepOf(std.math.minInt(i32)));
}

test "a load holds the track from its first frame, stopped, at the deck's tempo; an unload holds nothing" {
    var a: Small = undefined;
    a.init(&memory);
    const tempo = sliderAt(.{}, 50_000, 1);
    const loaded = command_(tempo, .{ .load = .{ .of = a.loaded(0), .frames = 1234 } });
    try testing.expectEqual(@as(?Cut, null), loaded.cut);
    try testing.expectEqual(@as(i32, 50_000), loaded.deck.tempo.ppm);
    try testing.expectEqual(@as(u32, 1234), loaded.deck.track.loaded.frames);
    try testing.expectEqual(Position{ .frame = 0 }, loaded.deck.track.loaded.at);
    try testing.expectEqual(Transport.stopped, loaded.deck.track.loaded.transport);
    try testing.expectEqual(Track.empty, command_(loaded.deck, .unload).deck.track);
}

test "PLAY, an edge of the jog's reply, plays a stopped deck from its playhead and pauses a playing one there; an empty deck does nothing" {
    var a: Small = undefined;
    a.init(&memory);
    const started = play(loadedDeck(&a));
    try testing.expectEqual(@as(?Cut, .start), started.cut);
    try testing.expectEqual(Transport.playing, started.deck.track.loaded.transport);
    const paused = play(started.deck);
    try testing.expectEqual(@as(?Cut, .stop), paused.cut);
    try testing.expectEqual(Transport.stopped, paused.deck.track.loaded.transport);
    const empty = play(.{});
    try testing.expectEqual(@as(?Cut, null), empty.cut);
    try testing.expectEqual(Track.empty, empty.deck.track);
    // a track taken from under a playing deck is a cut
    try testing.expectEqual(@as(?Cut, .replaced), command_(started.deck, .unload).cut);
}

test "the slider writes the tempo while unlocked and caught; TEMPO RESET: it unlocks, with SHIFT down it locks, else the tempo is 0; after either the slider catches up" {
    var deck = sliderAt(.{}, 30_000, 1);
    try testing.expectEqual(@as(i32, 30_000), deck.tempo.ppm);
    // the same reading again moves nothing
    deck = sliderAt(deck, 30_000, 1);
    // TEMPO RESET, unlocked, no SHIFT: 0, and the slider not caught
    deck = command_(deck, .{ .tempo_reset = .{ .shift = false } }).deck;
    try testing.expectEqual(@as(i32, 0), deck.tempo.ppm);
    try testing.expect(!deck.tempo.caught);
    // the slider moved, still above 0: nothing; brought down past 0: caught, and it writes
    deck = sliderAt(deck, 20_000, 2);
    try testing.expectEqual(@as(i32, 0), deck.tempo.ppm);
    deck = sliderAt(deck, -5_000, 3);
    try testing.expect(deck.tempo.caught);
    try testing.expectEqual(@as(i32, -5_000), deck.tempo.ppm);
    // SHIFT down and TEMPO RESET: locked; the slider moves nothing
    deck = command_(deck, .{ .tempo_reset = .{ .shift = true } }).deck;
    try testing.expect(deck.tempo.locked);
    deck = sliderAt(deck, 40_000, 4);
    try testing.expectEqual(@as(i32, -5_000), deck.tempo.ppm);
    // TEMPO RESET while locked unlocks, the tempo kept, and the slider catches up to it
    deck = command_(deck, .{ .tempo_reset = .{ .shift = false } }).deck;
    try testing.expect(!deck.tempo.locked and !deck.tempo.caught);
    try testing.expectEqual(@as(i32, -5_000), deck.tempo.ppm);
    deck = sliderAt(deck, 35_000, 5);
    try testing.expectEqual(@as(i32, -5_000), deck.tempo.ppm);
    deck = sliderAt(deck, -10_000, 6);
    try testing.expectEqual(@as(i32, -10_000), deck.tempo.ppm);
}

test "with a start time, a change of the tempo while playing is at once, an exact step; during a start it is where the start goes" {
    var a: Small = undefined;
    a.init(&memory);
    const track = counting();
    place(&a, &track);
    var deck = play(surfaced(loadedDeck(&a), .{ .start_ms = 50 })).deck;
    _ = renderBlocks(&a, &deck, 20);
    try testing.expectEqual(unit, deck.track.loaded.motor);
    deck = sliderAt(deck, 80_000, 1);
    const moved_ = renderBlocks(&a, &deck, 1);
    try testing.expectEqual(stepOf(80_000), moved_.step);
    try testing.expect(!moved_.deck.track.loaded.slid);
    // paused at once, played again: during the start a tempo is where the start goes
    deck = surfaced(deck, .{ .start_ms = 50, .slider = deck.tempo.slider });
    deck = play(deck).deck;
    _ = renderBlocks(&a, &deck, 1);
    deck = play(deck).deck;
    try testing.expectEqual(perBlock(50), renderBlocks(&a, &deck, 1).step);
    deck = sliderAt(deck, -80_000, 2);
    try testing.expectEqual(2 * perBlock(50), renderBlocks(&a, &deck, 1).step);
    _ = renderBlocks(&a, &deck, 20);
    try testing.expectEqual(stepOf(-80_000), renderBlocks(&a, &deck, 1).step);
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
    try testing.expectEqual(Track.empty, none.deck.track);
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

test "a tempo moves the playhead by its step a frame: a tenth up, a block is 140.8 of the track's frames" {
    var a: Small = undefined;
    a.init(&memory);
    const track = counting();
    place(&a, &track);
    var deck = play(sliderAt(loadedDeck(&a), 100_000, 1)).deck;
    const made = renderBlocks(&a, &deck, 1);
    try testing.expectEqual(stepOf(100_000), made.step);
    try testing.expectEqual(@as(u32, 140), made.deck.track.loaded.at.frame);
}

test "a deck that plays off its track's end is stopped there and says so once; PLAY at the end stays at the end" {
    var a: Small = undefined;
    a.init(&memory);
    const track = counting();
    place(&a, &track);
    var deck = play(loadedDeck(&a)).deck;
    var ends: u32 = 0;
    for (0..track_frames / block.block_frames + 2) |_| ends += @intFromBool(renderBlocks(&a, &deck, 1).ended);
    try testing.expectEqual(@as(u32, 1), ends);
    try testing.expectEqual(Transport.stopped, deck.track.loaded.transport);
    try testing.expectEqual(Position{ .frame = track_frames }, deck.track.loaded.at);
    deck = play(deck).deck;
    try testing.expect(renderBlocks(&a, &deck, 1).ended);
    try testing.expectEqual(Position{ .frame = track_frames }, deck.track.loaded.at);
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

test "with a brake time PLAY again is no cut: the step falls in a line, a brake's share a block, to nothing, then the deck is still" {
    var a: Small = undefined;
    a.init(&memory);
    const track = counting();
    place(&a, &track);
    var deck = play(surfaced(loadedDeck(&a), .{ .brake_ms = 50 })).deck;
    _ = renderBlocks(&a, &deck, 2);
    const paused = play(deck);
    try testing.expectEqual(@as(?Cut, null), paused.cut);
    deck = paused.deck;
    var last_step: Step = unit;
    var blocks: u32 = 0;
    while (true) : (blocks += 1) {
        const r = renderBlocks(&a, &deck, 1);
        if (r.step == 0) break;
        try testing.expectEqual(@max(0, last_step - perBlock(50)), r.step);
        last_step = r.step;
        try testing.expect(blocks < 100);
    }
    try testing.expectEqual(@as(u32, 17), blocks);
    const at = deck.track.loaded.at;
    const still = renderBlocks(&a, &deck, 3);
    try testing.expect(still.made.still);
    try testing.expectEqual(at, still.deck.track.loaded.at);
}

test "with a start time PLAY is no cut: the step rises in a line from nothing to the tempo's, then holds" {
    var a: Small = undefined;
    a.init(&memory);
    const track = counting();
    place(&a, &track);
    var deck = sliderAt(surfaced(loadedDeck(&a), .{ .start_ms = 50 }), 100_000, 1);
    const started = play(deck);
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
    try testing.expectEqual(@as(u32, 18), blocks);
}

/// A hand at the jog: the replies it makes, each through the deck's tracker and applied to
/// the deck, as the deck's thread does.
const Hand = struct {
    jog: Tracker = .{},
    raw: u16 = 1000,
    seq: u32 = 0,
    touch: bool = false,
    shift: bool = false,
    /// The period the last reply carried: a reply that changes only the touch carries it
    /// still, as the jog's microcontroller does.
    period: ?u16 = null,
    /// What the last event or block counted.
    noted: ?platter.Noted = null,

    /// A reply at `ns`, the count moved by `moved` with the period `period`.
    fn reply(h: *Hand, deck: *Deck, ns: u64, moved: i32, period: ?u16) void {
        h.raw = @bitCast(@as(i16, @bitCast(h.raw)) +% @as(i16, @intCast(moved)));
        h.period = period;
        const r: Sample = .{ .down = moved < 0, .touch = h.touch, .count = h.raw, .period = period };
        const edges = h.jog.feed(r, .from(ns), h.seq);
        h.seq +%= 1;
        const n = next(deck.*, &h.jog, deck_limits, .{ .reply = .{ .edges = edges, .ns = ns } }, ns);
        deck.* = n.deck;
        if (n.noted) |noted| h.noted = noted;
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
        if (r.noted) |noted| h.noted = noted;
        return r;
    }
};

/// The jog's period for a speed of `thousandths` of the record's: 289.35 / speed.
fn periodFor(thousandths: u32) u16 {
    return @intCast(289_352 / thousandths);
}

/// A track long enough for a hand to scratch on: lane 0, its 64 pages, silence.
fn longTrack(a: *Small) Deck {
    a.init(&memory);
    var page: u32 = 0;
    const quiet: [page_frames][2]i32 = @splat(.{ 1000, 1000 });
    _ = a.reserve(0, 64);
    while (page < 64) : (page += 1) {
        const ticket = a.take(0, page).fresh;
        sample.store(a.bytes(ticket).?, &quiet);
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

test "a steady drag, its replies 1 ms +-0.5 ms apart with 1 to 4 counts each: the step moves less than 0.5% from block to block" {
    var a: Small = undefined;
    var deck = longTrack(&a);
    deck.track.loaded.at = .{ .frame = 1000 };
    var h = handAt(&deck, 0);
    h.press(&deck, 1 * ms, true);
    // the record's speed: 3.6 counts a millisecond, the period 289
    const gaps = [_]u64{ 500_000, 1_500_000, 1_000_000, 700_000, 1_300_000, 900_000, 1_100_000 };
    var t: u64 = 1 * ms;
    var sent: i64 = 0;
    var wake: u64 = 5 * ms;
    var g: usize = 0;
    var last_step: ?Step = null;
    for (0..80) |n| {
        while (t + gaps[g % gaps.len] <= wake) {
            t += gaps[g % gaps.len];
            g += 1;
            const due: i64 = @intCast((t - 1 * ms) * 36 / (10 * ms));
            h.reply(&deck, t, @intCast(due - sent), 289);
            sent = due;
        }
        const r = h.block_(&a, &deck, wake);
        wake += block_ns;
        if (n >= 20) {
            if (last_step) |was| try testing.expect(@abs(r.step - was) * 200 < unit);
            last_step = r.step;
        }
    }
    try testing.expect(deck.platter == .held);
    // and it is the record's speed, near enough
    try testing.expect(@abs(last_step.? - unit) * 50 < unit);
}

test "ten held turns forwards through the 16-bit wrap: the held place is ten turns of the track on, to within one count; and back where it began, to within one count" {
    var a: Small = undefined;
    var deck = longTrack(&a);
    // a track of ten turns and more, longer than the test's arena holds: the place is the
    // deck's own sum, its anchor and the follow point, which the block then follows (the
    // next case sees the deck reach its place)
    deck.track.loaded.frames = 1 << 30;
    deck.track.loaded.at = .{ .frame = 1_000_000 };
    var h: Hand = .{ .raw = 64_000 };
    h.reply(&deck, 0, 0, null);
    h.press(&deck, 1 * ms, true);
    const start = deck.platter.held.anchor_frame;
    // 64,800 counts in 4s a millisecond, the platter at 1.1 records
    var t: u64 = 1 * ms;
    var wake: u64 = 4 * ms;
    for (0..16_200) |_| {
        t += 1 * ms;
        while (wake < t) : (wake += block_ns) _ = h.block_(&a, &deck, wake);
        h.reply(&deck, t, 4, 260);
    }
    // the hand at rest: the place is where the count is
    for (0..200) |_| {
        _ = h.block_(&a, &deck, wake);
        wake += block_ns;
    }
    const ten_turns: i64 = 10 * (@as(i64, config.deck.jog.turn_frames) << 32);
    try testing.expect(@abs(heldPlace(deck) - (start + ten_turns)) <= Platter.count_frames);
    // and back the ten turns
    for (0..16_200) |_| {
        t += 1 * ms;
        while (wake < t) : (wake += block_ns) _ = h.block_(&a, &deck, wake);
        h.reply(&deck, t, -4, 260);
    }
    for (0..200) |_| {
        _ = h.block_(&a, &deck, wake);
        wake += block_ns;
    }
    try testing.expect(@abs(heldPlace(deck) - start) <= Platter.count_frames);
}

/// A held deck's place: its anchor's frame and the follow point's movement since.
fn heldPlace(deck: Deck) i64 {
    const held = deck.platter.held;
    return held.anchor_frame + Platter.framesOfPlace(held.follow - held.anchor_count);
}

test "a hand pushing a held record on against its track's end counts one end: the block that ran onto it" {
    var a: Small = undefined;
    var deck = longTrack(&a);
    // a turn's frames short of the end, forwards at twice the record's speed until well past it
    deck.track.loaded.at = .{ .frame = 64 * page_frames - 400 };
    var h = handAt(&deck, 0);
    h.press(&deck, 1 * ms, true);
    var t: u64 = 1 * ms;
    var wake: u64 = 4 * ms;
    var ends: u32 = 0;
    for (0..200) |_| {
        t += 1 * ms;
        while (wake < t) : (wake += block_ns) ends += @intFromBool(h.block_(&a, &deck, wake).ended);
        h.reply(&deck, t, 7, periodFor(1944));
    }
    try testing.expectEqual(@as(u32, 1), ends);
    try testing.expectEqual(@as(u32, 64 * page_frames), deck.track.loaded.at.frame);
}

test "a held deck moved a tenth of a turn and left at rest comes to its place, to within the correction's dead band" {
    var a: Small = undefined;
    var deck = longTrack(&a);
    deck.track.loaded.at = .{ .frame = 2000 };
    var h = handAt(&deck, 0);
    h.press(&deck, 1 * ms, true);
    var t: u64 = 1 * ms;
    var wake: u64 = 4 * ms;
    // 648 counts, three a millisecond
    for (0..216) |_| {
        t += 1 * ms;
        while (wake < t) : (wake += block_ns) _ = h.block_(&a, &deck, wake);
        h.reply(&deck, t, 3, periodFor(833));
    }
    for (0..300) |_| {
        _ = h.block_(&a, &deck, wake);
        wake += block_ns;
    }
    const at: i64 = @intCast(deck.track.loaded.at.fixed());
    // at rest within the correction's dead band of a count, give or take its last block's line
    try testing.expect(@abs(heldPlace(deck) - at) <= 2 * Platter.count_frames);
    // and that place is the tenth of a turn exactly, but for the count past the newest reply
    // a platter between counts may be (spec/controls.md, "What it answers")
    const tenth: i64 = Platter.framesOfPlace(648 * tracker.one);
    try testing.expect(@abs(heldPlace(deck) - ((2000 << 32) + tenth)) <= Platter.count_frames);
}

test "a resting hand rocking the count within the band: the deck still and silent, its place kept" {
    var a: Small = undefined;
    var deck = longTrack(&a);
    deck.track.loaded.at = .{ .frame = 5000 };
    var h = handAt(&deck, 0);
    h.press(&deck, 1 * ms, true);
    const at = deck.track.loaded.at;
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
    try testing.expectEqual(at, deck.track.loaded.at);
}

test "a let-go on a playing deck returns to the tempo at the lift ramp: from -3 in four times the lift" {
    var a: Small = undefined;
    var deck = play(surfaced(longTrack(&a), .{ .lift_ms = 100 })).deck;
    deck.track.loaded.at = .{ .frame = 10_000 };
    var h = handAt(&deck, 0);
    var wake: u64 = 3 * ms;
    for (0..4) |_| {
        _ = h.block_(&a, &deck, wake);
        wake += block_ns;
    }
    h.press(&deck, wake, true);
    // a backspin at -3: 10.8 counts a millisecond back, its period 96
    var t = wake;
    for (0..40) |_| {
        t += 1 * ms;
        while (wake < t) : (wake += block_ns) _ = h.block_(&a, &deck, wake);
        h.reply(&deck, t, -11, 96);
    }
    try testing.expect(deck.track.loaded.step < -2 * unit);
    h.press(&deck, wake, false);
    try testing.expect(deck.platter == .spin);
    // each block a lift's share nearer the tempo's step: four speeds in four lifts
    var blocks: u32 = 0;
    while (deck.platter == .spin) : (blocks += 1) {
        _ = h.block_(&a, &deck, wake);
        wake += block_ns;
        try testing.expect(blocks < 1000);
    }
    try testing.expectEqual(unit, deck.track.loaded.step);
    const lift_blocks = 100 * config.arena.rate / (1000 * block.block_frames);
    try testing.expect(blocks >= 3 * lift_blocks and blocks <= 5 * lift_blocks);
    try testing.expect(deck.platter == .free);
}

test "a let-go on a stopped deck goes on following the platter exactly as it coasts, the hand's spin carried on, until it is still: then Free, stopped, where the counts put it" {
    var a: Small = undefined;
    // a long brake, which a let-go on a stopped deck does not run: the platter is followed
    var deck = surfaced(longTrack(&a), .{ .brake_ms = 2000 });
    deck.track.loaded.at = .{ .frame = 1000 };
    var h = handAt(&deck, 0);
    h.press(&deck, 1 * ms, true);
    const anchor = deck.platter.held.anchor_frame;
    var t: u64 = 1 * ms;
    var wake: u64 = 4 * ms;
    var counted: i64 = 0;
    // scratched forwards at twice the record's speed for 30 ms
    for (0..30) |_| {
        t += 1 * ms;
        while (wake < t) : (wake += block_ns) _ = h.block_(&a, &deck, wake);
        h.reply(&deck, t, 7, periodFor(1944));
        counted += 7;
    }
    // let go: the jog coasts on, slowing by its friction, and the deck follows it
    h.press(&deck, t, false);
    try testing.expect(deck.platter == .held);
    const coast = [_]i32{ 6, 6, 5, 5, 4, 4, 3, 3, 2, 2, 2, 1, 1, 1 };
    for (coast) |counts| {
        t += 1 * ms;
        // its period what those counts in a millisecond are: 3.6 a millisecond is the record's
        while (wake < t) : (wake += block_ns) {
            _ = h.block_(&a, &deck, wake);
            try testing.expect(deck.platter == .held);
        }
        h.reply(&deck, t, counts, periodFor(@intCast(@as(i32, 278) * counts)));
        counted += counts;
    }
    // still: the hold ends after the release time, Free and stopped
    var blocks: u32 = 0;
    while (deck.platter != .free) : (blocks += 1) {
        _ = h.block_(&a, &deck, wake);
        wake += block_ns;
        try testing.expect(blocks < 200);
    }
    try testing.expectEqual(@as(Step, 0), deck.track.loaded.step);
    // and the deck is where every count, the coast's included, put the track
    const want = anchor + Platter.framesOfPlace(counted * tracker.one);
    try testing.expect(@abs(@as(i64, @intCast(deck.track.loaded.at.fixed())) - want) <= Platter.count_frames);
}

/// A reply of a coasting platter: `gap_ms` after the last, the count moved by `counts`, its
/// period that of `thousandths` of the record's speed (0: no period).
const Coasting = struct { gap_ms: u64, counts: i32, thousandths: u32 };

/// `n` replies, each `r`.
fn repeat(comptime n: usize, comptime r: Coasting) [n]Coasting {
    return @splat(r);
}

/// A let-go on a stopped deck and the platter's coast after it, as its replies come.
const Coast = struct {
    /// What the case is for.
    what: []const u8,
    /// The hand rested on the platter, the count standing, before it let go.
    rested: bool = false,
    replies: []const Coasting,
    /// After the last reply, a reply each millisecond for this long with the count standing and
    /// the last period still in it (as a key's or the touch's reply carries it).
    standing_ms: u32 = 0,
    /// Then this long with no reply at all, blocks made: a jog's link sends only when something
    /// changed, so after a platter's last count nothing comes.
    silent_ms: u32 = 0,
};

const coasts = [_]Coast{
    .{ .what = "a hand rested before the let-go, each of the spin's replies moving less than the band", .rested = true, .replies = &(repeat(20, .{ .gap_ms = 5, .counts = 20, .thousandths = 1111 })) },
    .{ .what = "a stall before the last reply, its counts less than the band", .replies = &(repeat(10, .{ .gap_ms = 5, .counts = 20, .thousandths = 1111 }) ++ .{Coasting{ .gap_ms = 15, .counts = 12, .thousandths = 1111 }}) },
    .{ .what = "every reply stalled 40 ms, its period faster than its counts came", .replies = &(repeat(6, .{ .gap_ms = 40, .counts = 20, .thousandths = 1111 })) },
    .{ .what = "a coast slowing to a tail under the still speed, its counts ever further apart", .replies = &.{
        .{ .gap_ms = 2, .counts = 7, .thousandths = 1000 }, .{ .gap_ms = 2, .counts = 5, .thousandths = 700 },
        .{ .gap_ms = 3, .counts = 4, .thousandths = 400 },  .{ .gap_ms = 5, .counts = 3, .thousandths = 170 },
        .{ .gap_ms = 8, .counts = 2, .thousandths = 70 },   .{ .gap_ms = 12, .counts = 1, .thousandths = 30 },
        .{ .gap_ms = 18, .counts = 1, .thousandths = 20 },  .{ .gap_ms = 24, .counts = 1, .thousandths = 15 },
    } },
    .{ .what = "a tail under the still speed, then silence until the hold has ended", .silent_ms = 600, .replies = &.{
        .{ .gap_ms = 3, .counts = 6, .thousandths = 600 }, .{ .gap_ms = 5, .counts = 4, .thousandths = 250 },
        .{ .gap_ms = 8, .counts = 2, .thousandths = 80 },  .{ .gap_ms = 12, .counts = 1, .thousandths = 30 },
        .{ .gap_ms = 20, .counts = 1, .thousandths = 20 },
    } },
    .{ .what = "a spin at the record's speed stopped dead, then replies with the count standing and the period still in them", .standing_ms = 80, .replies = &repeat(10, .{ .gap_ms = 2, .counts = 7, .thousandths = 1000 }) },
    .{ .what = "a spin at the record's speed stopped dead, then silence until the hold has ended", .silent_ms = 600, .replies = &repeat(10, .{ .gap_ms = 2, .counts = 7, .thousandths = 1000 }) },
    .{ .what = "a flick at 3 slowing, a stall in its middle", .replies = &(repeat(8, .{ .gap_ms = 2, .counts = 22, .thousandths = 3000 }) ++ .{ Coasting{ .gap_ms = 30, .counts = 16, .thousandths = 2200 }, Coasting{ .gap_ms = 2, .counts = 8, .thousandths = 1100 }, Coasting{ .gap_ms = 14, .counts = 3, .thousandths = 300 } }) },
    .{ .what = "a coast whose replies come in bursts 300 ms apart, each hold over before the next burst", .replies = &(repeat(5, .{ .gap_ms = 1, .counts = 4, .thousandths = 1111 }) ++ .{Coasting{ .gap_ms = 300, .counts = 4, .thousandths = 1111 }} ++ repeat(4, .{ .gap_ms = 1, .counts = 4, .thousandths = 1111 }) ++ .{Coasting{ .gap_ms = 300, .counts = 4, .thousandths = 1111 }} ++ repeat(4, .{ .gap_ms = 1, .counts = 4, .thousandths = 1111 }) ++ .{Coasting{ .gap_ms = 300, .counts = 4, .thousandths = 1111 }} ++ repeat(4, .{ .gap_ms = 1, .counts = 4, .thousandths = 1111 })) },
    .{ .what = "a backspin, a stall before its last reply", .rested = true, .replies = &(repeat(12, .{ .gap_ms = 3, .counts = -21, .thousandths = 1944 }) ++ .{Coasting{ .gap_ms = 20, .counts = -9, .thousandths = 500 }}) },
};

test "a let-go on a stopped deck ends where every count put the track, within one count, whatever the coast's speed and however its replies came" {
    var failed = false;
    each: for (coasts) |coast| {
        var a: Small = undefined;
        var deck = surfaced(longTrack(&a), .{ .brake_ms = 2000 });
        deck.track.loaded.at = .{ .frame = 8000 };
        var h = handAt(&deck, 0);
        h.press(&deck, 1 * ms, true);
        const anchor = deck.platter.held.anchor_frame;
        var t: u64 = 1 * ms;
        var wake: u64 = 4 * ms;
        var counted: i64 = 0;
        const way: i32 = if (coast.replies[0].counts < 0) -1 else 1;
        // dragged at twice the record's speed for 10 ms
        for (0..10) |_| {
            t += 1 * ms;
            while (wake < t) : (wake += block_ns) _ = h.block_(&a, &deck, wake);
            h.reply(&deck, t, 7 * way, periodFor(1944));
            counted += 7 * way;
        }
        if (coast.rested) {
            // the hand still on the platter for 300 ms, the count standing: at rest in its band
            for (0..300) |_| {
                t += 1 * ms;
                while (wake < t) : (wake += block_ns) _ = h.block_(&a, &deck, wake);
                h.reply(&deck, t, 0, null);
            }
        }
        h.press(&deck, t, false);
        for (coast.replies) |r| {
            t += r.gap_ms * ms;
            while (wake <= t) : (wake += block_ns) _ = h.block_(&a, &deck, wake);
            h.reply(&deck, t, r.counts, if (r.thousandths == 0) null else periodFor(r.thousandths));
            counted += r.counts;
        }
        const last = coast.replies[coast.replies.len - 1];
        for (0..coast.standing_ms) |_| {
            t += 1 * ms;
            while (wake < t) : (wake += block_ns) _ = h.block_(&a, &deck, wake);
            h.reply(&deck, t, 0, if (last.thousandths == 0) null else periodFor(last.thousandths));
        }
        t += @as(u64, coast.silent_ms) * ms;
        while (wake <= t) : (wake += block_ns) _ = h.block_(&a, &deck, wake);
        // the platter still, its replies saying so, until the deck is Free
        var blocks: u32 = 0;
        while (deck.platter != .free) : (blocks += 1) {
            t += 1 * ms;
            while (wake < t) : (wake += block_ns) _ = h.block_(&a, &deck, wake);
            h.reply(&deck, t, 0, null);
            if (blocks > 2000) {
                std.debug.print("{s}: never Free, {any}\n", .{ coast.what, deck.platter });
                failed = true;
                continue :each;
            }
        }
        const want = anchor + Platter.framesOfPlace(counted * tracker.one);
        const at: i64 = @intCast(deck.track.loaded.at.fixed());
        if (deck.track.loaded.step != 0 or @abs(at - want) > Platter.count_frames) {
            std.debug.print("{s}: Free at {d} frames, the counts at {d}, its step {d}\n", .{ coast.what, at >> 32, want >> 32, deck.track.loaded.step });
            failed = true;
        }
    }
    try testing.expect(!failed);
}

/// A platter turned at a steady speed and stopped dead: its replies `cadence_ms` apart.
const Stop = struct {
    what: []const u8,
    thousandths: u32,
    cadence_ms: u32,
    /// Held under the hand to the stop; else let go before it, the deck stopped.
    touched: bool,
};

const stops = [_]Stop{
    .{ .what = "the record's speed, replies 1 ms apart, let go", .thousandths = 1000, .cadence_ms = 1, .touched = false },
    .{ .what = "the record's speed, replies 1 ms apart, under the hand", .thousandths = 1000, .cadence_ms = 1, .touched = true },
    .{ .what = "a flick at 3, replies 1 ms apart, let go", .thousandths = 3000, .cadence_ms = 1, .touched = false },
    .{ .what = "a flick at 3, replies 2 ms apart, under the hand", .thousandths = 3000, .cadence_ms = 2, .touched = true },
    .{ .what = "the record's speed, replies 10 ms apart, let go", .thousandths = 1000, .cadence_ms = 10, .touched = false },
};

/// The counts a platter stopped dead at `thousandths` may run the deck on: the speed stands
/// until the next count was due, a cadence on, and a block more, since a block reads the
/// platter once at its time and slides its step across its 2.9 ms; then it falls by stock's
/// formula, two counts over the time overdue, from the period's time to the still speed's
/// 11.1 ms; and a count either way for where between counts the platter stopped and the
/// deck's own dead band. Stock's 10 ms wait ran the deck 35 counts past at the record's speed.
fn runOn(thousandths: u32, cadence_ms: u32) f64 {
    const speed: f64 = @as(f64, @floatFromInt(thousandths)) / 1000;
    const counts_a_ms = speed * 3.6;
    const period_ms = 2 / counts_a_ms;
    const block_ms: f64 = @as(f64, @floatFromInt(block_ns)) / ms;
    return counts_a_ms * (@as(f64, @floatFromInt(cadence_ms)) + block_ms) + 2 * @log(11.1 / period_ms) + 2;
}

test "a platter stopped dead runs the deck on no further than its cadence and stock's formula allow, and the deck ends within one count of it" {
    var failed = false;
    for (stops) |stop| {
        var a: Small = undefined;
        var deck = surfaced(longTrack(&a), .{ .brake_ms = 2000 });
        deck.track.loaded.at = .{ .frame = 3000 };
        var h = handAt(&deck, 0);
        h.press(&deck, 1 * ms, true);
        const anchor = deck.platter.held.anchor_frame;
        var t: u64 = 1 * ms;
        var wake: u64 = 4 * ms;
        var counted: i64 = 0;
        // counts a reply at the speed and the cadence, 3.6 a millisecond at the record's, and
        // the period from their actual rate, as a platter's is
        const each: i32 = @intCast(@divTrunc(@as(u64, stop.thousandths) * 36 * stop.cadence_ms, 10_000));
        const actual: u32 = @intCast(@divTrunc(@as(u64, @intCast(each)) * 10_000, 36 * @as(u64, stop.cadence_ms)));
        var past: i64 = 0;
        for (0..@divTrunc(60, stop.cadence_ms) + 1) |n| {
            t += @as(u64, stop.cadence_ms) * ms;
            while (wake < t) : (wake += block_ns) _ = h.block_(&a, &deck, wake);
            if (n == 3 and !stop.touched) h.press(&deck, t, false);
            h.reply(&deck, t, each, periodFor(actual));
            counted += each;
        }
        // stopped dead: nothing more comes; blocks for 600 ms
        const want = anchor + Platter.framesOfPlace(counted * tracker.one);
        for (0..@divTrunc(600 * ms, block_ns)) |_| {
            _ = h.block_(&a, &deck, wake);
            wake += block_ns;
            past = @max(past, @as(i64, @intCast(deck.track.loaded.at.fixed())) - want);
        }
        const allowed: i64 = @intFromFloat(runOn(actual, stop.cadence_ms) * @as(f64, @floatFromInt(Platter.count_frames)));
        const at: i64 = @intCast(deck.track.loaded.at.fixed());
        if (past > allowed) {
            std.debug.print("{s}: ran {d} frames past the platter, {d} allowed\n", .{ stop.what, past >> 32, allowed >> 32 });
            failed = true;
        }
        if (@abs(at - want) > Platter.count_frames or (!stop.touched and deck.platter != .free)) {
            std.debug.print("{s}: at {d} frames, the counts at {d}, {t}\n", .{ stop.what, at >> 32, want >> 32, deck.platter });
            failed = true;
        }
    }
    try testing.expect(!failed);
}

test "a held platter turned steadily, its replies 10 ms apart, is heard steadily: no block's step falls away between them" {
    var a: Small = undefined;
    var deck = longTrack(&a);
    deck.track.loaded.at = .{ .frame = 1000 };
    var h = handAt(&deck, 0);
    h.press(&deck, 1 * ms, true);
    var t: u64 = 1 * ms;
    var wake: u64 = 4 * ms;
    // twice the record's speed: 72 counts every 10 ms, the period 144
    for (0..30) |n| {
        t += 10 * ms;
        while (wake < t) : (wake += block_ns) {
            const r = h.block_(&a, &deck, wake);
            // past the first replies, the platter read at every block at the replies' speed,
            // never fallen between them; the step that and the correction's 15% of it at most
            const speed = Tracker.speedOf(periodFor(2000));
            if (n >= 2) {
                try testing.expectEqual(speed, r.platter_at.speed);
                try testing.expect(@abs(r.step - speed) * 1_000_000 <= speed * config.deck.jog.correction_share_ppm + unit / 1000);
            }
        }
        h.reply(&deck, t, 72, periodFor(2000));
    }
}

test "a platter under the hand stopped dead from 5.6 times the record's speed: the first block that knows of the stop is silent and the deck on the platter's place, and it never crawls back" {
    for ([_]u32{ 1, 10 }) |cadence_ms| {
        var a: Small = undefined;
        var deck = longTrack(&a);
        deck.track.loaded.at = .{ .frame = 1000 };
        var h = handAt(&deck, 0);
        h.press(&deck, 1 * ms, true);
        const anchor = deck.platter.held.anchor_frame;
        var t: u64 = 1 * ms;
        var wake: u64 = 4 * ms;
        var counted: i64 = 0;
        // 20 counts a millisecond, 5.56 times the record's speed, the period from that rate
        const each: i32 = @intCast(20 * cadence_ms);
        for (0..@divTrunc(60, cadence_ms)) |_| {
            t += @as(u64, cadence_ms) * ms;
            while (wake < t) : (wake += block_ns) _ = h.block_(&a, &deck, wake);
            h.reply(&deck, t, each, periodFor(5556));
            counted += each;
        }
        // the hand stops it dead: the next reply has the count where it was and no period
        t += @as(u64, cadence_ms) * ms;
        while (wake < t) : (wake += block_ns) _ = h.block_(&a, &deck, wake);
        h.reply(&deck, t, 0, null);
        const want = anchor + Platter.framesOfPlace(counted * tracker.one);
        // the first block that knows of it: silent, at step 0, the deck on the place
        const first = h.block_(&a, &deck, wake);
        wake += block_ns;
        try testing.expect(first.made.still);
        try testing.expectEqual(@as(Step, 0), first.step);
        const at: i64 = @intCast(deck.track.loaded.at.fixed());
        try testing.expect(@abs(at - want) <= Platter.count_frames);
        // and there it stays, the hand still on it: no crawl back, nothing heard
        for (0..30) |_| {
            const r = h.block_(&a, &deck, wake);
            wake += block_ns;
            try testing.expect(r.made.still);
            try testing.expectEqual(at, @as(i64, @intCast(deck.track.loaded.at.fixed())));
        }
        try testing.expect(deck.platter == .held);
    }
}

test "a hold begun on an empty deck is anchored at a load where the platter is then, not where its last count before the load put it" {
    var a: Small = undefined;
    // the track's pages made, the deck empty
    _ = longTrack(&a);
    var deck: Deck = .{};
    var h = handAt(&deck, 0);
    // a stale count and then the far end's own, 20,000 counts on, before a track is loaded:
    // untouched on a motor at rest it is a hold by motion, on a deck with nothing to follow
    var wake: u64 = 3 * ms;
    h.reply(&deck, 1 * ms, 20_000, periodFor(1000));
    try testing.expect(deck.platter == .held);
    for (0..4) |_| {
        _ = h.block_(&a, &deck, wake);
        wake += block_ns;
    }
    // the track loaded: the hold goes on from where the platter is, at the track's first frame
    deck = next(deck, &h.jog, deck_limits, .{ .command = .{ .load = .{ .of = a.loaded(0), .frames = 64 * page_frames } } }, wake).deck;
    for (0..20) |_| {
        _ = h.block_(&a, &deck, wake);
        wake += block_ns;
    }
    try testing.expect(@abs(@as(i64, @intCast(deck.track.loaded.at.fixed()))) <= Platter.count_frames);
}

test "a hold that outlasts the jog's link going and coming back moves by the counts the platter moved meanwhile, through the wrap: the track's place does not jump" {
    var a: Small = undefined;
    var deck = longTrack(&a);
    deck.track.loaded.at = .{ .frame = 8000 };
    var h: Hand = .{ .raw = 65_530 };
    h.reply(&deck, 0, 0, null);
    h.press(&deck, 1 * ms, true);
    const anchor = deck.platter.held.anchor_frame;
    var wake: u64 = 4 * ms;
    for (0..20) |_| {
        _ = h.block_(&a, &deck, wake);
        wake += block_ns;
    }
    // the link goes for less than the release time: the touch taken as off, the platter
    // followed as a let-go on a deck at rest, the hold not yet over
    deck = next(deck, &h.jog, deck_limits, .{ .reply = .{ .edges = h.jog.lost(.from(wake)), .ns = wake } }, wake).deck;
    for (0..5) |_| {
        _ = h.block_(&a, &deck, wake);
        wake += block_ns;
    }
    try testing.expect(deck.platter == .held);
    // it comes back, the hand on, which confirms the hold: the platter ten counts on, through
    // the 16-bit wrap
    h.raw = 4;
    const r: Sample = .{ .down = false, .touch = true, .count = h.raw, .period = null };
    deck = next(deck, &h.jog, deck_limits, .{ .reply = .{ .edges = h.jog.feed(r, .from(wake), 0), .ns = wake } }, wake).deck;
    for (0..200) |_| {
        _ = h.block_(&a, &deck, wake);
        wake += block_ns;
    }
    const at: i64 = @intCast(deck.track.loaded.at.fixed());
    try testing.expect(@abs(at - (anchor + Platter.framesOfPlace(10 * tracker.one))) <= Platter.count_frames);
}

test "on a running motor an untouched movement past the hand's speed is held from the reply where it left rest; a slow one-way turn is a nudge" {
    var a: Small = undefined;
    var deck = play(longTrack(&a)).deck;
    var h = handAt(&deck, 0);
    var wake: u64 = 3 * ms;
    for (0..10) |_| {
        _ = h.block_(&a, &deck, wake);
        wake += block_ns;
    }
    // slow and one way: two counts a reply every 4 ms, 0.14 of the record's speed
    h.reply(&deck, wake, 1, null);
    try testing.expect(deck.platter == .nudge);
    h.reply(&deck, wake + 4 * ms, 1, periodFor(140));
    try testing.expect(deck.platter == .nudge);
    // quick: past the hand's speed, held from where it left rest
    h.reply(&deck, wake + 5 * ms, 4, periodFor(1000));
    try testing.expect(deck.platter == .held);
    try testing.expectEqual(platter.By.motion, deck.platter.held.by);
    try testing.expectEqual(@as(i64, 1000 * tracker.one), deck.platter.held.anchor_count);
    try testing.expectEqual(@as(?platter.Noted, .hold_by_motion), h.noted);
}

test "on a running motor a switch-off begins the let-go at once; on again within the release time it is a fresh hold, the let-go taken back and counted" {
    var a: Small = undefined;
    var deck = play(longTrack(&a)).deck;
    var h = handAt(&deck, 0);
    // the motor running: its first block made
    _ = h.block_(&a, &deck, 1 * ms);
    h.press(&deck, 1 * ms, true);
    try testing.expect(deck.platter == .held);
    h.press(&deck, 2 * ms, false);
    try testing.expect(deck.platter == .spin);
    h.press(&deck, 2 * ms + 10 * ms, true);
    try testing.expect(deck.platter == .held);
    try testing.expectEqual(@as(?platter.Noted, .letgo_taken_back), h.noted);
}

test "on a motor at rest a switch off for less than the release time does not let go" {
    var a: Small = undefined;
    var deck = longTrack(&a);
    var h = handAt(&deck, 0);
    h.press(&deck, 1 * ms, true);
    h.press(&deck, 2 * ms, false);
    _ = h.block_(&a, &deck, 2 * ms + 10 * ms);
    try testing.expect(deck.platter == .held);
    h.press(&deck, 2 * ms + 20 * ms, true);
    _ = h.block_(&a, &deck, 2 * ms + 60 * ms);
    try testing.expect(deck.platter == .held);
}

test "a flick past 8 is held at 8, the place it cannot reach given up and counted" {
    var a: Small = undefined;
    var deck = longTrack(&a);
    deck.track.loaded.frames = 1 << 30;
    deck.track.loaded.at = .{ .frame = 1000 };
    var h = handAt(&deck, 0);
    h.press(&deck, 1 * ms, true);
    // 12 records' speed: 43 counts a millisecond, its period 24
    var t: u64 = 1 * ms;
    var wake: u64 = 4 * ms;
    var given: u32 = 0;
    var held_at_most = false;
    for (0..40) |_| {
        t += 1 * ms;
        while (wake < t) : (wake += block_ns) {
            const r = h.block_(&a, &deck, wake);
            given += r.given_up;
            held_at_most = held_at_most or r.step == resample.greatest;
        }
        h.reply(&deck, t, 43, 24);
    }
    try testing.expect(held_at_most);
    try testing.expect(given > 0);
}

test "a nudge from the period's speed: steady from its first believed reply, held to its most, gone when the platter is still" {
    var a: Small = undefined;
    var deck = play(longTrack(&a)).deck;
    var h = handAt(&deck, 0);
    var wake: u64 = 3 * ms;
    _ = h.block_(&a, &deck, wake);
    var t = wake;
    // a tenth of the record's speed, one way: a count every 2.8 ms
    for (0..30) |_| {
        t += 2_800_000;
        while (wake < t) : (wake += block_ns) _ = h.block_(&a, &deck, wake);
        h.reply(&deck, t, 1, periodFor(100));
    }
    try testing.expect(deck.platter == .nudge);
    const bent = deck.track.loaded.step;
    try testing.expect(bent > unit and bent < unit + @divTrunc(unit * config.deck.jog.nudge_most_ppm, 1_000_000) + 1);
    // still: the nudge ends, the motor's step again
    for (0..20) |_| {
        _ = h.block_(&a, &deck, wake);
        wake += block_ns;
    }
    try testing.expect(deck.platter == .free);
    try testing.expectEqual(unit, deck.track.loaded.step);
}

test "a turn with SHIFT held scrubs: the playhead jumps by its counts, held to the track, each a cut; none when no count moved; SHIFT let go, a turn is not a scrub" {
    var a: Small = undefined;
    var deck = longTrack(&a);
    deck.track.loaded.at = .{ .frame = 1000 };
    var h = handAt(&deck, 0);
    deck = surfaced(deck, .{ .shift = true });
    h.reply(&deck, 1 * ms, 7, null);
    try testing.expect(deck.platter == .scrub);
    const jumped = h.block_(&a, &deck, 3 * ms);
    try testing.expect(jumped.jumped);
    // seven counts of a turn's 6,480 and its 30 s: 1,429 frames
    try testing.expectEqual(@as(u32, 1000 + 1429), deck.track.loaded.at.frame);
    try testing.expect(!h.block_(&a, &deck, 6 * ms).jumped);
    // back past the first frame: held there
    h.reply(&deck, 7 * ms, -100, null);
    _ = h.block_(&a, &deck, 9 * ms);
    try testing.expectEqual(@as(u32, 0), deck.track.loaded.at.frame);
    // SHIFT let go, untouched: free, the scrub's coast ignored
    deck = surfaced(deck, .{ .shift = false });
    try testing.expect(deck.platter == .free);
    h.reply(&deck, 10 * ms, 3, null);
    try testing.expect(deck.platter == .free);
}

test "a load during a spin ends it, the new track still; the platter on an empty deck is tracked and nothing heard" {
    var a: Small = undefined;
    var deck = play(longTrack(&a)).deck;
    var h = handAt(&deck, 0);
    _ = h.block_(&a, &deck, 1 * ms);
    h.press(&deck, 1 * ms, true);
    h.press(&deck, 2 * ms, false);
    try testing.expect(deck.platter == .spin);
    const loaded = next(deck, &h.jog, deck_limits, .{ .command = .{ .load = .{ .of = a.loaded(0), .frames = 100 } } }, 3 * ms);
    try testing.expect(loaded.deck.platter == .free);
    try testing.expectEqual(Transport.stopped, loaded.deck.track.loaded.transport);
    var empty: Deck = .{};
    var e = handAt(&empty, 0);
    e.press(&empty, 1 * ms, true);
    try testing.expect(empty.platter == .held);
    const r = e.block_(&a, &empty, 4 * ms);
    try testing.expectEqual(@as(Step, 0), r.step);
}

test "a touch never locks the tempo" {
    var a: Small = undefined;
    var deck = longTrack(&a);
    var h = handAt(&deck, 0);
    h.press(&deck, 1 * ms, true);
    try testing.expect(!deck.tempo.locked);
    deck = sliderAt(deck, 20_000, 1);
    try testing.expectEqual(@as(i32, 20_000), deck.tempo.ppm);
}

test "after a let-go the coasting jog is neither a nudge nor a hold by motion; once still, an untouched turn counts again" {
    var a: Small = undefined;
    var deck = play(surfaced(longTrack(&a), .{ .lift_ms = 0 })).deck;
    var h = handAt(&deck, 0);
    var wake: u64 = 1 * ms;
    _ = h.block_(&a, &deck, wake);
    h.press(&deck, wake, true);
    // the hand moving the record, then letting go of it while it turns
    var t = wake;
    for (0..10) |_| {
        t += 1 * ms;
        while (wake < t) : (wake += block_ns) _ = h.block_(&a, &deck, wake);
        h.reply(&deck, t, 3, periodFor(800));
    }
    h.press(&deck, t, false);
    _ = h.block_(&a, &deck, wake);
    wake += block_ns;
    try testing.expect(deck.platter == .free);
    // the jog coasting on: turns ignored
    for (0..5) |_| {
        t += 1 * ms;
        while (wake < t) : (wake += block_ns) _ = h.block_(&a, &deck, wake);
        h.reply(&deck, t, 2, periodFor(600));
    }
    try testing.expect(deck.platter == .free);
    // still for a while: a turn counts
    for (0..20) |_| {
        _ = h.block_(&a, &deck, wake);
        wake += block_ns;
    }
    h.reply(&deck, wake, 1, null);
    try testing.expect(deck.platter == .nudge);
}

/// A hold on a playing deck spun backwards at -3 and let go: the deck spinning back to the
/// tempo at a lift of `lift_ms`, the jog coasting with no replies. The clock after it.
fn spinning(a: *Small, deck: *Deck, h: *Hand, lift_ms: u16) u64 {
    deck.* = play(surfaced(longTrack(a), .{ .lift_ms = lift_ms })).deck;
    deck.track.loaded.at = .{ .frame = 12_000 };
    h.* = handAt(deck, 0);
    var wake: u64 = 3 * ms;
    for (0..4) |_| {
        _ = h.block_(a, deck, wake);
        wake += block_ns;
    }
    h.press(deck, wake, true);
    var t = wake;
    for (0..20) |_| {
        t += 1 * ms;
        while (wake < t) : (wake += block_ns) _ = h.block_(a, deck, wake);
        h.reply(deck, t, -11, 96);
    }
    h.press(deck, wake, false);
    // past the release time: the spin confirmed
    for (0..12) |_| {
        _ = h.block_(a, deck, wake);
        wake += block_ns;
    }
    return wake;
}

test "a press during a spin takes the platter's speed at once: across one block, and no backward run after it" {
    var a: Small = undefined;
    var deck: Deck = undefined;
    var h: Hand = undefined;
    var wake = spinning(&a, &deck, &h, 1000);
    try testing.expect(deck.platter == .spin);
    try testing.expect(deck.track.loaded.step < 0);
    // the hand comes down on the still jog
    h.press(&deck, wake, true);
    try testing.expect(deck.platter == .held);
    const anchor = deck.platter.held.anchor_frame;
    // the block after the press slides from the spin's step to the platter's: the last
    // backward travel; from the next one on the deck moves forwards to its place, never back
    _ = h.block_(&a, &deck, wake);
    wake += block_ns;
    var was: i64 = @intCast(deck.track.loaded.at.fixed());
    for (0..100) |_| {
        const r = h.block_(&a, &deck, wake);
        wake += block_ns;
        try testing.expect(r.step >= 0);
        const at: i64 = @intCast(deck.track.loaded.at.fixed());
        try testing.expect(at >= was);
        was = at;
    }
    try testing.expect(@abs(was - anchor) <= 2 * Platter.count_frames);
}

test "a hand lifted off a playing deck leaves the platter drifting under a hand's speed and slowing: no catch, the deck returns to the tempo and never stops again" {
    var a: Small = undefined;
    var deck = play(surfaced(longTrack(&a), .{ .lift_ms = 100 })).deck;
    var h = handAt(&deck, 0);
    var wake: u64 = 3 * ms;
    for (0..4) |_| {
        _ = h.block_(&a, &deck, wake);
        wake += block_ns;
    }
    // a hand rests on the top, the platter creeping back under it at 0.07 of the record's speed
    h.press(&deck, wake, true);
    var t = wake;
    for (0..6) |_| {
        t += 4 * ms;
        while (wake < t) : (wake += block_ns) _ = h.block_(&a, &deck, wake);
        h.reply(&deck, t, -1, periodFor(70));
    }
    // the hand lifts; the platter drifts on, a count every 5 ms, losing a third of its speed
    // within 20 ms: the unit's left jog after a let-go, read by the links-chart probe at the
    // unit on 2026-11-23, 1388.4 s into its run. The five speeds below are that drift's, in
    // thousandths of the record's speed
    h.press(&deck, t, false);
    try testing.expect(deck.platter == .spin);
    const drift = [_]u32{ 73, 60, 44, 42, 36 };
    for (drift) |thousandths| {
        t += 5 * ms;
        while (wake < t) : (wake += block_ns) {
            _ = h.block_(&a, &deck, wake);
            try testing.expect(deck.platter != .held);
        }
        h.reply(&deck, t, -1, periodFor(thousandths));
        try testing.expect(deck.platter != .held);
    }
    // and on to the tempo: the step only rises, and the deck is free at the tempo's step
    var was: Step = deck.track.loaded.step;
    for (0..80) |_| {
        const r = h.block_(&a, &deck, wake);
        wake += block_ns;
        try testing.expect(deck.platter != .held);
        try testing.expect(r.step >= was);
        was = r.step;
    }
    try testing.expect(deck.platter == .free);
    try testing.expectEqual(@as(Step, unit), was);
    try testing.expectEqual(@as(?platter.Noted, null), h.noted);
}

test "a hand braking a coasting spin at 3 is a hold by motion from where the braking began; the correction stays within 15% of the platter's speed, and 3% of the record's once still" {
    var a: Small = undefined;
    var deck = play(surfaced(longTrack(&a), .{ .lift_ms = 1000 })).deck;
    var h = handAt(&deck, 0);
    var wake: u64 = 3 * ms;
    for (0..4) |_| {
        _ = h.block_(&a, &deck, wake);
        wake += block_ns;
    }
    // a hold at 3, let go: the jog coasts on at 3
    h.press(&deck, wake, true);
    var t = wake;
    for (0..20) |_| {
        t += 1 * ms;
        while (wake < t) : (wake += block_ns) _ = h.block_(&a, &deck, wake);
        h.reply(&deck, t, 11, 96);
    }
    h.press(&deck, t, false);
    for (0..30) |_| {
        t += 1 * ms;
        while (wake < t) : (wake += block_ns) _ = h.block_(&a, &deck, wake);
        h.reply(&deck, t, 11, 96);
    }
    try testing.expect(deck.platter == .spin);
    // a hand catches it: the speed falls to 1 within 10 ms, and the hand moves on at 1
    h.noted = null;
    for (0..10) |n| {
        t += 1 * ms;
        while (wake < t) : (wake += block_ns) _ = h.block_(&a, &deck, wake);
        h.reply(&deck, t, if (n < 5) 7 else 4, periodFor(if (n < 5) 2000 else 1000));
    }
    try testing.expect(deck.platter == .held);
    try testing.expectEqual(platter.By.motion, deck.platter.held.by);
    try testing.expectEqual(@as(?platter.Noted, .hold_by_motion), h.noted);
    // the stroke goes on at 1: the correction is never past 15% of the platter's speed
    const look = config.deck.jog.look_back_ms * ms;
    for (0..60) |_| {
        t += 1 * ms;
        while (wake < t) : (wake += block_ns) {
            const v = h.jog.at(.from(wake - look)).speed;
            const r = h.block_(&a, &deck, wake);
            if (!r.made.held) try testing.expect(@abs(r.step - v) * 1_000_000 <= @abs(v) * config.deck.jog.correction_share_ppm + unit);
        }
        h.reply(&deck, t, 4, periodFor(1100));
    }
    // the hand still, the hold confirmed by its touch: the correction alone, never past 3%
    // of the record's speed (a hold by motion no touch confirms would end as a let-go)
    h.press(&deck, t, true);
    for (0..200) |_| {
        const still = h.jog.at(.from(wake - look)).speed == 0;
        const r = h.block_(&a, &deck, wake);
        wake += block_ns;
        try testing.expect(deck.platter == .held);
        if (still) try testing.expect(@abs(r.step) * 1_000_000 <= unit * config.deck.jog.correction_floor_ppm + unit / 1000);
    }
}

test "a slow move past the band, under the still speed, is followed exactly: at rest, the place where the count is, within a count" {
    var a: Small = undefined;
    var deck = longTrack(&a);
    deck.track.loaded.at = .{ .frame = 3000 };
    var h = handAt(&deck, 0);
    h.press(&deck, 1 * ms, true);
    const start: i64 = @intCast(deck.track.loaded.at.fixed());
    // 0.03 of the record's speed: a count every 9 ms, with no period the tracker believes
    // fast enough to be a speed: the place alone moves
    var t: u64 = 1 * ms;
    var wake: u64 = 4 * ms;
    for (0..200) |_| {
        t += 9 * ms;
        while (wake < t) : (wake += block_ns) _ = h.block_(&a, &deck, wake);
        h.reply(&deck, t, 1, null);
    }
    // with no believed period the deck catches up at the correction's floor, 3% of the
    // record's speed: a while
    for (0..1500) |_| {
        _ = h.block_(&a, &deck, wake);
        wake += block_ns;
    }
    const want: i64 = Platter.framesOfPlace(200 * tracker.one);
    try testing.expect(@abs(heldPlace(deck) - (start + want)) <= Platter.count_frames);
    // and the deck on it, within the correction's dead band
    try testing.expect(@abs(@as(i64, @intCast(deck.track.loaded.at.fixed())) - heldPlace(deck)) <= 2 * Platter.count_frames);
}

test "a creep slow one way and quick back, a hundred times, leaves the place where it began, within a count" {
    var a: Small = undefined;
    var deck = longTrack(&a);
    deck.track.loaded.at = .{ .frame = 3000 };
    var h = handAt(&deck, 0);
    h.press(&deck, 1 * ms, true);
    const start: i64 = @intCast(deck.track.loaded.at.fixed());
    var t: u64 = 1 * ms;
    var wake: u64 = 4 * ms;
    for (0..100) |_| {
        // slow forwards: 30 counts a count every 6 ms
        for (0..30) |_| {
            t += 6 * ms;
            while (wake < t) : (wake += block_ns) _ = h.block_(&a, &deck, wake);
            h.reply(&deck, t, 1, null);
        }
        // quick back: 30 counts in 3 replies
        for (0..3) |_| {
            t += 1 * ms;
            while (wake < t) : (wake += block_ns) _ = h.block_(&a, &deck, wake);
            h.reply(&deck, t, -10, periodFor(2500));
        }
    }
    // with no believed period the deck catches up at the correction's floor, 3% of the
    // record's speed: a while
    for (0..1500) |_| {
        _ = h.block_(&a, &deck, wake);
        wake += block_ns;
    }
    // the place where it began, within a count; the deck on its place, within the
    // correction's dead band and its last block's line
    try testing.expect(@abs(heldPlace(deck) - start) <= Platter.count_frames);
    try testing.expect(@abs(@as(i64, @intCast(deck.track.loaded.at.fixed())) - heldPlace(deck)) <= 2 * Platter.count_frames);
}

test "a deck braking after PLAY is a running motor: a slow untouched turn on it is a nudge, not a hold" {
    var a: Small = undefined;
    var deck = play(surfaced(longTrack(&a), .{ .brake_ms = 2000 })).deck;
    var h = handAt(&deck, 0);
    var wake: u64 = 3 * ms;
    for (0..10) |_| {
        _ = h.block_(&a, &deck, wake);
        wake += block_ns;
    }
    deck = play(deck).deck;
    _ = h.block_(&a, &deck, wake);
    wake += block_ns;
    try testing.expectEqual(Transport.stopped, deck.track.loaded.transport);
    try testing.expect(deck.track.loaded.motor > 0);
    h.reply(&deck, wake, 1, null);
    try testing.expect(deck.platter == .nudge);
}

test "a hold by motion that no touch confirms ends as a let-go when the platter has been still for the release time, counted" {
    var a: Small = undefined;
    var deck = longTrack(&a);
    var h = handAt(&deck, 0);
    // a motor at rest: an untouched turn is a hold by motion at once
    h.reply(&deck, 1 * ms, 3, null);
    try testing.expect(deck.platter == .held);
    try testing.expectEqual(platter.By.motion, deck.platter.held.by);
    h.noted = null;
    var wake: u64 = 3 * ms;
    var blocks: u32 = 0;
    while (deck.platter == .held) : (blocks += 1) {
        _ = h.block_(&a, &deck, wake);
        wake += block_ns;
        try testing.expect(blocks < 100);
    }
    try testing.expect(deck.platter == .spin or deck.platter == .free);
    try testing.expectEqual(@as(?platter.Noted, .hold_unconfirmed), h.noted);
}

test "a load, PLAY and a pause during a hold: the hold goes on at the new track's first frame; the motor starts and brakes underneath, heard after the let-go" {
    var a: Small = undefined;
    var deck = longTrack(&a);
    deck.track.loaded.at = .{ .frame = 4000 };
    var h = handAt(&deck, 0);
    h.press(&deck, 1 * ms, true);
    // a load: the hold goes on, its place the new track's first frame
    deck = next(deck, &h.jog, deck_limits, .{ .command = .{ .load = .{ .of = a.loaded(0), .frames = 64 * page_frames } } }, 2 * ms).deck;
    try testing.expect(deck.platter == .held);
    try testing.expectEqual(@as(i64, 0), deck.platter.held.anchor_frame);
    // PLAY under the hand: the transport plays and the motor rises, but the deck is the
    // platter's, still
    deck = play(deck).deck;
    try testing.expectEqual(Transport.playing, deck.track.loaded.transport);
    var wake: u64 = 4 * ms;
    for (0..10) |_| {
        const r = h.block_(&a, &deck, wake);
        wake += block_ns;
        try testing.expect(r.made.still);
    }
    try testing.expectEqual(unit, deck.track.loaded.motor);
    // let go: the deck goes to the motor, which plays
    h.press(&deck, wake, false);
    for (0..60) |_| {
        _ = h.block_(&a, &deck, wake);
        wake += block_ns;
    }
    try testing.expect(deck.platter == .free);
    try testing.expectEqual(unit, deck.track.loaded.step);
    // held again and paused under the hand: the motor brakes underneath
    h.press(&deck, wake, true);
    deck = play(deck).deck;
    for (0..10) |_| {
        _ = h.block_(&a, &deck, wake);
        wake += block_ns;
    }
    try testing.expectEqual(@as(Step, 0), deck.track.loaded.motor);
    try testing.expectEqual(Transport.stopped, deck.track.loaded.transport);
}

test "a hand already on the record when the jog's link answers again holds it at once, anchored where the deck is, nothing repaid; PLAY found down is no press" {
    var a: Small = undefined;
    var deck = play(longTrack(&a)).deck;
    var h = handAt(&deck, 0);
    var wake: u64 = 1 * ms;
    for (0..5) |_| {
        _ = h.block_(&a, &deck, wake);
        wake += block_ns;
    }
    h.press(&deck, wake, true);
    try testing.expect(deck.platter == .held);
    // the link stops answering mid-hold: the touch taken as off, a let-go on the running motor
    const edges = h.jog.lost(.from(wake));
    deck = next(deck, &h.jog, deck_limits, .{ .reply = .{ .edges = edges, .ns = wake } }, wake).deck;
    try testing.expect(deck.platter == .spin);
    // back to the motor at the lift ramp, within the test's short track
    for (0..60) |_| {
        _ = h.block_(&a, &deck, wake);
        wake += block_ns;
    }
    try testing.expect(deck.platter == .free);
    // it answers again, the hand still on (and PLAY found down, a level and no press: the
    // keys' rule, jog/reply.zig): held at once where the deck is, and the transport as it was
    const at: i64 = @intCast(deck.track.loaded.at.fixed());
    const r: Sample = .{ .down = false, .touch = true, .count = h.raw, .period = null };
    const first = h.jog.feed(r, .from(wake), h.seq);
    try testing.expectEqual(@as(?bool, true), first.touch);
    deck = next(deck, &h.jog, deck_limits, .{ .reply = .{ .edges = first, .ns = wake } }, wake).deck;
    try testing.expect(deck.platter == .held);
    try testing.expectEqual(at, deck.platter.held.anchor_frame);
    try testing.expectEqual(Transport.playing, deck.track.loaded.transport);
}

test "CUE on a playing deck goes back to the cue point and stops there at once: a cut, the next block silent on it" {
    var a: Small = undefined;
    a.init(&memory);
    place(&a, &counting());
    var deck = play(loadedDeck(&a)).deck;
    _ = renderBlocks(&a, &deck, 4);
    const back = cueDown(deck);
    try testing.expectEqual(@as(?Cut, .cue), back.cut);
    deck = back.deck;
    try testing.expectEqual(Transport.stopped, deck.track.loaded.transport);
    try testing.expectEqual(Position{ .frame = 0 }, deck.track.loaded.at);
    // the block after is still on the cue point: nothing slides from the speed it had
    var out: [block.block_frames][2]f32 = undefined;
    const r = render(Small, &a, &out, deck, &idle, deck_limits, 0);
    try testing.expectEqual(@as(Step, 0), r.step);
    for (out) |f| try testing.expectEqual([2]f32{ 0, 0 }, f);
    try testing.expectEqual(Position{ .frame = 0 }, r.deck.track.loaded.at);
    // CUE let go on a deck not sounding from its cue does nothing
    try testing.expectEqual(@as(?Cut, null), cueUp(r.deck).cut);
}

test "CUE on a stopped deck away from its cue point moves the point there; on it, the deck sounds from it while CUE is held, and goes back when it is let go" {
    var a: Small = undefined;
    a.init(&memory);
    place(&a, &counting());
    var deck = play(loadedDeck(&a)).deck;
    _ = renderBlocks(&a, &deck, 3);
    deck = play(deck).deck;
    const stood = deck.track.loaded.at.frame;
    // away from the cue point: the point moves to where the deck stands, and nothing sounds
    const marked = cueDown(deck);
    try testing.expectEqual(@as(?Cut, null), marked.cut);
    try testing.expectEqual(stood, marked.deck.track.loaded.cue);
    deck = cueUp(marked.deck).deck;
    // on it: it sounds from the cue point at once, at the tempo's speed
    const from = cueDown(deck);
    try testing.expectEqual(@as(?Cut, .cue), from.cut);
    deck = from.deck;
    try testing.expectEqual(@as(i32, @intCast(stood)), firstHeard(&a, &deck));
    try testing.expectEqual(@as(i32, @intCast(stood + block.block_frames)), firstHeard(&a, &deck));
    // let go: back on the cue point and still
    const back = cueUp(deck);
    try testing.expectEqual(@as(?Cut, .cue), back.cut);
    try testing.expectEqual(Transport.stopped, back.deck.track.loaded.transport);
    try testing.expectEqual(Position{ .frame = stood }, back.deck.track.loaded.at);
}

test "PLAY pressed while the deck sounds from its cue point: it plays on when CUE is let go; an empty deck takes no CUE" {
    var a: Small = undefined;
    a.init(&memory);
    place(&a, &counting());
    var deck = cueDown(loadedDeck(&a)).deck;
    try testing.expectEqual(Preview.held, deck.track.loaded.preview);
    deck = play(deck).deck;
    try testing.expectEqual(Preview.play_on, deck.track.loaded.preview);
    _ = renderBlocks(&a, &deck, 2);
    const on = cueUp(deck);
    try testing.expectEqual(@as(?Cut, null), on.cut);
    try testing.expectEqual(Transport.playing, on.deck.track.loaded.transport);
    deck = on.deck;
    try testing.expectEqual(@as(i32, 2 * block.block_frames), firstHeard(&a, &deck));
    // nothing on an empty deck
    const empty: Deck = .{};
    try testing.expectEqual(@as(?Cut, null), cueDown(empty).cut);
    try testing.expectEqual(@as(?Cut, null), cueUp(empty).cut);
}

/// CUE pressed and let go through the hand's tracker, at `ns`.
fn cueAt(h: *Hand, deck: *Deck, ns: u64, down: bool) ?Cut {
    const pressed: command.Pressed = if (down) .{ .cue = true } else .{ .cue_up = true };
    const n = next(deck.*, &h.jog, deck_limits, .{ .reply = .{ .pressed = pressed, .ns = ns } }, ns);
    deck.* = n.deck;
    return n.cut;
}

test "CUE during a spin on a playing deck: the deck stays on its cue point while the platter coasts on" {
    var a: Small = undefined;
    var deck = play(surfaced(longTrack(&a), .{ .lift_ms = 400 })).deck;
    deck.track.loaded.at = .{ .frame = 12_000 };
    const cue = deck.track.loaded.cue;
    var h = handAt(&deck, 0);
    var wake: u64 = 3 * ms;
    _ = h.block_(&a, &deck, wake);
    wake += block_ns;
    h.press(&deck, wake, true);
    // the hand spins the record backwards at 3 and lets go: the platter turns on, a reply a
    // millisecond, past the release time
    var t = wake;
    for (0..60) |n| {
        t += 1 * ms;
        while (wake < t) : (wake += block_ns) _ = h.block_(&a, &deck, wake);
        // the touch comes off on a reply that still moves, as on the unit
        if (n == 20) h.touch = false;
        h.reply(&deck, t, -11, 96);
    }
    try testing.expectEqual(std.meta.Tag(platter.State).spin, std.meta.activeTag(deck.platter));
    try testing.expectEqual(@as(?Cut, .cue), cueAt(&h, &deck, t, true));
    _ = cueAt(&h, &deck, t, false);
    // the platter turning on from the spin, then slowing, then at rest
    for (0..40) |n| {
        t += 1 * ms;
        while (wake < t) : (wake += block_ns) _ = h.block_(&a, &deck, wake);
        h.reply(&deck, t, if (n < 20) -11 else -3, if (n < 20) 96 else 350);
        try testing.expectEqual(Position{ .frame = cue }, deck.track.loaded.at);
    }
    for (0..40) |_| {
        _ = h.block_(&a, &deck, wake);
        wake += block_ns;
    }
    try testing.expectEqual(platter.State{ .free = .{} }, deck.platter);
    try testing.expectEqual(Transport.stopped, deck.track.loaded.transport);
    try testing.expectEqual(Position{ .frame = cue }, deck.track.loaded.at);
}

test "a cue marked under a resting hand: the record stays on the mark, so the next CUE sounds from it" {
    var a: Small = undefined;
    var deck = longTrack(&a);
    deck.track.loaded.at = .{ .frame = 5000 };
    var h = handAt(&deck, 0);
    h.press(&deck, 1 * ms, true);
    var t: u64 = 1 * ms;
    var wake: u64 = 4 * ms;
    // the hand finds the beat a few counts on, and rests there
    for (0..5) |_| {
        t += 3 * ms;
        while (wake < t) : (wake += block_ns) _ = h.block_(&a, &deck, wake);
        h.reply(&deck, t, 7, periodFor(400));
    }
    for (0..20) |_| {
        _ = h.block_(&a, &deck, wake);
        wake += block_ns;
    }
    try testing.expect(deck.platter == .held);
    try testing.expectEqual(@as(?Cut, null), cueAt(&h, &deck, wake, true));
    const cue = deck.track.loaded.cue;
    try testing.expect(cue > 5000);
    _ = cueAt(&h, &deck, wake, false);
    for (0..20) |_| {
        _ = h.block_(&a, &deck, wake);
        wake += block_ns;
    }
    try testing.expectEqual(Position{ .frame = cue }, deck.track.loaded.at);
    // the hand off the record, the platter still: CUE sounds from the mark
    h.press(&deck, wake, false);
    for (0..40) |_| {
        _ = h.block_(&a, &deck, wake);
        wake += block_ns;
    }
    try testing.expectEqual(Position{ .frame = cue }, deck.track.loaded.at);
    try testing.expectEqual(@as(?Cut, .cue), cueAt(&h, &deck, wake, true));
    try testing.expectEqual(Transport.playing, deck.track.loaded.transport);
}

test "a load sets the cue point to the track's first frame and lets go of any loop" {
    var a: Small = undefined;
    a.init(&memory);
    place(&a, &counting());
    var deck = play(loadedDeck(&a)).deck;
    _ = renderBlocks(&a, &deck, 3);
    deck = command_(deck, .loop_in).deck;
    deck = play(deck).deck;
    deck = cueDown(deck).deck;
    deck = command_(deck, .{ .load = .{ .of = a.loaded(0), .frames = track_frames } }).deck;
    try testing.expectEqual(@as(u32, 0), deck.track.loaded.cue);
    try testing.expectEqual(Loop.none, deck.track.loaded.loop);
}

test "IN, then OUT past it: the deck loops at once; RELOOP leaves the loop and plays on, and again goes back to its start and loops" {
    var a: Small = undefined;
    a.init(&memory);
    place(&a, &counting());
    var deck = play(loadedDeck(&a)).deck;
    _ = renderBlocks(&a, &deck, 2);
    // IN at frame 256, two blocks in
    deck = command_(deck, .loop_in).deck;
    try testing.expectEqual(Loop{ .started = 2 * block.block_frames }, deck.track.loaded.loop);
    _ = renderBlocks(&a, &deck, 3);
    // OUT at frame 640: the loop is 256 up to 640, and the deck goes on from its start
    const out = command_(deck, .loop_out);
    try testing.expectEqual(@as(?Refused, null), out.refused);
    deck = out.deck;
    try testing.expectEqual(Loop{ .looping = .{ .in = 2 * block.block_frames, .out = 5 * block.block_frames } }, deck.track.loaded.loop);
    try testing.expectEqual(@as(i32, 2 * block.block_frames), firstHeard(&a, &deck));
    // round and round: three blocks of 128 later it is at the start again
    _ = renderBlocks(&a, &deck, 2);
    try testing.expectEqual(@as(i32, 2 * block.block_frames), firstHeard(&a, &deck));
    // RELOOP/EXIT inside the loop: out of it, playing on past its end
    _ = renderBlocks(&a, &deck, 1);
    const exit = command_(deck, .reloop);
    try testing.expectEqual(@as(?Cut, null), exit.cut);
    deck = exit.deck;
    try testing.expectEqual(Loop{ .set = .{ .in = 2 * block.block_frames, .out = 5 * block.block_frames } }, deck.track.loaded.loop);
    try testing.expectEqual(@as(i32, 4 * block.block_frames), firstHeard(&a, &deck));
    try testing.expectEqual(@as(i32, 5 * block.block_frames), firstHeard(&a, &deck));
    try testing.expectEqual(@as(i32, 6 * block.block_frames), firstHeard(&a, &deck));
    // RELOOP again: back to the start, a cut, and looping
    const again = command_(deck, .reloop);
    try testing.expectEqual(@as(?Cut, .reloop), again.cut);
    deck = again.deck;
    try testing.expectEqual(@as(i32, 2 * block.block_frames), firstHeard(&a, &deck));
}

/// A deck looping 256 up to 640 of the counting track, playing, its jog's hand on the
/// link and off the record.
fn looping(a: *Small, deck: *Deck) Hand {
    a.init(&memory);
    place(a, &counting());
    deck.* = play(loadedDeck(a)).deck;
    _ = renderBlocks(a, deck, 2);
    deck.* = command_(deck.*, .loop_in).deck;
    _ = renderBlocks(a, deck, 3);
    deck.* = command_(deck.*, .loop_out).deck;
    return handAt(deck, 0);
}

fn loopOf(deck: Deck) sinc.Loop {
    return deck.track.loaded.loop.looping;
}

test "LOOP OUT held on a looping deck: the jog moves the loop's end, 12.25 frames a count, to the nearest whole frame; the platter has nothing of it; let go, the jog is the platter's again" {
    var a: Small = undefined;
    var deck: Deck = undefined;
    var h = looping(&a, &deck);
    deck = surfaced(deck, .{ .adjust = .out });
    try testing.expectEqual(Adjusting{ .end = .out }, deck.track.loaded.adjusting.?);
    // eight counts on: 98 frames later
    h.reply(&deck, 1 * ms, 8, periodFor(500));
    try testing.expectEqual(sinc.Loop{ .in = 256, .out = 738 }, loopOf(deck));
    // a count back: 725.75, so 726; another: 713.5, so 714
    h.reply(&deck, 2 * ms, -1, periodFor(500));
    try testing.expectEqual(@as(u32, 726), loopOf(deck).out);
    h.reply(&deck, 3 * ms, -1, periodFor(500));
    try testing.expectEqual(@as(u32, 714), loopOf(deck).out);
    // a touch and the turns took nothing of the platter: it is free, and the deck goes on
    // from where it was, inside the longer loop
    h.press(&deck, 4 * ms, true);
    try testing.expect(deck.platter == .free);
    try testing.expectEqual(@as(i32, 640), firstHeard(&a, &deck));
    // OUT let go with the hand on the record: the hand holds it where the deck is
    deck = next(deck, &h.jog, deck_limits, .{ .surface = .{} }, 5 * ms).deck;
    try testing.expectEqual(@as(?Adjusting, null), deck.track.loaded.adjusting);
    try testing.expect(deck.platter == .held);
    try testing.expectEqual(sinc.Loop{ .in = 256, .out = 714 }, loopOf(deck));
}

test "LOOP IN held on a looping deck moves the start; IN and OUT pressed on a looping deck keep the loop and are not refused" {
    var a: Small = undefined;
    var deck: Deck = undefined;
    var h = looping(&a, &deck);
    const in = command_(deck, .loop_in);
    try testing.expectEqual(sinc.Loop{ .in = 256, .out = 640 }, loopOf(in.deck));
    const out = command_(deck, .loop_out);
    try testing.expectEqual(@as(?Refused, null), out.refused);
    try testing.expectEqual(sinc.Loop{ .in = 256, .out = 640 }, loopOf(out.deck));
    deck = surfaced(deck, .{ .adjust = .in });
    h.reply(&deck, 1 * ms, -4, periodFor(500));
    try testing.expectEqual(sinc.Loop{ .in = 207, .out = 640 }, loopOf(deck));
    // let go, no hand on the record: free, the platter's turning on ignored until it is still
    deck = surfaced(deck, .{});
    try testing.expectEqual(platter.State{ .free = .{ .coasting = true } }, deck.platter);
}

test "a loop's end moved stops at the track's ends and a frame from the other end; an end moved back past the deck sends it to the loop's start, a cut" {
    var a: Small = undefined;
    var deck: Deck = undefined;
    var h = looping(&a, &deck);
    deck = surfaced(deck, .{ .adjust = .in });
    // the start turned past the end: a frame before it
    h.reply(&deck, 1 * ms, 100, periodFor(500));
    try testing.expectEqual(sinc.Loop{ .in = 639, .out = 640 }, loopOf(deck));
    // and back at once: the turn past the end is not owed
    h.reply(&deck, 2 * ms, -1, periodFor(500));
    try testing.expectEqual(@as(u32, 627), loopOf(deck).in);
    // to the track's first frame and no further
    h.reply(&deck, 3 * ms, -200, periodFor(500));
    try testing.expectEqual(@as(u32, 0), loopOf(deck).in);
    // the end turned back to before where the deck is: the deck goes to the start
    deck = surfaced(deck, .{ .adjust = .out });
    _ = renderBlocks(&a, &deck, 3);
    const at = deck.track.loaded.at.frame;
    try testing.expect(at > 2 * block.block_frames);
    var cut: ?Cut = null;
    var ns: u64 = 4 * ms;
    while (loopOf(deck).out > at) : (ns += 1 * ms) {
        const n = next(deck, &h.jog, deck_limits, .{ .reply = .{ .edges = .{ .moved = -4 }, .ns = ns } }, ns);
        deck = n.deck;
        cut = n.cut orelse cut;
    }
    try testing.expectEqual(@as(?Cut, .reloop), cut);
    try testing.expectEqual(Position{ .frame = 0 }, deck.track.loaded.at);
    // to the track's end and no further
    h.reply(&deck, ns, 1000, periodFor(500));
    try testing.expectEqual(@as(u32, track_frames), loopOf(deck).out);
}

test "RELOOP/EXIT while an end is held: the deck leaves its loop, and the jog is the platter's again" {
    var a: Small = undefined;
    var deck: Deck = undefined;
    _ = looping(&a, &deck);
    deck = surfaced(deck, .{ .adjust = .out });
    deck = command_(deck, .reloop).deck;
    try testing.expectEqual(@as(?Adjusting, null), deck.track.loaded.adjusting);
    try testing.expect(deck.track.loaded.loop == .set);
    // a load lets go of the loop, and of an adjustment with it
    deck = command_(deck, .reloop).deck;
    try testing.expect(deck.track.loaded.adjusting != null);
    deck = command_(deck, .{ .load = .{ .of = a.loaded(0), .frames = track_frames } }).deck;
    try testing.expectEqual(@as(?Adjusting, null), deck.track.loaded.adjusting);
}

test "OUT with no start, or at or before the start, and RELOOP with no loop set, are refused and change nothing" {
    var a: Small = undefined;
    a.init(&memory);
    place(&a, &counting());
    var deck = play(loadedDeck(&a)).deck;
    _ = renderBlocks(&a, &deck, 2);
    try testing.expectEqual(@as(?Refused, .loop_out), command_(deck, .loop_out).refused);
    try testing.expectEqual(@as(?Refused, .reloop), command_(deck, .reloop).refused);
    // IN here, then OUT at the same place: refused
    deck = command_(deck, .loop_in).deck;
    try testing.expectEqual(@as(?Refused, .loop_out), command_(deck, .loop_out).refused);
    // a started loop is no loop to RELOOP into
    try testing.expectEqual(@as(?Refused, .reloop), command_(deck, .reloop).refused);
    // an empty deck refuses OUT and RELOOP
    try testing.expectEqual(@as(?Refused, .loop_out), command_(.{}, .loop_out).refused);
    try testing.expectEqual(@as(?Refused, .reloop), command_(.{}, .reloop).refused);
}

test "SHIFT and IN while looping goes back to the loop's start; IN alone keeps the loop, for its start to be moved while IN is held; out of the loop, IN sets a new start" {
    var a: Small = undefined;
    a.init(&memory);
    place(&a, &counting());
    var deck = play(loadedDeck(&a)).deck;
    _ = renderBlocks(&a, &deck, 2);
    deck = command_(deck, .loop_in).deck;
    _ = renderBlocks(&a, &deck, 3);
    deck = command_(deck, .loop_out).deck;
    _ = renderBlocks(&a, &deck, 1);
    var shifted = surfaced(deck, .{ .shift = true, .lift_ms = deck.settings.lift_ms });
    const back = command_(shifted, .loop_in);
    try testing.expectEqual(@as(?Cut, .reloop), back.cut);
    shifted = back.deck;
    try testing.expectEqual(@as(i32, 2 * block.block_frames), firstHeard(&a, &shifted));
    try testing.expect(shifted.track.loaded.loop == .looping);
    // without SHIFT: the loop kept
    try testing.expect(command_(deck, .loop_in).deck.track.loaded.loop == .looping);
    // out of the loop: a new start where the deck is, the loop let go
    const exited = command_(deck, .reloop).deck;
    const anew = command_(exited, .loop_in).deck;
    try testing.expectEqual(Loop{ .started = 3 * block.block_frames }, anew.track.loaded.loop);
}
