//! A WAV file: where its audio is, what it is, and its frames out of its bytes. Pure: the
//! header is read through a source that gives bytes at an offset (`readAt`: a `files`
//! window in the program, bytes in memory in a test), and nothing here touches a file.
//!
//! A WAV is a RIFF container of chunks in any order. The two that matter are "fmt " (what
//! the samples are) and "data" (where they are); everything else is passed over by its
//! length. The audio is little endian and interleaved. What is taken: integer PCM, stereo,
//! 16 or 24 bits; the plain form and the extensible one. Which rates load is the arena's
//! to say, not this file's: a header gives its rate and the loader asks.
const std = @import("std");
const core = @import("zlktr_core");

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

pub const Info = struct {
    /// Where the first frame is in the file.
    data_offset: u64,
    /// Frames of audio, of the file's own rate.
    frames: u32,
    rate: u32,
    depth: Depth,

    /// The bytes that hold `count` frames from frame `first`.
    pub fn bytesOf(info: Info, first: u32, count: u32) struct { offset: u64, len: usize } {
        return .{ .offset = info.data_offset + @as(u64, first) * info.depth.frameBytes(), .len = @as(usize, count) * info.depth.frameBytes() };
    }
};

pub const Error = error{
    /// Not a RIFF/WAVE file, or its format chunk does not hold together.
    NotWav,
    /// No "fmt " or no "data" chunk among the chunks looked at.
    Incomplete,
    /// Not integer PCM: compressed, or floating point.
    UnsupportedEncoding,
    /// Not stereo.
    UnsupportedChannels,
    /// Not 16 or 24 bits a sample.
    UnsupportedDepth,
    /// No audio in it.
    Empty,
    /// More frames than a count of them holds.
    TooLong,
    /// The source did not have bytes the header's walk wanted.
    ReadFailed,
};

/// The refusal a header's fault is, in the one set every program shares.
pub fn refusal(e: Error) core.Refusal {
    return switch (e) {
        error.NotWav => .not_wav,
        error.Incomplete => .incomplete,
        error.UnsupportedEncoding => .unsupported_encoding,
        error.UnsupportedChannels => .unsupported_channels,
        error.UnsupportedDepth => .unsupported_depth,
        error.Empty => .empty,
        error.TooLong => .too_long,
        error.ReadFailed => .read_failed,
    };
}

/// Chunks looked at before giving up: a file with more than this ahead of its audio is
/// not one this reader takes (xzii deck/stream/wav.zig, `max_chunks`).
pub const max_chunks = 32;

const format_pcm: u16 = 1;
const format_extensible: u16 = 0xFFFE;

/// Read the header through `source`, which has
/// `readAt(offset: u64, buffer: []u8) error{ReadFailed}!usize`, giving fewer bytes than
/// asked only at the file's end.
pub fn parse(source: anytype) Error!Info {
    var head: [12]u8 = undefined;
    if (try source.readAt(0, &head) != head.len) return error.NotWav;
    if (!std.mem.eql(u8, head[0..4], "RIFF") or !std.mem.eql(u8, head[8..12], "WAVE")) return error.NotWav;

    var format: ?struct { rate: u32, depth: Depth } = null;
    var offset: u64 = 12;
    for (0..max_chunks) |_| {
        var header: [8]u8 = undefined;
        if (try source.readAt(offset, &header) != header.len) return error.Incomplete;
        const size: u64 = std.mem.readInt(u32, header[4..8], .little);
        const body = offset + 8;
        if (std.mem.eql(u8, header[0..4], "fmt ")) {
            var fmt: [40]u8 = undefined;
            const want: usize = @intCast(@min(size, fmt.len));
            if (want < 16 or try source.readAt(body, fmt[0..want]) != want) return error.NotWav;
            var encoding = std.mem.readInt(u16, fmt[0..2], .little);
            const channels = std.mem.readInt(u16, fmt[2..4], .little);
            const rate = std.mem.readInt(u32, fmt[4..8], .little);
            const bits = std.mem.readInt(u16, fmt[14..16], .little);
            // the extensible form carries the real encoding in the first two bytes of its
            // sub-format, 24 bytes into the chunk
            if (encoding == format_extensible) {
                if (want < 26) return error.NotWav;
                encoding = std.mem.readInt(u16, fmt[24..26], .little);
            }
            if (encoding != format_pcm) return error.UnsupportedEncoding;
            if (channels != 2) return error.UnsupportedChannels;
            format = .{ .rate = rate, .depth = switch (bits) {
                16 => .s16,
                24 => .s24,
                else => return error.UnsupportedDepth,
            } };
        } else if (std.mem.eql(u8, header[0..4], "data")) {
            const f = format orelse return error.Incomplete;
            const count = size / f.depth.frameBytes();
            if (count == 0) return error.Empty;
            if (count > std.math.maxInt(u32)) return error.TooLong;
            return .{ .data_offset = body, .frames = @intCast(count), .rate = f.rate, .depth = f.depth };
        }
        // a chunk's body is padded to an even length
        offset = body + size + (size & 1);
    }
    return error.Incomplete;
}

/// The file's frames out of its bytes: each sample at 24-bit scale, a 16-bit one times
/// 256 and a 24-bit one as it is, which is the form the arena takes a file's frames in.
/// `bytes` holds `out.len` frames or fewer: a frame the bytes do not hold (the file ended
/// short of what its header said) is silence.
pub fn unpack(depth: Depth, bytes: []const u8, out: [][2]i32) void {
    const frame_bytes = depth.frameBytes();
    const have = @min(out.len, bytes.len / frame_bytes);
    for (out[0..have], 0..) |*frame, i| {
        const at = bytes[i * frame_bytes ..];
        frame.* = switch (depth) {
            .s16 => .{
                @as(i32, std.mem.readInt(i16, at[0..2], .little)) * 256,
                @as(i32, std.mem.readInt(i16, at[2..4], .little)) * 256,
            },
            .s24 => .{
                std.mem.readInt(i24, at[0..3], .little),
                std.mem.readInt(i24, at[3..6], .little),
            },
        };
    }
    @memset(out[have..], .{ 0, 0 });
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

/// A WAV's bytes, made a field at a time.
const Made = struct {
    buf: [160]u8 = undefined,
    len: usize = 0,

    fn add(m: *Made, text: []const u8) void {
        @memcpy(m.buf[m.len..][0..text.len], text);
        m.len += text.len;
    }

    fn word(m: *Made, comptime T: type, value: T) void {
        std.mem.writeInt(T, m.buf[m.len..][0..@sizeOf(T)], value, .little);
        m.len += @sizeOf(T);
    }

    fn file(m: *const Made) Bytes {
        return .{ .bytes = m.buf[0..m.len] };
    }
};

/// What a format chunk says: the plain form's sixteen bytes, and what the extensible form
/// adds when `sub_encoding` is given.
const Format = struct {
    encoding: u16 = 1,
    channels: u16 = 2,
    rate: u32 = 44_100,
    bits: u16 = 16,
    sub_encoding: ?u16 = null,
};

/// A WAV up to its audio: its format, any chunks before the audio, and a data chunk said
/// to hold `data_bytes`.
fn wavHead(format: Format, before_data: []const u8, data_bytes: u32) Made {
    var m: Made = .{};
    m.add("RIFF");
    m.word(u32, 0);
    m.add("WAVE");
    m.add("fmt ");
    m.word(u32, if (format.sub_encoding == null) 16 else 40);
    const block = format.channels * format.bits / 8;
    m.word(u16, format.encoding);
    m.word(u16, format.channels);
    m.word(u32, format.rate);
    m.word(u32, format.rate * block);
    m.word(u16, block);
    m.word(u16, format.bits);
    if (format.sub_encoding) |sub| {
        // the extension's size, the valid bits, the speakers; then the sub-format, whose
        // first two bytes are the encoding
        m.word(u16, 22);
        m.word(u16, format.bits);
        m.word(u32, 3);
        m.word(u16, sub);
        m.add(&@as([14]u8, @splat(0)));
    }
    m.add(before_data);
    m.add("data");
    m.word(u32, data_bytes);
    return m;
}

test "a plain file: its audio after the two chunks, its frames from the data's length and the depth" {
    const sixteen = try parse(wavHead(.{}, "", 4000).file());
    try testing.expectEqual(Info{ .data_offset = 44, .frames = 1000, .rate = 44_100, .depth = .s16 }, sixteen);
    const twenty_four = try parse(wavHead(.{ .rate = 96_000, .bits = 24 }, "", 6000).file());
    try testing.expectEqual(Info{ .data_offset = 44, .frames = 1000, .rate = 96_000, .depth = .s24 }, twenty_four);
    // where a run of frames lies in the file
    const run = twenty_four.bytesOf(10, 3);
    try testing.expectEqual(@as(u64, 44 + 60), run.offset);
    try testing.expectEqual(@as(usize, 18), run.len);
}

test "chunks before the audio are passed over by their lengths, an odd one with its padding" {
    // a LIST chunk of 5 bytes, padded to 6
    const info = try parse(wavHead(.{ .rate = 48_000 }, "LIST\x05\x00\x00\x00abcde\x00", 400).file());
    try testing.expectEqual(@as(u64, 44 + 14), info.data_offset);
    try testing.expectEqual(@as(u32, 100), info.frames);
}

test "the extensible form carries its encoding in its sub-format" {
    const info = try parse(wavHead(.{ .encoding = 0xFFFE, .bits = 24, .sub_encoding = 1 }, "", 600).file());
    try testing.expectEqual(Depth.s24, info.depth);
    try testing.expectEqual(@as(u64, 12 + 8 + 40 + 8), info.data_offset);
    // and one whose sub-format is floating point is not taken
    try testing.expectError(error.UnsupportedEncoding, parse(wavHead(.{ .encoding = 0xFFFE, .bits = 24, .sub_encoding = 3 }, "", 600).file()));
}

test "each thing not taken is refused by name, and each is a refusal of the shared set" {
    try testing.expectError(error.NotWav, parse(Bytes{ .bytes = "RIFF\x00\x00\x00\x00AVI " }));
    try testing.expectError(error.NotWav, parse(Bytes{ .bytes = "fLaC" }));
    try testing.expectError(error.UnsupportedEncoding, parse(wavHead(.{ .encoding = 3 }, "", 400).file()));
    try testing.expectError(error.UnsupportedChannels, parse(wavHead(.{ .channels = 1 }, "", 400).file()));
    try testing.expectError(error.UnsupportedDepth, parse(wavHead(.{ .bits = 8 }, "", 400).file()));
    try testing.expectError(error.Empty, parse(wavHead(.{}, "", 3).file()));
    // audio before any format, and a file that ends before its audio's chunk
    try testing.expectError(error.Incomplete, parse(Bytes{ .bytes = "RIFF\x00\x00\x00\x00WAVEdata\x10\x00\x00\x00" }));
    const whole = wavHead(.{}, "", 400);
    try testing.expectError(error.Incomplete, parse(Bytes{ .bytes = whole.buf[0..36] }));
    try testing.expectEqual(core.Refusal.not_wav, refusal(error.NotWav));
    try testing.expectEqual(core.Refusal.unsupported_depth, refusal(error.UnsupportedDepth));
    try testing.expectEqual(core.Refusal.read_failed, refusal(error.ReadFailed));
}

test "a file's frames out of its bytes: a 16-bit sample times 256, a 24-bit one as it is, and silence past what the bytes hold" {
    // two frames at 16 bits: (1, -1), (32767, -32768)
    const sixteen = "\x01\x00\xff\xff" ++ "\xff\x7f\x00\x80";
    var out: [3][2]i32 = undefined;
    unpack(.s16, sixteen, &out);
    try testing.expectEqual([2]i32{ 256, -256 }, out[0]);
    try testing.expectEqual([2]i32{ 32767 * 256, -32768 * 256 }, out[1]);
    // a third frame was asked and the bytes hold two
    try testing.expectEqual([2]i32{ 0, 0 }, out[2]);
    // one frame at 24 bits: the greatest and the least a sample can be
    const twenty_four = "\xff\xff\x7f" ++ "\x00\x00\x80";
    unpack(.s24, twenty_four, out[0..1]);
    try testing.expectEqual([2]i32{ 8_388_607, -8_388_608 }, out[0]);
}
