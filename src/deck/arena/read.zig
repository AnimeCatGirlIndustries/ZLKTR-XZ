//! What a deck reads of the arena: a run of one lane's frames, as `f32`, across however
//! many pages it lies in, with the count of its frames that were not resident. One call,
//! one pass over the pages' bytes: the frames are made float as they are copied, into the
//! caller's own memory, and the run is as long as the caller's block needs and no longer.
//!
//! A hot path. For each page the run touches it makes one read of that page (arena.zig:
//! the lane's entry, the page's generation, the copy, the entry again, the generation
//! again), one attempt. A page that is not there, is being filled, or changed hands under
//! the copy is silence in the run, all of its part of it: nothing of a failed copy is
//! used. It never waits, allocates nothing and makes no call into the kernel.
//!
//! A deck reads by the handle of the load it was given (arena.zig, `Loaded`). The lane's
//! load is looked at before the pages and again after them: when it is still the present
//! one at the end, nothing of the lane was taken back under the run, so every page read
//! was that track's. When it is not, the whole run is silence: a deck is never given the
//! frames of a track loaded into its lane after its own.
//!
//! Where this ends: it gives one lane's frames. Which lanes a deck sums and at what level,
//! which frames a block asks for and what is made of them are the deck's.
const std = @import("std");
const core = @import("zlktr_core");
const sample = @import("sample.zig");
const Loaded = @import("arena.zig").Loaded;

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

/// Fill `out` with the frames of a loaded track from frame `first` on. Returns how many of
/// them were not resident: those are silence in `out`. All of them, when `of` is not its
/// lane's present load, at the start or by the end. A frame past the longest track the
/// arena holds is not resident, in every build: the run is bounded here, not by an
/// assertion.
pub fn run(comptime A: type, arena: *A, of: Loaded, first: u32, out: [][2]f32) u32 {
    const page_frames = pageFrames(A);
    const shift = comptime std.math.log2_int(u32, page_frames);
    const l = of.lane;
    if (!arena.isLoaded(of)) return nothing(out);
    var missing: u32 = 0;
    var done: usize = 0;
    while (done < out.len) {
        const frame = @as(u64, first) + done;
        const track_page = frame >> shift;
        const within: usize = @intCast(frame & (page_frames - 1));
        const part = out[done..][0..@min(out.len - done, page_frames - within)];
        const whole = whole: {
            if (track_page >= A.max_track_pages) break :whole false;
            const reading = arena.begin(l, @intCast(track_page)) orelse break :whole false;
            sample.load(part, arena.contents(reading), within);
            break :whole arena.end(l, @intCast(track_page), reading);
        };
        if (!whole) {
            @memset(part, .{ 0, 0 });
            missing += @intCast(part.len);
        }
        done += part.len;
    }
    // after the last page's read has ended: the lane was not unloaded under the run
    if (!arena.isLoaded(of)) return nothing(out);
    return missing;
}

/// The frames a deck's block may read past its last place, and before its first: the
/// resampler's reach at the shape the deck plays with.
pub const reach = core.sinc.Kernel(core.sinc.shape.shared).reach_max;

/// What a deck may play of lane `l`'s track, `frames` long, when no more of it will come: the
/// runs of its pages that are resident, each `margin` frames short of an end that is not the
/// track's, so that no block of a deck inside one reads a frame that is not there. The run
/// of page `near`, where the deck is, first, and of more runs than are said the rest in the
/// track's order. Null for a track that is whole. The lane's writer's: two looks at
/// each of the track's pages, one at each of a track's that is whole.
pub fn there(comptime A: type, arena: *const A, l: u8, frames: u32, near: u32) ?core.deck.model.There {
    return thereWithin(A, arena, l, frames, near, reach);
}

fn thereWithin(comptime A: type, arena: *const A, l: u8, frames: u32, near: u32, margin: u32) ?core.deck.model.There {
    const page_frames = pageFrames(A);
    const pages = std.math.divCeil(u32, frames, page_frames) catch unreachable;
    var said: core.deck.model.There = .{};
    for ([_]bool{ true, false }) |nearest| {
        var page: u32 = 0;
        while (page < pages) {
            const first = page;
            while (page < pages and arena.lookup(l, page) != null) page += 1;
            if (first == 0 and page == pages) return null;
            if (page > first and (near >= first and near < page) == nearest) {
                const in = first * page_frames + if (first == 0) 0 else margin;
                const out = if (page == pages) frames else page * page_frames - margin;
                said.add(.{ .in = in, .out = out }, frames);
            }
            // the page that ended the run is not resident
            page += 1;
        }
    }
    return said;
}

/// A run of which nothing is the deck's to hear.
fn nothing(out: [][2]f32) u32 {
    @memset(out, .{ 0, 0 });
    return @intCast(out.len);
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

/// A page of a lane's track taken to be filled, the lane's reservation grown by one for it.
fn takeOne(a: *Small, l: u8, track_page: u32) @import("arena.zig").Ticket {
    _ = a.reserve(l, a.held(l).held + 1);
    return a.take(l, track_page).fresh;
}

/// What the loader does for one page of a lane's track: take it, store its frames, publish it.
fn load(a: *Small, l: u8, track_page: u32) void {
    const ticket = takeOne(a, l, track_page);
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
        const want: f32 = @as(f32, @floatFromInt(stamp(l, first + @as(u32, @intCast(i))))) * core.audio.sample.scale;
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
    try testing.expectEqual(@as(u32, 0), run(Small, &a, a.loaded(0), 17, &out));
    try expectFrames(0, 17, &out);
    // the whole page, edge to edge
    var whole: [8][2]f32 = undefined;
    try testing.expectEqual(@as(u32, 0), run(Small, &a, a.loaded(0), 16, &whole));
    try expectFrames(0, 16, &whole);
}

test "a run across a page's edge is the end of one page and the start of the next, in order" {
    var a: Small = undefined;
    a.init(&small_memory);
    load(&a, 0, 2);
    load(&a, 0, 3);
    var out: [6][2]f32 = undefined;
    // frames 21 to 26: three of page 2, three of page 3
    try testing.expectEqual(@as(u32, 0), run(Small, &a, a.loaded(0), 21, &out));
    try expectFrames(0, 21, &out);
}

test "a page that is not resident is silence for its part of the run and counted; what lies either side is read" {
    var a: Small = undefined;
    a.init(&small_memory);
    load(&a, 0, 1);
    load(&a, 0, 3);
    // frames 12 to 27: four of page 1, the eight of page 2, which is not there, four of page 3
    var out: [16][2]f32 = undefined;
    try testing.expectEqual(@as(u32, 8), run(Small, &a, a.loaded(0), 12, &out));
    try expectFrames(0, 12, out[0..4]);
    try expectSilence(out[4..12]);
    try expectFrames(0, 24, out[12..16]);
    // nothing of the track resident at all: the whole run is silence, every frame counted
    try testing.expectEqual(@as(u32, 16), run(Small, &a, a.loaded(1), 12, &out));
    try expectSilence(&out);
}

test "a page being filled is not read, and is read once it is published" {
    var a: Small = undefined;
    a.init(&small_memory);
    const ticket = takeOne(&a, 0, 0);
    const frames: [8][2]i32 = @splat(.{ 7, -7 });
    sample.store(a.bytes(ticket).?, &frames);
    var out: [4][2]f32 = undefined;
    try testing.expectEqual(@as(u32, 4), run(Small, &a, a.loaded(0), 2, &out));
    try expectSilence(&out);
    _ = a.publish(ticket);
    try testing.expectEqual(@as(u32, 0), run(Small, &a, a.loaded(0), 2, &out));
    for (out) |frame| try testing.expectEqual([2]f32{ 7 * core.audio.sample.scale, -7 * core.audio.sample.scale }, frame);
}

test "a lane reads its own track: the same frames of another lane's are that lane's" {
    var a: Small = undefined;
    a.init(&small_memory);
    load(&a, 0, 4);
    load(&a, 1, 4);
    var out: [8][2]f32 = undefined;
    _ = run(Small, &a, a.loaded(0), 32, &out);
    try expectFrames(0, 32, &out);
    _ = run(Small, &a, a.loaded(1), 32, &out);
    try expectFrames(1, 32, &out);
}

test "a track unloaded is silence to its deck from then, and the pages another track is given read as that track's" {
    var a: Small = undefined;
    a.init(&small_memory);
    for (0..8) |t| load(&a, 0, @intCast(t));
    var out: [8][2]f32 = undefined;
    const unloaded = a.loaded(0);
    try testing.expectEqual(@as(u32, 0), run(Small, &a, unloaded, 20, &out));
    a.release(0);
    try testing.expectEqual(@as(u32, 8), run(Small, &a, unloaded, 20, &out));
    try expectSilence(&out);
    // every page of the arena is free again; lane 1's track takes them all
    try testing.expectEqual(@as(u32, 8), a.free_len);
    for (0..8) |t| load(&a, 1, @intCast(t));
    try testing.expectEqual(@as(u32, 0), run(Small, &a, a.loaded(1), 20, &out));
    try expectFrames(1, 20, &out);
    try testing.expectEqual(@as(u32, 8), run(Small, &a, a.loaded(0), 20, &out));
}

test "a deck reads by the load it was given: once its lane is unloaded it is given nothing, whatever the lane holds next" {
    var a: Small = undefined;
    a.init(&small_memory);
    // a track is loaded into lane 0, and its deck is given the handle of that load
    const first = a.loaded(0);
    for (0..4) |t| load(&a, 0, @intCast(t));
    var out: [8][2]f32 = undefined;
    try testing.expectEqual(@as(u32, 0), run(Small, &a, first, 8, &out));
    try expectFrames(0, 8, &out);
    // the lane is unloaded and another track loaded into it, its pages at the same places
    a.release(0);
    const second = a.loaded(0);
    try testing.expect(first != second);
    for (0..4) |t| {
        const ticket = takeOne(&a, 0, @intCast(t));
        const frames: [8][2]i32 = @splat(.{ 5, -5 });
        sample.store(a.bytes(ticket).?, &frames);
        _ = a.publish(ticket);
    }
    // the first deck, still holding its handle, is given silence: every frame not resident
    try testing.expectEqual(@as(u32, 8), run(Small, &a, first, 8, &out));
    try expectSilence(&out);
    // the deck given the second load reads the second track
    try testing.expectEqual(@as(u32, 0), run(Small, &a, second, 8, &out));
    for (out) |frame| try testing.expectEqual([2]f32{ 5 * core.audio.sample.scale, -5 * core.audio.sample.scale }, frame);
    // a handle is 32 bits
    try testing.expectEqual(4, @sizeOf(Loaded));
}

test "a run past the longest track is not resident: silence, counted, and nothing read outside the lane's table" {
    var a: Small = undefined;
    a.init(&small_memory);
    // the last page of the longest track, sixteen pages of eight frames
    load(&a, 0, 15);
    var out: [12][2]f32 = undefined;
    // frames 124 to 135: four of the last page, eight past the longest track
    try testing.expectEqual(@as(u32, 8), run(Small, &a, a.loaded(0), 124, &out));
    try expectFrames(0, 124, out[0..4]);
    try expectSilence(out[4..]);
    // and a run at the very top of 32 bits of frames
    try testing.expectEqual(@as(u32, 12), run(Small, &a, a.loaded(0), std.math.maxInt(u32) - 3, &out));
    try expectSilence(&out);
}

test "a run of no frames reads nothing, and a long run reads every page it lies in" {
    var a: Small = undefined;
    a.init(&small_memory);
    for (0..8) |t| load(&a, 0, @intCast(t));
    var none: [0][2]f32 = .{};
    try testing.expectEqual(@as(u32, 0), run(Small, &a, a.loaded(0), 5, &none));
    var out: [60][2]f32 = undefined;
    try testing.expectEqual(@as(u32, 0), run(Small, &a, a.loaded(0), 3, &out));
    try expectFrames(0, 3, &out);
}

test "what there is of a track no more of which will come: the run the deck is in first, each run short of an end that is not the track's by the margin; none said of a whole track" {
    const Said = core.deck.model.There;
    var a: Small = undefined;
    a.init(&small_memory);
    // a track of 75 frames, ten pages: 0 and 1, 4 and 5, and its last
    for ([_]u32{ 0, 1, 4, 5, 9 }) |page| load(&a, 0, page);
    var want: Said = .{ .count = 3 };
    want.runs[0..3].* = .{ .{ .in = 34, .out = 46 }, .{ .in = 0, .out = 14 }, .{ .in = 74, .out = 75 } };
    try testing.expectEqual(want, thereWithin(Small, &a, 0, 75, 5, 2).?);
    // the deck on a page that is not there: in the track's order
    want.runs[0..3].* = .{ .{ .in = 0, .out = 14 }, .{ .in = 34, .out = 46 }, .{ .in = 74, .out = 75 } };
    try testing.expectEqual(want, thereWithin(Small, &a, 0, 75, 7, 2).?);
    // a last page with less than the margin in it is nothing to play
    try testing.expectEqual(@as(u8, 2), thereWithin(Small, &a, 0, 74, 0, 2).?.count);
    // the other lane holds none of its track, and then all of it
    try testing.expectEqual(Said{}, thereWithin(Small, &a, 1, 12, 0, 2).?);
    for ([_]u32{ 0, 1 }) |page| load(&a, 1, page);
    try testing.expectEqual(null, thereWithin(Small, &a, 1, 12, 0, 2));
}
