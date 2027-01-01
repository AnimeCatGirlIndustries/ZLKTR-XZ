//! A deck's light block in the power controller's frame, 52 bytes (the frame's bytes 0 to 51
//! for deck 1 and 52 to 103 for deck 2): the layout, and the block with every light dark.
//! Which light each level and flag is, is not charted (docs/components/deck/spec/links.md,
//! "Who drives which light"), so the program sets none yet; the charting probe sets them by
//! this layout.
const std = @import("std");
const Link = @import("../links/Link.zig");

pub const State = Link.ErpState;
pub const len = State.lights_len;

/// The levels of a block: its bytes before the flags.
pub const levels = 48;
/// The levels in fours.
pub const groups = levels / 4;
/// The two bytes of a block that hold on/off lights, and how many bits of each.
pub const flags = [_]struct { at: u8, bits: u8 }{ .{ .at = 49, .bits = 8 }, .{ .at = 51, .bits = 1 } };

/// A deck's lights dark, as the link driver sends them while no program has set any: 1 in
/// each fourth level.
pub const dark: [len]u8 = made: {
    var block: [len]u8 = @splat(0);
    for (0..groups) |group| block[group * 4 + 3] = 1;
    break :made block;
};

/// Every light dark, and the mute's release not asked: a light needs no sound, and a mute
/// that is open already is closed by nothing sent.
pub const rest: State = .{ .lights = @splat(dark), .mute_off = 0, .standby_light = 0 };

test "the dark block: 1 in each fourth level, every flag clear" {
    for (dark, 0..) |byte, at| try std.testing.expectEqual(@as(u8, @intFromBool(at < levels and at % 4 == 3)), byte);
}
