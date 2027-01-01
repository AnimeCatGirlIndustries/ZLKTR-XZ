//! The audio files the drive's machine tests make: a tone that says where it is, as a WAV, an
//! AIFF and a FLAC of any length, and an MP3, each written a field at a time, so that no
//! case needs an encoder or a file kept.
const std = @import("std");
const deck = @import("deck");
const far = @import("far");
const bench = @import("bench.zig");

/// The left channel's sample of frame `i` of the test's tone, and the right's its
/// negative: a saw that says where it is, never full scale.
pub fn sampleOf(i: usize) i16 {
    return @intCast(@as(i32, @intCast(i % 20_000)) - 10_000);
}

/// The 44 bytes before a 16-bit stereo WAV's audio, a field at a time.
fn wavHeader(buf: *[wav_header]u8, rate: u32, frames: u32) void {
    @memcpy(buf[0..4], "RIFF");
    std.mem.writeInt(u32, buf[4..8], 36 + frames * 4, .little);
    @memcpy(buf[8..16], "WAVEfmt ");
    std.mem.writeInt(u32, buf[16..20], 16, .little);
    // integer PCM, two channels
    std.mem.writeInt(u16, buf[20..22], 1, .little);
    std.mem.writeInt(u16, buf[22..24], 2, .little);
    std.mem.writeInt(u32, buf[24..28], rate, .little);
    std.mem.writeInt(u32, buf[28..32], rate * 4, .little);
    std.mem.writeInt(u16, buf[32..34], 4, .little);
    std.mem.writeInt(u16, buf[34..36], 16, .little);
    @memcpy(buf[36..40], "data");
    std.mem.writeInt(u32, buf[40..44], frames * 4, .little);
}

pub const wav_header = 44;

pub fn wavBytes(frames: u32) usize {
    return wav_header + frames * 4;
}

/// A 16-bit stereo WAV at `rate` whose frame i is (sampleOf(i), -sampleOf(i)).
pub fn makeWav(buf: []u8, rate: u32, frames: u32) []const u8 {
    wavHeader(buf[0..wav_header], rate, frames);
    for (0..frames) |i| {
        std.mem.writeInt(i16, buf[wav_header + i * 4 ..][0..2], sampleOf(i), .little);
        std.mem.writeInt(i16, buf[wav_header + 2 + i * 4 ..][0..2], -sampleOf(i), .little);
    }
    return buf[0..wavBytes(frames)];
}

/// A 16-bit stereo WAV at the arena's rate of the tone `far.tone.heard` is found by: `hertz`,
/// a whole number of hundreds, so that a hundredth of a second has whole cycles of it.
pub fn makeTone(buf: []u8, hertz: u32, frames: u32) []const u8 {
    const rate = deck.config.arena.rate;
    std.debug.assert(hertz % 100 == 0);
    wavHeader(buf[0..wav_header], rate, frames);
    var cycle: [rate / 100]i16 = undefined;
    for (&cycle, 0..) |*s, n| s.* = @intFromFloat(@round(far.tone.level / 256 * @sin(2 * std.math.pi * @as(f64, @floatFromInt(hertz * n)) / rate)));
    for (0..frames) |i| {
        std.mem.writeInt(i16, buf[wav_header + i * 4 ..][0..2], cycle[i % cycle.len], .little);
        std.mem.writeInt(i16, buf[wav_header + 2 + i * 4 ..][0..2], cycle[i % cycle.len], .little);
    }
    return buf[0..wavBytes(frames)];
}

/// A 16-bit stereo AIFF at `rate` whose frame i is (sampleOf(i), -sampleOf(i)), big endian:
/// its header a field at a time (the rate as an 80-bit extended number), then its frames.
pub fn makeAiff(buf: []u8, rate: u32, frames: u32) []const u8 {
    @memcpy(buf[0..4], "FORM");
    std.mem.writeInt(u32, buf[4..8], 4 + 26 + 16 + frames * 4, .big);
    @memcpy(buf[8..12], "AIFF");
    @memcpy(buf[12..16], "COMM");
    std.mem.writeInt(u32, buf[16..20], 18, .big);
    std.mem.writeInt(u16, buf[20..22], 2, .big);
    std.mem.writeInt(u32, buf[22..26], frames, .big);
    std.mem.writeInt(u16, buf[26..28], 16, .big);
    const top: u6 = @intCast(31 - @clz(rate));
    std.mem.writeInt(u16, buf[28..30], @as(u16, 16383) + top, .big);
    std.mem.writeInt(u64, buf[30..38], @as(u64, rate) << (63 - top), .big);
    @memcpy(buf[38..42], "SSND");
    std.mem.writeInt(u32, buf[42..46], 8 + frames * 4, .big);
    std.mem.writeInt(u32, buf[46..50], 0, .big);
    std.mem.writeInt(u32, buf[50..54], 0, .big);
    for (0..frames) |i| {
        std.mem.writeInt(i16, buf[54 + i * 4 ..][0..2], sampleOf(i), .big);
        std.mem.writeInt(i16, buf[56 + i * 4 ..][0..2], -sampleOf(i), .big);
    }
    return buf[0 .. 54 + frames * 4];
}

/// A 16-bit stereo FLAC at 44,100 Hz whose frame i is (sampleOf(i), -sampleOf(i)): the
/// "fLaC" mark and its stream's facts, then, when `padding` is not 0, a padding block of
/// that many bytes as the last before the audio; then frames of 4,000 samples each channel
/// written as they are (FLAC's verbatim subframes), each frame with its header's check and
/// its own. 4,000 and not the page's 4,096, so a page's frames lie across two of the file's
/// and what was decoded past one page is kept for the next. Written here so the case is
/// about the loader's way through a compressed file, not about an encoder; the decoder's
/// reading of the reference encoder's output is `codec-encoded`'s.
pub fn makeFlac(buf: []u8, frames: u32, padding: u24) []const u8 {
    const block = 4000;
    @memcpy(buf[0..4], "fLaC");
    // the stream's facts, 34 bytes: the last metadata block unless padding follows
    buf[4] = if (padding == 0) 0x80 else 0x00;
    std.mem.writeInt(u24, buf[5..8], 34, .big);
    std.mem.writeInt(u16, buf[8..10], block, .big);
    std.mem.writeInt(u16, buf[10..12], block, .big);
    std.mem.writeInt(u24, buf[12..15], 0, .big);
    std.mem.writeInt(u24, buf[15..18], 0, .big);
    // the rate (20 bits), the channels less one (3), the bits less one (5), the frames (36)
    std.mem.writeInt(u64, buf[18..26], (@as(u64, 44_100) << 44) | (@as(u64, 1) << 41) | (@as(u64, 15) << 36) | frames, .big);
    @memset(buf[26..42], 0);
    var at: usize = 42;
    if (padding != 0) {
        // the last metadata block: padding (1), its bytes all 0
        buf[at] = 0x81;
        std.mem.writeInt(u24, buf[at + 1 ..][0..3], padding, .big);
        @memset(buf[at + 4 ..][0..padding], 0);
        at += 4 + @as(usize, padding);
    }
    var first: u32 = 0;
    var number: u32 = 0;
    while (first < frames) : ({
        first += block;
        number += 1;
    }) {
        const n = @min(block, frames - first);
        const start = at;
        // the sync code and a fixed block size; the size given at the header's end (7), the
        // rate the stream's (0); independent channels (1), 16 bits (4)
        buf[at] = 0xFF;
        buf[at + 1] = 0xF8;
        buf[at + 2] = 0x70;
        buf[at + 3] = 0x18;
        at += 4;
        // the frame's number, as UTF-8 writes a character
        if (number < 0x80) {
            buf[at] = @intCast(number);
            at += 1;
        } else {
            buf[at] = @intCast(0xC0 | (number >> 6));
            buf[at + 1] = @intCast(0x80 | (number & 0x3F));
            at += 2;
        }
        std.mem.writeInt(u16, buf[at..][0..2], @intCast(n - 1), .big);
        at += 2;
        buf[at] = bench.crc8(buf[start..at]);
        at += 1;
        for (0..2) |ch| {
            // a verbatim subframe, no wasted bits
            buf[at] = 0x02;
            at += 1;
            for (0..n) |i| {
                const s = sampleOf(first + i);
                std.mem.writeInt(i16, buf[at..][0..2], if (ch == 0) s else -s, .big);
                at += 2;
            }
        }
        std.mem.writeInt(u16, buf[at..][0..2], bench.crc16(buf[start..at]), .big);
        at += 2;
    }
    return buf[0..at];
}

/// An MP3 of `count` silent frames (MPEG-1 Layer III, 44,100 Hz, 128 kbit/s, stereo, 417
/// bytes each: side information and data all zero) after the encoder's frame, whose Info
/// tag says how many follow and whose LAME tag the delay and padding given. Written here, as
/// the FLAC is, for the loader's way through one; the decoding of the reference encoder's is
/// `codec-encoded`'s.
pub fn makeMp3(buf: []u8, count: u32, delay: u12, padding: u12) []const u8 {
    const frame_bytes = 417;
    for (0..count + 1) |f| {
        const frame = buf[f * frame_bytes ..][0..frame_bytes];
        @memset(frame, 0);
        frame[0..4].* = .{ 0xFF, 0xFB, 0x90, 0x00 };
    }
    // the encoder's frame: after its header (4) and side information (32), "Info", the flag
    // that the frames' count follows, the count; then the LAME tag, 21 bytes into which are
    // the delay and the padding in twelve bits each
    @memcpy(buf[36..40], "Info");
    std.mem.writeInt(u32, buf[40..44], 1, .big);
    std.mem.writeInt(u32, buf[44..48], count, .big);
    @memcpy(buf[48..57], "LAME3.100");
    buf[48 + 21] = @intCast(delay >> 4);
    buf[48 + 22] = @intCast((@as(u16, delay) & 0x0F) << 4 | padding >> 8);
    buf[48 + 23] = @intCast(padding & 0xFF);
    return buf[0 .. (count + 1) * frame_bytes];
}

/// An MP3 of MPEG-2 at 22,050 Hz and 64 kbit/s, two channels, `count` silent frames after
/// the encoder's tag frame, as `makeMp3`: 576 samples a frame, 208 bytes, 17 of side
/// information.
pub fn makeMpeg2(buf: []u8, count: u32, delay: u12, padding: u12) []const u8 {
    const frame_bytes = 208;
    for (0..count + 1) |f| {
        const frame = buf[f * frame_bytes ..][0..frame_bytes];
        @memset(frame, 0);
        frame[0..4].* = .{ 0xFF, 0xF3, 0x80, 0x00 };
    }
    const tag = 4 + 17;
    @memcpy(buf[tag..][0..4], "Info");
    std.mem.writeInt(u32, buf[tag + 4 ..][0..4], 1, .big);
    std.mem.writeInt(u32, buf[tag + 8 ..][0..4], count, .big);
    @memcpy(buf[tag + 12 ..][0..9], "LAME3.100");
    buf[tag + 12 + 21] = @intCast(delay >> 4);
    buf[tag + 12 + 22] = @intCast((@as(u16, delay) & 0x0F) << 4 | padding >> 8);
    buf[tag + 12 + 23] = @intCast(padding & 0xFF);
    return buf[0 .. (count + 1) * frame_bytes];
}

/// An MP3 as `makeMp3`'s, heard: every frame holds its own notes, 360 lines of one step each
/// in both granules of both channels, their signs from the frame's number.
pub fn makeHeardMp3(buf: []u8, count: u32, delay: u12, padding: u12) []const u8 {
    const mp3 = makeMp3(buf, count, delay, padding);
    const frame_bytes = 417;
    // a granule's channel: this many bytes of its lines, a byte each four
    const lines_bytes = 90;
    for (1..count + 1) |f| {
        const frame = buf[f * frame_bytes ..][0..frame_bytes];
        // the side information after the header: 20 bits of nothing (no bytes of the frame
        // before, no scale factors shared), then 59 bits for each granule's channel: its
        // bits (12), no pairs of big values (9), its gain, 2^-8 a step (8), and 30 bits
        // that are 0 but for the last, which names the table of fours
        const side = frame[4..36];
        for (0..4) |part| {
            const at = 20 + part * 59;
            putBits(side, at, 12, lines_bytes * 8);
            putBits(side, at + 21, 8, 210 - 4 * 8);
            putBits(side, at + 58, 1, 1);
        }
        // a byte: four lines of one step (the table's code 0000), then their four signs
        for (frame[36..][0 .. 4 * lines_bytes], 0..) |*lines, i| lines.* = @truncate((f *% 2_654_435_761 +% i *% 40_503) >> 9 & 0x0F);
    }
    return mp3;
}

/// `value` in the `count` bits of `bytes` from bit `at`, the first bit a byte's highest.
fn putBits(bytes: []u8, at: usize, count: u5, value: u32) void {
    for (0..count) |i| {
        const bit: u8 = @intCast(value >> @intCast(count - 1 - i) & 1);
        bytes[(at + i) / 8] |= bit << @intCast(7 - (at + i) % 8);
    }
}

/// How far into the tone `makeOther`'s file begins: another sample at every frame.
pub const other_from = 5_000;

/// A 16-bit stereo WAV as `makeWav`'s, whose frame i is the tone's `other_from` later.
pub fn makeOther(buf: []u8, frames: u32) []const u8 {
    const made = makeWav(buf, 44_100, frames);
    for (0..frames) |i| {
        std.mem.writeInt(i16, buf[wav_header + i * 4 ..][0..2], sampleOf(i + other_from), .little);
        std.mem.writeInt(i16, buf[wav_header + 2 + i * 4 ..][0..2], -sampleOf(i + other_from), .little);
    }
    return made;
}
