//! A deck's brake and start: what VINYL SPEED ADJUST and the overlay's presets set, as the
//! deck is sent it and as the screen's overlay shows it. One value a deck, which `step`
//! alone changes; this file only says what it is and answers what it says
//! (docs/components/deck/notes/jog-plan.md, "The brake and start overlay: the seam with the
//! screen"; Colin's answers in ui-plan.md, "The brake and start overlay").
const std = @import("std");
const config = @import("../config.zig");
const command = @import("../engine/command.zig");
const targets = @import("../scene/targets.zig");

/// Which the knob sets now: the brake, or with SHIFT held or in its cool-down the start.
pub const Knob = enum(u8) { brake, start };

/// The time presets: each sets brake and start together (the screen's OQ6).
pub const Preset = enum(u8) {
    immediate,
    turntable,
    power,

    pub fn vinyl(preset: Preset) command.Vinyl {
        const p = config.control.brake_presets;
        const of: config.control.BrakePreset = switch (preset) {
            .immediate => p.immediate,
            .turntable => p.turntable,
            .power => p.power,
        };
        return .{ .brake_ms = of.brake_ms, .start_ms = of.start_ms };
    }
};

pub const Brakes = struct {
    /// The brake and start as last sent the deck.
    vinyl: command.Vinyl = .{},
    /// BEAT: brake and start counted in beats at the track's tempo. Refused until a deck
    /// has a beat grid, so today it is always off; the fractions and the time held under it
    /// come with the grid.
    beat: bool = false,
    /// Frozen: the knob, with SHIFT or without, changes nothing and sends nothing, and of
    /// the overlay only the lock's toggle takes a touch.
    locked: bool = false,
    /// When the overlay last began to show and was last adjusted.
    overlay: targets.Times = .{},
    /// The knob's own place, as the milliseconds it would set; null before it was read.
    knob_ms: ?u16 = null,
    /// Whether the knob has reached the value it sets (`sets`) since that last changed under
    /// it: an unlock, a preset, or the knob going over from brake to start or back. Until it
    /// has, a turn moves nothing: the knob is absolute, and a value does not jump to it
    /// (Colin: "cool down, and then catch up"). Not caught at the start: the knob's place at
    /// power-on sets nothing, the held value stands (the defaults, or a drive's), and the
    /// knob catches up to it (the coordinator's default, 2026-11-24, told to Colin).
    caught: bool = false,
    /// Which the knob set when `caught` was last worked out.
    sets: Knob = .brake,

    /// The value the knob sets as `knob`.
    pub fn of(self: Brakes, knob: Knob) u16 {
        return switch (knob) {
            .brake => self.vinyl.brake_ms,
            .start => self.vinyl.start_ms,
        };
    }

    /// Whether the knob, moved from `was` to `now` (milliseconds), reached the value it
    /// sets as `knob`: on it, or passed over it. A knob not read before reaches it only on it.
    pub fn reaches(self: Brakes, knob: Knob, was: ?u16, now: u16) bool {
        const v = self.of(knob);
        const from = was orelse now;
        return (from <= v and v <= now) or (now <= v and v <= from);
    }
};

/// VINYL SPEED ADJUST's reading as a brake's or a start's time: a line from no time at the
/// knob's 0 to the longest at its top.
pub fn vinylMs(reading: u16) u16 {
    const r: u32 = @min(reading, config.control.vinyl_top);
    return @intCast(r * config.control.vinyl_most_ms / config.control.vinyl_top);
}

comptime {
    std.debug.assert(config.control.vinyl_most_ms <= std.math.maxInt(u16));
    for (std.enums.values(Preset)) |preset| {
        std.debug.assert(preset.vinyl().brake_ms <= config.control.vinyl_most_ms);
        std.debug.assert(preset.vinyl().start_ms <= config.control.vinyl_most_ms);
    }
}

const testing = std.testing;

test "VINYL SPEED ADJUST is no time at 0, the longest at its top and past it, a line between" {
    try testing.expectEqual(@as(u16, 0), vinylMs(0));
    try testing.expectEqual(@as(u16, config.control.vinyl_most_ms), vinylMs(config.control.vinyl_top));
    try testing.expectEqual(@as(u16, config.control.vinyl_most_ms), vinylMs(std.math.maxInt(u16)));
    // the middle of the knob: half the longest, to a millisecond
    try testing.expectEqual(@as(u16, 2_497), vinylMs(511));
    // it never goes back as the knob goes on
    var last: u16 = 0;
    for (0..config.control.vinyl_top + 1) |r| {
        const ms = vinylMs(@intCast(r));
        try testing.expect(ms >= last);
        last = ms;
    }
}

test "the knob reaches its value on it or passing over it, either way; not read before, only on it" {
    const b: Brakes = .{ .vinyl = .{ .brake_ms = 700, .start_ms = 2000 } };
    try testing.expect(b.reaches(.brake, 600, 700));
    try testing.expect(b.reaches(.brake, 600, 800));
    try testing.expect(b.reaches(.brake, 900, 650));
    try testing.expect(!b.reaches(.brake, 600, 690));
    try testing.expect(!b.reaches(.start, 600, 800));
    try testing.expect(b.reaches(.start, 2100, 1990));
    try testing.expect(b.reaches(.brake, null, 700));
    try testing.expect(!b.reaches(.brake, null, 705));
}
