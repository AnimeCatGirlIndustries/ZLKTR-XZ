//! What a deck reads of the arena: a run of one lane's frames, as `f32`, across however
//! many pages it lies in, with the count of its frames that were not resident. One call,
//! one pass over the pages' bytes: the frames are made float as they are copied, into the
//! caller's own memory, and the run is as long as the caller's block needs and no longer
//! (zlktr-core's review, R24; the sinc plan's C4).
//!
//! A hot path. For each page the run touches it makes one read of that page (arena.zig:
//! the lane's entry, the page's generation, the copy, the generation again, the entry
//! again), one attempt. A page that is not there, is being filled, or changed hands under
//! the copy is silence in the run, all of its part of it: nothing of a failed copy is
//! used. It never waits, allocates nothing and makes no call into the kernel.
//!
//! Where this ends: it gives one lane's frames. Which lanes a deck sums and at what level,
//! which frames a block asks for and what is made of them are the deck's.
const std = @import("std");
const sample = @import("sample.zig");

/// The frames a page of arena `A` holds: a power of two, so a frame's page is a shift.
pub fn pageFrames(comptime A: type) comptime_int {
    const frames = sample.framesIn(A.page_bytes);
    std.debug.assert(frames * sample.frame_bytes == A.page_bytes);
    std.debug.assert(std.math.isPowerOfTwo(frames));
    return frames;
}

/// The most pages a run of `frames` frames lies in.
pub fn pagesOf(comptime A: type, frames: usize) usize {
    return if (frames == 0) 0 else (frames - 1) / pageFrames(A) + 2;
}

/// Fill `out` with the frames of lane `l`'s track from frame `first` on. Returns how many
/// of them were not resident: those are silence in `out`. The run lies within the longest
/// track the arena holds.
pub fn run(comptime A: type, arena: *A, l: u8, first: u32, out: [][2]f32) u32 {
    const page_frames = pageFrames(A);
    const shift = comptime std.math.log2_int(u32, page_frames);
    std.debug.assert(@as(u64, first) + out.len <= @as(u64, A.max_track_pages) * page_frames);
    var missing: u32 = 0;
    var done: usize = 0;
    while (done < out.len) {
        const frame = first + @as(u32, @intCast(done));
        const track_page = frame >> shift;
        const within = frame & (page_frames - 1);
        const part = out[done..][0..@min(out.len - done, page_frames - within)];
        const whole = whole: {
            const reading = arena.begin(l, track_page) orelse break :whole false;
            sample.load(part, arena.contents(reading), within);
            break :whole arena.end(l, track_page, reading);
        };
        if (!whole) {
            @memset(part, .{ 0, 0 });
            missing += @intCast(part.len);
        }
        done += part.len;
    }
    return missing;
}

const testing = std.testing;
const Arena = @import("arena.zig").Arena;

/// Eight pages of eight frames for two lanes; a track is at most sixteen pages.
const Small = Arena(.{ .pages = 8, .page_bytes = 8 * sample.frame_bytes, .lanes = 2, .max_track_pages = 16, .filling = 2 });

var small_memory: [Small.memory_bytes]u8 = undefined;

/// The left sample of frame `frame` of lane `l`'s track, as the loader hands it over: the
/// frame's own number, and the lane's in the thousands, so a frame says where it is from.
fn stamp(l: u8, frame: u32) i32 {
    return @as(i32, l + 1) * 100_000 + @as(i32, @intCast(frame));
}

/// What the loader does for one page of a lane's track: take it, store its frames, publish it.
fn load(a: *Small, l: u8, track_page: u32) void {
    const ticket = a.take(l, track_page, .spare).fresh;
    var frames: [8][2]i32 = undefined;
    for (&frames, 0..) |*f, i| {
        const value = stamp(l, track_page * 8 + @as(u32, @intCast(i)));
        f.* = .{ value, -value };
    }
    sample.store(a.bytes(ticket).?, &frames);
    std.debug.assert(a.publish(ticket) == .done);
}

fn expectFrames(l: u8, first: u32, out: []const [2]f32) !void {
    for (out, 0..) |frame, i| {
        const want: f32 = @as(f32, @floatFromInt(stamp(l, first + @as(u32, @intCast(i))))) * sample.scale;
        try testing.expectEqual([2]f32{ want, -want }, frame);
    }
}

fn expectSilence(out: []const [2]f32) !void {
    for (out) |frame| try testing.expectEqual([2]f32{ 0, 0 }, frame);
}

test "a page of the small arena is eight frames, and a run no longer than a page lies in two pages at most" {
    try testing.expectEqual(8, pageFrames(Small));
    try testing.expectEqual(@as(usize, 0), pagesOf(Small, 0));
    try testing.expectEqual(@as(usize, 2), pagesOf(Small, 1));
    try testing.expectEqual(@as(usize, 2), pagesOf(Small, 8));
    try testing.expectEqual(@as(usize, 3), pagesOf(Small, 9));
}

test "a run inside one page is that page's frames, and all of them resident" {
    var a: Small = undefined;
    a.init(&small_memory);
    load(&a, 0, 2);
    var out: [5][2]f32 = undefined;
    try testing.expectEqual(@as(u32, 0), run(Small, &a, 0, 17, &out));
    try expectFrames(0, 17, &out);
    // the whole page, edge to edge
    var whole: [8][2]f32 = undefined;
    try testing.expectEqual(@as(u32, 0), run(Small, &a, 0, 16, &whole));
    try expectFrames(0, 16, &whole);
}

test "a run across a page's edge is the end of one page and the start of the next, in order" {
    var a: Small = undefined;
    a.init(&small_memory);
    load(&a, 0, 2);
    load(&a, 0, 3);
    var out: [6][2]f32 = undefined;
    // frames 21 to 26: three of page 2, three of page 3
    try testing.expectEqual(@as(u32, 0), run(Small, &a, 0, 21, &out));
    try expectFrames(0, 21, &out);
}

test "a page that is not resident is silence for its part of the run and counted; what lies either side is read" {
    var a: Small = undefined;
    a.init(&small_memory);
    load(&a, 0, 1);
    load(&a, 0, 3);
    // frames 12 to 27: four of page 1, the eight of page 2, which is not there, four of page 3
    var out: [16][2]f32 = undefined;
    try testing.expectEqual(@as(u32, 8), run(Small, &a, 0, 12, &out));
    try expectFrames(0, 12, out[0..4]);
    try expectSilence(out[4..12]);
    try expectFrames(0, 24, out[12..16]);
    // nothing of the track resident at all: the whole run is silence, every frame counted
    try testing.expectEqual(@as(u32, 16), run(Small, &a, 1, 12, &out));
    try expectSilence(&out);
}

test "a page being filled is not read, and is read once it is published" {
    var a: Small = undefined;
    a.init(&small_memory);
    const ticket = a.take(0, 0, .spare).fresh;
    const frames: [8][2]i32 = @splat(.{ 7, -7 });
    sample.store(a.bytes(ticket).?, &frames);
    var out: [4][2]f32 = undefined;
    try testing.expectEqual(@as(u32, 4), run(Small, &a, 0, 2, &out));
    try expectSilence(&out);
    _ = a.publish(ticket);
    try testing.expectEqual(@as(u32, 0), run(Small, &a, 0, 2, &out));
    for (out) |frame| try testing.expectEqual([2]f32{ 7 * sample.scale, -7 * sample.scale }, frame);
}

test "a lane reads its own track: the same frames of another lane's are that lane's" {
    var a: Small = undefined;
    a.init(&small_memory);
    load(&a, 0, 4);
    load(&a, 1, 4);
    var out: [8][2]f32 = undefined;
    _ = run(Small, &a, 0, 32, &out);
    try expectFrames(0, 32, &out);
    _ = run(Small, &a, 1, 32, &out);
    try expectFrames(1, 32, &out);
}

test "a track unloaded is silence to its deck from then, and the pages another track is given read as that track's" {
    var a: Small = undefined;
    a.init(&small_memory);
    for (0..8) |t| load(&a, 0, @intCast(t));
    var out: [8][2]f32 = undefined;
    try testing.expectEqual(@as(u32, 0), run(Small, &a, 0, 20, &out));
    a.release(0);
    try testing.expectEqual(@as(u32, 8), run(Small, &a, 0, 20, &out));
    try expectSilence(&out);
    // every page of the arena is free again; lane 1's track takes them all
    try testing.expectEqual(@as(u32, 8), a.freePages());
    for (0..8) |t| load(&a, 1, @intCast(t));
    try testing.expectEqual(@as(u32, 0), run(Small, &a, 1, 20, &out));
    try expectFrames(1, 20, &out);
    try testing.expectEqual(@as(u32, 8), run(Small, &a, 0, 20, &out));
}

test "a run of no frames reads nothing, and a long run reads every page it lies in" {
    var a: Small = undefined;
    a.init(&small_memory);
    for (0..8) |t| load(&a, 0, @intCast(t));
    var none: [0][2]f32 = .{};
    try testing.expectEqual(@as(u32, 0), run(Small, &a, 0, 5, &none));
    var out: [60][2]f32 = undefined;
    try testing.expectEqual(@as(u32, 0), run(Small, &a, 0, 3, &out));
    try expectFrames(0, 3, &out);
}
