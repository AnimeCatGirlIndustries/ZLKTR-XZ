//! The decoders against the reference encoders' own output: each named tone (tools/tones.zig)
//! as the pinned encoders made it (zbuild/encoded.zig), decoded from its first frame to its
//! last, and every sample of both channels compared with the tone's own. A FLAC is lossless:
//! every sample is the same. Run by `zig build test`, in the tests' container, given the
//! directory the encoders wrote into; never on the emulator (the decoders are pure; their
//! 32-bit build is shown by the drive area's load of a FLAC).
//!
//!   codec-encoded DIRECTORY
//!
//! Status 0 when every file decoded to its tone; 1 when one did not, or was not there, with
//! the line that names it; 2 when not given the directory. It never passes over a file.
const std = @import("std");
const codec = @import("codec");
const tones = @import("tones");

/// A frame's samples, too large for a stack.
var block: codec.flac.Block = undefined;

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
    var checked: u32 = 0;
    for (tones.all) |tone| {
        for (tone.flac) |setting| {
            const name = try std.fmt.allocPrint(arena, "{s}{s}.flac", .{ tone.name, setting });
            const bytes = dir.readFileAlloc(io, name, arena, .unlimited) catch |e| {
                std.debug.print("codec-encoded: {s} is not there ({t})\n", .{ name, e });
                return 1;
            };
            if (!flac(name, bytes, tone)) return 1;
            checked += 1;
        }
    }
    std.debug.print("codec-encoded: {d} files of the reference encoders, each decoded to its tone, every sample\n", .{checked});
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
    const header = codec.parse(Bytes{ .bytes = bytes }) catch |e| {
        std.debug.print("codec-encoded: {s}: its header is refused ({t})\n", .{ name, e });
        return false;
    };
    const info = switch (header) {
        .flac => |f| f,
        .pcm => {
            std.debug.print("codec-encoded: {s}: read as samples as they lie, not as FLAC\n", .{name});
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
