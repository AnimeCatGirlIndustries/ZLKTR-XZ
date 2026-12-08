//! MP3 (MPEG Layer III): its frames decoded one after another by the vendored minimp3
//! (vendor/minimp3/), which this file alone calls. A frame is decoded from bytes its caller
//! holds, into this decoder's own buffer of samples. The file's header (its length, where its
//! audio begins, the delay to pass over) is zlktr-core's (`core.audio.mp3`), and so is a
//! frame header's length, which says when a whole frame has arrived.
const std = @import("std");
const core = @import("zlktr_core");

const frameHeader = core.audio.mp3.frameHeader;
const max_frame_samples = core.audio.mp3.max_frame_samples;
const max_frame_bytes = core.audio.mp3.max_frame_bytes;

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
        /// Samples a channel in `pcm`; 0 for bytes passed over that held no frame. A frame
        /// found whose bit reservoir is not whole (the first frames after a decoding begins
        /// mid-file) is silence of its length, so frames are counted as from the start.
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
        // what minimp3 sets of it says what it found: `channels` only for a frame
        var info = std.mem.zeroes(FrameInfo);
        const n = mp3dec_decode_frame(&self.state, bytes.ptr, @intCast(@min(bytes.len, std.math.maxInt(c_int))), &self.pcm, &info);
        if (info.frame_bytes <= 0) return null;
        const channels: u32 = @intCast(@max(info.channels, 1));
        if (n == 0 and info.channels != 0) {
            // a frame, not made: its samples are silence
            const offset: usize = @intCast(info.frame_offset);
            const header = frameHeader(bytes[offset..][0..4]) orelse return .{ .samples = 0, .channels = channels, .bytes = @intCast(info.frame_bytes) };
            @memset(self.pcm[0 .. header.samples * channels], 0);
            return .{ .samples = header.samples, .channels = channels, .bytes = @intCast(info.frame_bytes) };
        }
        return .{ .samples = @intCast(n), .channels = channels, .bytes = @intCast(info.frame_bytes) };
    }
};

const testing = std.testing;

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

test "a frame whose bit reservoir is not whole, as at a decoding begun mid-file, is silence of a frame's length" {
    var buf: [8 * 417]u8 = undefined;
    for (0..8) |i| _ = silentFrame(buf[i * 417 ..]);
    // the first frame's data begins 32 bytes back, in frames this decoding never had: its
    // side information's first nine bits
    buf[4] = 0x10;
    var d: Decoder = .{};
    d.init();
    @memset(&d.pcm, 1);
    const first = d.frame(&buf, true).?;
    try testing.expectEqual(@as(u32, 1152), first.samples);
    try testing.expectEqual(@as(usize, 417), first.bytes);
    for (d.pcm[0 .. 2 * first.samples]) |s| try testing.expectEqual(@as(f32, 0), s);
    // the next, whose data is its own, is made as any
    const second = d.frame(buf[417..], true).?;
    try testing.expectEqual(@as(u32, 1152), second.samples);
}
