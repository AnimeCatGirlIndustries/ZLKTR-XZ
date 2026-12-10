//! The format of a page of the arena: 24 bits for every file. A frame is two samples, left then right; a sample is three bytes, low
//! byte first, a signed whole number whose full scale is 2^23. So a frame is 6 bytes
//! whatever its file was, a page holds the same count of frames for every track, and
//! there is one way to read one.
//!
//! What is stored is handed over by the loader as frames of whole numbers at that scale:
//! a 16-bit file's sample times 256, a 24-bit file's as it is. What is read is `f32`, a
//! sample over 2^23: exact, since an `f32` holds 24 bits whole.
//!
//! Pure: no I/O, no allocation.
const std = @import("std");

/// Bytes in a sample and in a frame of a page.
pub const sample_bytes = 3;
pub const frame_bytes = 2 * sample_bytes;

/// Full scale, 2^23: a sample of 1.0 is this many, one more than the greatest stored sample.
pub const full_scale: f32 = 8_388_608.0;
pub const highest: i32 = 8_388_607;
pub const lowest: i32 = -8_388_608;

/// One over full scale: a stored sample times this is in [-1, 1).
pub const scale: f32 = 1.0 / full_scale;

/// A value already at full scale as a 24-bit sample, and whether it had to be held to full
/// scale: to the nearest, a half away from 0; a whole number is itself. What is not a
/// number is silence, and said as held too: it is counted where clips are. The one place a
/// float becomes a sample: the loader's decoded frames and the device's words.
pub inline fn wordOf(v: f32) struct { i32, bool } {
    // the greatest value that still rounds to the greatest sample is half a sample above it,
    // which an `f32` holds; below the least sample no `f32` lies within half a sample of it
    if (v >= @as(f32, @floatFromInt(lowest)) and v < @as(f32, @floatFromInt(highest)) + 0.5) {
        return .{ @intFromFloat(if (v < 0) v - 0.5 else v + 0.5), false };
    }
    if (v != v) return .{ 0, true };
    return .{ if (v < 0) lowest else highest, true };
}

/// The frames `bytes` of a page hold.
pub fn framesIn(bytes: usize) usize {
    return bytes / frame_bytes;
}

/// Put `frames` in a page from its frame `first`, each sample within 24 bits. The rest of
/// the page is left as it is.
pub fn put(page: []u8, first: usize, frames: []const [2]i32) void {
    std.debug.assert(first + frames.len <= framesIn(page.len));
    for (frames, first..) |frame, i| {
        const at = page[i * frame_bytes ..][0..frame_bytes];
        std.mem.writeInt(i24, at[0..sample_bytes], @intCast(frame[0]), .little);
        std.mem.writeInt(i24, at[sample_bytes..frame_bytes], @intCast(frame[1]), .little);
    }
}

/// Put `frames` given as `f32` (zlktr-core's conversion's, a chunk's) in a page from its
/// frame `first`, each sample the nearest 24-bit word; one beyond full scale, or not a
/// number, is held and counted. How many were held.
pub fn putFloats(page: []u8, first: usize, frames: []const [2]f32) u32 {
    std.debug.assert(first + frames.len <= framesIn(page.len));
    var held: u32 = 0;
    for (frames, first..) |frame, i| {
        const at = page[i * frame_bytes ..][0..frame_bytes];
        const left, const left_held = wordOf(frame[0] * full_scale);
        const right, const right_held = wordOf(frame[1] * full_scale);
        std.mem.writeInt(i24, at[0..sample_bytes], @intCast(left), .little);
        std.mem.writeInt(i24, at[sample_bytes..frame_bytes], @intCast(right), .little);
        held += @as(u32, @intFromBool(left_held)) + @intFromBool(right_held);
    }
    return held;
}

/// Fill a page with `frames` from its start and silence after them: a page past its
/// file's end is the frames the file has and then nothing.
pub fn store(page: []u8, frames: []const [2]i32) void {
    put(page, 0, frames);
    @memset(page[frames.len * frame_bytes ..], 0);
}

/// `out.len` frames of a page from its frame `first`, as `f32`. A hot path: its work is
/// `out.len` frames and nothing else. The page may be a deck's read under way
/// (arena.zig, `contents`), whose bytes can change beneath it, so they are read as
/// volatile: every byte is loaded once, where it is written here, before the read's end.
/// Every value read becomes a float and nothing is decided from one, so a torn read is
/// only wrong audio, which the read's end throws away.
pub fn load(out: [][2]f32, page: []const volatile u8, first: usize) void {
    std.debug.assert(first + out.len <= framesIn(page.len));
    const bytes = page[first * frame_bytes ..][0 .. out.len * frame_bytes];
    for (out, 0..) |*frame, i| {
        const at = bytes[i * frame_bytes ..][0..frame_bytes];
        frame.* = .{ sampleOf(at[0..sample_bytes]), sampleOf(at[sample_bytes..frame_bytes]) };
    }
}

/// A stored sample as `f32`: its three bytes, each loaded once.
fn sampleOf(bytes: *const volatile [sample_bytes]u8) f32 {
    const low: i32 = bytes[0];
    const middle: i32 = bytes[1];
    const high: i32 = @as(i8, @bitCast(bytes[2]));
    return @as(f32, @floatFromInt(high << 16 | middle << 8 | low)) * scale;
}

const testing = std.testing;

test "a sample is three bytes, low byte first, and a frame is left then right" {
    var page: [2 * frame_bytes]u8 = undefined;
    // the left sample 0x123456, the right its negative; then a frame of small numbers
    store(&page, &.{ .{ 0x123456, -0x123456 }, .{ 1, -1 } });
    try testing.expectEqualSlices(u8, &.{ 0x56, 0x34, 0x12, 0xAA, 0xCB, 0xED }, page[0..6]);
    try testing.expectEqualSlices(u8, &.{ 0x01, 0x00, 0x00, 0xFF, 0xFF, 0xFF }, page[6..12]);
}

test "full scale: the most negative sample reads as -1, the most positive one step under 1, half as a half" {
    var page: [3 * frame_bytes]u8 = undefined;
    store(&page, &.{ .{ -8_388_608, 8_388_607 }, .{ 4_194_304, -4_194_304 }, .{ 0, 1 } });
    var out: [3][2]f32 = undefined;
    load(&out, &page, 0);
    try testing.expectEqual([2]f32{ -1.0, 8_388_607.0 / 8_388_608.0 }, out[0]);
    try testing.expectEqual([2]f32{ 0.5, -0.5 }, out[1]);
    try testing.expectEqual([2]f32{ 0.0, 1.0 / 8_388_608.0 }, out[2]);
}

test "a 16-bit file's sample, handed over times 256, reads as the same part of full scale it was in its file" {
    var page: [2 * frame_bytes]u8 = undefined;
    // 16-bit samples 16384 (a half), -32768 (the most negative), 32767 and 1
    store(&page, &.{ .{ 16_384 * 256, -32_768 * 256 }, .{ 32_767 * 256, 1 * 256 } });
    var out: [2][2]f32 = undefined;
    load(&out, &page, 0);
    try testing.expectEqual([2]f32{ 0.5, -1.0 }, out[0]);
    try testing.expectEqual([2]f32{ 32_767.0 / 32_768.0, 1.0 / 32_768.0 }, out[1]);
}

test "every 24-bit value comes back from a page as the value it was" {
    // every 251st value from the most negative to the most positive, and both ends
    var page: [frame_bytes]u8 = undefined;
    var out: [1][2]f32 = undefined;
    var value: i32 = -8_388_608;
    while (value <= 8_388_607) : (value += 251) {
        store(&page, &.{.{ value, -value - 1 }});
        load(&out, &page, 0);
        try testing.expectEqual(value, @as(i32, @intFromFloat(out[0][0] / scale)));
        try testing.expectEqual(-value - 1, @as(i32, @intFromFloat(out[0][1] / scale)));
    }
}

test "a page given fewer frames than it holds is those frames and then silence" {
    var page: [4 * frame_bytes]u8 = @splat(0x7F);
    store(&page, &.{.{ 100, 200 }});
    var out: [4][2]f32 = undefined;
    load(&out, &page, 0);
    try testing.expectEqual([2]f32{ 100 * scale, 200 * scale }, out[0]);
    for (out[1..]) |frame| try testing.expectEqual([2]f32{ 0, 0 }, frame);
    // and one given none is all silence
    @memset(&page, 0x7F);
    store(&page, &.{});
    load(&out, &page, 0);
    for (out) |frame| try testing.expectEqual([2]f32{ 0, 0 }, frame);
}

test "frames put in the middle of a page leave the frames either side as they were" {
    var page: [4 * frame_bytes]u8 = undefined;
    store(&page, &.{ .{ 1, 1 }, .{ 2, 2 }, .{ 3, 3 }, .{ 4, 4 } });
    put(&page, 1, &.{ .{ 20, -20 }, .{ 30, -30 } });
    var out: [4][2]f32 = undefined;
    load(&out, &page, 0);
    try testing.expectEqual([2]f32{ 1 * scale, 1 * scale }, out[0]);
    try testing.expectEqual([2]f32{ 20 * scale, -20 * scale }, out[1]);
    try testing.expectEqual([2]f32{ 30 * scale, -30 * scale }, out[2]);
    try testing.expectEqual([2]f32{ 4 * scale, 4 * scale }, out[3]);
}

test "frames are read from any place in a page: the ones asked for and no others" {
    var page: [8 * frame_bytes]u8 = undefined;
    var frames: [8][2]i32 = undefined;
    // frame i is (i, -i) at a scale that keeps them apart
    for (&frames, 0..) |*frame, i| frame.* = .{ @as(i32, @intCast(i)) * 1000, -@as(i32, @intCast(i)) * 1000 };
    store(&page, &frames);
    var out: [3][2]f32 = undefined;
    load(&out, &page, 5);
    for (out, 5..) |frame, i| {
        const want: f32 = @floatFromInt(i * 1000);
        try testing.expectEqual([2]f32{ want * scale, -want * scale }, frame);
    }
    // a run of no frames reads nothing, at the page's very end too
    load(out[0..0], &page, 8);
}

test "frames as f32 put in a page are the nearest 24-bit words, exact for any 24-bit sample; beyond full scale or not a number, held and counted" {
    var page: [4 * frame_bytes]u8 = @splat(0xAA);
    // a 24-bit sample as a float is exactly itself again
    const exact: [2][2]f32 = .{ .{ 1000.0 * scale, -1000.0 * scale }, .{ @as(f32, @floatFromInt(highest)) * scale, -1.0 } };
    try std.testing.expectEqual(@as(u32, 0), putFloats(&page, 0, &exact));
    var out: [2][2]f32 = undefined;
    load(&out, &page, 0);
    try std.testing.expectEqualSlices([2]f32, &exact, &out);
    // between two words, the nearest; past full scale either way, and not a number, held
    const odd: [2][2]f32 = .{ .{ 1000.4 * scale, 1.5 }, .{ -1.5, std.math.nan(f32) } };
    try std.testing.expectEqual(@as(u32, 3), putFloats(&page, 2, &odd));
    load(&out, &page, 2);
    try std.testing.expectEqual(1000.0 * scale, out[0][0]);
    try std.testing.expectEqual(@as(f32, @floatFromInt(highest)) * scale, out[0][1]);
    try std.testing.expectEqual(-1.0, out[1][0]);
    try std.testing.expectEqual(@as(f32, 0), out[1][1]);
    // the frames before the place are as they were
    load(&out, &page, 0);
    try std.testing.expectEqualSlices([2]f32, &exact, &out);
}
