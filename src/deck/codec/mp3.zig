//! MP3 (MPEG Layer III): a file's header, and its frames decoded one after another by the
//! vendored minimp3 (vendor/minimp3/), which this file alone calls. The header is read
//! through a source that gives bytes at an offset, as the other containers' are; a frame is
//! decoded from bytes its caller holds, into this decoder's own buffer of samples.
//!
//! An MP3 is frames, perhaps after an ID3v2 tag. A frame's header says its version, its
//! rate, its bit rate and how many samples it holds (1,152 in MPEG-1, 576 in MPEG-2 and
//! 2.5). The encoder's first frame carries no audio: its Xing or Info tag says how many
//! frames follow, and its LAME tag how many samples the encoder put before the audio and
//! after it. So the track's length is exact, and its first decoded samples, the encoder's
//! and the decoder's own delay (529 samples: the filter bank's), are passed over: the track
//! is the samples that were encoded, no more. A file without that tag is not taken: its
//! length is not known until it is decoded whole, and a lane is reserved by a track's
//! length.
const std = @import("std");

pub const Error = error{
    /// Not frames of MPEG Layer III, after an ID3v2 tag or none.
    NotMp3,
    /// No Xing or Info tag in its first frame: its length is not said.
    Incomplete,
    /// No audio in it.
    Empty,
    /// More frames than a count of them holds.
    TooLong,
    /// The source did not have bytes the header's walk wanted.
    ReadFailed,
};

/// The most samples a frame holds, each channel.
pub const max_frame_samples = 1152;

/// The longest a frame is: MPEG-1 at 320 kbit/s and 32,000 Hz, padded.
const max_frame_bytes = 144_000 * 320 / 32_000 + 1;

/// The samples the decoder gives before the first it was given: its filter bank's delay,
/// which every decoder of the format has (the LAME project's figure, which minimp3's own
/// gapless reader uses).
pub const decoder_delay = 529;

pub const Info = struct {
    /// Where the first frame of audio begins: the frame after the encoder's tag.
    audio_offset: u64,
    /// The track's samples, each channel: what was encoded, no more.
    frames: u32,
    rate: u32,
    /// Decoded samples to pass over at the start: the encoder's delay and the decoder's.
    skip: u32,
};

/// A frame's header: its version's samples a frame, its rate, its length in bytes, whether
/// it is one channel, and the side information's length (where a Xing tag begins).
const Header = struct {
    samples: u32,
    rate: u32,
    bytes: u32,
    mono: bool,
    side: u32,
};

fn frameHeader(b: *const [4]u8) ?Header {
    if (b[0] != 0xFF or b[1] & 0xE0 != 0xE0) return null;
    const version: u2 = @intCast(b[1] >> 3 & 3);
    const layer: u2 = @intCast(b[1] >> 1 & 3);
    // Layer III only, and not the reserved version
    if (layer != 1 or version == 1) return null;
    const mpeg1 = version == 3;
    const bitrate_index = b[2] >> 4;
    const rate_index = b[2] >> 2 & 3;
    if (bitrate_index == 0 or bitrate_index == 15 or rate_index == 3) return null;
    const kbps: u32 = if (mpeg1)
        ([_]u16{ 0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320 })[bitrate_index]
    else
        ([_]u16{ 0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160 })[bitrate_index];
    const rate: u32 = switch (version) {
        3 => ([_]u32{ 44_100, 48_000, 32_000 })[rate_index],
        2 => ([_]u32{ 22_050, 24_000, 16_000 })[rate_index],
        else => ([_]u32{ 11_025, 12_000, 8_000 })[rate_index],
    };
    const padding: u32 = b[2] >> 1 & 1;
    const mono = b[3] >> 6 == 3;
    return .{
        .samples = if (mpeg1) 1152 else 576,
        .rate = rate,
        .bytes = (if (mpeg1) @as(u32, 144_000) else 72_000) * kbps / rate + padding,
        .mono = mono,
        .side = if (mpeg1) (if (mono) @as(u32, 17) else 32) else (if (mono) @as(u32, 9) else 17),
    };
}

/// Read the header through `source` (`readAt(offset, buffer) error{ReadFailed}!usize`).
pub fn parse(source: anytype) Error!Info {
    var offset: u64 = 0;
    var tag: [10]u8 = undefined;
    if (try source.readAt(0, &tag) != tag.len) return error.NotMp3;
    if (std.mem.eql(u8, tag[0..3], "ID3")) {
        // its length in four bytes of seven bits each, after its own ten; a footer of ten more
        var size: u64 = 0;
        for (tag[6..10]) |byte| {
            if (byte & 0x80 != 0) return error.NotMp3;
            size = size << 7 | byte;
        }
        offset = 10 + size + (if (tag[5] & 0x10 != 0) @as(u64, 10) else 0);
    }
    var first: [4]u8 = undefined;
    if (try source.readAt(offset, &first) != first.len) return error.NotMp3;
    const header = frameHeader(&first) orelse return error.NotMp3;
    // the encoder's tag, after the frame's header and its side information
    var xing: [8 + 4 + 4 + 100 + 4 + 36]u8 = undefined;
    const at = offset + 4 + header.side;
    const got = try source.readAt(at, &xing);
    if (got < 12 or !(std.mem.eql(u8, xing[0..4], "Xing") or std.mem.eql(u8, xing[0..4], "Info"))) return error.Incomplete;
    const flags = std.mem.readInt(u32, xing[4..8], .big);
    if (flags & 1 == 0) return error.Incomplete;
    const count = std.mem.readInt(u32, xing[8..12], .big);
    // past the fields it has, the LAME tag: the delay and the padding in twelve bits each,
    // 21 bytes in
    var p: usize = 12;
    if (flags & 2 != 0) p += 4;
    if (flags & 4 != 0) p += 100;
    if (flags & 8 != 0) p += 4;
    var delay: u32 = 0;
    var padding: u32 = 0;
    if (got >= p + 24 and std.mem.eql(u8, xing[p..][0..4], "LAME")) {
        const d = xing[p + 21 ..][0..3];
        delay = @as(u32, d[0]) << 4 | d[1] >> 4;
        padding = @as(u32, d[1] & 0x0F) << 8 | d[2];
    }
    const total = @as(u64, count) * header.samples;
    if (total <= delay + padding) return error.Empty;
    const frames = total - delay - padding;
    if (frames > std.math.maxInt(u32)) return error.TooLong;
    return .{ .audio_offset = offset + header.bytes, .frames = @intCast(frames), .rate = header.rate, .skip = delay + decoder_delay };
}

/// minimp3's own two structs, as minimp3.h has them.
const FrameInfo = extern struct {
    frame_bytes: c_int,
    frame_offset: c_int,
    channels: c_int,
    hz: c_int,
    layer: c_int,
    bitrate_kbps: c_int,
};

const State = extern struct {
    mdct_overlap: [2][9 * 32]f32,
    qmf_state: [15 * 2 * 32]f32,
    reserv: c_int,
    free_format_bytes: c_int,
    header: [4]u8,
    reserv_buf: [511]u8,
};

extern fn mp3dec_init(dec: *State) void;
extern fn mp3dec_decode_frame(dec: *State, mp3: [*]const u8, mp3_bytes: c_int, pcm: [*]f32, info: *FrameInfo) c_int;

/// One file's decoding, from its first frame of audio.
pub const Decoder = struct {
    state: State = undefined,
    /// The last frame's samples, interleaved, each between -1 and 1 or a little beyond.
    pcm: [2 * max_frame_samples]f32 = undefined,

    pub fn init(self: *Decoder) void {
        mp3dec_init(&self.state);
    }

    pub const Frame = struct {
        /// Samples a channel in `pcm`; 0 for bytes passed over that held no frame.
        samples: u32,
        /// One channel, or two.
        channels: u32,
        /// The bytes it took.
        bytes: usize,
    };

    /// The frame at the start of `bytes`. Null when they do not hold a whole frame: more of
    /// the file is needed, or, `at_end` (no more of the file will come), there is none.
    /// minimp3 passes over bytes that hold no whole frame as if they were no audio, so short
    /// of the file's end it is given a frame only when the whole of it has arrived, and bytes
    /// that are no frame only when enough have arrived to tell.
    pub fn frame(self: *Decoder, bytes: []const u8, at_end: bool) ?Frame {
        if (!at_end) {
            if (bytes.len < 4) return null;
            if (frameHeader(bytes[0..4])) |h| {
                if (bytes.len < h.bytes) return null;
            } else if (bytes.len < 2 * max_frame_bytes) return null;
        }
        var info: FrameInfo = undefined;
        const n = mp3dec_decode_frame(&self.state, bytes.ptr, @intCast(@min(bytes.len, std.math.maxInt(c_int))), &self.pcm, &info);
        if (info.frame_bytes <= 0) return null;
        return .{ .samples = @intCast(n), .channels = @intCast(@max(info.channels, 1)), .bytes = @intCast(info.frame_bytes) };
    }
};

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

/// A frame of MPEG-1 Layer III at 44,100 Hz and 128 kbit/s, two channels, that holds
/// nothing: its side information and its data all zero, which decodes to silence. 417 bytes.
fn silentFrame(out: []u8) []const u8 {
    const frame = out[0..417];
    @memset(frame, 0);
    // the sync, MPEG-1, Layer III, no check; 128 kbit/s, 44,100 Hz, no padding; stereo
    frame[0..4].* = .{ 0xFF, 0xFB, 0x90, 0x00 };
    return frame;
}

/// An MP3 of `count` silent frames after the encoder's tag frame, its Info tag saying so and
/// its LAME tag the delay and padding given; after an ID3v2 tag of `id3` bytes when not 0.
fn silentMp3(buf: []u8, count: u32, delay: u12, padding: u12, id3: u32) []const u8 {
    var at: usize = 0;
    if (id3 != 0) {
        @memcpy(buf[0..5], "ID3\x04\x00");
        buf[5] = 0;
        buf[6] = @intCast(id3 >> 21 & 0x7F);
        buf[7] = @intCast(id3 >> 14 & 0x7F);
        buf[8] = @intCast(id3 >> 7 & 0x7F);
        buf[9] = @intCast(id3 & 0x7F);
        @memset(buf[10..][0..id3], 0);
        at = 10 + id3;
    }
    const tag_frame = buf[at..][0..417];
    _ = silentFrame(tag_frame);
    // after the header (4) and the side information (32): "Info", the frames flag, the count
    @memcpy(tag_frame[36..40], "Info");
    std.mem.writeInt(u32, tag_frame[40..44], 1, .big);
    std.mem.writeInt(u32, tag_frame[44..48], count, .big);
    // the LAME tag: its name, and 21 bytes in, the delay and the padding
    @memcpy(tag_frame[48..57], "LAME3.100");
    tag_frame[48 + 21] = @intCast(delay >> 4);
    tag_frame[48 + 22] = @intCast((@as(u16, delay) & 0x0F) << 4 | padding >> 8);
    tag_frame[48 + 23] = @intCast(padding & 0xFF);
    at += 417;
    for (0..count) |_| {
        _ = silentFrame(buf[at..]);
        at += 417;
    }
    return buf[0..at];
}

test "the header: where the audio begins, past an ID3v2 tag and the encoder's frame; the length the tags say, less the encoder's delay and padding" {
    var buf: [40 * 417 + 64]u8 = undefined;
    const plain = try parse(Bytes{ .bytes = silentMp3(&buf, 20, 576, 1000, 0) });
    try testing.expectEqual(Info{ .audio_offset = 417, .frames = 20 * 1152 - 576 - 1000, .rate = 44_100, .skip = 576 + 529 }, plain);
    const tagged = try parse(Bytes{ .bytes = silentMp3(&buf, 20, 576, 1000, 40) });
    try testing.expectEqual(@as(u64, 10 + 40 + 417), tagged.audio_offset);
}

test "what is not taken is refused by name: no frame, no tag saying its length, nothing in it" {
    var buf: [40 * 417 + 64]u8 = undefined;
    try testing.expectError(error.NotMp3, parse(Bytes{ .bytes = "RIFF\x00\x00\x00\x00WAVE" }));
    // a frame and no Info tag in it
    var bare: [3 * 417]u8 = undefined;
    _ = silentFrame(bare[0..]);
    _ = silentFrame(bare[417..]);
    _ = silentFrame(bare[834..]);
    try testing.expectError(error.Incomplete, parse(Bytes{ .bytes = &bare }));
    // a tag that says no more frames than its delay and padding
    try testing.expectError(error.Empty, parse(Bytes{ .bytes = silentMp3(&buf, 1, 576, 576, 0) }));
}

test "frames decoded one after another: silence decodes to silence, 1,152 samples a channel, and bytes short of a frame ask for more" {
    var buf: [40 * 417 + 64]u8 = undefined;
    const file = silentMp3(&buf, 20, 576, 1000, 0);
    var d: Decoder = .{};
    d.init();
    var at: usize = 417;
    var decoded: u32 = 0;
    while (at < file.len) {
        const f = d.frame(file[at..], true) orelse break;
        at += f.bytes;
        decoded += f.samples;
        for (d.pcm[0 .. 2 * f.samples]) |s| try testing.expectEqual(@as(f32, 0), s);
    }
    try testing.expectEqual(@as(u32, 20 * 1152), decoded);
    // half a frame: not a whole one
    var e: Decoder = .{};
    e.init();
    try testing.expectEqual(@as(?Decoder.Frame, null), e.frame(file[417..][0..200], false));
    // and a frame and a half: the whole frame, and then a wait for the rest
    const first = e.frame(file[417..][0..600], false).?;
    try testing.expectEqual(@as(usize, 417), first.bytes);
    try testing.expectEqual(@as(?Decoder.Frame, null), e.frame(file[417 + 417 ..][0..183], false));
}
