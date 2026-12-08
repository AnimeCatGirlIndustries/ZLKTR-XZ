//! The platter's state machine (spec/controls.md, "The platter's state machine"): what the
//! platter is doing, which gates every input of a deck. Pure; called by the deck's `next`
//! with each edge of the jog's reply and each SHIFT change, and by its `render` once a block
//! for what the clock alone moves. Its state persists: a let-go does not forget the platter,
//! and the tracker never starts again.
//!
//! What it needs of the deck is `Seen`: where the deck is, the step it last made, its motor,
//! and the turn's wake. What it gives back is the state after, and what is to be counted.
const std = @import("std");
const config = @import("../config.zig");
const sinc = @import("zlktr_core").sinc;
const tracker = @import("../jog/tracker.zig");
const Tracker = @import("../jog/root.zig").Tracker;

const Step = sinc.position.Step;
const unit = sinc.position.unit;
const jog = config.deck.jog;
const one = tracker.one;
const ns_per_ms = std.time.ns_per_ms;

/// What the platter is doing (spec/controls.md, "The states").
pub const Tag = enum(u8) {
    /// Not acted on: the motor is heard.
    free,
    /// Turned untouched from rest, slowly and one way, while the motor runs: the rim.
    nudge,
    /// The record under the hand.
    held,
    /// Let go of: the record carried on, returning to the motor.
    spin,
    /// Turned with SHIFT held.
    scrub,
};

/// The platter's state, and what each state keeps: nothing is read in a state it does not
/// belong to.
pub const State = union(Tag) {
    free: Free,
    nudge: Nudge,
    held: Held,
    spin: Spin,
    scrub: Scrub,
};

pub const Free = struct {
    /// The platter has not been still since the last let-go or scrub: it is coasting from the
    /// hand, and its turn is not a turn (spec/controls.md, "A let-go's coast").
    coasting: bool = false,
};

/// The reply where the platter left rest, and where the deck was then: what a hold by motion
/// is anchored at.
pub const Rest = struct {
    /// The count there, in `one`s.
    count: i64,
    /// The deck's place then, in 2^-32 of a frame.
    frame: i64,
    /// The way the platter left it.
    way: i2,
};

pub const Nudge = struct {
    rest: Rest,
};

/// How a hold began.
pub const By = enum { touch, motion };

pub const Held = struct {
    /// Where the hold took the platter and the track, set once (spec/deck.md, "The platter
    /// held"): moved only by the place given up past the greatest step.
    anchor_count: i64,
    anchor_frame: i64,
    /// The follow point, in `one`s: the platter's place while it moves, exactly; the rest
    /// point while it rests (spec/controls.md, "Still, and the band").
    follow: i64,
    /// The platter has come to rest here, in `one`s: the band is centred on it, and what the
    /// count does within the band is a resting hand, not heard. Null while it moves.
    rest: ?i64 = null,
    by: By,
    /// On a motor at rest, the touch went off then: let go, the deck goes on following the
    /// platter exactly, the record carried on by the hand's spin, until it is still.
    off_ns: ?u64 = null,
    /// Untouched (let go, or a hold by motion): the platter still since then.
    still_ns: ?u64 = null,
};

pub const Spin = struct {
    /// Begun at a switch-off on a running motor, not yet the release time ago: a touch again
    /// before then is a fresh hold, nothing repaid.
    provisional_until: ?u64 = null,
    /// The platter's speed some time ago, to see a hand braking it (spec/controls.md, "Motion
    /// before the touch": a spin).
    ref: Ref,
};

/// A sight of the coasting platter: its speed, when, its count, and where the deck was.
pub const Ref = struct {
    speed: Step,
    ns: u64,
    count: i64,
    frame: i64,
};

pub const Scrub = struct {
    /// The count the last block had, whole.
    last: i64,
};

/// The machine's thresholds (spec/controls.md, "Open": first guesses, to be set from a
/// recording): one value, given at run time, so that a replay tries them against one
/// recording without rebuilding. The deck's are `jog/root.zig`'s, from `config.deck.jog`.
pub const Limits = struct {
    /// How long the touch must be off before a let-go is taken, in milliseconds.
    release_ms: u32,
    /// The hand's speed, in parts a million of the record's: on a running motor an untouched
    /// movement faster than it, or turned round, is a hand; slower and one way, the rim.
    hand_speed_ppm: u32,
    /// A hand catching a spin: more than this share of its speed lost within the window, in
    /// parts a million, or turned round.
    grab_drop_ppm: u32,
    grab_window_ms: u32,
    /// The hold's band, in counts: within it of the rest point a resting hand is not heard.
    hold_band: u32,
    /// The held platter's correction: its error over this many milliseconds of frames, held
    /// to the greater of the floor and a share of the platter's speed, in parts a million.
    correction_ms: u32,
    correction_floor_ppm: u32,
    correction_share_ppm: u32,
    /// A nudge's bend: parts a million a turn a second, held to the most.
    nudge_ppm_a_turn_a_second: u32,
    nudge_most_ppm: u32,

    /// The hand's speed as a step.
    fn handSpeed(self: *const Limits) Step {
        return tracker.partsOf(unit, self.hand_speed_ppm);
    }

    /// Where a held platter's follow point is, seen at `p` with the platter `still` or not
    /// (spec/controls.md, "Still, and the band"). While it moves the follow point is the
    /// exact count. When it comes to rest under a hand the band is centred on the rest point,
    /// and what the count does within it is the hand's jitter, held still. A count leaving
    /// the band ends the rest, and the follow point is the exact count again, with no lag
    /// carried. A rest ends by the band alone: a resting hand rocking a few counts one way
    /// may read as a speed, and is still a resting hand. A hand is known by its touch: let
    /// go, or held by motion before any touch, the follow point is the exact count until the
    /// hold ends, every count followed.
    pub fn follow(self: *const Limits, held: Held, p: i64, still: bool) Held {
        const band = @as(i64, self.hold_band) * one;
        var after = held;
        if (held.by != .touch or held.off_ns != null) {
            after.follow = p;
            after.rest = null;
            return after;
        }
        if (held.rest) |centre| {
            if (@abs(p - centre) <= band) {
                after.follow = centre;
                return after;
            }
            after.rest = null;
        }
        after.follow = p;
        if (still) after.rest = p;
        return after;
    }

    /// The correction that keeps a held deck locked to its place (spec/deck.md, "The platter
    /// held", steps 2 and 3). While the platter moves: 0 within a count's frames, so that a
    /// platter at a count's edge does not make the deck hunt, and past it the error less a
    /// count over `correction_ms` of frames, rising from 0 at the dead band's edge. With the
    /// platter still its place stands, and there is nothing to hunt: the whole error over
    /// them, so that the deck settles onto its place, a silent crawl at the last. Either is
    /// held either way to the greater of the floor and a share of the platter's speed. `e` in
    /// 2^-32 of a frame; the correction a step.
    pub fn correction(self: *const Limits, e: i64, speed: Step) Step {
        const frames: i64 = @divTrunc(@as(i64, self.correction_ms) * config.arena.rate, 1000);
        if (speed != 0 and @abs(e) <= count_frames) return 0;
        const less = if (speed == 0) e else e - std.math.sign(e) * count_frames;
        const c = @divTrunc(less, frames);
        const floor = tracker.partsOf(unit, self.correction_floor_ppm);
        const share = tracker.partsOf(@intCast(@abs(speed)), self.correction_share_ppm);
        const most: i64 = @max(floor, share);
        return std.math.clamp(c, -most, most);
    }

    /// The parts a million a nudge bends the motor by, from the platter's speed: a turn a
    /// second `nudge_ppm_a_turn_a_second`, held to `nudge_most_ppm`.
    pub fn nudgePpm(self: *const Limits, speed: Step) i64 {
        // turns a second: the speed in records' speeds over a turn's 1.8 s
        const turn_ms: i128 = @divTrunc(@as(i128, jog.turn_frames) * 1000, config.arena.rate);
        const ppm: i64 = @intCast(@divTrunc(@as(i128, speed) * self.nudge_ppm_a_turn_a_second * 1000, @as(i128, unit) * turn_ms));
        return std.math.clamp(ppm, -@as(i64, self.nudge_most_ppm), self.nudge_most_ppm);
    }
};

/// What the machine needs of the deck at an event, and its thresholds.
pub const Seen = struct {
    limits: *const Limits,
    /// Where the deck is: where its next block starts, in 2^-32 of a frame; 0 when empty.
    at: i64,
    /// The step the last block ended at.
    step: Step,
    /// The motor's step: not 0 is a running motor, whatever the transport.
    motor: Step,
    /// The turn's wake, the clock the jog's replies are stamped by.
    wake_ns: u64,
    /// SHIFT held.
    shift: bool,
    /// The track's length in frames: 0 when the deck is empty.
    frames: u32 = 0,

    fn running(seen: Seen) bool {
        return seen.motor != 0;
    }

    /// Where the deck was at `ns`: where it is less what it has played since, at its last
    /// step (spec/deck.md, "The platter held": its steps are its own).
    fn atTime(seen: Seen, ns: u64) i64 {
        const since: i128 = @divTrunc(@as(i128, seen.wake_ns -| ns) * config.arena.rate, std.time.ns_per_s);
        return seen.at - @as(i64, @intCast(@as(i128, seen.step) * since));
    }
};

/// What is counted of a transition (spec/deck.md, "What a deck says").
pub const Noted = enum {
    /// A hold begun by motion, before any touch.
    hold_by_motion,
    /// A hold by motion that ended with no touch confirming it.
    hold_unconfirmed,
    /// A provisional let-go taken back by a touch within the release time.
    letgo_taken_back,
};

pub const Moved = struct {
    state: State,
    noted: ?Noted = null,
};

/// A hold by the switch, anchored where the deck is now: at rest from its start when the
/// platter is still, so that a resting hand's jitter is not heard.
fn holdHere(jog_: *const Tracker, at: i64, wake_ns: u64) Held {
    const count = jog_.count * one;
    const still = jog_.at(wake_ns).speed == 0;
    return .{ .anchor_count = count, .anchor_frame = at, .follow = count, .rest = if (still) count else null, .by = .touch };
}

/// A let-go on a motor at rest, or a spin whose deck has stopped: the platter followed from
/// where the deck is, untouched, until it is still (a spin is "a continuation of the
/// scratch state").
pub fn released(jog_: *const Tracker, seen: Seen) Held {
    var held = holdHere(jog_, seen.at, seen.wake_ns);
    held.rest = null;
    held.off_ns = seen.wake_ns;
    return held;
}

/// A hold by motion, anchored at a reply and where the deck was then.
fn holdAt(count: i64, frame: i64) Held {
    return .{ .anchor_count = count, .anchor_frame = frame, .follow = count, .by = .motion };
}

/// A spin begun now, the platter's speed at the let-go its first sight.
fn spinFrom(jog_: *const Tracker, seen: Seen, provisional: bool) Spin {
    return .{
        .provisional_until = if (provisional) seen.wake_ns + @as(u64, seen.limits.release_ms) * ns_per_ms else null,
        .ref = .{ .speed = jog_.speed, .ns = seen.wake_ns, .count = jog_.count * one, .frame = seen.at },
    };
}

/// The touch went on or off.
pub fn touched(state: State, jog_: *const Tracker, seen: Seen, on: bool) Moved {
    if (on) return switch (state) {
        .free, .nudge => .{ .state = .{ .held = holdHere(jog_, seen.at, seen.wake_ns) } },
        .held => |held| .{ .state = .{ .held = confirmed(held) } },
        .spin => |spin| .{
            .state = .{ .held = holdHere(jog_, seen.at, seen.wake_ns) },
            .noted = if (spin.provisional_until != null) .letgo_taken_back else null,
        },
        // kept for after: the tracker has it
        .scrub => .{ .state = state },
    };
    return switch (state) {
        .held => |held| if (seen.running())
            // the let-go begins at the switch-off, provisionally
            .{ .state = .{ .spin = spinFrom(jog_, seen, true) } }
        else blk: {
            // no hand: nothing of a rest under it is kept
            var waiting = held;
            waiting.off_ns = seen.wake_ns;
            waiting.rest = null;
            break :blk .{ .state = .{ .held = waiting } };
        },
        .free, .nudge, .spin, .scrub => .{ .state = state },
    };
}

/// A hold that a touch confirms: by the switch from here, nothing waiting to let go.
fn confirmed(held: Held) Held {
    var by_touch = held;
    by_touch.by = .touch;
    by_touch.off_ns = null;
    by_touch.still_ns = null;
    return by_touch;
}

/// A reply that moved the count by `moved`, at `ns`. With SHIFT held it is a scrub's turn; a
/// touched one is followed by the hold; an untouched one is gated by the state.
pub fn turned(state: State, jog_: *const Tracker, seen: Seen, moved: i32, ns: u64) Moved {
    if (seen.shift) return switch (state) {
        .scrub => .{ .state = state },
        // a spin ends; whatever was, the platter scrubs from the count before this turn
        .free, .nudge, .held, .spin => .{ .state = .{ .scrub = .{ .last = jog_.count - moved } } },
    };
    if (jog_.touch) return .{ .state = state };
    const way: i2 = if (moved > 0) 1 else -1;
    return switch (state) {
        .free => |free| if (free.coasting) .{ .state = state } else blk: {
            // from rest: the count before this turn, and where the deck was at this reply
            const rest: Rest = .{ .count = (jog_.count - moved) * one, .frame = seen.atTime(ns), .way = way };
            if (!seen.running() or @abs(jog_.speed) > seen.limits.handSpeed())
                break :blk .{ .state = .{ .held = holdAt(rest.count, rest.frame) }, .noted = .hold_by_motion };
            break :blk .{ .state = .{ .nudge = .{ .rest = rest } } };
        },
        .nudge => |nudge| if (way != nudge.rest.way or @abs(jog_.speed) > seen.limits.handSpeed())
            .{ .state = .{ .held = holdAt(nudge.rest.count, nudge.rest.frame) }, .noted = .hold_by_motion }
        else
            .{ .state = state },
        .held => |held| blk: {
            // a hold by motion that moves again is not still
            var moving = held;
            moving.still_ns = null;
            break :blk .{ .state = .{ .held = moving } };
        },
        .spin => |spin| blk: {
            const now = jog_.speed;
            const was = spin.ref;
            // a hand braking the coasting platter: much of its speed lost within the window,
            // or turned round. Only a platter that was turning faster than a hand's speed is a
            // spin to catch: the drift a lifting hand leaves is slower, and dies by itself
            if (@abs(was.speed) > seen.limits.handSpeed() and ns -| was.ns <= @as(u64, seen.limits.grab_window_ms) * ns_per_ms) {
                const kept = tracker.partsOf(@intCast(@abs(was.speed)), 1_000_000 - @as(i64, seen.limits.grab_drop_ppm));
                const turned_round = (now > 0) != (was.speed > 0) and now != 0;
                if (turned_round or @abs(now) < kept)
                    break :blk .{ .state = .{ .held = holdAt(was.count, was.frame) }, .noted = .hold_by_motion };
            }
            var watching = spin;
            if (ns -| was.ns > @as(u64, seen.limits.grab_window_ms) * ns_per_ms)
                watching.ref = .{ .speed = now, .ns = ns, .count = jog_.count * one, .frame = seen.atTime(ns) };
            break :blk .{ .state = .{ .spin = watching } };
        },
        .scrub => .{ .state = state },
    };
}

/// SHIFT let go: a scrub ends, held if touched, else free with the scrub's coast ignored.
pub fn unshifted(state: State, jog_: *const Tracker, seen: Seen) State {
    return switch (state) {
        .scrub => resumed(jog_, seen),
        .free, .nudge, .held, .spin => state,
    };
}

/// The jog given back to the platter after something else had it (a scrub, a loop's end
/// moved): held where the deck is if touched, else free with the platter's turning on
/// ignored until it has been still.
pub fn resumed(jog_: *const Tracker, seen: Seen) State {
    return if (jog_.touch) .{ .held = holdHere(jog_, seen.at, seen.wake_ns) } else .{ .free = .{ .coasting = true } };
}

/// A load or an unload at `ns`: a spin ends, held if touched (anchored at the new track's
/// first frame, at rest there if the platter is still then), else free; a hold's place is
/// the new track's first frame; a nudge ends, since the load stops the motor it bent; a
/// scrub goes on.
pub fn loaded(state: State, jog_: *const Tracker, ns: u64) State {
    return switch (state) {
        .spin => if (jog_.touch) .{ .held = holdHere(jog_, 0, ns) } else .{ .free = .{ .coasting = true } },
        .held => |held| blk: {
            // anchored where the platter is now: the follow point is moved only by a loaded
            // deck's blocks, so on a deck that was empty it is the count the hold began at
            var moved = held;
            const count = jog_.count * one;
            moved.anchor_frame = 0;
            moved.anchor_count = count;
            moved.follow = count;
            moved.rest = if (held.rest != null) count else null;
            break :blk .{ .held = moved };
        },
        .nudge => .{ .free = .{} },
        .free, .scrub => state,
    };
}

/// CUE put the deck on `cue_frame`: back to its cue point, or a cue marked where it stands
/// (spec/deck.md, "Cues and loops"). A hold goes on, anchored at that frame where the platter
/// is, so the hand moves the record from the cue and a coast goes on from it; a spin ends,
/// Free and coasting; anything else goes on.
pub fn cued(state: State, jog_: *const Tracker, cue_frame: u32) State {
    return switch (state) {
        // the platter turns on from the spin: ignored until it has been still, as at a load
        .spin => .{ .free = .{ .coasting = true } },
        .held => |held| blk: {
            var moved = held;
            const count = jog_.count * one;
            moved.anchor_frame = @as(i64, cue_frame) << 32;
            moved.anchor_count = count;
            moved.follow = count;
            moved.rest = if (held.rest != null) count else null;
            break :blk .{ .held = moved };
        },
        .free, .nudge, .scrub => state,
    };
}

/// What the clock alone moves, at the block's time `t` on the platter: a nudge or a coast
/// ending when the platter is still; an untouched hold (let go on a motor at rest, or begun
/// by motion) ending once the platter has been still for the release time, Free on a motor
/// at rest and a spin to the tempo on a running one; a provisional spin confirmed.
pub fn tick(state: State, jog_: *const Tracker, seen: Seen, t: u64) Moved {
    const still = jog_.at(t).speed == 0;
    return switch (state) {
        .free => |free| .{ .state = .{ .free = .{ .coasting = free.coasting and !still } } },
        .nudge => if (still) .{ .state = .{ .free = .{} } } else .{ .state = state },
        .held => |held| blk: {
            const release = @as(u64, seen.limits.release_ms) * ns_per_ms;
            if (!jog_.touch and (held.off_ns != null or held.by == .motion)) {
                if (!still) {
                    var moving = held;
                    moving.still_ns = null;
                    break :blk .{ .state = .{ .held = moving } };
                }
                const was_still = held.still_ns orelse {
                    var resting = held;
                    resting.still_ns = seen.wake_ns;
                    break :blk .{ .state = .{ .held = resting } };
                };
                // still, and its count standing: a coast's last counts, under the still speed
                // and ever further apart, are each followed
                const since = @max(was_still, jog_.moved_ns);
                // and the deck on its place, within a frame: a hold untouched ends where the
                // platter is, never short of it or past it, so that a hold the next counts begin
                // anchors where the last one left the track (at rest the deck's block puts it on
                // its place: deck.zig, `render`)
                const place = std.math.clamp(held.anchor_frame + framesOfPlace(held.follow - held.anchor_count), 0, @as(i64, seen.frames) << 32);
                if (seen.wake_ns -| since >= release and @abs(place - seen.at) <= settled) {
                    const noted: ?Noted = if (held.off_ns == null) .hold_unconfirmed else null;
                    // still: on a running motor (a hold by motion) the record returns to the
                    // tempo at the lift ramp; on a motor at rest it is Free and stopped
                    if (seen.running()) break :blk .{ .state = .{ .spin = spinFrom(jog_, seen, false) }, .noted = noted };
                    break :blk .{ .state = .{ .free = .{} }, .noted = noted };
                }
            }
            break :blk .{ .state = state };
        },
        .spin => |spin| blk: {
            var confirmed_spin = spin;
            if (spin.provisional_until) |until| if (seen.wake_ns >= until) {
                confirmed_spin.provisional_until = null;
            };
            break :blk .{ .state = .{ .spin = confirmed_spin } };
        },
        .scrub => .{ .state = state },
    };
}

/// A count's frames, in 2^-32 of a frame: 12.25.
pub const count_frames: i64 = framesOfPlace(one);

/// A deck settled on a still platter's place: within a frame of it.
pub const settled: i64 = 1 << 32;

/// The frames of a place in counts (`one`s), in 2^-32 of a frame.
pub fn framesOfPlace(counts: i64) i64 {
    return @intCast(@divTrunc(@as(i128, counts) * (@as(i128, jog.turn_frames) << 32), @as(i128, jog.counts_a_turn) * one));
}

const testing = std.testing;
const deck_limits = &@import("../jog/root.zig").limits;

/// A sample of the case's, touched, counting up.
fn touchedReply(count: u16, period: ?u16) tracker.Sample {
    return .{ .down = false, .touch = true, .count = count, .period = period };
}

test "a load that ends a touched spin judges the platter at the load's time; a load ends a nudge" {
    var jog_: Tracker = .{};
    _ = jog_.feed(touchedReply(1000, null), 1000 * ns_per_ms, 0);
    _ = jog_.feed(touchedReply(1004, 289), 1001 * ns_per_ms, 1);
    _ = jog_.feed(touchedReply(1008, 289), 1002 * ns_per_ms, 2);
    // turning at the load: the hold is not at rest, as it would be judged at the oldest reply
    const held = loaded(.{ .spin = undefined }, &jog_, 1002 * ns_per_ms).held;
    try testing.expectEqual(@as(?i64, null), held.rest);
    try testing.expectEqual(@as(i64, 1008 * one), held.anchor_count);
    try testing.expectEqual(State{ .free = .{} }, loaded(.{ .nudge = .{ .rest = .{ .count = 0, .frame = 0, .way = 1 } } }, &jog_, 1002 * ns_per_ms));
}

test "the follow point is the exact count while the platter moves; at rest the band holds its jitter; leaving the band, the exact count again with no lag" {
    const band = @as(i64, deck_limits.hold_band) * one;
    var held: Held = .{ .anchor_count = 0, .anchor_frame = 0, .follow = 0, .by = .touch };
    // moving: exactly the count
    held = deck_limits.follow(held, 100 * one, false);
    try testing.expectEqual(@as(i64, 100 * one), held.follow);
    try testing.expectEqual(@as(?i64, null), held.rest);
    // still there: the rest point
    held = deck_limits.follow(held, 101 * one, true);
    try testing.expectEqual(@as(?i64, 101 * one), held.rest);
    // jitter within the band either way, moving or not: held at the rest point
    held = deck_limits.follow(held, 101 * one + band, false);
    try testing.expectEqual(@as(i64, 101 * one), held.follow);
    held = deck_limits.follow(held, 101 * one - band, true);
    try testing.expectEqual(@as(i64, 101 * one), held.follow);
    // past the band: the exact count, the rest over
    held = deck_limits.follow(held, 101 * one + band + one, false);
    try testing.expectEqual(101 * one + band + one, held.follow);
    try testing.expectEqual(@as(?i64, null), held.rest);
}

test "while the platter moves the correction is 0 within a count and past it the error less a count over 50 ms; still, the whole error; held to the greater of 3% and 15% of the platter's speed" {
    try testing.expectEqual(@as(Step, 0), deck_limits.correction(-count_frames, unit));
    try testing.expectEqual(@as(Step, 0), deck_limits.correction(0, 0));
    // still, inside a count too: the deck settles onto its place
    try testing.expectEqual(@divTrunc(count_frames, 2205), deck_limits.correction(count_frames, 0));
    // fifty frames off, a platter at the record's speed: (50 - 12.25) frames over 2,205
    try testing.expectEqual(@divTrunc((50 << 32) - count_frames, 2205), deck_limits.correction(50 << 32, unit));
    // a platter still: the whole fifty over 2,205, 2.3%, under the floor, so that the deck
    // crosses into the dead band and stops in it; a hair outside it, still a push in
    try testing.expectEqual(@divTrunc(50 << 32, 2205), deck_limits.correction(50 << 32, 0));
    try testing.expectEqual(-@divTrunc(count_frames + 1, 2205), deck_limits.correction(-count_frames - 1, 0));
    // ten thousand frames off: held to 3% of the record's speed while still, to 15% of a
    // platter at 3
    try testing.expectEqual(@divTrunc(@as(Step, unit) * 30_000, 1_000_000), deck_limits.correction(10_000 << 32, 0));
    try testing.expectEqual(-@divTrunc(3 * @as(Step, unit) * 150_000, 1_000_000), deck_limits.correction(-10_000 << 32, -3 * unit));
}

test "a count is 12.25 frames: a turn's 1.8 s of 44,100 over 6,480 counts" {
    try testing.expectEqual(@as(i64, 12 << 32 | 1 << 30), count_frames);
}

test "a nudge bends by 250,000 parts a million for a turn a second, held to 4%" {
    // a platter at the record's speed is a turn in 1.8 s: 138,888 ppm, held to 40,000
    try testing.expectEqual(@as(i64, deck_limits.nudge_most_ppm), deck_limits.nudgePpm(unit));
    // a tenth of that: 13,888
    const tenth = deck_limits.nudgePpm(@divTrunc(unit, 10));
    try testing.expect(tenth > 13_800 and tenth < 13_900);
    try testing.expectEqual(-tenth, deck_limits.nudgePpm(-@divTrunc(unit, 10)));
}

test "CUE: a spin ends, Free and coasting; a hold goes on anchored at the cue point where the platter is" {
    const jog_: Tracker = .{ .count = 40 };
    try testing.expectEqual(State{ .free = .{ .coasting = true } }, cued(.{ .spin = undefined }, &jog_, 1_000));
    const held: Held = .{ .anchor_count = 5 * one, .anchor_frame = 7 << 32, .follow = 9 * one, .rest = 9 * one, .by = .touch };
    const moved = cued(.{ .held = held }, &jog_, 1_000).held;
    try testing.expectEqual(@as(i64, 1_000) << 32, moved.anchor_frame);
    try testing.expectEqual(40 * one, moved.anchor_count);
    try testing.expectEqual(40 * one, moved.follow);
    try testing.expectEqual(@as(?i64, 40 * one), moved.rest);
    try testing.expectEqual(State{ .free = .{ .coasting = true } }, cued(.{ .free = .{ .coasting = true } }, &jog_, 1_000));
}
