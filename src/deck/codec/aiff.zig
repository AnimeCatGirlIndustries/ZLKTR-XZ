//! An AIFF file: where its audio is and what it is. Pure, as the WAV reader is: the header
//! is read through a source that gives bytes at an offset, and its frames come out of its
//! bytes as every container's do (`pcm.unpack`).
//!
//! An AIFF is an IFF container of chunks, big endian, in any order. The two that matter are
//! "COMM" (what the samples are: channels, frames, bits, and the rate as an 80-bit IEEE
//! extended number) and "SSND" (where they are, after an offset it gives). AIFF-C adds the
//! compression to "COMM"; what is taken of it is uncompressed: `NONE` and `twos` (big
//! endian), and `sowt` (little endian, as some programs write). What is taken: integer PCM,
//! stereo, 16 or 24 bits. Which rates load is the loader's to say.
const std = @import("std");
const pcm = @import("pcm.zig");

const Info = pcm.Info;

pub const Error = error{
    /// Not a FORM/AIFF or FORM/AIFC file, or its "COMM" chunk does not hold together.
    NotAiff,
    /// No "COMM" or no "SSND" chunk among the chunks looked at.
    Incomplete,
    /// Compressed, or floating point.
    UnsupportedEncoding,
    /// Not stereo.
    UnsupportedChannels,
    /// Not 16 or 24 bits a sample.
    UnsupportedDepth,
    /// A rate that is no whole number of frames a second.
    UnsupportedRate,
    /// No audio in it.
    Empty,
    /// The source did not have bytes the header's walk wanted.
    ReadFailed,
};

/// Chunks looked at before giving up, as for a WAV.
pub const max_chunks = 32;

/// Read the header through `source`, which has
/// `readAt(offset: u64, buffer: []u8) error{ReadFailed}!usize`, giving fewer bytes than
/// asked only at the file's end.
pub fn parse(source: anytype) Error!Info {
    var head: [12]u8 = undefined;
    if (try source.readAt(0, &head) != head.len) return error.NotAiff;
    if (!std.mem.eql(u8, head[0..4], "FORM")) return error.NotAiff;
    const compressed = if (std.mem.eql(u8, head[8..12], "AIFC")) true else if (std.mem.eql(u8, head[8..12], "AIFF")) false else return error.NotAiff;

    var format: ?struct { frames: u32, rate: u32, depth: pcm.Depth, order: std.builtin.Endian } = null;
    var sound: ?struct { offset: u64, bytes: u64 } = null;
    var offset: u64 = 12;
    for (0..max_chunks) |_| {
        if (format != null and sound != null) break;
        var header: [8]u8 = undefined;
        if (try source.readAt(offset, &header) != header.len) return error.Incomplete;
        const size: u64 = std.mem.readInt(u32, header[4..8], .big);
        const body = offset + 8;
        if (std.mem.eql(u8, header[0..4], "COMM")) {
            // channels (2), frames (4), bits (2), the rate (10); AIFF-C's compression (4)
            var comm: [22]u8 = undefined;
            const want: usize = if (compressed) 22 else 18;
            if (size < want or try source.readAt(body, comm[0..want]) != want) return error.NotAiff;
            const channels = std.mem.readInt(u16, comm[0..2], .big);
            const frames = std.mem.readInt(u32, comm[2..6], .big);
            const bits = std.mem.readInt(u16, comm[6..8], .big);
            const rate = rateOf(comm[8..18]) orelse return error.UnsupportedRate;
            const order: std.builtin.Endian = if (!compressed) .big else if (std.mem.eql(u8, comm[18..22], "NONE") or std.mem.eql(u8, comm[18..22], "twos")) .big else if (std.mem.eql(u8, comm[18..22], "sowt")) .little else return error.UnsupportedEncoding;
            if (channels != 2) return error.UnsupportedChannels;
            format = .{ .frames = frames, .rate = rate, .order = order, .depth = switch (bits) {
                16 => .s16,
                24 => .s24,
                else => return error.UnsupportedDepth,
            } };
        } else if (std.mem.eql(u8, header[0..4], "SSND")) {
            // where the samples start after the chunk's own eight bytes, and its block size
            var ssnd: [8]u8 = undefined;
            if (size < 8 or try source.readAt(body, &ssnd) != ssnd.len) return error.NotAiff;
            const skip: u64 = std.mem.readInt(u32, ssnd[0..4], .big);
            if (skip > size - 8) return error.NotAiff;
            sound = .{ .offset = body + 8 + skip, .bytes = size - 8 - skip };
        }
        // a chunk's body is padded to an even length
        offset = body + size + (size & 1);
    }
    const f = format orelse return error.Incomplete;
    const s = sound orelse return error.Incomplete;
    // the frames "COMM" says, and no more than the sound chunk holds
    const held = s.bytes / f.depth.frameBytes();
    const frames: u32 = @intCast(@min(f.frames, held));
    if (frames == 0) return error.Empty;
    return .{ .data_offset = s.offset, .frames = frames, .rate = f.rate, .depth = f.depth, .order = f.order };
}

/// An 80-bit IEEE extended number, big endian (a sign and 15 bits of exponent, then a
/// 64-bit mantissa whose top bit is the whole part), as a whole number of frames a second;
/// null for one that is not a whole number, or not a rate.
fn rateOf(bytes: *const [10]u8) ?u32 {
    const head = std.mem.readInt(u16, bytes[0..2], .big);
    const mantissa = std.mem.readInt(u64, bytes[2..10], .big);
    if (head & 0x8000 != 0 or mantissa == 0) return null;
    const exponent = @as(i32, head & 0x7FFF) - 16383;
    if (exponent < 0 or exponent > 31) return null;
    const shift: u6 = @intCast(63 - exponent);
    // what is below the point must be nothing
    if (mantissa & ((@as(u64, 1) << shift) - 1) != 0) return null;
    return @intCast(mantissa >> shift);
}

const testing = std.testing;

/// A file held in memory.
const Bytes = struct {
    bytes: []const u8,

    pub fn readAt(self: Bytes, offset: u64, buffer: []u8) error{ReadFailed}!usize {
        if (offset >= self.bytes.len) return 0;
        const n = @min(buffer.len, self.bytes.len - @as(usize, @intCast(offset)));
        @memcpy(buffer[0..n], self.bytes[@intCast(offset)..][0..n]);
        return n;
    }
};

/// An AIFF's bytes, made a field at a time.
const Made = struct {
    buf: [200]u8 = undefined,
    len: usize = 0,

    fn add(m: *Made, text: []const u8) void {
        @memcpy(m.buf[m.len..][0..text.len], text);
        m.len += text.len;
    }

    fn word(m: *Made, comptime T: type, value: T) void {
        std.mem.writeInt(T, m.buf[m.len..][0..@sizeOf(T)], value, .big);
        m.len += @sizeOf(T);
    }

    fn file(m: *const Made) Bytes {
        return .{ .bytes = m.buf[0..m.len] };
    }
};

/// A rate as an 80-bit extended number: the exponent that puts its top bit at the
/// mantissa's top, and the mantissa.
fn extended(rate: u32) [10]u8 {
    var out: [10]u8 = undefined;
    const top: u6 = @intCast(31 - @clz(rate));
    std.mem.writeInt(u16, out[0..2], @as(u16, 16383) + top, .big);
    std.mem.writeInt(u64, out[2..10], @as(u64, rate) << (63 - top), .big);
    return out;
}

/// What a "COMM" chunk says, and whether the file is AIFF-C with this compression.
const Format = struct {
    channels: u16 = 2,
    frames: u32 = 1000,
    bits: u16 = 16,
    rate: u32 = 44_100,
    compression: ?*const [4]u8 = null,
};

/// An AIFF up to its audio: its "COMM", any chunks between, and an "SSND" said to hold
/// `sound_bytes` after an offset of `skip`.
fn aiffHead(format: Format, between: []const u8, skip: u32, sound_bytes: u32) Made {
    var m: Made = .{};
    m.add("FORM");
    m.word(u32, 0);
    m.add(if (format.compression == null) "AIFF" else "AIFC");
    m.add("COMM");
    m.word(u32, if (format.compression == null) 18 else 22);
    m.word(u16, format.channels);
    m.word(u32, format.frames);
    m.word(u16, format.bits);
    m.add(&extended(format.rate));
    if (format.compression) |c| m.add(c);
    m.add(between);
    m.add("SSND");
    m.word(u32, 8 + skip + sound_bytes);
    m.word(u32, skip);
    m.word(u32, 0);
    const zeros: [16]u8 = @splat(0);
    m.add(zeros[0..skip]);
    return m;
}

test "a plain AIFF: its audio after the sound chunk's offset, big endian, its frames from the format chunk" {
    const info = try parse(aiffHead(.{}, "", 0, 4000).file());
    try testing.expectEqual(Info{ .data_offset = 12 + 8 + 18 + 8 + 8, .frames = 1000, .rate = 44_100, .depth = .s16, .order = .big }, info);
    // an offset inside the sound chunk is passed over
    const skipped = try parse(aiffHead(.{ .bits = 24, .rate = 96_000 }, "", 4, 6000).file());
    try testing.expectEqual(@as(u64, 12 + 8 + 18 + 8 + 8 + 4), skipped.data_offset);
    try testing.expectEqual(pcm.Depth.s24, skipped.depth);
    try testing.expectEqual(@as(u32, 96_000), skipped.rate);
}

test "chunks between are passed over by their lengths, an odd one with its padding; frames no more than the sound chunk holds" {
    const info = try parse(aiffHead(.{ .frames = 5000 }, "NAME\x00\x00\x00\x05abcde\x00", 0, 400).file());
    try testing.expectEqual(@as(u64, 12 + 8 + 18 + 14 + 8 + 8), info.data_offset);
    // "COMM" says 5,000 frames and the sound chunk holds 100
    try testing.expectEqual(@as(u32, 100), info.frames);
}

test "AIFF-C uncompressed is taken, big endian or swapped; compressed is not" {
    try testing.expectEqual(std.builtin.Endian.big, (try parse(aiffHead(.{ .compression = "NONE" }, "", 0, 400).file())).order);
    try testing.expectEqual(std.builtin.Endian.big, (try parse(aiffHead(.{ .compression = "twos" }, "", 0, 400).file())).order);
    try testing.expectEqual(std.builtin.Endian.little, (try parse(aiffHead(.{ .compression = "sowt" }, "", 0, 400).file())).order);
    try testing.expectError(error.UnsupportedEncoding, parse(aiffHead(.{ .compression = "fl32" }, "", 0, 400).file()));
}

test "each thing not taken is refused by name" {
    try testing.expectError(error.NotAiff, parse(Bytes{ .bytes = "FORM\x00\x00\x00\x008SVX" }));
    try testing.expectError(error.NotAiff, parse(Bytes{ .bytes = "RIFF" }));
    try testing.expectError(error.UnsupportedChannels, parse(aiffHead(.{ .channels = 1 }, "", 0, 400).file()));
    try testing.expectError(error.UnsupportedDepth, parse(aiffHead(.{ .bits = 8 }, "", 0, 400).file()));
    try testing.expectError(error.Empty, parse(aiffHead(.{}, "", 0, 3).file()));
    // a file that ends before its sound chunk
    const whole = aiffHead(.{}, "", 0, 400);
    try testing.expectError(error.Incomplete, parse(Bytes{ .bytes = whole.buf[0..38] }));
}

test "a rate is read from its 80-bit form: each rate taken, and one that is no whole number refused" {
    for ([_]u32{ 44_100, 48_000, 88_200, 96_000 }) |rate| try testing.expectEqual(@as(?u32, rate), rateOf(&extended(rate)));
    // 44,100.5: a bit below the point
    var half = extended(44_100);
    std.mem.writeInt(u64, half[2..10], std.mem.readInt(u64, half[2..10], .big) | (@as(u64, 1) << (63 - 16)), .big);
    try testing.expectEqual(@as(?u32, null), rateOf(&half));
}
