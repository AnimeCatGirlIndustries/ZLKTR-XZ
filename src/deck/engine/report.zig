//! What a deck says of itself: one value, made once a block by the deck's thread and
//! published, which every other thread reads in place. There is no second snapshot. What it
//! says of its track's marks, published apart and only when it changes (`Points`). And
//! what a deck counts: its cuts and what its blocks found.
//!
//! Pure: a report is made here from the deck after a block and what the device said; the
//! thread that publishes it is `threads/deck.zig` (docs/components/deck/spec/deck-thread.md).
const std = @import("std");
const core = @import("zlktr_core");
const sinc = core.sinc;
const Clock = @import("../audio/clock.zig").Clock;
const config = @import("config");
const Loaded = @import("../arena/arena.zig").Loaded;
const block = @import("block.zig");
const command = @import("command.zig");
const deck = @import("deck.zig");
const platter = core.jog.platter;
const ranges_ppm = core.control.tempo.ranges_ppm;

/// The place among the deck's tempo ranges of the one that gives `ppm` at the slider's stop;
/// null when there is none such.
pub fn rangePlace(ppm: i64) ?u8 {
    for (ranges_ppm, 0..) |range, place| if (range == ppm) return @intCast(place);
    return null;
}

const Position = sinc.position.Position;
const Step = sinc.position.Step;

/// What a deck's thread is at with its device.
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
    /// The device and the jog open, nothing written: the stream not begun, until the owner of
    /// the machine's state tells the thread to begin it.
    opened,
};

/// What the deck's thread knows of its device after a block.
pub const Device = struct {
    /// The stream, and its last period's end.
    clock: Clock,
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
/// and the transport hold, and a reader's own reckoning beyond that. What is queued
/// is taken to have been made on the way the deck goes now. After a jump, and after a loop
/// begun, left or changed in length, the blocks queued from before were not: until they have
/// been played, 5.8 ms at the most (`config.audio.periods`), a place among them is the line
/// to the new place, or round the loop as it is now.
pub const Report = struct {
    /// The deck as Core says it (`Deck.view`): its track, its playhead, its transport, its
    /// cue point and loop, its tempo and its levels. One definition, read by every thread
    /// that shows the deck.
    view: deck.View,
    clock: Clock,
    written: u64,
    /// The signed step the last block was made at: 0 for a deck that is not playing.
    step: Step,
    phase: Phase,

    /// The frame of the track a deck is heard at at `t_ns`, by the deck thread's reckoning
    /// (above): the frame leaving the device then is `written - (edge_frames +
    /// frames from edge_ns to t)` output frames behind the report's playhead, at its step a
    /// frame, round the loop it plays. Held to the track. A deck whose device has no edge
    /// yet is heard at its playhead.
    /// The screen and the jog's display show this place.
    pub fn heardFrame(report: *const Report, t_ns: u64) u32 {
        const view = &report.view;
        if (report.clock.edge_ns == 0) return @min(view.at.frame, view.frames);
        const since: i128 = @divFloor((@as(i128, t_ns) - report.clock.edge_ns) * config.arena.rate, std.time.ns_per_s);
        const behind: i128 = @as(i128, report.written) - report.clock.edge_frames - since;
        const at: i128 = view.at.fixed();
        const away = -behind * report.step;
        // held so that it fits what goes round a loop, far past any track's end
        const line: i64 = @intCast(std.math.clamp(at + away, -(1 << 62), 1 << 62));
        const heard = if (goesRound(view, away, behind > 0)) |l| sinc.position.round(line, if (away < 0) -1 else 1, l) else line;
        if (heard <= 0) return 0;
        return @intCast(@min(heard >> 32, view.frames));
    }

    /// The loop the deck goes round between its playhead and the place `away` from it, in
    /// 2^-32 of a frame: the one it plays. What is queued of a deck still on its way to its
    /// loop came there straight, and goes round nothing.
    fn goesRound(view: *const deck.View, away: i128, queued: bool) ?sinc.position.Loop {
        if (view.loop.state != .looping or away == 0) return null;
        if (queued and if (away < 0) view.at.frame < view.loop.in else view.at.frame >= view.loop.out) return null;
        return .{ .in = view.loop.in, .out = view.loop.out };
    }
};

/// What a deck says of its track's marks, for the threads that show them: the hot cues and
/// the stored loops it holds, its file's and those set on it, and how many beats the loop it
/// plays is long. It changes at a load, when the file's marks are taken, at a pad that sets
/// or clears a point, at a loop kept or deleted and when a loop begins or ends, so it is published apart from the report, when it has
/// changed (docs/components/deck/spec/deck-thread.md, "The points").
pub const Points = struct {
    /// The load they are of; absent when the deck is empty.
    of: ?Loaded = null,
    /// Each hot cue's place, a whole frame of the load; null where none is set.
    hot: [core.model.points.hot_cues]?u32 = @splat(null),
    /// Each stored loop's two ends, whole frames of the load; null where none is kept.
    loops: [core.model.points.loops]?sinc.position.Loop = @splat(null),
    /// While the deck loops a loop two to a power beats long by its track's grid, that
    /// power (-2 a quarter of a beat, 2 four beats); null for any other loop, with no grid,
    /// and while it does not loop.
    loop_beats: ?i8 = null,

    /// The last loop whose length in beats was looked for, and what was found: the grid is
    /// searched when the loop is another, not once a turn. Whoever holds it begins it again
    /// (`.{}`) when the track's grid may be another.
    pub const Beats = struct {
        loop: ?sinc.position.Loop = null,
        exp: ?i8 = null,
    };

    /// As the deck and its track's marks stand.
    pub fn standing(d: *const deck.Deck, marks: *const core.deck.model.Marks, beats: *Beats) Points {
        const playing = switch (d.track) {
            .empty => return .{},
            .loaded => |playing| playing,
        };
        var out: Points = .{ .of = playing.of };
        for (&out.hot, 0..) |*hot, i| hot.* = if (marks.points.hotCue(i)) |frame| @intCast(frame) else null;
        for (&out.loops, 0..) |*kept, i| kept.* = if (marks.points.loopAt(i)) |loop| .{ .in = @intCast(loop.in), .out = @intCast(loop.out) } else null;
        switch (playing.loop) {
            .looping => |loop| {
                if (!std.meta.eql(beats.loop, @as(?sinc.position.Loop, loop))) beats.* = .{ .loop = loop, .exp = marks.grid.expOf(.{ .in = loop.in, .out = loop.out }, playing.frames) };
                out.loop_beats = beats.exp;
            },
            .none, .started, .set => {},
        }
        return out;
    }
};

/// The report of a deck as it stands after a turn: `step` the step its last block was made at, 0
/// after a turn that made none.
pub fn of(d: *const deck.Deck, step: Step, device: Device) Report {
    return .{
        .view = deck.view(d),
        .clock = device.clock,
        .written = device.written,
        .step = step,
        .phase = device.phase,
    };
}

/// What a deck counts, each from the program's start and wrapping: published when one has
/// moved, and read by the main thread, which says it in the log.
///
/// The cuts are counted by kind so that a click heard on the unit can be put to its cause:
/// cuts stay exact.
pub const Counts = struct {
    /// A stopped deck began to play.
    starts: u32 = 0,
    /// A playing deck was stopped by a press.
    stops: u32 = 0,
    /// A playing deck's track was taken from under it.
    replaced: u32 = 0,
    /// The wheel scrubbed the position on.
    jumps: u32 = 0,
    /// CUE took the deck back to its cue point or started it there; RELOOP took it to its
    /// loop's start.
    cues: u32 = 0,
    reloops: u32 = 0,
    /// A hot cue's pad took the deck to its point, at once or at the beat it waited for.
    hot_cues: u32 = 0,
    /// Slip ended away from where the motor had gone on to: the deck put back there.
    slips: u32 = 0,
    /// Loop keys the deck's state refused: OUT with no start, RELOOP with no loop.
    refused: u32 = 0,
    /// A playing deck ran off an end of its track.
    ended: u32 = 0,
    /// A block put the position on a whole frame before it began.
    moved: u32 = 0,
    /// Blocks that read the track on both sides of a loop's seam.
    seams: u32 = 0,
    /// Blocks whose step asked was past the greatest, 8, and was made at it.
    at_greatest: u32 = 0,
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
    /// Gaps in the numbers of the replies read, one however many replies it is:
    /// `jog_replies_lost` has the replies.
    jog_gaps: u32 = 0,
    /// Times the jog's link was found not answering, its node gone or unreadable.
    jog_lost: u32 = 0,
    /// What went wrong at the jog's link, by its reader's running totals: replies the driver
    /// dropped because they were not read in time, reads that were no record of the link, and
    /// records of a kind this program does not know.
    jog_replies_lost: u32 = 0,
    jog_malformed: u32 = 0,
    jog_unknown: u32 = 0,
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
    /// The platter's episodes that found the main thread's ring full, and were not said.
    episodes_dropped: u32 = 0,
    /// Lines of the trace that found its ring full, and were lost.
    trace_dropped: u32 = 0,

    /// The counts whose moving is no reason to say the deck's line: those that move while the
    /// deck is well, a slowly turning platter's blocks past the newest reply among them (a held
    /// or spinning platter's `Episode` says its own); the gaps and opens INFO shows; and the link's, which have
    /// their own line.
    const quiet = .{ "turns", "turn_us_total", "jog_replies", "jog_gaps", "jog_opens", "jog_past_newest", "jog_replies_lost", "jog_malformed", "jog_unknown" };

    /// Whether the deck's line is to be said: a cut, a count of trouble or the longest turn
    /// has moved since `last`; any count but the `quiet`.
    pub fn movedSince(now: *const Counts, last: *const Counts) bool {
        var was = last.*;
        inline for (quiet) |name| @field(was, name) = @field(now, name);
        return !std.meta.eql(now.*, was);
    }

    /// Whether the line of the jog's link is to be said: one of its reader's totals has moved
    /// since `last`.
    pub fn linkMoved(now: *const Counts, last: *const Counts) bool {
        return now.jog_replies_lost != last.jog_replies_lost or now.jog_malformed != last.jog_malformed or now.jog_unknown != last.jog_unknown;
    }

    /// A cut a command made.
    pub fn cut(self: *Counts, made: core.deck.model.Cut) void {
        switch (made) {
            .start => self.starts +%= 1,
            .stop => self.stops +%= 1,
            .replaced => self.replaced +%= 1,
            .jump => self.jumps +%= 1,
            .cue => self.cues +%= 1,
            .reloop => self.reloops +%= 1,
            .hot_cue => self.hot_cues +%= 1,
            .slip => self.slips +%= 1,
        }
    }

    /// What the platter's state machine did that is counted.
    pub fn noted(self: *Counts, what: platter.Noted) void {
        switch (what) {
            .hold_by_motion => self.holds_by_motion +%= 1,
            .hold_unconfirmed => self.holds_unconfirmed +%= 1,
            .letgo_taken_back => self.letgos_taken_back +%= 1,
        }
    }

    /// What a block found.
    pub fn rendered(self: *Counts, r: *const deck.Rendered) void {
        if (r.jumped) self.cut(.jump);
        if (r.taken) |made| self.cut(made);
        self.given_up +%= r.given_up;
        self.jog_past_newest +%= @intFromBool(r.past_newest);
        if (r.noted) |what| self.noted(what);
        self.ended +%= @intFromBool(r.ended);
        self.moved +%= @intFromBool(r.made.moved);
        self.seams +%= @intFromBool(r.made.seam);
        self.at_greatest +%= @intFromBool(r.made.held);
        self.starved +%= @intFromBool(r.made.missing != 0);
        self.missing +%= r.made.missing;
    }
};

/// A line of a deck's trace: every input the deck's state took, in the order its thread took
/// them (its jog's replies, its commands), what it was when one of those changed
/// it, and every block it made. So a replay given the inputs remakes the blocks.
pub const Trace = union(enum) {
    reply: TraceReply,
    /// The jog's link not answering, at this wake: the tracker let go (`Tracker.lost`).
    lost: u64,
    block: TraceBlock,
    command: TraceCommand,
    state: TraceState,
    /// A key held its time at this wake: what the deck made of its own hold (`Event.wake`).
    held: TraceHeld,
    /// The thread's phase became this at this wake: its stream begun, its fade, its end, a
    /// suspension's steps. What the thread was told is not on the deck's ring, so this is
    /// where a trace says when it took it.
    phase: TracePhase,
};

pub const TracePhase = struct {
    wake: u64,
    phase: Phase,
};

/// The holds a turn's wake made: 4 BEAT's, LOOP IN's, or both.
pub const TraceHeld = struct {
    wake: u64,
    four_beat: bool,
    loop_in: bool,
};

pub const TraceReply = struct {
    /// The reply's time, the kernel's.
    ns: u64,
    count: u16,
    /// Its period in ticks of 1.92 us; 0 for none.
    period: u16,
    down: bool,
    touch: bool,
    play: bool,
    cue: bool,
    /// The wake of the turn that took it.
    wake: u64,
};

/// A command the deck took at a turn's wake: an event of its ring, or the load or unload its
/// lane's word made. A load says the track's length:
/// the arena's handle is this run's alone.
pub const TraceCommand = struct {
    wake: u64,
    kind: std.meta.Tag(command.Command),
    /// A load's track length; 0 for any other.
    frames: u32,
    /// The command's one flag: SHIFT down; QUANTIZE as kept; CALL to the loop before; a
    /// SEARCH key's way back. False for any other.
    flag: bool,
    /// The command's one number: a pad's, pressed or let go; a pad mode's; the slider's place,
    /// parts a million of its travel; a kept tempo range, parts a million at the slider's stop (0 for
    /// one no deck has); a vinyl time's ms. 0 for any other.
    value: i32 = 0,

    /// A command as the trace says it, taken at the wake `wake`.
    pub fn of(wake: u64, sent_: command.Command) TraceCommand {
        return .{
            .wake = wake,
            .kind = sent_,
            .frames = switch (sent_) {
                .load => |load| load.frames,
                else => 0,
            },
            .flag = switch (sent_) {
                .shift, .quantize => |on| on,
                .loop_call => |way| way == .previous,
                .search, .search_up => |way| way == .back,
                else => false,
            },
            .value = switch (sent_) {
                .pad, .pad_up => |n| n,
                .pad_mode => |mode| @backingInt(mode),
                .slide => |place| place,
                // the range itself: its place means nothing to a program with other ranges
                .tempo_range_kept => |range| if (range < ranges_ppm.len) @intCast(ranges_ppm[range]) else 0,
                .brake_ms, .start_ms, .lift_ms => |ms| ms,
                else => 0,
            },
        };
    }
};

/// What the deck is, after an input changed it: its transport, its tempo, the track it holds,
/// its cue point, its loop and the levels its events set. A replay of part of a trace starts
/// from the last of these.
pub const TraceState = struct {
    wake: u64,
    playing: bool,
    tempo: i32,
    locked: bool,
    caught: bool,
    /// The track's length; 0 for an empty deck.
    frames: u32,
    cue: u32,
    loop: std.meta.Tag(core.deck.model.Loop),
    /// The loop's start and end (a started loop's start, both 0 with none).
    in: u32,
    out: u32,
    shift: bool = false,
    brake_ms: u16 = 0,
    start_ms: u16 = 0,
    lift_ms: u16 = 0,
    adjust: core.deck.sent.Adjust = .none,
    slip: bool = false,
    quantize: bool = false,
    /// The tempo's range: the tempo at the slider's stop, parts a million.
    range: u32 = ranges_ppm[core.control.tempo.range_default],
    /// Where the slider last stood, parts a million of its travel; null until it is read.
    slider: ?i32 = null,

    /// The deck's state as a trace says it.
    pub fn of(wake: u64, d: *const deck.Deck) TraceState {
        const v = deck.view(d);
        return .{
            .wake = wake,
            .playing = v.transport == .playing,
            .tempo = v.tempo,
            .locked = v.locked,
            .caught = v.caught,
            .frames = v.frames,
            .cue = v.cue,
            .loop = v.loop.state,
            .in = v.loop.in,
            .out = v.loop.out,
            .shift = v.shift,
            .brake_ms = d.times.brake_ms,
            .start_ms = d.times.start_ms,
            .lift_ms = d.times.lift_ms,
            .adjust = d.holds.adjust(),
            .slip = v.slip_on,
            .quantize = v.quantize,
            .range = ranges_ppm[v.range],
            .slider = d.tempo.slider,
        };
    }

    /// The levels this says, set on a deck: what a replay that begins at this line begins
    /// with, so that the deck it makes says the same levels back. Of the tempo, its range,
    /// which is one of the deck's, and where the slider stood.
    pub fn level(self: TraceState, d: *deck.Deck) void {
        d.shift = self.shift;
        d.times = .{ .brake_ms = self.brake_ms, .start_ms = self.start_ms, .lift_ms = self.lift_ms };
        // a key that is down already keeps what it holds: only a change is made
        if ((self.adjust == .in) != d.holds.on(.loop_in)) {
            if (self.adjust == .in) d.holds.begin(.loop_in, .down) else d.holds.end(.loop_in);
        }
        if ((self.adjust == .out) != d.holds.on(.loop_out)) {
            if (self.adjust == .out) d.holds.begin(.loop_out, .down) else d.holds.end(.loop_out);
        }
        d.slip = self.slip;
        d.quantize = self.quantize;
        if (rangePlace(self.range)) |place| d.tempo.range = place;
        d.tempo.slider = self.slider;
    }

    /// Whether `other` says the same of the deck, whenever it was said.
    pub fn same(self: TraceState, other: TraceState) bool {
        var a = self;
        a.wake = other.wake;
        return std.meta.eql(a, other);
    }
};

pub const TraceBlock = struct {
    /// The turn's wake.
    wake: u64,
    /// The platter's state the block was made in.
    state: platter.Tag,
    past_newest: bool,
    /// The tracker's place at the block's time on the platter, in counts in 2^-16, and its
    /// speed.
    place: i64,
    speed: Step,
    /// Where the deck was after the block, in 2^-32 of a frame.
    at: u64,
    /// The step the block ended at, and a held platter's correction in it.
    step: Step,
    correction: Step,
};

/// A block's line of the trace.
pub fn traced(wake: u64, r: *const deck.Rendered) Trace {
    return .{ .block = .{
        .wake = wake,
        .state = r.deck.platter,
        .past_newest = r.past_newest,
        .place = r.platter_at.place,
        .speed = r.platter_at.speed,
        .at = switch (r.deck.track) {
            .empty => 0,
            .loaded => |playing| playing.at.fixed(),
        },
        .step = r.step,
        .correction = r.correction,
    } };
}

/// A held or spinning platter's episode, said when it ends: which limit it met. Speeds and
/// steps in thousandths of the record's own speed. Gathered on the deck's thread
/// (`Watch`), said by the main thread at its beat: a diagnostic of which limit each spin
/// hits.
pub const Episode = struct {
    /// The state it was, and the one it went to.
    left: platter.Tag,
    to: platter.Tag,
    /// A hold, how it began: by the switch or by motion.
    by: platter.By,
    /// How long it lasted.
    ms: u32,
    /// The platter's greatest speed in it, from the tracker, and the greatest step heard.
    peak_speed: u32,
    peak_step: u32,
    /// Blocks made at the greatest step, 8, the step asked held to it.
    at_greatest: u32,
    /// Frames of the place given up past the greatest step.
    given_up: u32,
    /// Blocks whose time on the platter fell past the newest reply while it moved.
    past_newest: u32,
    /// Blocks the still threshold made silent (block.zig's `still`).
    stilled: u32,
    /// The platter's speed when it left the state: a hold's let-go.
    left_at: i32,
};

/// Thousandths of the record's speed, of a step.
fn thousandths(step: Step) i32 {
    return @intCast(std.math.clamp(@divTrunc(@as(i128, step) * 1000, sinc.position.unit), std.math.minInt(i32), std.math.maxInt(i32)));
}

/// An episode gathered as it goes: the platter's state each turn, what each block was. Pure;
/// the deck's thread holds one beside its deck.
pub const Watch = struct {
    tag: platter.Tag = .free,
    since_ns: u64 = 0,
    gathering: Episode = undefined,

    /// The platter's state now, at `ns`, and its speed: the episode that ended, when it left
    /// Held or Spin.
    pub fn saw(self: *Watch, state: platter.State, ns: u64, speed: Step) ?Episode {
        const tag = std.meta.activeTag(state);
        if (tag == self.tag) return null;
        var ended: ?Episode = null;
        if (self.tag == .held or self.tag == .spin) {
            var e = self.gathering;
            e.to = tag;
            e.ms = @intCast(@min(std.math.maxInt(u32), (ns -| self.since_ns) / std.time.ns_per_ms));
            e.left_at = thousandths(speed);
            ended = e;
        }
        self.tag = tag;
        self.since_ns = ns;
        if (tag == .held or tag == .spin) self.gathering = .{
            .left = tag,
            .to = tag,
            .by = switch (state) {
                .held => |held| held.by,
                .free, .nudge, .spin, .scrub => .touch,
            },
            .ms = 0,
            .peak_speed = 0,
            .peak_step = 0,
            .at_greatest = 0,
            .given_up = 0,
            .past_newest = 0,
            .stilled = 0,
            .left_at = 0,
        };
        return ended;
    }

    /// A block made while the platter was in Held or Spin, the platter's speed at its time.
    pub fn block(self: *Watch, r: *const deck.Rendered, speed: Step) void {
        if (self.tag != .held and self.tag != .spin) return;
        const e = &self.gathering;
        e.peak_speed = @max(e.peak_speed, @abs(thousandths(speed)));
        e.peak_step = @max(e.peak_step, @abs(thousandths(r.step)));
        e.at_greatest +%= @intFromBool(r.made.held);
        e.given_up +%= r.given_up;
        e.past_newest +%= @intFromBool(r.past_newest);
        e.stilled +%= @intFromBool(r.made.still);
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
const Tracker = @import("../jog/root.zig").Tracker;
const idle: Tracker = .{};
const deck_limits = &@import("../jog/root.zig").limits;

fn sent(d: deck.Deck, event: deck.Event) deck.Next {
    var marks: core.deck.model.TrackMarks = .{};
    return deck.next(d, &marks, &idle, deck_limits, event, 0);
}

/// PLAY pressed: an edge of the jog's reply.
const play: deck.Event = .{ .reply = .{ .pressed = .{ .play = true }, .ns = 0 } };

const said: Device = .{
    .clock = .{ .stream = 3, .edge_frames = 4096, .edge_ns = 5_000_000_000 },
    .written = 4608,
    .phase = .running,
};

test "a deck's points: none on an empty deck; its track's hot cues and stored loops by their numbers; the beats of the loop it plays, found once a loop, and none for a loop of no whole power of two of beats or with no grid" {
    var beats: Points.Beats = .{};
    var marks: core.deck.model.Marks = .{};
    try testing.expectEqual(Points{}, Points.standing(&deck.Deck{}, &marks, &beats));
    const loaded: Loaded = .{ .lane = 0, .load = 1 };
    var d = sent(.{}, .{ .command = .{ .load = .{ .of = loaded, .frames = 400_000 } } }).deck;
    try testing.expectEqual(Points{ .of = loaded }, Points.standing(&d, &marks, &beats));
    // hot cues 2 and 7 set; a beat 22,050 frames long by the tag's tempo
    try marks.points.set(.{ .hot_cue = 2 }, 44_100, 400_000);
    try marks.points.set(.{ .hot_cue = 7 }, 399_999, 400_000);
    marks.grid = .{ .tempo = core.units.beatFramesFromMicroBpm(44_100, 120_000_000) };
    var want: Points = .{ .of = loaded };
    want.hot[2] = 44_100;
    want.hot[7] = 399_999;
    try testing.expectEqual(want, Points.standing(&d, &marks, &beats));
    // a loop kept in the fourth place, and deleted
    try marks.points.setLoop(3, 22_050, 110_250, 400_000);
    want.loops[3] = .{ .in = 22_050, .out = 110_250 };
    try testing.expectEqual(want, Points.standing(&d, &marks, &beats));
    try marks.points.clear(.{ .loop = 3 });
    want.loops[3] = null;
    try testing.expectEqual(want, Points.standing(&d, &marks, &beats));
    // a loop that is set and not played says no beats
    d.track.loaded.loop = .{ .set = .{ .in = 1000, .out = 89_200 } };
    try testing.expectEqual(want, Points.standing(&d, &marks, &beats));
    try testing.expectEqual(Points.Beats{}, beats);
    // looping four beats, from any frame
    d.track.loaded.loop = .{ .looping = .{ .in = 1000, .out = 89_200 } };
    want.loop_beats = 2;
    try testing.expectEqual(want, Points.standing(&d, &marks, &beats));
    try testing.expectEqual(Points.Beats{ .loop = .{ .in = 1000, .out = 89_200 }, .exp = 2 }, beats);
    // the same loop is not looked for again: what was found is said, whatever the grid
    marks.grid = .{ .none = .no_source };
    try testing.expectEqual(want, Points.standing(&d, &marks, &beats));
    // begun again, as at another track's marks: no grid, no beats
    beats = .{};
    want.loop_beats = null;
    try testing.expectEqual(want, Points.standing(&d, &marks, &beats));
    // half a beat; and a loop of three beats is no power of two
    marks.grid = .{ .tempo = core.units.beatFramesFromMicroBpm(44_100, 120_000_000) };
    d.track.loaded.loop = .{ .looping = .{ .in = 0, .out = 11_025 } };
    want.loop_beats = -1;
    try testing.expectEqual(want, Points.standing(&d, &marks, &beats));
    d.track.loaded.loop = .{ .looping = .{ .in = 0, .out = 66_150 } };
    want.loop_beats = null;
    try testing.expectEqual(want, Points.standing(&d, &marks, &beats));
    // left: no beats
    d.track.loaded.loop = .{ .set = .{ .in = 0, .out = 66_150 } };
    try testing.expectEqual(want, Points.standing(&d, &marks, &beats));
}

test "an empty deck's report: no load, no length, stopped, its tempo and the device's clock all the same" {
    var a: Small = undefined;
    a.init(&memory);
    var out: [block.block_frames][2]f32 = undefined;
    const tempo = sent(.{}, .{ .command = .{ .slide = -400_000 } }).deck;
    const r = deck.make(Small, &a, &out, tempo, deck.step(tempo, &idle, deck_limits, 0));
    const report = of(&r.deck, r.step, said);
    try testing.expectEqual(@as(?Loaded, null), report.view.of);
    try testing.expectEqual(@as(u32, 0), report.view.frames);
    try testing.expectEqual(Position{ .frame = 0 }, report.view.at);
    try testing.expectEqual(@as(u32, 0), report.view.cue);
    try testing.expectEqual(@as(Step, 0), report.step);
    try testing.expectEqual(core.deck.model.Transport.stopped, report.view.transport);
    try testing.expectEqual(@as(i32, -40_000), report.view.tempo);
    try testing.expectEqual(said.clock, report.clock);
    try testing.expectEqual(@as(u64, 4608), report.written);
    try testing.expectEqual(Phase.running, report.phase);
}

test "a playing deck's report: its load, its length, where its next block starts and the step the last was made at" {
    var a: Small = undefined;
    a.init(&memory);
    // a track of 3,000 frames, its first page of silence resident: enough for one block
    _ = a.reserve(0, 1);
    const ticket = a.take(0, 0).fresh;
    sample.store(a.bytes(ticket).?, &@as([256][2]i32, @splat(.{ 0, 0 })));
    std.debug.assert(a.publish(ticket) == .done);
    var d = sent(.{}, .{ .command = .{ .load = .{ .of = a.loaded(0), .frames = 3000 } } }).deck;
    d = sent(d, .{ .command = .{ .slide = 1_000_000 } }).deck;
    d = sent(d, play).deck;
    var out: [block.block_frames][2]f32 = undefined;
    const r = deck.make(Small, &a, &out, d, deck.step(d, &idle, deck_limits, 0));
    const report = of(&r.deck, r.step, said);
    try testing.expectEqual(@as(?Loaded, a.loaded(0)), report.view.of);
    try testing.expectEqual(@as(u32, 3000), report.view.frames);
    try testing.expectEqual(deck.stepOf(100_000), report.step);
    try testing.expectEqual(r.made.at, report.view.at);
    try testing.expectEqual(@as(u32, 140), report.view.at.frame);
    // a load's cue point is the track's first frame; stopped at 140.8 and CUE pressed, the
    // cue is marked at the whole frame nearest where the next block starts, 141, and the
    // report says it
    try testing.expectEqual(@as(u32, 0), report.view.cue);
    const marked = sent(sent(r.deck, play).deck, .{ .reply = .{ .pressed = .{ .cue = true }, .ns = 0 } }).deck;
    try testing.expectEqual(@as(u32, 141), of(&marked, r.step, said).view.cue);
    try testing.expectEqual(core.deck.model.Transport.playing, report.view.transport);
    try testing.expectEqual(@as(i32, 100_000), report.view.tempo);
    // stopped: the step is 0, the tempo still the deck's, the playhead kept
    const pressed = sent(r.deck, play).deck;
    const paused = deck.make(Small, &a, &out, pressed, deck.step(pressed, &idle, deck_limits, 0));
    const stopped = of(&paused.deck, paused.step, said);
    try testing.expectEqual(@as(Step, 0), stopped.step);
    try testing.expectEqual(@as(i32, 100_000), stopped.view.tempo);
    try testing.expectEqual(report.view.at, stopped.view.at);
    try testing.expectEqual(core.deck.model.Transport.stopped, stopped.view.transport);
}

test "a deck that missed frames says so; the counts take each cut by its kind and what each block found" {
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
    const first = deck.make(Small, &a, &out, d, deck.step(d, &idle, deck_limits, 0));
    counts.rendered(&first);
    // the second runs off the track's end, 72 frames in
    const second = deck.make(Small, &a, &out, first.deck, deck.step(first.deck, &idle, deck_limits, 0));
    counts.rendered(&second);
    try testing.expectEqual(true, second.ended);
    // played again and paused, then a track loaded over a playing deck
    const again = sent(second.deck, play);
    counts.cut(again.cut.?);
    const paused = sent(again.deck, play);
    counts.cut(paused.cut.?);
    const over = sent(sent(paused.deck, play).deck, .{ .command = .{ .load = .{ .of = a.loaded(0), .frames = 9 } } });
    counts.cut(over.cut.?);
    try testing.expectEqual(Counts{ .starts = 2, .stops = 1, .replaced = 1, .ended = 1, .moved = 0, .at_greatest = 0, .starved = 2, .missing = 200 }, counts);
}

test "a deck's line is said when a cut or trouble moved, and not for a deck at work; its jog's link has its own line" {
    const last: Counts = .{ .starts = 1, .jog_lost = 2 };
    const working: Counts = .{ .starts = 1, .jog_lost = 2, .turns = 9, .turn_us_total = 9, .jog_replies = 9, .jog_gaps = 1, .jog_opens = 1, .jog_past_newest = 1 };
    try testing.expect(!working.movedSince(&last) and !working.linkMoved(&last));
    for ([_]Counts{
        .{ .starts = 2, .jog_lost = 2 },
        .{ .starts = 1, .jog_lost = 3 },
        .{ .starts = 1, .jog_lost = 2, .turn_us_most = 1 },
    }) |now| try testing.expect(now.movedSince(&last) and !now.linkMoved(&last));
    for ([_]Counts{
        .{ .starts = 1, .jog_lost = 2, .jog_replies_lost = 1 },
        .{ .starts = 1, .jog_lost = 2, .jog_malformed = 1 },
        .{ .starts = 1, .jog_lost = 2, .jog_unknown = 1 },
    }) |now| try testing.expect(!now.movedSince(&last) and now.linkMoved(&last));
}

test "the report says the deck's own SLIP, QUANTIZE and pad mode; a trace's state says the deck's levels, and a deck set to them says them back" {
    var d: deck.Deck = .{};
    try testing.expect(!of(&d, 0, said).view.slip_on and !of(&d, 0, said).view.quantize);
    for ([_]command.Command{ .slip, .{ .quantize = true }, .{ .shift = true }, .{ .brake_ms = 300 }, .{ .start_ms = 400 }, .{ .lift_ms = 500 }, .loop_out }) |event| d = sent(d, .{ .command = event }).deck;
    const r = of(&d, 0, said);
    try testing.expect(r.view.slip_on and r.view.quantize);
    try testing.expectEqual(core.deck.sent.PadMode.hot_cue, r.view.pads);
    try testing.expectEqual(core.deck.sent.PadMode.beat_jump, of(&sent(d, .{ .command = .{ .pad_mode = .beat_jump } }).deck, 0, said).view.pads);
    // SHIFT is down: SLIP's key turns instant start, and SLIP stands
    d = sent(d, .{ .command = .slip }).deck;
    try testing.expect(of(&d, 0, said).view.instant and of(&d, 0, said).view.slip_on);
    d = sent(sent(d, .{ .command = .{ .shift = false } }).deck, .{ .command = .slip }).deck;
    try testing.expect(!of(&d, 0, said).view.slip_on and of(&d, 0, said).view.quantize and of(&d, 0, said).view.instant);
    d = sent(d, .{ .command = .{ .shift = true } }).deck;

    const state: TraceState = .of(7, &d);
    try testing.expect(state.shift and !state.slip and state.quantize);
    try testing.expectEqual(core.deck.sent.Adjust.out, state.adjust);
    try testing.expectEqual([3]u16{ 300, 400, 500 }, .{ state.brake_ms, state.start_ms, state.lift_ms });
    var fresh: deck.Deck = .{};
    try testing.expect(!state.same(.of(7, &fresh)));
    state.level(&fresh);
    try testing.expect(state.same(.of(9, &fresh)));
    // its range and where its slider stands, each alone a difference
    for ([_]deck.Deck{ .{ .tempo = .{ .range = 3 } }, .{ .tempo = .{ .slider = 500_000 } } }) |other| {
        const says: TraceState = .of(7, &other);
        fresh = .{};
        try testing.expect(!says.same(.of(7, &fresh)));
        says.level(&fresh);
        try testing.expect(says.same(.of(7, &fresh)));
    }
}

test "a deck slip holds away says where its motor has gone on to, a whole frame; no other deck says a place; the deck put back there is a cut counted" {
    var a: Small = undefined;
    a.init(&memory);
    var d = sent(.{}, .{ .command = .{ .load = .{ .of = a.loaded(0), .frames = 3000 } } }).deck;
    d = sent(d, play).deck;
    try testing.expectEqual(@as(?u32, null), of(&d, 0, said).view.slip);
    d.track.loaded.slip = .{ .frame = 512, .part = 1 << 31 };
    try testing.expectEqual(@as(?u32, 512), of(&d, 0, said).view.slip);
    try testing.expectEqual(@as(?u32, null), of(&.{}, 0, said).view.slip);
    var counts: Counts = .{};
    counts.cut(.slip);
    try testing.expectEqual(Counts{ .slips = 1 }, counts);
}

test "a watched hold, then its spin: each said when it ends, with its length, its peaks and the limits it met" {
    var w: Watch = .{};
    const unit = sinc.position.unit;
    try testing.expectEqual(@as(?Episode, null), w.saw(.{ .free = .{} }, 0, 0));
    const held: platter.State = .{ .held = .{ .anchor_count = 0, .anchor_frame = 0, .follow = 0, .by = .motion } };
    try testing.expectEqual(@as(?Episode, null), w.saw(held, 1_000_000_000, 0));
    var r: deck.Rendered = undefined;
    r.made = std.mem.zeroes(block.Made);
    r.step = 8 * unit;
    r.made.held = true;
    r.given_up = 120;
    r.past_newest = true;
    w.block(&r, 12 * unit);
    r.step = 2 * unit;
    r.made.held = false;
    r.given_up = 0;
    r.past_newest = false;
    w.block(&r, 2 * unit);
    const spin: platter.State = .{ .spin = .{ .ref = .{ .speed = 0, .time = .from(0), .count = 0, .frame = 0 } } };
    const hold = w.saw(spin, 1_250_000_000, -3 * @divTrunc(unit, 2)).?;
    try testing.expectEqual(platter.Tag.held, hold.left);
    try testing.expectEqual(platter.Tag.spin, hold.to);
    try testing.expectEqual(platter.By.motion, hold.by);
    try testing.expectEqual(@as(u32, 250), hold.ms);
    try testing.expectEqual(@as(u32, 12_000), hold.peak_speed);
    try testing.expectEqual(@as(u32, 8_000), hold.peak_step);
    try testing.expectEqual(@as(u32, 1), hold.at_greatest);
    try testing.expectEqual(@as(u32, 120), hold.given_up);
    try testing.expectEqual(@as(u32, 1), hold.past_newest);
    try testing.expectEqual(@as(i32, -1_500), hold.left_at);
    // the spin, still: its silence counted, said when it is free
    r.step = 0;
    r.made.still = true;
    w.block(&r, 0);
    const spun = w.saw(.{ .free = .{} }, 1_500_000_000, 0).?;
    try testing.expectEqual(platter.Tag.spin, spun.left);
    try testing.expectEqual(@as(u32, 1), spun.stilled);
}

/// A deck playing at `step`, its next block at frame 10,000, 4,608 frames of its stream
/// written, of which the device had taken 4,096 at the fifth second.
fn moving(step: i64) Report {
    var r: Report = .{ .view = .{ .at = .{ .frame = 0 }, .of = .{ .lane = 0, .load = 1 }, .frames = 0, .tempo = 0, .transport = .playing }, .clock = undefined, .written = 0, .step = 0, .phase = .running };
    r.view.at = .{ .frame = 10_000 };
    r.view.frames = 44_100;
    r.step = step;
    r.written = 4_608;
    r.clock = .{ .stream = 1, .edge_frames = 4_096, .edge_ns = 5 * std.time.ns_per_s };
    return r;
}

test "a deck is heard behind its playhead by what is queued and not yet played, at its step" {
    const unit = core.sinc.position.unit;
    // at the edge itself: 512 queued, so heard 512 frames behind the playhead
    try testing.expectEqual(@as(u32, 10_000 - 512), moving(unit).heardFrame(5 * std.time.ns_per_s));
    // a millisecond on, 44 frames more have left the device
    try testing.expectEqual(@as(u32, 10_000 - 512 + 44), moving(unit).heardFrame(5 * std.time.ns_per_s + std.time.ns_per_ms));
    // twice the speed: twice as far behind in the track
    try testing.expectEqual(@as(u32, 10_000 - 1_024), moving(2 * unit).heardFrame(5 * std.time.ns_per_s));
    // backwards: as far ahead
    try testing.expectEqual(@as(u32, 10_000 + 512), moving(-unit).heardFrame(5 * std.time.ns_per_s));
    // still: where it is
    try testing.expectEqual(@as(u32, 10_000), moving(0).heardFrame(5 * std.time.ns_per_s));
}

test "a deck in a loop is heard in the loop, on both sides of its seam and both ways" {
    const unit = core.sinc.position.unit;
    const edge = 5 * std.time.ns_per_s;
    const later = edge + 20 * std.time.ns_per_ms;
    var r = moving(unit);
    r.view.loop = .{ .state = .looping, .in = 9_800, .out = 10_200 };
    // 512 queued: 200 of them since the loop's start, the 312 before those at its end
    try testing.expectEqual(@as(u32, 10_200 - 312), r.heardFrame(edge));
    // 370 past the playhead: 200 to the loop's end, and 170 of the next time round
    try testing.expectEqual(@as(u32, 9_800 + 170), r.heardFrame(later));
    // more than once round
    r.view.loop = .{ .state = .looping, .in = 9_950, .out = 10_050 };
    try testing.expectEqual(@as(u32, 9_950 + 20), r.heardFrame(later));
    try testing.expectEqual(@as(u32, 10_050 - 62), r.heardFrame(edge));
    // backwards: what is queued came over the start from the end, and what comes goes so
    r = moving(-unit);
    r.view.loop = .{ .state = .looping, .in = 9_800, .out = 10_200 };
    try testing.expectEqual(@as(u32, 9_800 + 312), r.heardFrame(edge));
    try testing.expectEqual(@as(u32, 10_200 - 170), r.heardFrame(later));
}

test "a deck on its way to its loop is heard where it came from; a loop that is set and not played turns nothing" {
    const unit = core.sinc.position.unit;
    const edge = 5 * std.time.ns_per_s;
    const later = edge + 20 * std.time.ns_per_ms;
    var r = moving(unit);
    r.view.loop = .{ .state = .looping, .in = 10_100, .out = 10_300 };
    try testing.expectEqual(@as(u32, 10_000 - 512), r.heardFrame(edge));
    try testing.expectEqual(@as(u32, 10_100 + 70), r.heardFrame(later));
    r.view.loop = .{ .state = .set, .in = 9_800, .out = 10_200 };
    try testing.expectEqual(@as(u32, 10_000 - 512), r.heardFrame(edge));
    try testing.expectEqual(@as(u32, 10_000 + 370), r.heardFrame(later));
    // still, past the loop's end: where it is
    r = moving(0);
    r.view.loop = .{ .state = .looping, .in = 9_000, .out = 9_500 };
    try testing.expectEqual(@as(u32, 10_000), r.heardFrame(later));
}

test "a loop's seam is the audio's to the frame, a part of a frame carried over it" {
    const unit = core.sinc.position.unit;
    const edge = 5 * std.time.ns_per_s;
    const later = edge + 20 * std.time.ns_per_ms;
    // 512 behind, 370 ahead. The playhead on the loop's first frame has just come round
    var r = moving(unit);
    r.view.loop = .{ .state = .looping, .in = 10_000, .out = 11_000 };
    try testing.expectEqual(@as(u32, 11_000 - 512), r.heardFrame(edge));
    // ahead, the loop's last frame is heard, and its end is its first frame
    r.view.loop = .{ .state = .looping, .in = 9_000, .out = 10_371 };
    try testing.expectEqual(@as(u32, 10_370), r.heardFrame(later));
    r.view.loop.out = 10_370;
    try testing.expectEqual(@as(u32, 9_000), r.heardFrame(later));
    // from three quarters into a frame, at half the speed, 185 frames on: on the loop's end
    // and three quarters past it, or three quarters into its last frame
    r = moving(@divExact(unit, 2));
    r.view.at.part = 3 << 30;
    r.view.loop = .{ .state = .looping, .in = 9_900, .out = 10_185 };
    try testing.expectEqual(@as(u32, 9_900), r.heardFrame(later));
    r.view.loop = .{ .state = .looping, .in = 9_900, .out = 10_186 };
    try testing.expectEqual(@as(u32, 10_185), r.heardFrame(later));
    // behind by half a frame, three quarters into the loop's first frame is a quarter into
    // it: with no part it would be before the loop's start, and so at its end
    r.written = 4_096 + 1;
    r.view.at = .{ .frame = 10_000, .part = 3 << 30 };
    r.view.loop = .{ .state = .looping, .in = 10_000, .out = 10_400 };
    try testing.expectEqual(@as(u32, 10_000), r.heardFrame(edge));
    // and by a whole one, a quarter of a frame before the loop's start is a quarter before
    // its end
    r.written = 4_096 + 2;
    r.view.at = .{ .frame = 10_000, .part = 3 << 30 };
    r.view.loop = .{ .state = .looping, .in = 10_000, .out = 10_400 };
    try testing.expectEqual(@as(u32, 10_399), r.heardFrame(edge));
}

test "backwards a deck above its loop is heard where it came from and goes round from the loop's start; a playhead past the end it goes toward is taken round at once" {
    const unit = core.sinc.position.unit;
    const edge = 5 * std.time.ns_per_s;
    const later = edge + 20 * std.time.ns_per_ms;
    var r = moving(-unit);
    r.view.loop = .{ .state = .looping, .in = 9_700, .out = 9_900 };
    try testing.expectEqual(@as(u32, 10_000 + 512), r.heardFrame(edge));
    try testing.expectEqual(@as(u32, 9_900 - 70), r.heardFrame(later));
    // on the loop's end, which is no frame of it: it has not been round
    r.view.loop = .{ .state = .looping, .in = 9_000, .out = 10_000 };
    try testing.expectEqual(@as(u32, 10_000 + 512), r.heardFrame(edge));
    // past the far end, as a hand that turned within a block leaves it: the next block wraps
    r.view.loop = .{ .state = .looping, .in = 10_100, .out = 11_100 };
    try testing.expectEqual(@as(u32, 11_000 - 370), r.heardFrame(later));
    r = moving(unit);
    r.view.loop = .{ .state = .looping, .in = 8_900, .out = 9_900 };
    try testing.expectEqual(@as(u32, 9_000 + 370), r.heardFrame(later));
}

test "a loop just begun where the deck is: what is queued from before it is taken for the loop's end until it is played" {
    const unit = core.sinc.position.unit;
    var r = moving(unit);
    r.view.loop = .{ .state = .looping, .in = 9_900, .out = 20_000 };
    try testing.expectEqual(@as(u32, 20_000 - 412), r.heardFrame(5 * std.time.ns_per_s));
}

test "a clock far behind or ahead gives a place in the loop or on the track, at any step" {
    const greatest = 8 * core.sinc.position.unit;
    for ([_]i64{ greatest, -greatest, 1, -1, 0 }) |step| for ([_]u64{ 1, std.math.maxInt(u64) }) |edge_ns| for ([_]u64{ 0, 1, std.math.maxInt(u64) }) |t| for ([_]u64{ 0, 1 << 40 }) |written| {
        var r = moving(step);
        r.clock.edge_ns = edge_ns;
        r.written = written;
        try testing.expect(r.heardFrame(t) <= r.view.frames);
        r.view.loop = .{ .state = .looping, .in = 9_800, .out = 10_200 };
        const at = r.heardFrame(t);
        try testing.expect(at >= 9_800 and at < 10_200);
    };
}

test "a time ahead of what is queued is past the playhead; and the track holds it" {
    const unit = core.sinc.position.unit;
    // 20 ms on, 882 frames have left: 370 past what was queued, so 370 past the playhead
    try testing.expectEqual(@as(u32, 10_000 + 370), moving(unit).heardFrame(5 * std.time.ns_per_s + 20 * std.time.ns_per_ms));
    // a second on, held to the track's end; far behind, held to its start
    try testing.expectEqual(@as(u32, 44_100), moving(unit).heardFrame(6 * std.time.ns_per_s + 0));
    var near_start = moving(unit);
    near_start.view.at = .{ .frame = 100 };
    try testing.expectEqual(@as(u32, 0), near_start.heardFrame(5 * std.time.ns_per_s));
    // no edge yet: at its playhead
    var fresh = moving(unit);
    fresh.clock = .{};
    try testing.expectEqual(@as(u32, 10_000), fresh.heardFrame(5 * std.time.ns_per_s));
}

test "a trace's command says a SEARCH key's way: back is its flag, down and up" {
    try std.testing.expect(TraceCommand.of(0, .{ .search = .back }).flag);
    try std.testing.expect(TraceCommand.of(0, .{ .search_up = .back }).flag);
    try std.testing.expect(!TraceCommand.of(0, .{ .search = .forward }).flag);
    try std.testing.expect(!TraceCommand.of(0, .{ .search_up = .forward }).flag);
    // a kept range as the tempo at the slider's stop, and none for a place past the last
    for (ranges_ppm, 0..) |range, place| try std.testing.expectEqual(@as(i32, @intCast(range)), TraceCommand.of(0, .{ .tempo_range_kept = @intCast(place) }).value);
    try std.testing.expectEqual(@as(i32, 0), TraceCommand.of(0, .{ .tempo_range_kept = ranges_ppm.len }).value);
}
