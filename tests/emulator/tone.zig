//! The tones the cases play, as the runner is to find them at the far end of a deck's link.
const far = @import("far.zig");

/// Half of full scale, as a word of 24 bits.
pub const level = 4_194_304;

/// A tone of `hertz` at `level` as the far end is to find it, played `tempo_ppm` away from its
/// own speed: its pitch to within half a hertz, its greatest sample within three hundredths of
/// its level (the sinc engine's kernel moves a tone's level a little off the track's own speed).
pub fn heard(hertz: u32, tempo_ppm: i32) far.Tone {
    return .{
        .millihertz = @intCast(@divTrunc(@as(i64, hertz) * 1000 * (1_000_000 + tempo_ppm), 1_000_000)),
        .within = 500,
        .low = level - level * 3 / 100,
        .high = level + level * 3 / 100,
    };
}
