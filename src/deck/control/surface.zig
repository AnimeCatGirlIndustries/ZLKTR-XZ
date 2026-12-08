//! A deck's controls as the controls thread holds them (spec/controls.md, "The controls
//! thread's state"): SHIFT and JOG MODE held and their cool-downs, the brake, start and lift
//! settings, and the TEMPO slider's reading. What the deck is given of
//! it is one published `engine.command.Surface`, levels it reads once a turn (spec/deck.md,
//! "The surface"). `step` alone changes it; this file says what it is and answers what it
//! says.
//!
//! JOG MODE (the button printed "VINYL") held turns the brake knob to the lift.
const std = @import("std");
const config = @import("../config.zig");
const command = @import("../engine/command.zig");
const settings = @import("settings.zig");

/// A button that changes what the brake knob sets while it is held: SHIFT (the start) or
/// JOG MODE (the lift).
pub const Hold = union(enum) {
    up,
    down,
    /// Let go, and still held for the brake knob until this time, in milliseconds of the
    /// monotonic clock: the cool-down. It is the knob's alone, never the jog's.
    cooling: u64,

    /// Whether it is held for the brake knob at `now_ms`: down, or let go less than the
    /// cool-down ago.
    pub fn holding(self: Hold, now_ms: u64) bool {
        return switch (self) {
            .up => false,
            .down => true,
            .cooling => |until| now_ms < until,
        };
    }

    /// The next state, from the key's value at `now_ms`: let go after being down, it cools
    /// down; up told again, as a level, does not start the cool-down over.
    pub fn next(self: Hold, is_down: bool, now_ms: u64) Hold {
        if (is_down) return .down;
        return switch (self) {
            .down => .{ .cooling = now_ms + config.control.shift_cool_down_ms },
            .up, .cooling => self,
        };
    }
};

/// One deck's controls.
pub const Deck = struct {
    shift: Hold = .up,
    /// JOG MODE, the button printed "VINYL": held, the brake knob sets the lift.
    jog_mode: Hold = .up,
    settings: settings.Settings = .{},
    /// The TEMPO slider's reading as the tempo it asks, and its readings counted; null
    /// before it was read.
    slider: ?command.Slider = null,
    /// LOOP IN and LOOP OUT down: the deck moves that end of a loop with the jog while it is.
    loop_in: bool = false,
    loop_out: bool = false,

    /// Whether SHIFT is down now: what the deck is given, and what TEMPO RESET carries
    /// The cool-down is not down.
    pub fn down(self: Deck) bool {
        return self.shift == .down;
    }

    /// What VINYL SPEED ADJUST, the brake knob, sets at `now_ms`: with JOG MODE held or
    /// cooling the lift; with SHIFT held or cooling the start; else the brake.
    pub fn knob(self: Deck, now_ms: u64) settings.Knob {
        if (self.jog_mode.holding(now_ms)) return .lift;
        if (self.shift.holding(now_ms)) return .start;
        return .brake;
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

    /// The loop's end the deck's jog moves: IN's while LOOP IN is down, else OUT's.
    pub fn adjust(self: Deck) command.Adjust {
        if (self.loop_in) return .in;
        if (self.loop_out) return .out;
        return .none;
    }

    /// What the deck is given.
    pub fn published(self: Deck) command.Surface {
        return .{
            .shift = self.down(),
            .brake_ms = self.settings.brake_ms,
            .start_ms = self.settings.start_ms,
            .lift_ms = self.settings.lift_ms,
            .adjust = self.adjust(),
            .slider = self.slider,
        };
    }
};

const testing = std.testing;
const cool = config.control.shift_cool_down_ms;

test "a held button let go is held for the knob for the cool-down and not a millisecond past it; to the deck SHIFT is up at once" {
    var d: Deck = .{};
    try testing.expect(!d.shift.holding(0));
    d.shift = d.shift.next(true, 1_000);
    try testing.expect(d.shift.holding(1_000));
    try testing.expect(d.down());
    d.shift = d.shift.next(false, 2_000);
    try testing.expectEqual(Hold{ .cooling = 2_000 + cool }, d.shift);
    try testing.expect(d.shift.holding(2_000 + cool - 1));
    try testing.expect(!d.shift.holding(2_000 + cool));
    // the deck and TEMPO RESET see no cool-down
    try testing.expect(!d.down());
    try testing.expect(!d.published().shift);
    // up told again, as a level after a gap, does not start the cool-down over
    d.shift = d.shift.next(false, 2_300);
    try testing.expectEqual(Hold{ .cooling = 2_000 + cool }, d.shift);
    try testing.expectEqual(Hold.up, @as(Hold, .up).next(false, 5));
}

test "the brake knob sets the brake; with SHIFT held or cooling the start; with JOG MODE held or cooling the lift" {
    var d: Deck = .{};
    try testing.expectEqual(settings.Knob.brake, d.knob(0));
    d.shift = .down;
    try testing.expectEqual(settings.Knob.start, d.knob(0));
    d.shift = .{ .cooling = 500 };
    try testing.expectEqual(settings.Knob.start, d.knob(499));
    try testing.expectEqual(settings.Knob.brake, d.knob(500));
    d.jog_mode = .down;
    try testing.expectEqual(settings.Knob.lift, d.knob(0));
    d.jog_mode = d.jog_mode.next(false, 1_000);
    try testing.expectEqual(settings.Knob.lift, d.knob(1_000 + cool - 1));
    try testing.expectEqual(settings.Knob.brake, d.knob(1_000 + cool));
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
