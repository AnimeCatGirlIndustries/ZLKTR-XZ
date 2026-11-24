//! The containers the loader takes: each a file's header read through a source that gives
//! bytes at an offset, giving where its audio is and what it is; and its frames out of its
//! bytes, the same for every one. This file is the map, one line a file, and the one
//! choice among them: by a file's first four bytes.
//!
//!   pcm   what every container holds: integer PCM, stereo, 16 or 24 bits; its frames out of its bytes
//!   wav   a RIFF/WAVE file
//!   aiff  a FORM/AIFF or AIFF-C file, uncompressed
//!   flac  a FLAC file: its header, and a frame decoded
//!   mp3   an MP3 file (MPEG Layer III): its header, and its frames decoded by the vendored minimp3
//!   picture  a JPEG embedded in any of them, found as the file is read
const std = @import("std");
const core = @import("zlktr_core");

pub const pcm = @import("pcm.zig");
pub const wav = @import("wav.zig");
pub const aiff = @import("aiff.zig");
pub const flac = @import("flac.zig");
pub const mp3 = @import("mp3.zig");
pub const picture = @import("picture.zig");

/// What a file's header says: its samples as they lie (a WAV's, an AIFF's), where a run of
/// frames is found by arithmetic; or a FLAC's or an MP3's, which are decoded in order.
pub const Header = union(enum) {
    pcm: pcm.Info,
    flac: flac.Info,
    mp3: mp3.Info,

    /// Frames of audio, of the file's own rate.
    pub fn frames(header: Header) u32 {
        return switch (header) {
            inline else => |info| info.frames,
        };
    }

    pub fn rate(header: Header) u32 {
        return switch (header) {
            inline else => |info| info.rate,
        };
    }

    /// Bits a sample as the file holds them; none for a file whose samples are made by its
    /// decoder (an MP3's).
    pub fn bits(header: Header) ?u8 {
        return switch (header) {
            .pcm => |info| if (info.depth == .s16) 16 else 24,
            .flac => |info| info.bits(),
            .mp3 => null,
        };
    }
};

pub const Error = wav.Error || aiff.Error || flac.Error || mp3.Error || error{
    /// None of the containers taken.
    UnknownFormat,
};

/// Read a file's header through `source`, by the container its first four bytes name.
pub fn parse(source: anytype) Error!Header {
    var magic: [4]u8 = undefined;
    if (try source.readAt(0, &magic) != magic.len) return error.UnknownFormat;
    if (std.mem.eql(u8, &magic, "RIFF")) return .{ .pcm = try wav.parse(source) };
    if (std.mem.eql(u8, &magic, "FORM")) return .{ .pcm = try aiff.parse(source) };
    if (std.mem.eql(u8, &magic, "fLaC")) return .{ .flac = try flac.parse(source) };
    // an ID3v2 tag, or a frame's sync at the file's start
    if (std.mem.eql(u8, magic[0..3], "ID3") or (magic[0] == 0xFF and magic[1] & 0xE0 == 0xE0)) return .{ .mp3 = try mp3.parse(source) };
    return error.UnknownFormat;
}

/// The refusal a header's fault is, in the one set every program shares.
pub fn refusal(e: Error) core.Refusal {
    return switch (e) {
        error.UnknownFormat => .unknown_format,
        error.NotWav => .not_wav,
        error.NotAiff => .not_aiff,
        error.NotFlac => .not_flac,
        // the shared set has no word for an MP3 that is not one
        error.NotMp3 => .unknown_format,
        error.UnsupportedBlock => .unsupported_block,
        error.Incomplete => .incomplete,
        error.UnsupportedEncoding => .unsupported_encoding,
        error.UnsupportedChannels => .unsupported_channels,
        error.UnsupportedDepth => .unsupported_depth,
        error.UnsupportedRate => .unsupported_rate,
        error.Empty => .empty,
        error.TooLong => .too_long,
        error.ReadFailed => .read_failed,
    };
}

const testing = std.testing;

const Bytes = struct {
    bytes: []const u8,

    pub fn readAt(self: Bytes, offset: u64, buffer: []u8) error{ReadFailed}!usize {
        if (offset >= self.bytes.len) return 0;
        const n = @min(buffer.len, self.bytes.len - @as(usize, @intCast(offset)));
        @memcpy(buffer[0..n], self.bytes[@intCast(offset)..][0..n]);
        return n;
    }
};

test "a file is read by the container its first four bytes name, and one of none taken is refused" {
    try testing.expectError(error.NotWav, parse(Bytes{ .bytes = "RIFF\x00\x00\x00\x00AVI " }));
    try testing.expectError(error.NotAiff, parse(Bytes{ .bytes = "FORM\x00\x00\x00\x008SVX" }));
    try testing.expectError(error.NotFlac, parse(Bytes{ .bytes = "fLaC\x00\x00\x00\x22" }));
    try testing.expectError(error.UnknownFormat, parse(Bytes{ .bytes = "OggS" }));
    try testing.expectError(error.UnknownFormat, parse(Bytes{ .bytes = "ID3" }));
}

test "each fault is a refusal of the shared set" {
    try testing.expectEqual(core.Refusal.not_wav, refusal(error.NotWav));
    try testing.expectEqual(core.Refusal.not_aiff, refusal(error.NotAiff));
    try testing.expectEqual(core.Refusal.not_flac, refusal(error.NotFlac));
    try testing.expectEqual(core.Refusal.unsupported_block, refusal(error.UnsupportedBlock));
    try testing.expectEqual(core.Refusal.unknown_format, refusal(error.UnknownFormat));
    try testing.expectEqual(core.Refusal.unsupported_rate, refusal(error.UnsupportedRate));
    try testing.expectEqual(core.Refusal.read_failed, refusal(error.ReadFailed));
}

test {
    _ = pcm;
    _ = wav;
    _ = aiff;
    _ = flac;
    _ = mp3;
    _ = picture;
}
