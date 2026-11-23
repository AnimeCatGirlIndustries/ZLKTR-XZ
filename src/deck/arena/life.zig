//! The life of a track in the arena, from its load to the day its pages are another's, as
//! one test: what every part of the arena does, in the order a track meets them. Each
//! part's own tests are beside it (arena.zig, sample.zig, read.zig, convert.zig); this is
//! the whole of it once through, with the sinc engine at both of its places: converting
//! the file as it is loaded, and making the deck's block as it is played.
const std = @import("std");
const units = @import("zlktr_core").units;
const sinc = @import("../sinc/root.zig");
const Arena = @import("arena.zig").Arena;
const Loaded = @import("arena.zig").Loaded;
const sample = @import("sample.zig");
const read = @import("read.zig");
const convert = @import("convert.zig");

const testing = std.testing;
const Position = sinc.position.Position;

/// Sixteen pages of 256 frames for two lanes; a track is at most 64 pages.
const Small = Arena(.{ .pages = 16, .page_bytes = 256 * sample.frame_bytes, .lanes = 2, .max_track_pages = 64, .filling = 2 });
const page_frames = 256;
const block = 128;

var memory: [Small.memory_bytes]u8 = undefined;

/// What the loader does for one page of a lane's track: take it, ask which of the file's
/// frames it needs, hand exactly those over, publish it.
fn place(a: *Small, l: u8, track_page: u32, class: @import("arena.zig").Class, file: []const [2]i32, file_rate: u32) !void {
    const ticket = a.take(l, track_page, class).fresh;
    const named = convert.needs(Small, track_page, file_rate, @intCast(file.len));
    const made = convert.make(Small, a.bytes(ticket).?, file[named.first..][0..named.count], track_page, file_rate, @intCast(file.len));
    try testing.expectEqual(@as(u32, 0), made.clipped);
    try testing.expectEqual(Small.Given.done, a.publish(ticket));
}

/// What a deck does for one block: ask the resampler which frames it reads, read that run
/// of its lane from the arena, and make the block. How many of the run's frames were not
/// resident.
fn render(a: *Small, load: Loaded, out: *[block][2]f32, at: Position, step: sinc.position.Step, track_frames: u32) u32 {
    var places: [block]u64 = undefined;
    const walked = sinc.resample.walk(&places, at, step, step, null, track_frames);
    var before: [sinc.resample.spanFrames(block)][2]f32 = undefined;
    const run = before[0..walked.spans.before.count];
    const missing = read.run(Small, a, load, walked.spans.before.first, run);
    sinc.resample.fill(out, .{ .before = run, .after = &.{} }, &places, walked);
    return missing;
}

test "the life of a track: loaded, converted and placed in the arena, rendered for playback, unloaded, and its pages given to another" {
    var a: Small = undefined;
    a.init(&memory);

    // THE FILE. A 1 kHz tone at half of full scale, 16 bits, at 48,000 Hz, 3,000 frames
    // long; the right channel is the left's negative. The loader hands its samples over at
    // 24-bit scale: a 16-bit sample times 256.
    const file_rate = 48_000;
    var file: [3000][2]i32 = undefined;
    for (&file, 0..) |*f, i| {
        const x = 0.5 * @sin(2 * std.math.pi * 1000.0 * @as(f64, @floatFromInt(i)) / @as(f64, file_rate));
        const sixteen: i32 = @intFromFloat(@round(x * 32_767.0));
        f.* = .{ sixteen * 256, -sixteen * 256 };
    }
    // In the arena it is 44,100 Hz: 3,000 x 44,100 / 48,000 frames, to the nearest, by
    // core's own conversion. Eleven pages.
    const track_frames: u32 = @intCast(units.framesAt(file.len, file_rate, convert.rate));
    try testing.expectEqual(@as(u32, 2756), track_frames);
    const track_pages = (track_frames + page_frames - 1) / page_frames;
    try testing.expectEqual(@as(u32, 11), track_pages);

    // LOADED. The track reserves the pages it must always hold: here its first four,
    // where it starts. The reservation fits, or the load would be refused with nothing
    // changed.
    try testing.expectEqual(Small.Reserved.reserved, a.reserve(0, 4));
    try testing.expectEqual(@as(u32, 16), a.freePages());
    // The deck is given the handle of this load of its lane, and reads by it from now.
    const first = a.loaded(0);

    // CONVERTED AND PLACED. Each page is made alone from the frames of the file it asks
    // for: resampled from 48,000 to 44,100 and stored as 24 bits. Until a page is
    // published the deck is given nothing of it.
    var out: [block][2]f32 = undefined;
    // a block at a speed of 1 from a whole frame reads its own frames and no other
    try testing.expectEqual(@as(u32, block), render(&a, first, &out, .{ .frame = 0 }, sinc.position.unit, track_frames));
    for (out) |frame| try testing.expectEqual([2]f32{ 0, 0 }, frame);
    // the pages it starts in first, as guaranteed; then the rest as spare, the last first:
    // the order a page is made in changes nothing
    for (0..4) |p| try place(&a, 0, @intCast(p), .guaranteed, &file, file_rate);
    var p: u32 = track_pages;
    while (p > 4) {
        p -= 1;
        try place(&a, 0, p, .spare, &file, file_rate);
    }
    try testing.expectEqual(Small.Held{ .reserved = 4, .guaranteed = 4, .spare = 7 }, a.held(0));
    try testing.expectEqual(@as(u32, 5), a.freePages());
    try testing.expectEqual(@as(u32, 11), a.residentFrom(0, 0, .forwards, 64));

    // RENDERED, at the speed it was recorded. The deck's block from frame 300: the
    // resampler names the frames it reads, the arena hands them over as one run, all
    // resident, and the block is the file's tone at 1 kHz and at its level, 44,100 frames
    // a second.
    try testing.expectEqual(@as(u32, 0), render(&a, first, &out, .{ .frame = 300 }, sinc.position.unit, track_frames));
    for (out, 300..) |frame, n| {
        const want: f32 = @floatCast(0.5 * @sin(2 * std.math.pi * 1000.0 * @as(f64, @floatFromInt(n)) / 44_100.0));
        try testing.expectApproxEqAbs(want, frame[0], 0.0002);
        try testing.expectApproxEqAbs(-want, frame[1], 0.0002);
    }

    // RENDERED, at one and a half times the speed, from frame 600 and a half: the run it
    // reads crosses pages, and the tone is heard at 1.5 kHz.
    const fast = sinc.position.unit + sinc.position.unit / 2;
    try testing.expectEqual(@as(u32, 0), render(&a, first, &out, .{ .frame = 600, .part = 1 << 31 }, fast, track_frames));
    for (out, 0..) |frame, i| {
        const at = 600.5 + 1.5 * @as(f64, @floatFromInt(i));
        const want: f32 = @floatCast(0.5 * @sin(2 * std.math.pi * 1000.0 * at / 44_100.0));
        try testing.expectApproxEqAbs(want, frame[0], 0.0005);
    }

    // RENDERED, backwards, from frame 2,000: the same frames in the other order.
    try testing.expectEqual(@as(u32, 0), render(&a, first, &out, .{ .frame = 2000 }, -sinc.position.unit, track_frames));
    for (out, 0..) |frame, i| {
        const want: f32 = @floatCast(0.5 * @sin(2 * std.math.pi * 1000.0 * @as(f64, @floatFromInt(2000 - i)) / 44_100.0));
        try testing.expectApproxEqAbs(want, frame[0], 0.0002);
    }

    // The pages of the arena the track holds, to be looked for again below.
    var held: [11]u32 = undefined;
    for (&held, 0..) |*h, t| h.* = a.lookup(0, @intCast(t)).?;

    // UNLOADED. The deck lets the track go: every page it held is free, its reservation is
    // gone, and from that moment the deck is given nothing: silence, every frame counted.
    a.release(0);
    try testing.expectEqual(@as(u32, 16), a.freePages());
    try testing.expectEqual(Small.Held{ .reserved = 0, .guaranteed = 0, .spare = 0 }, a.held(0));
    try testing.expectEqual(@as(u32, block), render(&a, first, &out, .{ .frame = 300 }, sinc.position.unit, track_frames));
    for (out) |frame| try testing.expectEqual([2]f32{ 0, 0 }, frame);

    // FREED TO BE GIVEN AGAIN. Another deck loads another track, at the arena's own rate
    // this time, long enough to take every page of the arena: every frame of it the same
    // two values, so that anything else read would show.
    const other: [16 * page_frames][2]i32 = @splat(.{ 1_000_000, -2_000_000 });
    const second = a.loaded(1);
    for (0..16) |t| try place(&a, 1, @intCast(t), .spare, &other, convert.rate);
    try testing.expectEqual(@as(u32, 0), a.freePages());
    // every page the first track held is this track's now
    for (held) |page| {
        const now = for (0..16) |t| {
            if (a.lookup(1, @intCast(t)) == page) break true;
        } else false;
        try testing.expect(now);
    }
    // and what its deck reads is its own audio and nothing of the first track's
    try testing.expectEqual(@as(u32, 0), render(&a, second, &out, .{ .frame = 300 }, sinc.position.unit, 16 * page_frames));
    for (out) |frame| try testing.expectEqual([2]f32{ 1_000_000 * sample.scale, -2_000_000 * sample.scale }, frame);

    // AND NEVER THE FIRST DECK'S AGAIN. The first deck's own lane is loaded with a third
    // track, its pages at the places the first track's were. A deck still holding the
    // first track's handle is given nothing of it: the handle names a load that is over.
    const third: [2 * page_frames][2]i32 = @splat(.{ 3_000_000, 3_000_000 });
    for (0..2) |t| try place(&a, 0, @intCast(t), .spare, &third, convert.rate);
    try testing.expectEqual(@as(u32, block), render(&a, first, &out, .{ .frame = 300 }, sinc.position.unit, track_frames));
    for (out) |frame| try testing.expectEqual([2]f32{ 0, 0 }, frame);
    try testing.expectEqual(@as(u32, 0), render(&a, a.loaded(0), &out, .{ .frame = 300 }, sinc.position.unit, 2 * page_frames));
    for (out) |frame| try testing.expectEqual([2]f32{ 3_000_000 * sample.scale, 3_000_000 * sample.scale }, frame);
}
