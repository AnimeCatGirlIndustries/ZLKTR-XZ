//! A deck's block as its device takes it: each sample, an `f32` where 1.0 is full scale,
//! as a 32-bit word holding 24 bits (the card's one format, S24_LE). Pure.
//!
//! The scale is the arena's (`arena/sample.zig`): a 24-bit sample over 2^23. So a track
//! played as it was recorded, whose block is the file's own samples, goes to the device as
//! those samples, bit for bit.
//!
//! A hot path: one pass over a block, no allocation, no call.
const std = @import("std");
const config = @import("../config.zig");

/// The frames of a block.
pub const block_frames = config.audio.block_frames;

/// The device's frame: two words, left and right, each a 24-bit sample with its sign
/// carried through the top byte.
pub const Frame = [2]i32;

/// Full scale: a sample of 1.0 is this many, one more than the greatest word.
const scale: f32 = 8_388_608.0;
const highest: i32 = 8_388_607;
const lowest: i32 = -8_388_608;

/// One sample, already scaled, as a word; and whether it had to be held to full scale. To
/// the nearest word; a whole number is itself. What is not a number is silence, and said
/// as held too: it is counted where clips are.
inline fn word(v: f32) struct { i32, bool } {
    // the greatest value that still rounds to the greatest word is half a word above it,
    // which an `f32` holds; below the least word no `f32` lies within half a word of it
    if (v >= @as(f32, @floatFromInt(lowest)) and v < @as(f32, @floatFromInt(highest)) + 0.5) {
        return .{ @intFromFloat(if (v < 0) v - 0.5 else v + 0.5), false };
    }
    if (v != v) return .{ 0, true };
    return .{ if (v < 0) lowest else highest, true };
}

/// Make `out`, the device's words, of `block`, at a level that moves in a straight line
/// from `from` at the block's first frame towards `to`, which the next block's first frame
/// has: a level of 1 leaves the samples as they are. The level moves only where the
/// program is switched off; everywhere else it is 1 and 1. Returns how many samples were
/// beyond full scale and were held to it.
pub fn make(out: *[block_frames]Frame, block: *const [block_frames][2]f32, from: f32, to: f32) u32 {
    const by = (to - from) / block_frames;
    var clipped: u32 = 0;
    for (out, block, 0..) |*o, frame, k| {
        const level = (from + by * @as(f32, @floatFromInt(k))) * scale;
        inline for (0..2) |channel| {
            const w, const held = word(frame[channel] * level);
            o[channel] = w;
            clipped += @intFromBool(held);
        }
    }
    return clipped;
}

const testing = std.testing;
const arena_sample = @import("../arena/sample.zig");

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
    try testing.expectEqual(@as(u32, 0), make(&out, &block, 1, 1));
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
    const clipped = make(&out, &block, 1, 1);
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
    try testing.expectEqual(@as(u32, 3), make(&out, &block, 1, 1));
    try testing.expectEqual(Frame{ 0, highest }, out[7]);
    try testing.expectEqual(Frame{ lowest, 2_097_152 }, out[8]);
    try testing.expectEqual(Frame{ 2_097_152, 2_097_152 }, out[6]);
}

test "a level that moves is a straight line from the block's first frame towards the next block's" {
    // half of full scale throughout, from a level of 1 to a level of 0: the first frame at
    // 1, the middle one at a half, the last one frame short of nothing
    const block = flat(0.5);
    var out: [block_frames]Frame = undefined;
    try testing.expectEqual(@as(u32, 0), make(&out, &block, 1, 0));
    try testing.expectEqual(Frame{ 4_194_304, 4_194_304 }, out[0]);
    try testing.expectEqual(Frame{ 2_097_152, 2_097_152 }, out[block_frames / 2]);
    try testing.expectEqual(Frame{ 32_768, 32_768 }, out[block_frames - 1]);
    for (out[0 .. block_frames - 1], out[1..]) |before, after| try testing.expect(after[0] < before[0]);
    // two blocks of a fade meet: the second begins at the level the first was moving to
    try testing.expectEqual(@as(u32, 0), make(&out, &block, 0.5, 0.25));
    try testing.expectEqual(Frame{ 2_097_152, 2_097_152 }, out[0]);
    // a level of nothing is silence
    try testing.expectEqual(@as(u32, 0), make(&out, &block, 0, 0));
    for (out) |frame| try testing.expectEqual(Frame{ 0, 0 }, frame);
}
