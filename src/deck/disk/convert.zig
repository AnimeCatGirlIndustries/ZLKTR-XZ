//! How a page is made from a file's frames: which of the file's frames a page needs, and
//! the page made from them. The loader's two calls on the way from a file to the arena,
//! and all the arithmetic of rates there is: the loader fetches the frames `needs` names
//! and hands them to `make`.
//!
//! The arena holds one rate (`config.arena.rate`). A file at that rate is stored as it is.
//! A file at another is converted once, here, with the sinc engine's `resample` at a step
//! of the file's rate over the arena's (Colin, 2026-11-22: "we'll use the same engine, but
//! convert once on load"; docs/components/deck/notes/sinc-plan.md, "A file at another
//! rate"). Nothing after this knows a file had another rate.
//!
//! A page is made alone. The place in the file of every block of a page is worked from the
//! block's own frame number and the two rates by whole-number division, never by a sum
//! carried from the block before: so pages made in any order, on any day, are the same
//! pages, they meet exactly at their edges, and nothing drifts along a track.
//!
//! The disk thread's, not a deck's: a page converted is `page` frames of the kernel's
//! taps. Pure: no I/O, no allocation; its working memory is this call's stack, a block at
//! a time.
const std = @import("std");
const config = @import("../config.zig");
const sinc = @import("zlktr_core").sinc;
/// The resampler at the shape both programs play with (`zlktr_core.constants.sinc`).
const resample = sinc.Resampler(sinc.shape.shared);
const sample = @import("../arena/sample.zig");
const read = @import("../arena/read.zig");

const Position = sinc.position.Position;
const Step = sinc.position.Step;

/// The rate of every frame the arena holds.
pub const rate: u32 = config.arena.rate;

/// Frames of a page converted at a time: the working memory is this many output frames
/// and the source frames under them.
const block = 128;

/// The most source frames one block reads.
const block_source = resample.spanFrames(block);

/// Full scale of a stored sample: one above the most positive.
const full: f32 = 1.0 / sample.scale;

comptime {
    // every rate taken is within what the kernel narrows for: nothing folds as it is converted
    for (config.arena.file_rates) |r| std.debug.assert(r != 0 and @as(u64, r) <= @as(u64, rate) * sinc.shape.shared.narrowing);
}

/// Whether a file at `file_rate` is one the arena takes. Any other is refused at its load.
pub fn takes(file_rate: u32) bool {
    for (config.arena.file_rates) |r| {
        if (r == file_rate) return true;
    }
    return false;
}

/// A run of a file's frames, in the file's own frames: `count` of them from `first`.
pub const Frames = struct {
    first: u32 = 0,
    count: u32 = 0,
};

/// Which of a file's frames page `track_page` of its track needs: for a file at the
/// arena's rate, the page's own; for another, the frames under the page and the kernel's
/// reach either side. Cut to the file: a page past its end needs none. The page's plan,
/// worked once and handed to `make` with the frames.
pub fn needs(comptime A: type, track_page: u32, file_rate: u32, file_frames: u32) Frames {
    std.debug.assert(takes(file_rate));
    const page_frames = read.pageFrames(A);
    const first = @as(u64, track_page) * page_frames;
    if (file_rate == rate) {
        if (first >= file_frames) return .{};
        return .{ .first = @intCast(first), .count = @intCast(@min(page_frames, file_frames - first)) };
    }
    // the step is the same for every block and goes forwards, so each block's span starts
    // and ends no earlier than the one before: the page's frames run from its first
    // block's first to the end of its last block that reads any
    const low = spanOf(first, file_rate, file_frames);
    if (low.count == 0) return .{};
    var last: u32 = page_frames - block;
    const high = while (true) : (last -= block) {
        const span = spanOf(first + last, file_rate, file_frames);
        if (span.count != 0) break span;
    };
    return .{ .first = low.first, .count = high.first + high.count - low.first };
}

/// The blocks a page is made in, each by a call of `make`: for a file at the arena's rate
/// the page is stored as it is, at once; for another, each of the resampler's blocks.
pub fn blocksOf(comptime A: type, file_rate: u32) u32 {
    return if (file_rate == rate) 1 else read.pageFrames(A) / block;
}

/// What making a block of a page found.
pub const Made = struct {
    /// Samples a conversion made beyond full scale, which were held to it.
    clipped: u32 = 0,
};

/// Make block `b` of page `track_page` of a track in `page`, a page's memory, from
/// `source`: the frames of `named`, what `needs` gave for the same page, rate and length,
/// each sample at 24-bit scale. What the file does not have is silence. A page is made by
/// its blocks in any order, each of them once (`blocksOf`).
pub fn make(comptime A: type, page: []u8, source: []const [2]i32, named: Frames, track_page: u32, b: u32, file_rate: u32, file_frames: u32) Made {
    const page_frames = read.pageFrames(A);
    std.debug.assert(page.len == page_frames * sample.frame_bytes);
    std.debug.assert(source.len == named.count and b < blocksOf(A, file_rate));
    if (file_rate == rate) {
        sample.store(page, source);
        return .{};
    }
    return converted(page_frames, page, source, named, track_page, b, file_rate, file_frames);
}

/// A block of a page made through the resampler, from its own exact place.
fn converted(comptime page_frames: u32, page: []u8, source: []const [2]i32, named: Frames, track_page: u32, b: u32, file_rate: u32, file_frames: u32) Made {
    comptime std.debug.assert(page_frames % block == 0);
    const done = b * block;
    const step = stepOf(file_rate);
    var made: Made = .{};
    // the block's walk, made once: where each of its frames is read, and which of the
    // file's frames that takes
    var places: [block]u64 = undefined;
    const walked = resample.walk(&places, placeOf(@as(u64, track_page) * page_frames + done, file_rate), step, step, null, file_frames);
    const span = walked.spans.before;
    // the block's source frames, as the resampler reads them. A block past the file's
    // end reads none, and its span names no place
    const from = if (span.count == 0) 0 else span.first - named.first;
    var floats: [block_source][2]f32 = undefined;
    for (floats[0..span.count], source[from..][0..span.count]) |*f, s| {
        f.* = .{ @as(f32, @floatFromInt(s[0])) * sample.scale, @as(f32, @floatFromInt(s[1])) * sample.scale };
    }
    var out: [block][2]f32 = undefined;
    resample.fill(&out, .{ .before = floats[0..span.count], .after = &.{} }, &places, walked);
    var stored: [block][2]i32 = undefined;
    for (&stored, out) |*s, o| s.* = .{ rounded(o[0], &made), rounded(o[1], &made) };
    sample.put(page, done, &stored);
    return made;
}

/// A file's frames an arena frame, in 2^-32 of a frame: the resampler's step.
fn stepOf(file_rate: u32) Step {
    return @intCast((@as(u64, file_rate) << 32) / rate);
}

/// Where arena frame `frame` of a track is in its file: exact, to 2^-32 of a file's frame.
fn placeOf(frame: u64, file_rate: u32) Position {
    return Position.of(@intCast((@as(u128, frame) * file_rate << 32) / rate));
}

/// The file's frames one block reads, from arena frame `frame` on.
fn spanOf(frame: u64, file_rate: u32, file_frames: u32) sinc.reach.Span {
    var places: [block]u64 = undefined;
    const walked = resample.walk(&places, placeOf(frame, file_rate), stepOf(file_rate), stepOf(file_rate), null, file_frames);
    std.debug.assert(walked.spans.before.count <= block_source);
    return walked.spans.before;
}

/// A converted sample as it is stored: the nearest of 24 bits, held to full scale and
/// counted when it was beyond.
fn rounded(x: f32, made: *Made) i32 {
    const v = @round(x * full);
    if (v > full - 1) {
        made.clipped += 1;
        return @intFromFloat(full - 1);
    }
    if (v < -full) {
        made.clipped += 1;
        return @intFromFloat(-full);
    }
    return @intFromFloat(v);
}

const testing = std.testing;
const Arena = @import("../arena/arena.zig").Arena;

/// An arena whose page is 256 frames, two blocks: only its sizes are used here.
const Small = Arena(.{ .pages = 4, .page_bytes = 256 * sample.frame_bytes, .lanes = 1, .max_track_pages = 64, .filling = 1 });
const small_frames = 256;
const small_bytes = Small.page_bytes;

/// A tone of `hz` at `file_rate`, `amplitude` of full scale, as a file's frames at 24-bit
/// scale; the right channel is the left's negative.
fn tone(comptime n: usize, hz: f64, file_rate: u32, amplitude: f64) [n][2]i32 {
    @setEvalBranchQuota(200 * n);
    var frames: [n][2]i32 = undefined;
    for (&frames, 0..) |*f, i| {
        const x = amplitude * @sin(2 * std.math.pi * hz * @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(file_rate)));
        const v: i32 = @intFromFloat(@round(x * sample.full_scale));
        f.* = .{ v, -v };
    }
    return frames;
}

/// Make page `track_page` of a file's track as the loader does: ask what it needs, hand
/// exactly that over, a block at a time.
fn pageOf(file: []const [2]i32, track_page: u32, file_rate: u32) struct { [small_bytes]u8, Made } {
    const named = needs(Small, track_page, file_rate, @intCast(file.len));
    var page: [small_bytes]u8 = undefined;
    var made: Made = .{};
    for (0..blocksOf(Small, file_rate)) |b| {
        made.clipped += make(Small, &page, file[named.first..][0..named.count], named, track_page, @intCast(b), file_rate, @intCast(file.len)).clipped;
    }
    return .{ page, made };
}

/// Which of a file's frames a page needs, found the long way: every block's span, the
/// lowest first to the highest end. What `needs` gives from its first and last blocks.
fn needsOfEveryBlock(track_page: u32, file_rate: u32, file_frames: u32) Frames {
    if (file_rate == rate) return needs(Small, track_page, file_rate, file_frames);
    var low: u64 = std.math.maxInt(u64);
    var high: u64 = 0;
    var done: u32 = 0;
    while (done < small_frames) : (done += block) {
        const span = spanOf(@as(u64, track_page) * small_frames + done, file_rate, file_frames);
        if (span.count == 0) continue;
        low = @min(low, span.first);
        high = @max(high, @as(u64, span.first) + span.count);
    }
    if (high == 0) return .{};
    return .{ .first = @intCast(low), .count = @intCast(high - low) };
}

test "a page's frames found from its first and last blocks are those every block of it reads, at every rate, to past the file's end" {
    for (config.arena.file_rates) |r| {
        for ([_]u32{ 1, 2, 255, 256, 300, 4_000, 100_000 }) |file_frames| {
            var p: u32 = 0;
            while (p < 20) : (p += 1) try testing.expectEqual(needsOfEveryBlock(p, r, file_frames), needs(Small, p, r, file_frames));
        }
    }
}

test "the arena takes files at the rates of its configuration, MPEG's lower ones among them, and no other" {
    for ([_]u32{ 44_100, 48_000, 88_200, 96_000, 32_000, 24_000, 22_050, 16_000, 12_000, 11_025, 8_000 }) |r| try testing.expect(takes(r));
    for ([_]u32{ 0, 44_099, 64_000, 176_400, 192_000 }) |r| try testing.expect(!takes(r));
}

test "a page of a file at the arena's rate needs its own frames, cut to the file's end" {
    try testing.expectEqual(Frames{ .first = 0, .count = 256 }, needs(Small, 0, 44_100, 1000));
    try testing.expectEqual(Frames{ .first = 512, .count = 256 }, needs(Small, 2, 44_100, 1000));
    // the file ends in page 3: 1000 - 768 frames of it
    try testing.expectEqual(Frames{ .first = 768, .count = 232 }, needs(Small, 3, 44_100, 1000));
    try testing.expectEqual(Frames{}, needs(Small, 4, 44_100, 1000));
    try testing.expectEqual(Frames{}, needs(Small, 0, 44_100, 0));
}

test "a page of a file at another rate needs the frames under it and the kernel's reach either side" {
    // 48,000 over 44,100: the kernel reaches 18 frames either side. Page 0 is arena frames
    // 0 to 255; its last is at 255 x 48,000 / 44,100 = 277.55 of the file, so the file's
    // frames to 277 + 18. Nothing is before a file's first frame.
    try testing.expectEqual(Frames{ .first = 0, .count = 296 }, needs(Small, 0, 48_000, 100_000));
    // Page 1 is arena frames 256 to 511: from 278.64 of the file, so from 278 - 18 + 1, to
    // 556.19, so to 556 + 18
    try testing.expectEqual(Frames{ .first = 261, .count = 314 }, needs(Small, 1, 48_000, 100_000));
    // 96,000: a reach of 35. Page 1 from 557.28, so from 557 - 35 + 1, to 1112.38, so to 1112 + 35
    try testing.expectEqual(Frames{ .first = 523, .count = 625 }, needs(Small, 1, 96_000, 100_000));
    // cut to the file's end, and none past it
    try testing.expectEqual(Frames{ .first = 261, .count = 39 }, needs(Small, 1, 48_000, 300));
    try testing.expectEqual(Frames{}, needs(Small, 2, 48_000, 300));
}

test "a page of a file at the arena's rate is the file's frames as they are, and silence past its end" {
    const file = tone(300, 1000, 44_100, 0.5);
    const first, _ = pageOf(&file, 0, 44_100);
    var out: [small_frames][2]f32 = undefined;
    sample.load(&out, &first, 0);
    for (out, file[0..256]) |got, want| try testing.expectEqual([2]f32{ @as(f32, @floatFromInt(want[0])) * sample.scale, @as(f32, @floatFromInt(want[1])) * sample.scale }, got);
    // page 1 holds the file's last 44 frames and then nothing
    const second, _ = pageOf(&file, 1, 44_100);
    sample.load(&out, &second, 0);
    for (out[0..44], file[256..300]) |got, want| try testing.expectEqual(@as(f32, @floatFromInt(want[0])) * sample.scale, got[0]);
    for (out[44..]) |got| try testing.expectEqual([2]f32{ 0, 0 }, got);
}

test "storing a file at the arena's rate is the conversion made cheaply: the same page comes of the resampler" {
    // a page stored as it is, and the same page put through the resampler at a step of
    // exactly 1: the kernel is 1 on the frame and 0 on every other, so they are one page
    const file = tone(700, 3000, 44_100, 0.9);
    const stored, _ = pageOf(&file, 1, 44_100);
    var through: [small_bytes]u8 = undefined;
    // every frame of the file handed over, named as such, so the resampler finds each
    var made: Made = .{};
    for (0..small_frames / block) |b| made.clipped += converted(small_frames, &through, &file, .{ .first = 0, .count = 700 }, 1, @intCast(b), 44_100, 700).clipped;
    try testing.expectEqualSlices(u8, &stored, &through);
    try testing.expectEqual(@as(u32, 0), made.clipped);
}

test "a 1 kHz tone in a file at 48,000 Hz is a 1 kHz tone in the arena, at its level, whole across the pages' edges" {
    // four pages of the arena made each alone, the last first; then every frame held to
    // the tone it should be: the same level, and a phase that runs on across each edge
    const file = tone(1000, 1000, 48_000, 0.5);
    var track: [4 * small_frames][2]f32 = undefined;
    for ([_]u32{ 3, 0, 2, 1 }) |p| {
        const page, const made = pageOf(&file, p, 48_000);
        try testing.expectEqual(@as(u32, 0), made.clipped);
        sample.load(track[p * small_frames ..][0..small_frames], &page, 0);
    }
    // the file's 1,000 frames are 918.75 of the arena's: the tone to there, away from
    // the file's very ends where the kernel has no frames to read on one side
    for (track[32..890], 32..) |frame, n| {
        const want: f32 = @floatCast(0.5 * @sin(2 * std.math.pi * 1000.0 * @as(f64, @floatFromInt(n)) / 44_100.0));
        try testing.expectApproxEqAbs(want, frame[0], 0.0001);
        try testing.expectApproxEqAbs(-want, frame[1], 0.0001);
    }
    // and silence from where the file has ended
    for (track[940..]) |frame| try testing.expectEqual([2]f32{ 0, 0 }, frame);
}

test "a page converted is the same page whenever it is made, and each block of it is at its own exact place" {
    const file = tone(4000, 440, 96_000, 0.7);
    const once, _ = pageOf(&file, 5, 96_000);
    _ = pageOf(&file, 2, 96_000);
    const again, _ = pageOf(&file, 5, 96_000);
    try testing.expectEqualSlices(u8, &once, &again);
    // arena frame 1,408 (page 5's second block) is at 1,408 x 96,000 / 44,100 of the file:
    // frame 3,065 and 3,774,873,600 / 2^32 of the way to the next, to the last place
    const at = placeOf(5 * small_frames + block, 96_000);
    try testing.expectEqual(@as(u32, 3065), at.frame);
    try testing.expectEqual(@as(u32, @intCast((@as(u128, 1408) * 96_000 << 32) / 44_100 & 0xFFFF_FFFF)), at.part);
    // the same place whether worked for the block or for the frame alone
    try testing.expectEqual(placeOf(1408, 96_000), at);
}

test "what a conversion makes beyond full scale is held to it and counted" {
    // a file at full scale that jumps between its extremes two frames at a time: between
    // its frames the true waveform is above full scale, and the resampler makes those values
    var file: [600][2]i32 = undefined;
    for (&file, 0..) |*f, i| f.* = if (i / 2 % 2 == 0) .{ 8_388_607, -8_388_608 } else .{ -8_388_608, 8_388_607 };
    const page, const made = pageOf(&file, 0, 48_000);
    try testing.expect(made.clipped > 0);
    var out: [small_frames][2]f32 = undefined;
    sample.load(&out, &page, 0);
    var at_full: u32 = 0;
    for (out) |frame| {
        for (frame) |x| {
            try testing.expect(x >= -1.0 and x < 1.0);
            at_full += @intFromBool(x == -1.0 or x == (full - 1) * sample.scale);
        }
    }
    try testing.expect(at_full >= made.clipped);
    // a file at the arena's rate is stored as it is: nothing is made, nothing clips
    _, const stored = pageOf(&file, 0, 44_100);
    try testing.expectEqual(@as(u32, 0), stored.clipped);
}

test "a page asks only for frames the file has, and is made from exactly those" {
    // every page of a short file at each rate: what it names lies in the file, and making
    // the page from that and nothing else does not read outside it (the safety checks
    // would stop the test)
    for (config.arena.file_rates) |r| {
        const file = tone(1500, 500, 48_000, 0.3);
        var p: u32 = 0;
        while (p < 8) : (p += 1) {
            const named = needs(Small, p, r, 1500);
            try testing.expect(@as(u64, named.first) + named.count <= 1500);
            _ = pageOf(&file, p, r);
        }
    }
}
