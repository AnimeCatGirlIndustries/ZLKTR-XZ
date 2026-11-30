//! The decoders against the reference encoders' own output: each named tone (tools/tones.zig)
//! as the pinned encoders made it (zbuild/encoded.zig), decoded from its first frame to its
//! last, and every sample of both channels compared with the tone's own. A FLAC is lossless:
//! every sample is the same. An MP3 is not: its length is the tone's exactly (the encoder's
//! delay and padding taken off, as the loader takes them), every sample within
//! `mp3_band` of the tone's, which a start misplaced by one sample would break, and each
//! channel's pitch, counted from its rising crossings of zero, within `pitch_band_hz`. Run by `zig build test`, in the tests' container, given the
//! directory the encoders wrote into; never on the emulator (the decoders are pure; their
//! 32-bit build is shown by the drive area's load of a FLAC).
//!
//!   codec-encoded DIRECTORY
//!
//! Status 0, and nothing said, when every file decoded to its tone (a build prints what a
//! step says beside its command, as if it had failed); 1 when one did not, or was not there,
//! with the line that names it; 2 when not given the directory. It never passes over a file.
const std = @import("std");
const codec = @import("codec");
const core = @import("zlktr_core");
const tones = @import("tones");

/// A frame's samples, too large for a stack.
var block: codec.flac.Block = undefined;
var decoder: codec.mp3.Decoder = .{};

/// How far a decoded MP3's sample may be from the tone's, a part of full scale: the 192
/// kbit/s encoder's error on these sines, with room (what the encoder at that rate leaves
/// of a steady tone is far under it; a sample's misplacement by one at 1 kHz is about 7%).
const mp3_band = 0.02;
/// How far a decoded MP3's pitch may be from the tone's, in hertz, counted over the track
/// away from its first and last frame.
const pitch_band_hz = 1.0;

pub fn main(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(arena);
    if (args.len != 2) {
        std.debug.print("codec-encoded: run as: codec-encoded DIRECTORY, the reference encoders' files (zbuild/encoded.zig)\n", .{});
        return 2;
    }
    var dir = std.Io.Dir.cwd().openDir(io, args[1], .{}) catch |e| {
        std.debug.print("codec-encoded: the encoders' directory {s} cannot be opened ({t}): nothing is checked, and that is a failure\n", .{ args[1], e });
        return 1;
    };
    defer dir.close(io);
    for (tones.all) |tone| {
        for (tone.flac) |setting| {
            const name = try std.fmt.allocPrint(arena, "{s}{s}.flac", .{ tone.name, setting });
            const bytes = dir.readFileAlloc(io, name, arena, .unlimited) catch |e| {
                std.debug.print("codec-encoded: {s} is not there ({t})\n", .{ name, e });
                return 1;
            };
            if (!flac(name, bytes, tone)) return 1;
        }
        for (tone.mp3) |m| {
            const name = try std.fmt.allocPrint(arena, "{s}-{s}.mp3", .{ tone.name, m.tag });
            const bytes = dir.readFileAlloc(io, name, arena, .unlimited) catch |e| {
                std.debug.print("codec-encoded: {s} is not there ({t})\n", .{ name, e });
                return 1;
            };
            if (!(try mp3(arena, name, bytes, tone))) return 1;
        }
    }
    return 0;
}

/// A file in memory, for the header's reader.
const Bytes = struct {
    bytes: []const u8,

    pub fn readAt(self: Bytes, offset: u64, buffer: []u8) error{ReadFailed}!usize {
        if (offset >= self.bytes.len) return 0;
        const n = @min(buffer.len, self.bytes.len - @as(usize, @intCast(offset)));
        @memcpy(buffer[0..n], self.bytes[@intCast(offset)..][0..n]);
        return n;
    }
};

/// A FLAC decoded whole: its header as the tone is, and every sample the tone's. False,
/// with the line that says where, when anything is not.
fn flac(name: []const u8, bytes: []const u8, tone: tones.Tone) bool {
    const header = core.audio.parse(Bytes{ .bytes = bytes }) catch |e| {
        std.debug.print("codec-encoded: {s}: its header is refused ({t})\n", .{ name, e });
        return false;
    };
    const info = switch (header) {
        .flac => |f| f,
        .pcm, .mp3 => {
            std.debug.print("codec-encoded: {s}: read as {t}, not as FLAC\n", .{ name, std.meta.activeTag(header) });
            return false;
        },
    };
    if (info.frames != tone.frames or info.rate != tone.rate or info.bits() != tone.bits) {
        std.debug.print("codec-encoded: {s}: its header says {d} frames at {d} Hz, {d} bits; the tone is {d} at {d}, {d}\n", .{ name, info.frames, info.rate, info.bits(), tone.frames, tone.rate, tone.bits });
        return false;
    }
    var at: usize = @intCast(info.audio_offset);
    var next: u64 = 0;
    while (next < info.frames) {
        const frame = codec.flac.decode(&info, bytes[at..], &block) catch |e| {
            std.debug.print("codec-encoded: {s}: the frame at byte {d}, frame {d} of the track, does not decode ({t})\n", .{ name, at, next, e });
            return false;
        };
        if (frame.first != next) {
            std.debug.print("codec-encoded: {s}: the frame at byte {d} says it starts at frame {d}, where {d} was next\n", .{ name, at, frame.first, next });
            return false;
        }
        for (0..frame.samples) |i| {
            const n: u32 = @intCast(next + i);
            for (0..2) |ch| {
                const want = tones.sample(tone, @intCast(ch), n);
                if (block[ch][i] != want) {
                    std.debug.print("codec-encoded: {s}: frame {d}, channel {d}: {d}, where the tone is {d}\n", .{ name, n, ch, block[ch][i], want });
                    return false;
                }
            }
        }
        next += frame.samples;
        at += frame.bytes;
    }
    return true;
}

/// An MP3 decoded whole, the encoder's delay passed over: its length the tone's, every
/// sample within `mp3_band` of the tone's, each channel's pitch within `pitch_band_hz`.
fn mp3(arena: std.mem.Allocator, name: []const u8, bytes: []const u8, tone: tones.Tone) !bool {
    const header = core.audio.parse(Bytes{ .bytes = bytes }) catch |e| {
        std.debug.print("codec-encoded: {s}: its header is refused ({t})\n", .{ name, e });
        return false;
    };
    const info = switch (header) {
        .mp3 => |m| m,
        .pcm, .flac => {
            std.debug.print("codec-encoded: {s}: read as {t}, not as MP3\n", .{ name, std.meta.activeTag(header) });
            return false;
        },
    };
    if (info.frames != tone.frames or info.rate != tone.rate) {
        std.debug.print("codec-encoded: {s}: its tags say {d} frames at {d} Hz; the tone is {d} at {d}\n", .{ name, info.frames, info.rate, tone.frames, tone.rate });
        return false;
    }
    const decoded = try arena.alloc([2]f32, info.frames);
    var have: u32 = 0;
    var skip = info.skip;
    var at: usize = @intCast(info.audio_offset);
    decoder.init();
    while (have < info.frames) {
        const frame = decoder.frame(bytes[at..], true) orelse break;
        at += frame.bytes;
        const skipped = @min(skip, frame.samples);
        skip -= skipped;
        for (skipped..frame.samples) |i| {
            if (have == info.frames) break;
            decoded[have] = .{ decoder.pcm[i * frame.channels], decoder.pcm[i * frame.channels + frame.channels - 1] };
            have += 1;
        }
    }
    if (have != info.frames) {
        std.debug.print("codec-encoded: {s}: {d} frames decoded, where its tags say {d}\n", .{ name, have, info.frames });
        return false;
    }
    const full: f32 = @floatFromInt((@as(i64, 1) << @intCast(tone.bits - 1)));
    // away from the first and the last frame, where the encoder's window meets silence
    const from = 1152;
    const to = info.frames - 1152;
    for (0..2) |ch| {
        var rising: u32 = 0;
        for (from..to) |i| {
            const n: u32 = @intCast(i);
            const want = @as(f32, @floatFromInt(tones.sample(tone, @intCast(ch), n))) / full;
            const got = decoded[i][ch];
            if (@abs(got - want) > mp3_band) {
                std.debug.print("codec-encoded: {s}: frame {d}, channel {d}: {d:.5}, where the tone is {d:.5}: more than {d} of full scale apart\n", .{ name, n, ch, got, want, mp3_band });
                return false;
            }
            if (i > from and decoded[i - 1][ch] < 0 and got >= 0) rising += 1;
        }
        const seconds = @as(f64, @floatFromInt(to - from)) / @as(f64, @floatFromInt(tone.rate));
        const hz = @as(f64, @floatFromInt(rising)) / seconds;
        const c = if (ch == 0) tone.left else tone.right;
        if (@abs(hz - @as(f64, @floatFromInt(c.hz))) > pitch_band_hz) {
            std.debug.print("codec-encoded: {s}: channel {d}'s pitch is {d:.2} Hz, where the tone's is {d}\n", .{ name, ch, hz, c.hz });
            return false;
        }
    }
    return true;
}
