//! A deck's brake and start: what VINYL SPEED ADJUST sets, as the deck is sent it and as
//! the screen's overlay shows it. One value a deck, which `step` alone changes; this file
//! only says what it is and what a knob's reading is (docs/components/deck/notes/jog-plan.md,
//! "The brake and start overlay: the seam with the screen").
const std = @import("std");
const config = @import("../config.zig");
const command = @import("../engine/command.zig");
const targets = @import("../scene/targets.zig");

/// What the setting is counted in. Colin, 2026-11-24: time (0 to 5 s), or tempo sync (beats
/// at the track's tempo). Sync is refused until a deck has a beat grid, so today it is
/// always time.
pub const Mode = enum(u8) { time, sync };

/// Which the knob sets now: the brake, or with SHIFT held or in its cool-down the start.
pub const Knob = enum(u8) { brake, start };

pub const Brakes = struct {
    /// The brake and start as last sent the deck.
    vinyl: command.Vinyl = .{},
    mode: Mode = .time,
    /// Frozen: the knob, with SHIFT or without, changes nothing and sends nothing, and of
    /// the overlay only the lock's toggle takes a touch.
    locked: bool = false,
    /// When the overlay last began to show and was last adjusted.
    overlay: targets.Times = .{},
};

/// VINYL SPEED ADJUST's reading as a brake's or a start's time: a line from no time at the
/// knob's 0 to the longest at its top.
pub fn vinylMs(reading: u16) u16 {
    const r: u32 = @min(reading, config.control.vinyl_top);
    return @intCast(r * config.control.vinyl_most_ms / config.control.vinyl_top);
}

comptime {
    std.debug.assert(config.control.vinyl_most_ms <= std.math.maxInt(u16));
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
