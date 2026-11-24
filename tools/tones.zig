//! The named tones the decoders are checked against, each with how the reference encoders
//! are to encode it: the one description of them. A build tool writes each as a WAV
//! (tools/tone_wav.zig) for the encoders in zbuild/encoded.zig, and the check that decodes
//! what they made (tests/encoded/main.zig) computes every sample again from here, so a
//! decoded sample is compared with the tone's own, not with a file.
//!
//! Each sample is a whole number made by the same arithmetic wherever it runs: a sine by
//! the standard library's own `sin` (not a processor's), noise by a fixed sequence of
//! numbers from a seed.
const std = @import("std");

pub const Wave = enum { sine, noise };

pub const Channel = struct {
    wave: Wave,
    /// A sine's frequency, in hertz.
    hz: u32 = 0,
    /// The largest a sample may be, a part of full scale.
    level: f64,
    /// Every sample a multiple of this: low bits that are zero in every sample, which FLAC
    /// leaves out (its "wasted bits").
    quantum: u32 = 1,
};

pub const Tone = struct {
    name: []const u8,
    rate: u32,
    bits: u8,
    frames: u32,
    left: Channel,
    right: Channel,
    /// The reference FLAC encoder's settings, each a file of its own: `-0` predicts with
    /// fixed polynomials only; `-5` (its default) and `-8` with coefficients of the frame's
    /// own, to higher orders, choosing how to write the two channels.
    flac: []const []const u8 = &.{},
    /// The reference MP3 encoder's settings, each a file of its own: `<name>-<tag>.mp3`.
    mp3: []const Mp3 = &.{},
};

pub const Mp3 = struct {
    tag: []const u8,
    /// The encoder's arguments, as one would type them.
    args: []const u8,
};

/// A constant 192 kbit/s, the encoder choosing how to write the two channels.
const cbr192: Mp3 = .{ .tag = "192k", .args = "--cbr -b 192" };

pub const all = [_]Tone{
    // two sines a channel apart, at the arena's rate and 16 bits
    .{ .name = "sines16-44k", .rate = 44_100, .bits = 16, .frames = 3 * 44_100, .left = .{ .wave = .sine, .hz = 1000, .level = 0.5 }, .right = .{ .wave = .sine, .hz = 1500, .level = 0.4 }, .flac = &.{ "-0", "-5", "-8" }, .mp3 = &.{cbr192} },
    // noise, which no predictor narrows, at the highest rate and depth taken
    .{ .name = "noise24-96k", .rate = 96_000, .bits = 24, .frames = 96_000, .left = .{ .wave = .noise, .level = 0.25 }, .right = .{ .wave = .noise, .level = 0.25 }, .flac = &.{ "-5", "-8" } },
    // the same sine on both channels, its low four bits always zero: the difference of the
    // channels is nothing, and the encoder leaves the zero bits out
    .{ .name = "wasted16-48k", .rate = 48_000, .bits = 16, .frames = 48_000, .left = .{ .wave = .sine, .hz = 440, .level = 0.5, .quantum = 16 }, .right = .{ .wave = .sine, .hz = 440, .level = 0.5, .quantum = 16 }, .flac = &.{"-5"}, .mp3 = &.{cbr192} },
};

/// A tone by its name.
pub fn named(name: []const u8) ?Tone {
    for (all) |tone| if (std.mem.eql(u8, tone.name, name)) return tone;
    return null;
}

/// Sample `i` of a channel (0 left, 1 right), at the tone's own depth.
pub fn sample(tone: Tone, ch: u1, i: u32) i32 {
    const c = if (ch == 0) tone.left else tone.right;
    const full: f64 = @floatFromInt((@as(i64, 1) << @intCast(tone.bits - 1)) - 1);
    const raw: i64 = switch (c.wave) {
        .sine => @intFromFloat(@round(c.level * full * std.math.sin(2.0 * std.math.pi * @as(f64, @floatFromInt(c.hz)) * @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(tone.rate))))),
        .noise => noise: {
            // a fixed sequence a sample: splitmix64 from the sample's place and channel
            var z: u64 = (@as(u64, i) << 1 | ch) +% 0x9E3779B97F4A7C15;
            z = (z ^ (z >> 30)) *% 0xBF58476D1CE4E5B9;
            z = (z ^ (z >> 27)) *% 0x94D049BB133111EB;
            z ^= z >> 31;
            const span: i64 = @intFromFloat(c.level * full);
            break :noise @as(i64, @intCast(z % @as(u64, @intCast(2 * span + 1)))) - span;
        },
    };
    const q: i64 = c.quantum;
    return @intCast(@divFloor(raw, q) * q);
}

test "a tone's samples are whole, within its level, and the same each time" {
    const sines = named("sines16-44k").?;
    try std.testing.expectEqual(@as(i32, 0), sample(sines, 0, 0));
    // a quarter of the 1 kHz cycle: its peak
    try std.testing.expect(sample(sines, 0, 11) > 16_000);
    const noise = named("noise24-96k").?;
    for (0..1000) |i| {
        const s = sample(noise, @intCast(i % 2), @intCast(i));
        try std.testing.expect(@abs(s) <= 2_097_152);
        try std.testing.expectEqual(s, sample(noise, @intCast(i % 2), @intCast(i)));
    }
    const wasted = named("wasted16-48k").?;
    for (0..1000) |i| try std.testing.expectEqual(@as(i32, 0), @mod(sample(wasted, 0, @intCast(i)), 16));
}
