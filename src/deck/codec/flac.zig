//! FLAC: a frame decoded. Pure: a frame is decoded from bytes its caller holds (the load
//! window), into a block of its caller's, by the file's facts as zlktr-core's header reader
//! gives them (`core.audio.flac.Info`). Nothing here allocates. Carried over from xzii's
//! decoder (deck/stream/flac.zig), its frame decoding as it was; the load stage reads a file
//! from its start and takes frames as `[2]i32`.
//!
//! A FLAC frame stands alone: it says how many samples it holds and which sample is its
//! first. Inside it each channel is a subframe: a constant, the samples as they are, or a
//! prediction (fixed, or with the frame's own coefficients) and what is left over, which is
//! written in Rice codes. Stereo may be written as left and right, or as one of them and
//! their difference, or as their middle and difference. Numbers are big endian and bits are
//! taken from the top of each byte.
const std = @import("std");
const core = @import("zlktr_core");

const Info = core.audio.flac.Info;
const max_block = core.constants.audio.flac_max_block;

pub const FrameError = error{
    /// The bytes do not begin with a frame, or the frame does not hold together.
    BadFrame,
    /// The frame's own check of itself failed: the bytes are not what was written.
    BadChecksum,
    /// The frame ends past the bytes given: more of the file is needed.
    Truncated,
    /// The frame is not as the file's header said: other channels or depth, or more
    /// samples than `max_block`.
    Mismatch,
};

/// What a decoded frame was.
pub const Frame = struct {
    /// The track's frame its first sample is.
    first: u64,
    /// How many samples it holds, each channel.
    samples: u16,
    /// How many bytes it took.
    bytes: usize,
};

/// A frame's samples, each channel its own: the caller's, and too large for a stack.
pub const Block = [2][max_block]i32;

/// A frame's header: what it holds, before any of it is decoded.
pub const Header = struct {
    /// The track's frame its first sample is.
    first: u64,
    /// How many samples it holds, each channel.
    samples: u16,
    /// How the two channels are written: 1 as they are, 8 left and difference, 9 difference
    /// and right, 10 middle and difference.
    channels: u4,
    /// The header's length in bytes, its own check included.
    len: usize,
};

/// Read the frame header that begins `bytes` and check it against itself and the file:
/// the sync code, the header's own check, and the channels, depth and block the file's
/// header allows. A place in the file that passes is a frame's start.
pub fn header(info: *const Info, bytes: []const u8) FrameError!Header {
    var r: Bits = .{ .bytes = bytes };
    // the sync code, fourteen ones' worth: 0b11111111_111110, then a reserved zero
    if (try r.take(15) != 0x7FFC) return error.BadFrame;
    const variable = try r.take(1) == 1;
    const block_code = try r.take(4);
    const rate_code = try r.take(4);
    const channel_code = try r.take(4);
    const depth_code = try r.take(3);
    if (try r.take(1) != 0) return error.BadFrame;
    const number = try r.number();
    const samples: u32 = switch (block_code) {
        0 => return error.BadFrame,
        1 => 192,
        2...5 => @as(u32, 576) << @intCast(block_code - 2),
        6 => try r.take(8) + 1,
        7 => try r.take(16) + 1,
        else => @as(u32, 256) << @intCast(block_code - 8),
    };
    // a rate given in the frame is the file's own again: only its bytes are passed over
    switch (rate_code) {
        12 => _ = try r.take(8),
        13, 14 => _ = try r.take(16),
        15 => return error.BadFrame,
        else => {},
    }
    const header_len = r.at / 8;
    const header_crc = try r.take(8);
    if (crc8(bytes[0..header_len]) != header_crc) return error.BadChecksum;

    if (samples > max_block or samples > info.max_block) return error.Mismatch;
    const bits_a_sample: u6 = switch (depth_code) {
        0 => info.bits(),
        4 => 16,
        6 => 24,
        else => return error.Mismatch,
    };
    if (bits_a_sample != info.bits()) return error.Mismatch;
    if (channel_code != 1 and (channel_code < 8 or channel_code > 10)) return error.Mismatch;
    // a file whose frames are all one size numbers its frames; one whose sizes vary
    // numbers each frame's first sample
    const first = if (variable) number else number * info.min_block;
    if (first >= info.frames) return error.Mismatch;
    return .{ .first = first, .samples = @intCast(samples), .channels = @intCast(channel_code), .len = header_len + 1 };
}

/// Decode the frame that begins `bytes`, into `out[0]` (left) and `out[1]` (right).
/// `bytes` may run past the frame's end; `Truncated` means it ends before it.
pub fn decode(info: *const Info, bytes: []const u8, out: *Block) FrameError!Frame {
    const h = try header(info, bytes);
    var r: Bits = .{ .bytes = bytes, .at = h.len * 8 };
    const samples = h.samples;
    const channel_code = h.channels;
    const bits_a_sample = info.bits();
    const n: usize = samples;
    for (0..2) |ch| {
        // the difference of two channels needs one bit more than either
        const is_side = (channel_code == 8 and ch == 1) or (channel_code == 9 and ch == 0) or (channel_code == 10 and ch == 1);
        try subframe(&r, out[ch][0..n], bits_a_sample + @intFromBool(is_side));
    }
    r.alignToByte();
    const body_len = r.at / 8;
    const frame_crc = try r.take(16);
    if (crc16(bytes[0..body_len]) != frame_crc) return error.BadChecksum;

    switch (channel_code) {
        8 => for (out[0][0..n], out[1][0..n]) |left, *side| {
            side.* = left - side.*;
        },
        9 => for (out[0][0..n], out[1][0..n]) |*side, right| {
            side.* = side.* + right;
        },
        10 => for (out[0][0..n], out[1][0..n]) |*mid, *side| {
            // the middle was halved when written; the difference's low bit is the bit lost
            const m = (mid.* << 1) | (side.* & 1);
            const s = side.*;
            mid.* = (m + s) >> 1;
            side.* = (m - s) >> 1;
        },
        else => {},
    }
    return .{ .first = h.first, .samples = samples, .bytes = r.at / 8 };
}

fn subframe(r: *Bits, out: []i32, sample_bits: u6) FrameError!void {
    if (try r.take(1) != 0) return error.BadFrame;
    const kind = try r.take(6);
    // low bits that are zero in every sample of the subframe are left out and put back
    var wasted: u6 = 0;
    if (try r.take(1) == 1) {
        const more = try r.unary();
        if (more + 1 >= sample_bits) return error.BadFrame;
        wasted = @intCast(more + 1);
    }
    const depth: u6 = sample_bits - wasted;
    if (kind == 0) {
        const v = try r.signed(depth);
        @memset(out, v);
    } else if (kind == 1) {
        for (out) |*s| s.* = try r.signed(depth);
    } else if (kind >= 8 and kind <= 12) {
        const order: usize = kind - 8;
        if (order > out.len) return error.BadFrame;
        for (out[0..order]) |*s| s.* = try r.signed(depth);
        try residual(r, out, order);
        switch (order) {
            0 => {},
            1 => for (1..out.len) |i| {
                out[i] +%= out[i - 1];
            },
            2 => for (2..out.len) |i| {
                out[i] +%= 2 *% out[i - 1] -% out[i - 2];
            },
            3 => for (3..out.len) |i| {
                out[i] +%= 3 *% out[i - 1] -% 3 *% out[i - 2] +% out[i - 3];
            },
            else => for (4..out.len) |i| {
                out[i] +%= 4 *% out[i - 1] -% 6 *% out[i - 2] +% 4 *% out[i - 3] -% out[i - 4];
            },
        }
    } else if (kind >= 32) {
        const order: usize = kind - 31;
        if (order > out.len) return error.BadFrame;
        for (out[0..order]) |*s| s.* = try r.signed(depth);
        const precision = try r.take(4);
        if (precision == 15) return error.BadFrame;
        const shift = try r.signed(5);
        if (shift < 0) return error.BadFrame;
        var coefficients: [32]i32 = undefined;
        for (coefficients[0..order]) |*c| c.* = try r.signed(@intCast(precision + 1));
        try residual(r, out, order);
        for (order..out.len) |i| {
            var sum: i64 = 0;
            for (coefficients[0..order], 0..) |c, j| sum += @as(i64, c) * out[i - 1 - j];
            out[i] +%= @truncate(sum >> @intCast(shift));
        }
    } else return error.BadFrame;
    if (wasted != 0) for (out) |*s| {
        s.* <<= @intCast(wasted);
    };
}

/// What prediction left over, for the samples after the first `order`: the block is cut
/// into equal parts, each with its own Rice parameter, or its values written as they are.
fn residual(r: *Bits, out: []i32, order: usize) FrameError!void {
    const method = try r.take(2);
    if (method > 1) return error.BadFrame;
    const parameter_bits: u6 = if (method == 0) 4 else 5;
    const escape: u32 = if (method == 0) 15 else 31;
    const partition_order: u5 = @intCast(try r.take(4));
    const parts = @as(usize, 1) << partition_order;
    if (out.len % parts != 0) return error.BadFrame;
    const each = out.len / parts;
    if (each < order and parts > 1) return error.BadFrame;
    var at: usize = order;
    for (0..parts) |p| {
        const end = (p + 1) * each;
        if (end < at) return error.BadFrame;
        const parameter = try r.take(parameter_bits);
        if (parameter == escape) {
            const raw: u6 = @intCast(try r.take(5));
            for (out[at..end]) |*s| s.* = if (raw == 0) 0 else try r.signed(raw);
        } else {
            const k: u6 = @intCast(parameter);
            for (out[at..end]) |*s| {
                const high = try r.unary();
                const low = if (k == 0) 0 else try r.take(k);
                const folded: u32 = (high << @intCast(k)) | low;
                // even numbers are zero and up, odd ones below zero
                s.* = @as(i32, @intCast(folded >> 1)) ^ -@as(i32, @intCast(folded & 1));
            }
        }
        at = end;
    }
}

/// Bits from the top of each byte.
const Bits = struct {
    bytes: []const u8,
    /// How many bits have been taken.
    at: usize = 0,

    fn take(self: *Bits, count: u6) FrameError!u32 {
        std.debug.assert(count <= 32);
        if (self.at + count > self.bytes.len * 8) return error.Truncated;
        var v: u64 = 0;
        var need: usize = count;
        while (need > 0) {
            const byte = self.bytes[self.at / 8];
            const have = 8 - self.at % 8;
            const n = @min(have, need);
            const shifted = (byte >> @intCast(have - n)) & ((@as(u16, 1) << @intCast(n)) - 1);
            v = v << @intCast(n) | shifted;
            self.at += n;
            need -= n;
        }
        return @intCast(v);
    }

    fn signed(self: *Bits, count: u6) FrameError!i32 {
        if (count == 0) return 0;
        const v = try self.take(count);
        if (count == 32) return @bitCast(v);
        const sign = @as(u32, 1) << @intCast(count - 1);
        return @as(i32, @intCast(v ^ sign)) - @as(i32, @intCast(sign));
    }

    /// How many zeros before the next one, which is taken too.
    fn unary(self: *Bits) FrameError!u32 {
        var zeros: u32 = 0;
        while (true) {
            if (self.at >= self.bytes.len * 8) return error.Truncated;
            const byte = self.bytes[self.at / 8];
            const have: u4 = @intCast(8 - self.at % 8);
            const rest: u8 = byte & @as(u8, @truncate((@as(u16, 1) << have) - 1));
            if (rest == 0) {
                zeros += have;
                self.at += have;
                continue;
            }
            // the top one among the bits left in this byte
            const lead: u32 = @clz(rest) - (8 - @as(u32, have));
            zeros += lead;
            self.at += lead + 1;
            return zeros;
        }
    }

    /// A frame's number or its first sample's, written as UTF-8 writes a character, up to
    /// 36 bits.
    fn number(self: *Bits) FrameError!u64 {
        const first = try self.take(8);
        if (first < 0x80) return first;
        const extra: u32 = @clz(~@as(u8, @intCast(first))) - 1;
        if (extra == 0 or extra > 6) return error.BadFrame;
        var v: u64 = if (extra == 6) 0 else first & ((@as(u32, 0x3F) >> @intCast(extra)));
        for (0..extra) |_| {
            const next = try self.take(8);
            if (next & 0xC0 != 0x80) return error.BadFrame;
            v = v << 6 | (next & 0x3F);
        }
        return v;
    }

    fn alignToByte(self: *Bits) void {
        self.at = (self.at + 7) / 8 * 8;
    }
};

fn crc8(bytes: []const u8) u8 {
    var crc: u8 = 0;
    for (bytes) |b| {
        crc ^= b;
        for (0..8) |_| crc = if (crc & 0x80 != 0) (crc << 1) ^ 0x07 else crc << 1;
    }
    return crc;
}

const crc16_table: [256]u16 = table: {
    @setEvalBranchQuota(10_000);
    var t: [256]u16 = undefined;
    for (&t, 0..) |*e, i| {
        var crc: u16 = @as(u16, @intCast(i)) << 8;
        for (0..8) |_| crc = if (crc & 0x8000 != 0) (crc << 1) ^ 0x8005 else crc << 1;
        e.* = crc;
    }
    break :table t;
};

fn crc16(bytes: []const u8) u16 {
    var crc: u16 = 0;
    for (bytes) |b| crc = (crc << 8) ^ crc16_table[(crc >> 8) ^ b];
    return crc;
}

const testing = std.testing;

test "a frame's header checks itself: one byte changed fails its check, and one cut short asks for more" {
    const info: Info = .{ .audio_offset = 42, .frames = 100_000, .rate = 44_100, .depth = .s16, .min_block = 4096, .max_block = 4096 };
    // a frame header: sync, a size given at its end (7) with the stream's rate, independent
    // channels, 16 bits; frame 0; 4,096 samples; its check
    var frame = [_]u8{ 0xFF, 0xF8, 0x70, 0x18, 0x00, 0x0F, 0xFF, 0 };
    frame[7] = crc8(frame[0..7]);
    const h = try header(&info, &frame);
    try testing.expectEqual(@as(u64, 0), h.first);
    try testing.expectEqual(@as(u16, 4096), h.samples);
    frame[4] ^= 1;
    try testing.expectError(error.BadChecksum, header(&info, &frame));
    try testing.expectError(error.Truncated, header(&info, frame[0..5]));
}
