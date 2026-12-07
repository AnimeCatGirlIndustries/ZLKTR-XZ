//! A track's overview: the whole track as a fixed count of columns, each the largest
//! sample of the frames it covers, made by the disk thread as the track's pages are made
//! and read by whatever draws it. One type below both: the screen imports it and adds
//! nothing; the loader's pass fills it (the shape agreed with the screen's session,
//! 2026-11-23: docs/components/deck/notes/files-plan.md).
//!
//! A column is zlktr-core's (`model.waveform.Column`): its `peak` is made here; its three
//! bands are 0, which is what core's type says where no analysis has run.
const std = @import("std");
const core = @import("zlktr_core");
const arena = @import("../arena/root.zig");

pub const Column = core.model.waveform.Column;

/// Columns of an overview, whatever the track's length.
pub const columns = core.constants.waveform.overview_columns;

/// What is published of a lane's overview: one value, so the columns and the load they are
/// of are never of two loads.
pub const Overview = struct {
    /// The load it is of; null for a lane with nothing loaded.
    of: ?arena.Loaded = null,
    /// How many columns from the track's start are finished: the unbroken run. A column
    /// past it may be finished already and is not said to be.
    filled: u16 = 0,
    columns: [columns]Column = @splat(.{ .peak = 0, .low = 0, .mid = 0, .high = 0 }),
};

/// A lane's overview as it is made, a page at a time, in whatever order the pages come.
/// `max_pages` is the longest track's pages.
pub fn Builder(comptime max_pages: usize, comptime page_frames: u32) type {
    return struct {
        const Self = @This();

        view: Overview = .{},
        /// The track's length, in the arena's frames.
        frames: u32 = 0,
        /// Which pages of the track have been taken in.
        seen: std.StaticBitSet(max_pages) = .empty,

        /// A track is loaded: nothing of it is seen yet.
        pub fn begin(self: *Self, of: arena.Loaded, frames: u32) void {
            self.* = .{ .view = .{ .of = of }, .frames = frames };
            // a track with fewer frames than columns has columns that cover nothing: they
            // are silence, and finished
            _ = self.settle();
        }

        /// The lane holds nothing.
        pub fn clear(self: *Self) void {
            self.* = .{};
        }

        /// The frames a column covers: from the first, up to and not including the last.
        fn span(self: *const Self, column: u32) struct { first: u32, end: u32 } {
            return .{
                .first = @intCast(@as(u64, column) * self.frames / columns),
                .end = @intCast(@as(u64, column + 1) * self.frames / columns),
            };
        }

        /// A page of the track has been made: `frames` are its frames, as many as the track
        /// has in that page. True when more columns are finished from the start than
        /// before: the overview is then worth publishing again.
        pub fn page(self: *Self, track_page: u32, frames: []const [2]f32) bool {
            if (track_page >= max_pages or self.frames == 0) return false;
            const first = track_page * page_frames;
            // each column the page touches takes the page's largest sample within it
            var column: u32 = @intCast(@as(u64, first) * columns / self.frames);
            while (column < columns) : (column += 1) {
                const covers = self.span(column);
                if (covers.first >= first + frames.len) break;
                const from = @max(covers.first, first) - first;
                const to = @min(covers.end, first + @as(u32, @intCast(frames.len))) -| first;
                const peak = if (to > from) level(frames[from..to]) else 0;
                self.view.columns[column].peak = @max(self.view.columns[column].peak, peak);
            }
            self.seen.set(track_page);
            return self.settle();
        }

        /// Move `filled` on over every column whose pages have all been seen.
        fn settle(self: *Self) bool {
            const before = self.view.filled;
            while (self.view.filled < columns) {
                const covers = self.span(self.view.filled);
                if (covers.end > covers.first) {
                    const first_page = covers.first / page_frames;
                    const last_page = (covers.end - 1) / page_frames;
                    var p = first_page;
                    const whole = while (p <= last_page) : (p += 1) {
                        if (!self.seen.isSet(p)) break false;
                    } else true;
                    if (!whole) break;
                }
                self.view.filled += 1;
            }
            return self.view.filled != before;
        }
    };
}

/// The largest sample of some frames, either channel, as a column's peak: 256 a full scale,
/// held to 255. A column's and a detail row's alike.
pub fn level(frames: []const [2]f32) u8 {
    var peak: f32 = 0;
    for (frames) |frame| peak = @max(peak, @max(@abs(frame[0]), @abs(frame[1])));
    return @intFromFloat(@min(255.0, peak * 256.0));
}

const testing = std.testing;

/// Pages of 256 frames, in a track of at most 64 pages.
const Small = Builder(64, 256);
const of_a: arena.Loaded = .{ .lane = 0, .load = 1 };

/// A page whose every frame is `value` on the left and nothing on the right.
fn pageOf(value: f32) [256][2]f32 {
    return @splat(.{ value, 0 });
}

test "a track's pages in order: the columns fill from the start, each the largest sample of its frames" {
    var b: Small = .{};
    // 4,096 frames, 16 pages: a column covers four frames, a page fills 64 columns
    b.begin(of_a, 4096);
    try testing.expectEqual(@as(?arena.Loaded, of_a), b.view.of);
    try testing.expectEqual(@as(u16, 0), b.view.filled);
    try testing.expect(b.page(0, &pageOf(0.5)));
    try testing.expectEqual(@as(u16, 64), b.view.filled);
    try testing.expectEqual(@as(u8, 128), b.view.columns[0].peak);
    try testing.expectEqual(@as(u8, 128), b.view.columns[63].peak);
    // the bands are 0: no analysis has run
    try testing.expectEqual(@as(u8, 0), b.view.columns[0].low);
    try testing.expectEqual(@as(u8, 0), b.view.columns[64].peak);
    // a sample's size, whichever way it goes
    try testing.expect(b.page(1, &pageOf(-0.25)));
    try testing.expectEqual(@as(u16, 128), b.view.filled);
    try testing.expectEqual(@as(u8, 64), b.view.columns[127].peak);
    // and whichever channel it is in; full scale is the largest a column says
    var right = pageOf(0);
    right[10] = .{ 0, 1.0 };
    try testing.expect(b.page(2, &right));
    try testing.expectEqual(@as(u8, 255), b.view.columns[128 + 2].peak);
    try testing.expectEqual(@as(u8, 0), b.view.columns[128 + 3].peak);
    for (3..16) |p| try testing.expect(b.page(@intCast(p), &pageOf(0.1)));
    try testing.expectEqual(@as(u16, columns), b.view.filled);
}

test "pages out of order: what is said to be filled is the unbroken run from the start" {
    var b: Small = .{};
    // 1,024 frames, 4 pages: a column is a frame, a page a quarter of the columns
    b.begin(of_a, 1024);
    // the last page first, as after a jump: finished, and not said to be
    try testing.expect(!b.page(3, &pageOf(0.5)));
    try testing.expectEqual(@as(u16, 0), b.view.filled);
    try testing.expectEqual(@as(u8, 128), b.view.columns[columns - 1].peak);
    try testing.expect(b.page(0, &pageOf(0.5)));
    try testing.expectEqual(@as(u16, columns / 4), b.view.filled);
    try testing.expect(!b.page(2, &pageOf(0.5)));
    // the gap behind is read: the run reaches the end at once
    try testing.expect(b.page(1, &pageOf(0.5)));
    try testing.expectEqual(@as(u16, columns), b.view.filled);
    // a page made again (given up and read again) changes nothing
    try testing.expect(!b.page(1, &pageOf(0.5)));
}

test "a column that spans pages is finished when every one of them is seen, and holds the larger of their samples" {
    var b: Small = .{};
    // 64 pages of 256 frames in 1,024 columns: a column is sixteen frames; and with twice
    // the frames a page, it would be two pages: made here with a track of 524,288 frames
    // in pages of 256, where a column is 512 frames, two pages
    const Long = Builder(4096, 256);
    var long: Long = .{};
    long.begin(of_a, 2 * 256 * columns);
    try testing.expect(!long.page(0, &pageOf(0.25)));
    try testing.expectEqual(@as(u16, 0), long.view.filled);
    try testing.expect(long.page(1, &pageOf(0.5)));
    try testing.expectEqual(@as(u16, 1), long.view.filled);
    try testing.expectEqual(@as(u8, 128), long.view.columns[0].peak);
    // and a page that is not whole: a track of a page and a half
    b.begin(of_a, 384);
    try testing.expect(b.page(0, &pageOf(0.5)));
    const half: [128][2]f32 = @splat(.{ 0.75, 0 });
    try testing.expect(b.page(1, &half));
    try testing.expectEqual(@as(u16, columns), b.view.filled);
    try testing.expectEqual(@as(u8, 192), b.view.columns[columns - 1].peak);
}

test "a track with fewer frames than columns: a column that covers no frame is silence, and finished" {
    var b: Small = .{};
    // 16 frames in 1,024 columns: one column in 64 covers a frame
    b.begin(of_a, 16);
    // the columns before the first that covers a frame are finished before anything is read
    try testing.expectEqual(@as(u16, 63), b.view.filled);
    const frames: [16][2]f32 = @splat(.{ 0.5, 0 });
    try testing.expect(b.page(0, &frames));
    try testing.expectEqual(@as(u16, columns), b.view.filled);
    try testing.expectEqual(@as(u8, 0), b.view.columns[0].peak);
    try testing.expectEqual(@as(u8, 128), b.view.columns[63].peak);
    try testing.expectEqual(@as(u8, 0), b.view.columns[64].peak);
    try testing.expectEqual(@as(u8, 128), b.view.columns[127].peak);
}

test "a lane with nothing loaded has an overview of nothing" {
    var b: Small = .{};
    b.begin(of_a, 1024);
    _ = b.page(0, &pageOf(0.5));
    b.clear();
    try testing.expectEqual(@as(?arena.Loaded, null), b.view.of);
    try testing.expectEqual(@as(u16, 0), b.view.filled);
    try testing.expect(!b.page(0, &pageOf(0.5)));
}
