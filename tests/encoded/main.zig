//! The decoders against the reference encoders' own output: each named tone (tools/tones.zig)
//! as the pinned encoders made it (zbuild/encoded.zig), its frames had as the loader has
//! them (`disk.Decoding`, core's `audio.decoding`, each page's in turn as `disk.Convert`
//! names them, the whole file held), and every sample of both channels compared with the
//! tone's own. A FLAC is
//! lossless: every sample is the same, at 24-bit scale. An MP3 is not: its length is the
//! tone's exactly (the encoder's delay and padding taken off, as the loader takes them),
//! every sample within `mp3_band` of the tone's, which a start misplaced by one sample would
//! break, and each channel's pitch, counted from its rising crossings of zero, within
//! `pitch_band_hz`. Run by `zig build test`, in the tests' container, given the directory
//! the encoders wrote into; never on the emulator (the decoding is pure; its 32-bit build is
//! shown by the drive area's loads).
//!
//!   codec-encoded DIRECTORY
//!
//! Status 0, and nothing said, when every file decoded to its tone (a build prints what a
//! step says beside its command, as if it had failed); 1 when one did not, or was not there,
//! with the line that names it; 2 when not given the directory. It never passes over a file.
const std = @import("std");
const deck = @import("deck");
const core = @import("zlktr_core");
const tones = @import("tones");

const Arena = deck.arena.Deck;
const Convert = deck.disk.Convert;

/// The loader's decoding, too large for a stack.
var decoding: deck.disk.Decoding = .{};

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
            if (!(try flac(arena, name, bytes, tone))) return 1;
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

/// Every frame of a file at its own rate, had as the loader has them: each page of the track
/// in order, its frames as the arena's `Convert.needs` names them, from a window holding the whole file.
/// Then each page had again as a streamed lane's refill has it, from the resume point noted
/// as it was first made and a window from there on: the same frames, exactly. Null, with the
/// line that says where, when a page's frames are not had, a frame of the file is no page's,
/// or a page resumed is not the page.
fn throughLoader(arena: std.mem.Allocator, name: []const u8, bytes: []const u8, header: core.audio.Header) !?[]const [2]i32 {
    const frames: u32 = @intCast(header.frames());
    const out = try arena.alloc([2]i32, frames);
    var given = try std.DynamicBitSetUnmanaged.initEmpty(arena, frames);
    const length: u32 = @intCast(core.units.framesAt(header.frames(), header.rate(), deck.config.arena.rate));
    const pages = std.math.divCeil(u32, length, deck.arena.read.pageFrames(Arena)) catch unreachable;
    const window: core.audio.decoding.Window = .{ .bytes = bytes, .file_bytes = bytes.len, .read_end = true };
    const points = try arena.alloc(?core.audio.decoding.Point, pages);
    decoding.begin(header);
    for (0..pages) |p| {
        const needs = Convert.needs(@intCast(p), header.rate(), frames);
        const supplied = decoding.frames(header, window, needs, std.math.maxInt(u32));
        points[p] = decoding.noted;
        switch (supplied) {
            .ready => |got| for (got, needs.first..) |frame, n| {
                out[n] = frame;
                given.set(n);
            },
            .wait, .later => {
                std.debug.print("codec-encoded: {s}: page {d} waits for more of a file that is all there\n", .{ name, p });
                return null;
            },
            .lost => {
                if (decoding.failed) |failed| {
                    std.debug.print("codec-encoded: {s}: page {d}: the frame at byte {d} does not decode ({t})\n", .{ name, p, failed.at, failed.why });
                } else std.debug.print("codec-encoded: {s}: page {d}: the file ends before its frames\n", .{ name, p });
                return null;
            },
        }
    }
    for (0..frames) |n| if (!given.isSet(n)) {
        std.debug.print("codec-encoded: {s}: frame {d} of {d} is no page's\n", .{ name, n, frames });
        return null;
    };
    for (0..pages) |p| {
        const needs = Convert.needs(@intCast(p), header.rate(), frames);
        // a compressed file's page well into it resumes from a frame of its own, not the start
        if (header != .pcm and needs.first >= 32_768 and points[p] == null) {
            std.debug.print("codec-encoded: {s}: page {d}, from frame {d}, noted no point to resume from\n", .{ name, p, needs.first });
            return null;
        }
        decoding.resumeAt(header, points[p]);
        const from = decoding.keepFrom(header, needs);
        const resumed: core.audio.decoding.Window = .{ .bytes = bytes[@intCast(from)..], .base = from, .file_bytes = bytes.len, .read_end = true };
        const got = switch (decoding.frames(header, resumed, needs, std.math.maxInt(u32))) {
            .ready => |got| got,
            .wait, .later, .lost => {
                std.debug.print("codec-encoded: {s}: page {d} resumed from byte {d} is not had\n", .{ name, p, from });
                return null;
            },
        };
        for (got, needs.first..) |frame, n| if (!std.meta.eql(frame, out[n])) {
            std.debug.print("codec-encoded: {s}: page {d} resumed from byte {d}: frame {d} is {any}, where the first pass gave {any}\n", .{ name, p, from, n, frame, out[n] });
            return null;
        };
    }
    return out;
}

/// A FLAC through the loader's decoding: its header as the tone is, and every sample the
/// tone's at 24-bit scale. False, with the line that says where, when anything is not.
fn flac(arena: std.mem.Allocator, name: []const u8, bytes: []const u8, tone: tones.Tone) !bool {
    const header = core.audio.parse(core.audio.decoding.Window{ .bytes = bytes, .file_bytes = bytes.len, .read_end = true }, bytes.len) catch |e| {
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
    const decoded = try throughLoader(arena, name, bytes, header) orelse return false;
    // at 24-bit scale: a 16-bit sample times 256
    const scale: i32 = @as(i32, 1) << @intCast(24 - tone.bits);
    for (decoded, 0..) |frame, i| {
        const n: u32 = @intCast(i);
        for (0..2) |ch| {
            const want = tones.sample(tone, @intCast(ch), n) * scale;
            if (frame[ch] != want) {
                std.debug.print("codec-encoded: {s}: frame {d}, channel {d}: {d}, where the tone is {d} at 24-bit scale\n", .{ name, n, ch, frame[ch], want });
                return false;
            }
        }
    }
    return true;
}

/// An MP3 through the loader's decoding, the encoder's delay passed over: its length the
/// tone's, every sample within `mp3_band` of the tone's, each channel's pitch within
/// `pitch_band_hz`.
fn mp3(arena: std.mem.Allocator, name: []const u8, bytes: []const u8, tone: tones.Tone) !bool {
    const header = core.audio.parse(core.audio.decoding.Window{ .bytes = bytes, .file_bytes = bytes.len, .read_end = true }, bytes.len) catch |e| {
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
    const decoded = try throughLoader(arena, name, bytes, header) orelse return false;
    const tone_full: f32 = @floatFromInt((@as(i64, 1) << @intCast(tone.bits - 1)));
    const full = deck.core.audio.sample.full_scale;
    // away from the first and the last frame, where the encoder's window meets silence
    const from = 1152;
    const to = info.frames - 1152;
    for (0..2) |ch| {
        var rising: u32 = 0;
        var before: f32 = 0;
        for (from..to) |i| {
            const n: u32 = @intCast(i);
            const want = @as(f32, @floatFromInt(tones.sample(tone, @intCast(ch), n))) / tone_full;
            const got = @as(f32, @floatFromInt(decoded[i][ch])) / full;
            if (@abs(got - want) > mp3_band) {
                std.debug.print("codec-encoded: {s}: frame {d}, channel {d}: {d:.5}, where the tone is {d:.5}: more than {d} of full scale apart\n", .{ name, n, ch, got, want, mp3_band });
                return false;
            }
            if (i > from and before < 0 and got >= 0) rising += 1;
            before = got;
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
