//! A tone as a WAV file, for the cases that play one and have the runner listen at the far
//! end of the deck's link.
const std = @import("std");
const deck = @import("deck");
const far = @import("far");

const rate = deck.config.arena.rate;

/// Half of full scale, as a word of 24 bits: the file's sample is its upper 16.
pub const level = 4_194_304;
const header_bytes = 44;
/// A hundredth of a second, which every tone here has a whole number of cycles in.
const period = rate / 100;

pub fn fileBytes(frames: u32) usize {
    return header_bytes + frames * 4;
}

/// The tone's WAV at the start of `buf`, 16 bits and stereo: its header a field at a time,
/// then its frames, each the tone's sample rounded to 16 bits. `hertz` is a whole number of
/// hundreds.
pub fn wav(buf: []u8, hertz: u32, frames: u32) []const u8 {
    std.debug.assert(hertz % 100 == 0);
    const file = buf[0..fileBytes(frames)];
    @memcpy(file[0..4], "RIFF");
    std.mem.writeInt(u32, file[4..8], 36 + frames * 4, .little);
    @memcpy(file[8..16], "WAVEfmt ");
    std.mem.writeInt(u32, file[16..20], 16, .little);
    std.mem.writeInt(u16, file[20..22], 1, .little);
    std.mem.writeInt(u16, file[22..24], 2, .little);
    std.mem.writeInt(u32, file[24..28], rate, .little);
    std.mem.writeInt(u32, file[28..32], rate * 4, .little);
    std.mem.writeInt(u16, file[32..34], 4, .little);
    std.mem.writeInt(u16, file[34..36], 16, .little);
    @memcpy(file[36..40], "data");
    std.mem.writeInt(u32, file[40..44], frames * 4, .little);
    var cycle: [period]i16 = undefined;
    for (&cycle, 0..) |*s, n| s.* = @intFromFloat(@round(level / 256 * @sin(2 * std.math.pi * @as(f64, @floatFromInt(hertz * n)) / rate)));
    for (0..frames) |i| {
        std.mem.writeInt(i16, file[header_bytes + i * 4 ..][0..2], cycle[i % period], .little);
        std.mem.writeInt(i16, file[header_bytes + 2 + i * 4 ..][0..2], cycle[i % period], .little);
    }
    return file;
}

/// The tone as the far end is to find it, played `tempo_ppm` away from its own speed.
pub fn heard(hertz: u32, tempo_ppm: i32) far.Tone {
    return .{
        .millihertz = @intCast(@divTrunc(@as(i64, hertz) * 1000 * (1_000_000 + tempo_ppm), 1_000_000)),
        .within = 500,
        .low = level - level * 3 / 100,
        .high = level + level * 3 / 100,
    };
}
