//! A deck's block as its device takes it: each sample, an `f32` where 1.0 is full scale,
//! as a word of the deck's stream's format, in a frame of its channels
//! (`config.audio.streams`): the deck's stereo the first two, any after them silent. Pure.
//!
//! The scale is the arena's (`arena/sample.zig`): a 24-bit sample over 2^23. So a track
//! played as it was recorded, whose block is the file's own samples, goes to a stream of
//! S24_LE as those samples, bit for bit; to S32_LE as them shifted up eight bits; to S16_LE
//! rounded to sixteen.
//!
//! A hot path: one pass over a block, no allocation, no call.
const std = @import("std");
const config = @import("../config.zig");

/// The frames of a block.
pub const block_frames = config.audio.block_frames;

/// A stream's words of `format`, in frames of `channels`. The program's one stream is the
/// configuration's (below); the type takes them as parameters for its tests, which make it
/// at every format.
pub fn Of(comptime format: config.audio.Format, comptime channels: comptime_int) type {
    std.debug.assert(channels >= 2);
    return struct {
        const Self = @This();

        /// A sample on the device: an `i16` for S16_LE; an `i32` for S24_LE, the sign
        /// carried through the top byte, and for S32_LE.
        pub const Word = switch (format) {
            .s16_le => i16,
            .s24_le, .s32_le => i32,
        };

        /// The bits of a sample's value: 16, 24 or 32.
        const bits = switch (format) {
            .s16_le => 16,
            .s24_le => 24,
            .s32_le => 32,
        };

        /// The device's frame: a word a channel, left and right the first two.
        pub const Frame = [channels]Self.Word;

        /// A frame of silence.
        pub const silent: Self.Frame = @splat(0);

        /// Full scale: a sample of 1.0 is this many, one more than the greatest word.
        const scale: f32 = @floatFromInt(@as(i64, 1) << (bits - 1));
        pub const highest: Self.Word = @intCast((@as(i64, 1) << (bits - 1)) - 1);
        pub const lowest: Self.Word = @intCast(-(@as(i64, 1) << (bits - 1)));
        /// The least value held to the greatest word: half a word above it, which an `f32`
        /// holds at 16 and 24 bits; at 32 an `f32` near full scale is a whole multiple of
        /// 128, so it is full scale itself.
        const top: f32 = if (bits < 32) @as(f32, @floatFromInt(Self.highest)) + 0.5 else Self.scale;

        /// One sample, already scaled, as a word; and whether it had to be held to full
        /// scale. To the nearest word; a whole number is itself. What is not a number is
        /// silence, and said as held too: it is counted where clips are.
        inline fn word(v: f32) struct { Self.Word, bool } {
            // below the least word no `f32` lies within half a word of it
            if (v >= @as(f32, @floatFromInt(Self.lowest)) and v < top) {
                return .{ @intFromFloat(if (v < 0) v - 0.5 else v + 0.5), false };
            }
            if (v != v) return .{ 0, true };
            return .{ if (v < 0) Self.lowest else Self.highest, true };
        }

        /// Make `out`, the device's words, of `block`, at a level that moves in a straight
        /// line from `from` at the block's first frame towards `to`, which the next block's
        /// first frame has: a level of 1 leaves the samples as they are. The level moves only
        /// where the program is switched off; everywhere else it is 1 and 1. The deck's
        /// stereo is the first two channels, any after them silent. Returns how many samples
        /// were beyond full scale and were held to it.
        pub fn make(out: *[block_frames]Self.Frame, block: *const [block_frames][2]f32, from: f32, to: f32) u32 {
            const by = (to - from) / block_frames;
            var clipped: u32 = 0;
            for (out, block, 0..) |*o, frame, k| {
                const level = (from + by * @as(f32, @floatFromInt(k))) * Self.scale;
                inline for (0..2) |channel| {
                    const w, const held = word(frame[channel] * level);
                    o[channel] = w;
                    clipped += @intFromBool(held);
                }
                inline for (2..channels) |channel| o[channel] = 0;
            }
            return clipped;
        }
    };
}

/// The most bytes a frame of a deck's stream takes: four channels of 32-bit words.
const frame_bytes_most = 16;

comptime {
    for (config.audio.streams) |stream| std.debug.assert(stream.channels == 2 or stream.channels == 4);
}

/// The bytes of a frame of `stream`.
pub fn frameBytes(stream: config.audio.Stream) u8 {
    const word_bytes: u8 = switch (stream.format) {
        .s16_le => 2,
        .s24_le, .s32_le => 4,
    };
    return word_bytes * stream.channels;
}

/// A block of a deck's stream as its device takes it: the words of `block_frames` frames,
/// in the deck's stream's format and channels (`config.audio.streams`). Its room is for the
/// widest stream; what is written is `bytes`.
pub const Block = struct {
    room: [block_frames * frame_bytes_most]u8 align(4),
    frame_bytes: u8,

    /// A block of silence in `stream`.
    pub fn silent(stream: config.audio.Stream) Block {
        return .{ .room = @splat(0), .frame_bytes = frameBytes(stream) };
    }

    /// What the device is written.
    pub fn bytes(self: *const Block) []const u8 {
        return self.room[0 .. block_frames * @as(usize, self.frame_bytes)];
    }
};

/// TRIAL, never for main: the probe tone a four-channel stream carries in its slots 3 and 4,
/// the same on both, so that one run says which slots the DSP plays (the coordinator,
/// 2026-11-24): 1 kHz at -20 dBFS, a tenth of full scale, its 441 frames ten whole cycles,
/// read from frame `at` of the stream.
pub fn probe(stream: config.audio.Stream, out: *Block, at: u64) void {
    if (stream.channels != 4) return;
    switch (stream.format) {
        inline else => |format| {
            const S = Of(format, 4);
            const frames: *[block_frames]S.Frame = @ptrCast(&out.room);
            for (frames, 0..) |*f, k| {
                const v: S.Word = @intFromFloat(@round(probe_cycle[@intCast((at + k) % probe_cycle.len)] * S.scale));
                f[2] = v;
                f[3] = v;
            }
        },
    }
}

/// Ten cycles of 1 kHz at a tenth of full scale, at 44,100 frames a second.
const probe_cycle: [441]f32 = cycle: {
    @setEvalBranchQuota(100_000);
    var c: [441]f32 = undefined;
    for (&c, 0..) |*v, n| v.* = @floatCast(0.1 * @sin(2.0 * std.math.pi * 1000.0 * @as(f64, @floatFromInt(n)) / 44_100.0));
    break :cycle c;
};

/// Make `out`, a block of `stream`, of `block` at a level from `from` towards `to`, as
/// `Of(...).make` does at the stream's format and channels. Returns the samples held to
/// full scale.
pub fn make(stream: config.audio.Stream, out: *Block, block: *const [block_frames][2]f32, from: f32, to: f32) u32 {
    std.debug.assert(out.frame_bytes == frameBytes(stream));
    return switch (stream.format) {
        inline else => |format| switch (stream.channels) {
            inline 2, 4 => |channels| Of(format, channels).make(@ptrCast(&out.room), block, from, to),
            else => unreachable,
        },
    };
}

const testing = std.testing;
const arena_sample = @import("../arena/sample.zig");

/// The stream the unit's links run today, which most cases are of.
const S24 = Of(.s24_le, 2);
const Frame = S24.Frame;
const scale = S24.scale;
const highest = S24.highest;
const lowest = S24.lowest;

fn make24(out: *[block_frames]Frame, block: *const [block_frames][2]f32, from: f32, to: f32) u32 {
    return S24.make(out, block, from, to);
}

/// A block of one value on both channels.
fn flat(value: f32) [block_frames][2]f32 {
    return @splat(.{ value, value });
}

test "a sample read from the arena goes to the device as the file's own 24 bits" {
    // 24-bit samples as a loader hands them over, the ends of the range among them, put in
    // a page and read back as a deck reads them
    var prng = std.Random.DefaultPrng.init(24);
    const r = prng.random();
    var file: [block_frames][2]i32 = undefined;
    for (&file) |*f| f.* = .{ r.intRangeAtMost(i32, lowest, highest), r.intRangeAtMost(i32, lowest, highest) };
    file[0] = .{ lowest, highest };
    file[1] = .{ 0, -1 };
    var page: [block_frames * arena_sample.frame_bytes]u8 = undefined;
    arena_sample.store(&page, &file);
    var block: [block_frames][2]f32 = undefined;
    arena_sample.load(&block, &page, 0);

    var out: [block_frames]Frame = undefined;
    try testing.expectEqual(@as(u32, 0), make24(&out, &block, 1, 1));
    try testing.expectEqualSlices(Frame, &file, &out);
}

test "a sample between two words goes to the nearer; one beyond full scale is held to it and counted" {
    var block = flat(0);
    // a third and two thirds of the way from word 100 to word 101, and the same below zero
    block[0] = .{ 100.33 / scale, 100.67 / scale };
    block[1] = .{ -100.33 / scale, -100.67 / scale };
    // full scale itself is one word past the greatest: held. Just inside it, on both sides
    block[2] = .{ 1.0, -1.0 };
    block[3] = .{ 8_388_607.0 / scale, 1.5 };
    block[4] = .{ -2.0, 0.5 };
    var out: [block_frames]Frame = undefined;
    const clipped = make24(&out, &block, 1, 1);
    try testing.expectEqual(Frame{ 100, 101 }, out[0]);
    try testing.expectEqual(Frame{ -100, -101 }, out[1]);
    try testing.expectEqual(Frame{ highest, lowest }, out[2]);
    try testing.expectEqual(Frame{ highest, highest }, out[3]);
    try testing.expectEqual(Frame{ lowest, 4_194_304 }, out[4]);
    // +1.0, 1.5 and -2.0: three. -1.0 is the least word and is not a clip
    try testing.expectEqual(@as(u32, 3), clipped);
    for (out[5..]) |frame| try testing.expectEqual(Frame{ 0, 0 }, frame);
}

test "what is not a number is silence at the device, and counted" {
    var block = flat(0.25);
    block[7] = .{ std.math.nan(f32), std.math.inf(f32) };
    block[8] = .{ -std.math.inf(f32), 0.25 };
    var out: [block_frames]Frame = undefined;
    try testing.expectEqual(@as(u32, 3), make24(&out, &block, 1, 1));
    try testing.expectEqual(Frame{ 0, highest }, out[7]);
    try testing.expectEqual(Frame{ lowest, 2_097_152 }, out[8]);
    try testing.expectEqual(Frame{ 2_097_152, 2_097_152 }, out[6]);
}

test "a level that moves is a straight line from the block's first frame towards the next block's" {
    // half of full scale throughout, from a level of 1 to a level of 0: the first frame at
    // 1, the middle one at a half, the last one frame short of nothing
    const block = flat(0.5);
    var out: [block_frames]Frame = undefined;
    try testing.expectEqual(@as(u32, 0), make24(&out, &block, 1, 0));
    try testing.expectEqual(Frame{ 4_194_304, 4_194_304 }, out[0]);
    try testing.expectEqual(Frame{ 2_097_152, 2_097_152 }, out[block_frames / 2]);
    try testing.expectEqual(Frame{ 32_768, 32_768 }, out[block_frames - 1]);
    for (out[0 .. block_frames - 1], out[1..]) |before, after| try testing.expect(after[0] < before[0]);
    // two blocks of a fade meet: the second begins at the level the first was moving to
    try testing.expectEqual(@as(u32, 0), make24(&out, &block, 0.5, 0.25));
    try testing.expectEqual(Frame{ 2_097_152, 2_097_152 }, out[0]);
    // a level of nothing is silence
    try testing.expectEqual(@as(u32, 0), make24(&out, &block, 0, 0));
    for (out) |frame| try testing.expectEqual(Frame{ 0, 0 }, frame);
}

test "at S16_LE in four channels: the stereo the first two rounded to sixteen bits, the rest silent, full scale held" {
    const S = Of(.s16_le, 4);
    var block = flat(0);
    block[0] = .{ 0.5, -0.5 };
    // a 24-bit sample between two 16-bit words: 100.25 and 100.75 of them
    block[1] = .{ 100.25 / 32_768.0, 100.75 / 32_768.0 };
    block[2] = .{ 1.0, -1.0 };
    var out: [block_frames]S.Frame = undefined;
    try testing.expectEqual(@as(u32, 1), S.make(&out, &block, 1, 1));
    try testing.expectEqual(S.Frame{ 16_384, -16_384, 0, 0 }, out[0]);
    try testing.expectEqual(S.Frame{ 100, 101, 0, 0 }, out[1]);
    try testing.expectEqual(S.Frame{ 32_767, -32_768, 0, 0 }, out[2]);
    try testing.expectEqual(@as(usize, 8), @sizeOf(S.Frame));
}

test "at S32_LE a 24-bit sample is its value shifted up eight bits, bit for bit, and full scale held" {
    const S = Of(.s32_le, 2);
    var file: [block_frames][2]i32 = @splat(.{ 0, 0 });
    file[0] = .{ lowest, highest };
    file[1] = .{ -1, 1 };
    file[2] = .{ 1_234_567, -7_654_321 };
    var page: [block_frames * arena_sample.frame_bytes]u8 = undefined;
    arena_sample.store(&page, &file);
    var block: [block_frames][2]f32 = undefined;
    arena_sample.load(&block, &page, 0);
    var out: [block_frames]S.Frame = undefined;
    try testing.expectEqual(@as(u32, 0), S.make(&out, &block, 1, 1));
    for (file, out) |f, o| try testing.expectEqual(S.Frame{ f[0] * 256, f[1] * 256 }, o);
    // and 1.0 itself, one past the greatest word, held to it
    block[3] = .{ 1.0, -1.0 };
    try testing.expectEqual(@as(u32, 1), S.make(&out, &block, 1, 1));
    try testing.expectEqual(S.Frame{ S.highest, S.lowest }, out[3]);
}

test "a block of a deck's stream is its frames' bytes, at its format and channels, the stereo the first two" {
    var block = flat(0);
    block[0] = .{ 0.5, -0.5 };
    const four: config.audio.Stream = .{ .format = .s16_le, .channels = 4 };
    var out: Block = .silent(four);
    try testing.expectEqual(@as(usize, block_frames * 8), out.bytes().len);
    try testing.expectEqual(@as(u32, 0), make(four, &out, &block, 1, 1));
    // 16,384 and -16,384, then two silent slots, little endian
    try testing.expectEqualSlices(u8, &.{ 0x00, 0x40, 0x00, 0xc0, 0, 0, 0, 0 }, out.bytes()[0..8]);
    const two: config.audio.Stream = .{ .format = .s24_le, .channels = 2 };
    var unit: Block = .silent(two);
    try testing.expectEqual(@as(usize, block_frames * 8), unit.bytes().len);
    _ = make(two, &unit, &block, 1, 1);
    try testing.expectEqualSlices(u8, &.{ 0x00, 0x00, 0x40, 0x00, 0x00, 0x00, 0xc0, 0xff }, unit.bytes()[0..8]);
}

test "TRIAL: the probe is 1 kHz at a tenth of full scale on slots 3 and 4 alone, continuing from block to block" {
    const four: config.audio.Stream = .{ .format = .s16_le, .channels = 4 };
    const S = Of(.s16_le, 4);
    var block = flat(0.25);
    var out: Block = .silent(four);
    _ = make(four, &out, &block, 1, 1);
    probe(four, &out, 0);
    const frames: *const [block_frames]S.Frame = @ptrCast(&out.room);
    var most: i16 = 0;
    for (frames) |f| {
        try testing.expectEqual(@as(i16, 8_192), f[0]);
        try testing.expectEqual(@as(i16, 8_192), f[1]);
        try testing.expectEqual(f[2], f[3]);
        most = @max(most, f[2]);
    }
    // a tenth of full scale at its peak, to a word
    try testing.expect(most >= 3_276 and most <= 3_277);
    // a quarter cycle in (11.025 frames): near its peak; and the next block goes on from it
    try testing.expect(frames[11][2] > 3_200);
    probe(four, &out, block_frames);
    const next: *const [block_frames]S.Frame = @ptrCast(&out.room);
    try testing.expectEqual(@as(i16, @intFromFloat(@round(probe_cycle[block_frames % 441] * 32_768.0))), next[0][2]);
    // a two-channel stream is left as it is
    const two: config.audio.Stream = .{ .format = .s24_le, .channels = 2 };
    var plain: Block = .silent(two);
    _ = make(two, &plain, &block, 1, 1);
    const before = plain;
    probe(two, &plain, 0);
    try testing.expectEqualSlices(u8, before.bytes(), plain.bytes());
}
