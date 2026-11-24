//! What every container the loader takes holds: integer PCM, stereo, 16 or 24 bits a
//! sample, interleaved, in one byte order, from one place in the file. A container's
//! reader says where and what (`Info`); the frames come out of the bytes here, in the form
//! the arena takes them: each sample at 24-bit scale.
const std = @import("std");

pub const Depth = enum {
    s16,
    s24,

    pub fn frameBytes(depth: Depth) u32 {
        return switch (depth) {
            .s16 => 4,
            .s24 => 6,
        };
    }
};

/// Where a file's audio is and what it is.
pub const Info = struct {
    /// Where the first frame is in the file.
    data_offset: u64,
    /// Frames of audio, of the file's own rate.
    frames: u32,
    rate: u32,
    depth: Depth,
    /// The samples' byte order: little in a WAV, big in an AIFF.
    order: std.builtin.Endian = .little,

    /// The bytes that hold `count` frames from frame `first`.
    pub fn bytesOf(info: Info, first: u32, count: u32) struct { offset: u64, len: usize } {
        return .{ .offset = info.data_offset + @as(u64, first) * info.depth.frameBytes(), .len = @as(usize, count) * info.depth.frameBytes() };
    }
};

/// The file's frames out of its bytes: each sample at 24-bit scale, a 16-bit one times
/// 256 and a 24-bit one as it is. `bytes` holds `out.len` frames or fewer: a frame the
/// bytes do not hold (the file ended short of what its header said) is silence.
pub fn unpack(info: Info, bytes: []const u8, out: [][2]i32) void {
    const frame_bytes = info.depth.frameBytes();
    const have = @min(out.len, bytes.len / frame_bytes);
    for (out[0..have], 0..) |*frame, i| {
        const at = bytes[i * frame_bytes ..];
        frame.* = switch (info.depth) {
            .s16 => .{
                @as(i32, std.mem.readInt(i16, at[0..2], info.order)) * 256,
                @as(i32, std.mem.readInt(i16, at[2..4], info.order)) * 256,
            },
            .s24 => .{
                std.mem.readInt(i24, at[0..3], info.order),
                std.mem.readInt(i24, at[3..6], info.order),
            },
        };
    }
    @memset(out[have..], .{ 0, 0 });
}

const testing = std.testing;

test "a file's frames out of its bytes: a 16-bit sample times 256, a 24-bit one as it is, and silence past what the bytes hold" {
    const sixteen: Info = .{ .data_offset = 0, .frames = 2, .rate = 44_100, .depth = .s16 };
    // two frames at 16 bits: (1, -1), (32767, -32768)
    var out: [3][2]i32 = undefined;
    unpack(sixteen, "\x01\x00\xff\xff" ++ "\xff\x7f\x00\x80", &out);
    try testing.expectEqual([2]i32{ 256, -256 }, out[0]);
    try testing.expectEqual([2]i32{ 32767 * 256, -32768 * 256 }, out[1]);
    // a third frame was asked and the bytes hold two
    try testing.expectEqual([2]i32{ 0, 0 }, out[2]);
    // one frame at 24 bits: the greatest and the least a sample can be
    var twenty_four = sixteen;
    twenty_four.depth = .s24;
    unpack(twenty_four, "\xff\xff\x7f" ++ "\x00\x00\x80", out[0..1]);
    try testing.expectEqual([2]i32{ 8_388_607, -8_388_608 }, out[0]);
}

test "big-endian samples, as an AIFF holds them, are the same frames" {
    var big: Info = .{ .data_offset = 0, .frames = 1, .rate = 44_100, .depth = .s16, .order = .big };
    var out: [1][2]i32 = undefined;
    unpack(big, "\x00\x01\xff\xff", &out);
    try testing.expectEqual([2]i32{ 256, -256 }, out[0]);
    big.depth = .s24;
    unpack(big, "\x7f\xff\xff" ++ "\x80\x00\x00", &out);
    try testing.expectEqual([2]i32{ 8_388_607, -8_388_608 }, out[0]);
    // where a run of frames lies in the file
    const run = big.bytesOf(10, 3);
    try testing.expectEqual(@as(u64, 60), run.offset);
    try testing.expectEqual(@as(usize, 18), run.len);
}
