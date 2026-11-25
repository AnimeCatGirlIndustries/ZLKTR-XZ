//! A deck's controls as the controls thread holds them (spec/controls.md, "The controls
//! thread's state"): SHIFT and its cool-down, the jog's top as the deck reports it, the
//! brake, start and lift settings, and the TEMPO slider's reading. What the deck is given of
//! it is one published `engine.command.Surface`, levels it reads once a turn (spec/deck.md,
//! "The surface"). `step` alone changes it; this file says what it is and answers what it
//! says.
//!
//! No jog mode while CDJ is paused (D111): JOG MODE is read and does nothing.
const std = @import("std");
const config = @import("../config.zig");
const command = @import("../engine/command.zig");
const settings = @import("settings.zig");

/// SHIFT, a deck's.
pub const Shift = union(enum) {
    up,
    down,
    /// Let go, and still held for the brake knob until this time, in milliseconds of the
    /// monotonic clock: the cool-down (D38). It is the knob's alone, never the jog's (D120).
    cooling: u64,
};

/// One deck's controls.
pub const Deck = struct {
    shift: Shift = .up,
    /// The jog's top touched, as the deck's report last said: with it held the knob sets the
    /// lift ramp (D117).
    touched: bool = false,
    settings: settings.Settings = .{},
    /// The TEMPO slider's reading as the tempo it asks, and its readings counted; null
    /// before it was read.
    slider: ?command.Slider = null,

    /// Whether SHIFT is down now: what the deck is given, and what TEMPO RESET carries
    /// (D53, D120). The cool-down is not down.
    pub fn down(self: Deck) bool {
        return self.shift == .down;
    }

    /// Whether SHIFT is held for the brake knob at `now_ms`: down, or let go less than the
    /// cool-down ago.
    pub fn shifted(self: Deck, now_ms: u64) bool {
        return switch (self.shift) {
            .up => false,
            .down => true,
            .cooling => |until| now_ms < until,
        };
    }

    /// What VINYL SPEED ADJUST sets at `now_ms`: with the jog's top held the lift ramp
    /// (D117); else with SHIFT held or cooling the start (D38, D120); else the brake. The top
    /// held comes first: SHIFT with a turn of the jog is a scrub, and the lift is set with
    /// the record under the hand (a choice: the spec does not order the two).
    pub fn knob(self: Deck, now_ms: u64) settings.Knob {
        if (self.touched) return .lift;
        if (self.shifted(now_ms)) return .start;
        return .brake;
    }

    /// SHIFT's next state, from its key's value at `now_ms`: let go after being down, it
    /// cools down; up told again, as a level, does not start the cool-down over.
    pub fn shiftTo(self: Deck, is_down: bool, now_ms: u64) Shift {
        if (is_down) return .down;
        return switch (self.shift) {
            .down => .{ .cooling = now_ms + config.control.shift_cool_down_ms },
            .up, .cooling => self.shift,
        };
    }

    /// The slider read as asking `ppm`; a level is where it stands. Whether the deck is to
    /// be given it: when it asks another tempo, or as a level (a link's first reply, or the
    /// first after a gap). A slider's readings wander at rest, and most of that is the same
    /// tempo, which the deck has.
    pub fn slide(self: *Deck, ppm: i32, level: bool) bool {
        const last = self.slider;
        if (!level) if (last) |s| if (s.ppm == ppm) return false;
        self.slider = .{ .ppm = ppm, .readings = if (last) |s| s.readings +% 1 else 1 };
        return true;
    }

    /// What the deck is given.
    pub fn published(self: Deck) command.Surface {
        return .{
            .shift = self.down(),
            .brake_ms = self.settings.brake_ms,
            .start_ms = self.settings.start_ms,
            .lift_ms = self.settings.lift_ms,
            .slider = self.slider,
        };
    }
};

const testing = std.testing;
const cool = config.control.shift_cool_down_ms;

test "SHIFT let go is held for the knob for the cool-down and not a millisecond past it; to the deck it is up at once" {
    var d: Deck = .{};
    try testing.expect(!d.shifted(0));
    d.shift = d.shiftTo(true, 1_000);
    try testing.expect(d.shifted(1_000));
    try testing.expect(d.down());
    d.shift = d.shiftTo(false, 2_000);
    try testing.expectEqual(Shift{ .cooling = 2_000 + cool }, d.shift);
    try testing.expect(d.shifted(2_000 + cool - 1));
    try testing.expect(!d.shifted(2_000 + cool));
    // the deck and TEMPO RESET see no cool-down (D120, D53)
    try testing.expect(!d.down());
    try testing.expect(!d.published().shift);
    // up told again, as a level after a gap, does not start the cool-down over
    d.shift = d.shiftTo(false, 2_300);
    try testing.expectEqual(Shift{ .cooling = 2_000 + cool }, d.shift);
    try testing.expectEqual(Shift.up, (Deck{}).shiftTo(false, 5));
}

test "the knob sets the brake; with SHIFT held or cooling the start; with the jog's top held the lift" {
    var d: Deck = .{};
    try testing.expectEqual(settings.Knob.brake, d.knob(0));
    d.shift = .down;
    try testing.expectEqual(settings.Knob.start, d.knob(0));
    d.shift = .{ .cooling = 500 };
    try testing.expectEqual(settings.Knob.start, d.knob(499));
    try testing.expectEqual(settings.Knob.brake, d.knob(500));
    d.touched = true;
    try testing.expectEqual(settings.Knob.lift, d.knob(0));
    d.shift = .down;
    try testing.expectEqual(settings.Knob.lift, d.knob(0));
}

test "the slider is given the deck when it asks another tempo, or as a level, each reading counted" {
    var d: Deck = .{};
    try testing.expect(d.slide(0, true));
    try testing.expectEqual(command.Slider{ .ppm = 0, .readings = 1 }, d.slider.?);
    // the same tempo again, a change: nothing
    try testing.expect(!d.slide(0, false));
    try testing.expectEqual(@as(u32, 1), d.slider.?.readings);
    // as a level: where it stands, given again
    try testing.expect(d.slide(0, true));
    try testing.expect(d.slide(-12, false));
    try testing.expectEqual(command.Slider{ .ppm = -12, .readings = 3 }, d.published().slider.?);
}

test "the deck is given SHIFT down, its three times and the slider" {
    const d: Deck = .{ .shift = .down, .settings = .{ .brake_ms = 700, .start_ms = 2_000, .lift_ms = 250 }, .slider = .{ .ppm = 5, .readings = 9 } };
    try testing.expectEqual(command.Surface{ .shift = true, .brake_ms = 700, .start_ms = 2_000, .lift_ms = 250, .slider = .{ .ppm = 5, .readings = 9 } }, d.published());
}
