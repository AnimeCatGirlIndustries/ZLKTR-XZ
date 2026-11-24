//! What a deck's jog wheel means: the surface around the jog (its mode, SHIFT, the touch,
//! and the brake and start that SHIFT shares with it) as one value a deck, and the pure
//! functions that read it. `step` is what changes it; this
//! file only answers what it says (docs/components/deck/notes/jog-plan.md).
//!
//! The deck is sent the platter's count with what its movement means
//! (`engine.command.Jog`), and does the rest: the count is absolute, so a count missed is
//! carried by the next, and nothing is summed here.
const std = @import("std");
const config = @import("../config.zig");
const command = @import("../engine/command.zig");
const brakes = @import("brakes.zig");

pub const Meaning = command.Meaning;

/// The jog's mode, which JOG MODE toggles: what a hand on the top does. The rim nudges in
/// either (Colin, 2026-11-23: "vinyl/cdj, nudge just the rim").
pub const Mode = enum(u8) {
    /// The top held is the record held: the platter is the position.
    vinyl,
    /// The top held and turned adjusts the deck's tempo, and TEMPO RESET clears what it
    /// added (Colin, 2026-11-24): to the deck the platter means nothing then.
    cdj,
};

/// SHIFT as a knob or the jog takes it.
pub const Shift = union(enum) {
    up,
    down,
    /// Let go, and still held as far as a knob or the jog is concerned until this time, in
    /// milliseconds of the monotonic clock: the cool-down.
    cooling: u64,
};

/// One deck's surface around its jog.
pub const Surface = struct {
    mode: Mode = .vinyl,
    shift: Shift = .up,
    /// A hand on the jog's top.
    touched: bool = false,
    /// The jog as last sent the deck: its count and what it meant. Null until the jog's
    /// link has given the platter's count.
    sent: ?command.Jog = null,
    /// The brake and start, and the overlay that shows them.
    brakes: brakes.Brakes = .{},

    /// Whether SHIFT is held for a knob or the jog at `now_ms`: down, or let go less than
    /// the cool-down ago.
    pub fn shifted(surface: Surface, now_ms: u64) bool {
        return switch (surface.shift) {
            .up => false,
            .down => true,
            .cooling => |until| now_ms < until,
        };
    }

    /// Which VINYL SPEED ADJUST sets at `now_ms`: the start while SHIFT is held for it.
    pub fn knob(surface: Surface, now_ms: u64) brakes.Knob {
        return if (surface.shifted(now_ms)) .start else .brake;
    }

    /// SHIFT's next state, from its key's value at `now_ms`: let go after being down, it
    /// cools down.
    pub fn shiftTo(surface: Surface, down: bool, now_ms: u64) Shift {
        if (down) return .down;
        return switch (surface.shift) {
            .down => .{ .cooling = now_ms + config.control.shift_cool_down_ms },
            .up, .cooling => surface.shift,
        };
    }

    /// What the platter's movement means to the deck when its count moved at `now_ms`. SHIFT
    /// overrides: a scrub. Else a hand on the top: the mode's. Else the rim: a nudge.
    pub fn turned(surface: Surface, now_ms: u64) Meaning {
        if (surface.shifted(now_ms)) return .scrub;
        if (surface.touched) return surface.held();
        return .nudge;
    }

    /// What the jog means at `now_ms` with its count still. A scrub stands while SHIFT is
    /// held; the top touched is the mode's, so a hand still on it when a scrub ends is
    /// holding the record again ("touch is preserved"); else nobody is on it.
    pub fn still(surface: Surface, now_ms: u64) Meaning {
        const scrubbing = if (surface.sent) |sent| sent.as == .scrub else false;
        if (scrubbing and surface.shifted(now_ms)) return .scrub;
        return if (surface.touched) surface.held() else .free;
    }

    /// Whether the platter's movement at `now_ms` adjusts the deck's tempo: CDJ mode, the
    /// top touched, SHIFT not held.
    pub fn adjusting(surface: Surface, now_ms: u64) bool {
        return surface.mode == .cdj and surface.touched and !surface.shifted(now_ms);
    }

    /// A hand on the top: the record held in VINYL mode; in CDJ mode the turns are the
    /// tempo's, and the deck only notes the count.
    fn held(surface: Surface) Meaning {
        return switch (surface.mode) {
            .vinyl => .hold,
            .cdj => .free,
        };
    }
};

const testing = std.testing;

test "SHIFT let go is held for the cool-down, and not a millisecond past it" {
    var s: Surface = .{};
    try testing.expect(!s.shifted(0));
    s.shift = s.shiftTo(true, 1_000);
    try testing.expect(s.shifted(1_000));
    s.shift = s.shiftTo(false, 2_000);
    try testing.expectEqual(Shift{ .cooling = 2_000 + config.control.shift_cool_down_ms }, s.shift);
    try testing.expect(s.shifted(2_000 + config.control.shift_cool_down_ms - 1));
    try testing.expect(!s.shifted(2_000 + config.control.shift_cool_down_ms));
    // up told again, as a level after a gap, does not start the cool-down over
    s.shift = s.shiftTo(false, 2_300);
    try testing.expectEqual(Shift{ .cooling = 2_000 + config.control.shift_cool_down_ms }, s.shift);
    // and up from up stays up
    try testing.expectEqual(Shift.up, (Surface{}).shiftTo(false, 5));
}

test "a turn means a scrub with SHIFT held, the mode's with the top held, a nudge at the rim" {
    var s: Surface = .{};
    try testing.expectEqual(Meaning.nudge, s.turned(0));
    s.touched = true;
    try testing.expectEqual(Meaning.hold, s.turned(0));
    s.mode = .cdj;
    try testing.expectEqual(Meaning.free, s.turned(0));
    try testing.expect(s.adjusting(0));
    s.shift = .down;
    try testing.expectEqual(Meaning.scrub, s.turned(0));
    s.touched = false;
    try testing.expectEqual(Meaning.scrub, s.turned(0));
    // in the cool-down still a scrub; past it the rim again
    s.shift = .{ .cooling = 500 };
    try testing.expectEqual(Meaning.scrub, s.turned(499));
    try testing.expectEqual(Meaning.nudge, s.turned(500));
}

test "a jog still: a scrub while SHIFT holds; then the hand on the top, or nobody" {
    var s: Surface = .{ .touched = true };
    // nothing sent yet: the hand on the top
    try testing.expectEqual(Meaning.hold, s.still(0));
    s.sent = .{ .count = 9, .as = .scrub };
    s.shift = .{ .cooling = 500 };
    try testing.expectEqual(Meaning.scrub, s.still(499));
    // the scrub over, the top still touched: the record held again
    try testing.expectEqual(Meaning.hold, s.still(500));
    s.touched = false;
    try testing.expectEqual(Meaning.free, s.still(500));
    // a nudge does not stand: with the rim still, nobody is on it
    s.sent = .{ .count = 9, .as = .nudge };
    try testing.expectEqual(Meaning.free, s.still(0));
    // the top touched with SHIFT held and not turned is the mode's, not a scrub
    s = .{ .touched = true, .shift = .down, .mode = .vinyl, .sent = .{ .count = 1, .as = .free } };
    try testing.expectEqual(Meaning.hold, s.still(0));
    // in CDJ mode a hand on the top means nothing to the deck; turned with SHIFT, a scrub
    s.mode = .cdj;
    try testing.expectEqual(Meaning.free, s.still(0));
    try testing.expectEqual(Meaning.scrub, s.turned(0));
    try testing.expect(!s.adjusting(0));
}
