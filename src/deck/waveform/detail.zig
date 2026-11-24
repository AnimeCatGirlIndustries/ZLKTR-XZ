//! A track's detail waveform around a deck's playhead: a window of rows, each a hundredth
//! of a second of the track (zlktr-core's detail row), made by the disk thread as the
//! track's pages are made and as the playhead moves, and read by whatever draws the track
//! scrolling past it. One type below both, as the overview is (the shape agreed with the
//! screen's session, 2026-11-23).
//!
//! A row's column is zlktr-core's (`model.waveform.Column`): its `peak` is made here, the
//! largest absolute sample of either channel among the row's frames; its three bands are 0.
const std = @import("std");
const core = @import("zlktr_core");
const config = @import("../config.zig");
const arena = @import("../arena/root.zig");
const overview = @import("overview.zig");

pub const Column = overview.Column;

/// Frames of the arena in a row: a hundredth of a second at its rate, whatever the file's.
pub const row_frames: u32 = core.model.waveform.detailRowFrames(arena.convert.rate).?;

/// The program's window: `config.waveform.detail_rows` rows.
pub const Detail = View(config.waveform.detail_rows);

/// What is published of a lane's window: one value, so its rows and the load they are of
/// are never of two loads.
pub fn View(comptime rows: u32) type {
    return struct {
        pub const count = rows;
        /// The load it is of; null for a lane with nothing loaded.
        of: ?arena.Loaded = null,
        /// The track's row that `columns[0]` is: the window is the rows from it.
        first: u32 = 0,
        /// Which rows of the window are made. One that is not is not yet known.
        made: std.StaticBitSet(rows) = .empty,
        columns: [rows]Column = @splat(.{ .peak = 0, .low = 0, .mid = 0, .high = 0 }),
    };
}

/// A lane's window as it is made: from each page as it is made, and moved with the
/// playhead. `rows` is the window's, `row_span` a row's frames, `page_frames` a page's.
pub fn Builder(comptime rows: u32, comptime row_span: u32, comptime page_frames: u32) type {
    comptime {
        // a row lies in one page or across two, never more
        std.debug.assert(row_span <= page_frames);
        // a window's quarter is where the playhead may go before it moves
        std.debug.assert(rows % 4 == 0);
    }
    return struct {
        const Self = @This();

        view: View(rows) = .{},
        /// The track's length, in the arena's frames.
        frames: u32 = 0,
        /// For a row across two pages, which of them have been taken in: the first, the
        /// second. A row in one page is made when that page is.
        early: std.StaticBitSet(rows) = .empty,
        late: std.StaticBitSet(rows) = .empty,

        /// A track is loaded: its window from its start, nothing of it made.
        pub fn begin(self: *Self, of: arena.Loaded, frames: u32) void {
            self.* = .{ .view = .{ .of = of }, .frames = frames };
            self.silencePastEnd();
        }

        /// The lane holds nothing.
        pub fn clear(self: *Self) void {
            self.* = .{};
        }

        /// The playhead is in this row: the window moves when it has left its middle half,
        /// to have the playhead at its middle. True when it moved: the rows it gained are
        /// to be made from the pages there are (`wants`, `page`).
        pub fn follow(self: *Self, row: u32) bool {
            if (self.frames == 0) return false;
            const first = self.view.first;
            if (row >= first + rows / 4 and row < first + rows / 4 * 3) return false;
            const to = row -| rows / 2;
            if (to == first) return false;
            var moved: Self = .{ .view = .{ .of = self.view.of, .first = to }, .frames = self.frames };
            // the rows in both windows are kept, with what was taken in of them
            var r: u32 = @max(first, to);
            while (r < @min(first, to) + rows) : (r += 1) {
                const from_i = r - first;
                const to_i = r - to;
                moved.view.columns[to_i] = self.view.columns[from_i];
                moved.view.made.setValue(to_i, self.view.made.isSet(from_i));
                moved.early.setValue(to_i, self.early.isSet(from_i));
                moved.late.setValue(to_i, self.late.isSet(from_i));
            }
            self.* = moved;
            self.silencePastEnd();
            return true;
        }

        /// Whether a page holds frames of a row of the window not yet made, that it has not
        /// given already: it is then worth taking in.
        pub fn wants(self: *const Self, track_page: u32) bool {
            const span = self.rowsOf(track_page) orelse return false;
            var i = span.from;
            while (i < span.to) : (i += 1) {
                if (self.view.made.isSet(i)) continue;
                const pages = self.pagesOf(i);
                if (pages.first == pages.last) return true;
                if (track_page == pages.first and !self.early.isSet(i)) return true;
                if (track_page == pages.last and !self.late.isSet(i)) return true;
            }
            return false;
        }

        /// The pages a row of the window lies in: one, or two.
        fn pagesOf(self: *const Self, i: u32) struct { first: u32, last: u32 } {
            const row_first = (self.view.first + i) * row_span;
            const row_end = @min(row_first + row_span, self.frames);
            return .{ .first = row_first / page_frames, .last = (row_end - 1) / page_frames };
        }

        /// A page of the track: `frames` are its frames, as many as the track has in that
        /// page. True when a row was made by it: the window is then worth publishing again.
        pub fn page(self: *Self, track_page: u32, frames: []const [2]f32) bool {
            const span = self.rowsOf(track_page) orelse return false;
            const page_first = track_page * page_frames;
            const page_end = page_first + @as(u32, @intCast(frames.len));
            var made_one = false;
            var i = span.from;
            while (i < span.to) : (i += 1) {
                if (self.view.made.isSet(i)) continue;
                const row_first = (self.view.first + i) * row_span;
                const row_end = @min(row_first + row_span, self.frames);
                const from = @max(row_first, page_first);
                const to = @min(row_end, page_end);
                var peak: f32 = 0;
                if (to > from) for (frames[from - page_first .. to - page_first]) |frame| {
                    peak = @max(peak, @max(@abs(frame[0]), @abs(frame[1])));
                };
                const level: u8 = @intFromFloat(@min(255.0, peak * 256.0));
                self.view.columns[i].peak = @max(self.view.columns[i].peak, level);
                // made when every page the row lies in has been taken in
                const pages = self.pagesOf(i);
                if (pages.first == pages.last) {
                    self.view.made.set(i);
                } else {
                    if (track_page == pages.first) self.early.set(i) else self.late.set(i);
                    if (self.early.isSet(i) and self.late.isSet(i)) self.view.made.set(i);
                }
                if (self.view.made.isSet(i)) made_one = true;
            }
            return made_one;
        }

        /// The window's rows a page lies in, as indices into it; null when none.
        fn rowsOf(self: *const Self, track_page: u32) ?struct { from: u32, to: u32 } {
            if (self.frames == 0) return null;
            const page_first = @as(u64, track_page) * page_frames;
            if (page_first >= self.frames) return null;
            const page_last = @min(page_first + page_frames, self.frames) - 1;
            const first_row: u64 = page_first / row_span;
            const last_row: u64 = page_last / row_span;
            const window_end: u64 = @as(u64, self.view.first) + rows;
            if (last_row < self.view.first or first_row >= window_end) return null;
            return .{
                .from = @intCast(@max(first_row, self.view.first) - self.view.first),
                .to = @intCast(@min(last_row + 1, window_end) - self.view.first),
            };
        }

        /// Rows of the window past the track's end are silence, and made.
        fn silencePastEnd(self: *Self) void {
            var i: u32 = 0;
            while (i < rows) : (i += 1) {
                const row_first = @as(u64, self.view.first + i) * row_span;
                if (row_first >= self.frames) {
                    self.view.columns[i].peak = 0;
                    self.view.made.set(i);
                }
            }
        }
    };
}

const testing = std.testing;

/// Windows of 16 rows of 10 frames, pages of 32 frames: a row in one page or across two.
const Small = Builder(16, 10, 32);
const of_a: arena.Loaded = .{ .lane = 0, .load = 1 };

/// A page whose frame i is `level` times (i + 1) / 32 on the left, nothing on the right.
fn rising(level: f32) [32][2]f32 {
    var frames: [32][2]f32 = undefined;
    for (&frames, 0..) |*f, i| f.* = .{ level * @as(f32, @floatFromInt(i + 1)) / 32.0, 0 };
    return frames;
}

test "the program's row is a hundredth of a second of the arena's frames" {
    try testing.expectEqual(@as(u32, 441), row_frames);
    try testing.expectEqual(@as(u32, 100), arena.convert.rate / row_frames);
}

test "rows within one page are made with it, each the largest sample of its frames; a row across two pages waits for both" {
    var b: Small = .{};
    // 320 frames: 32 rows, 10 pages
    b.begin(of_a, 320);
    try testing.expectEqual(@as(?arena.Loaded, of_a), b.view.of);
    try testing.expectEqual(@as(usize, 0), b.view.made.count());
    // page 0 holds rows 0, 1 and 2 whole, and the start of row 3 (frames 30 to 39)
    try testing.expect(b.page(0, &rising(1.0)));
    try testing.expect(b.view.made.isSet(0) and b.view.made.isSet(2));
    try testing.expect(!b.view.made.isSet(3));
    // row 0 is frames 0 to 9: the largest is the tenth, 10/32 of full scale
    try testing.expectEqual(@as(u8, 80), b.view.columns[0].peak);
    try testing.expectEqual(@as(u8, 240), b.view.columns[2].peak);
    // page 1 finishes row 3, which takes the larger of its two parts
    try testing.expect(b.wants(1));
    try testing.expect(b.page(1, &rising(0.5)));
    try testing.expect(b.view.made.isSet(3));
    try testing.expectEqual(@as(u8, 255), b.view.columns[3].peak);
}

test "pages out of order and twice: a row is made once both its pages are taken in, whichever comes first; a page taken again changes nothing" {
    var b: Small = .{};
    b.begin(of_a, 320);
    // page 1 is frames 32 to 63: rows 4 and 5 whole, made; the end of row 3, which is not
    try testing.expect(b.page(1, &rising(0.5)));
    try testing.expect(b.view.made.isSet(4) and b.view.made.isSet(5));
    try testing.expect(!b.view.made.isSet(3));
    // taken in again, it is still the later part of row 3 alone
    try testing.expect(!b.page(1, &rising(0.5)));
    try testing.expect(!b.view.made.isSet(3));
    _ = b.page(0, &rising(1.0));
    try testing.expect(b.view.made.isSet(3));
    // row 6 lies across pages 1 and 2: page 1 has given its part, page 2 has not
    try testing.expect(!b.wants(0) and !b.wants(1));
    try testing.expect(b.wants(2));
    try testing.expect(!b.page(0, &rising(1.0)));
}

test "the window follows the playhead: still while it is in its middle half; moved to have it at its middle, keeping what both windows hold; a page then wanted for the rows gained" {
    var b: Small = .{};
    // 1,000 frames: 100 rows, 32 pages
    b.begin(of_a, 1000);
    // pages 0 and 1, frames 0 to 63: rows 0 to 5 made; row 6 (frames 60 to 69) waits
    _ = b.page(0, &rising(1.0));
    _ = b.page(1, &rising(1.0));
    try testing.expect(!b.follow(4));
    try testing.expect(!b.follow(11));
    // row 12 is past the middle half (rows 4 to 11): the window starts at row 4
    try testing.expect(b.follow(12));
    try testing.expectEqual(@as(u32, 4), b.view.first);
    // rows 4 and 5 are kept, made, as the window's first two; row 6 is not made
    try testing.expect(b.view.made.isSet(0) and b.view.made.isSet(1));
    try testing.expect(!b.view.made.isSet(2));
    // row 4 is frames 40 to 49, page 1's 9th to 18th: 18/32 of full scale
    try testing.expectEqual(@as(u8, 144), b.view.columns[0].peak);
    try testing.expectEqual(@as(u8, 224), b.view.columns[1].peak);
    // page 0 holds none of the window's rows; page 1 gave row 6's start, page 2 has the rest
    try testing.expect(!b.wants(0) and !b.wants(1));
    try testing.expect(b.wants(2));
    // a jump far on: nothing kept, the pages there wanted, the ones behind not
    try testing.expect(b.follow(60));
    try testing.expectEqual(@as(u32, 52), b.view.first);
    try testing.expectEqual(@as(usize, 0), b.view.made.count());
    try testing.expect(!b.wants(0));
    try testing.expect(b.wants(17));
    // and back before the track's start: the window starts at its first row
    try testing.expect(b.follow(3));
    try testing.expectEqual(@as(u32, 0), b.view.first);
}

test "rows past the track's end are silence and made; a short last page makes its last row; nothing loaded, nothing made" {
    var b: Small = .{};
    // 95 frames: rows 0 to 9, the last of 5 frames; the window's rows 10 to 15 are past it
    b.begin(of_a, 95);
    try testing.expect(b.view.made.isSet(10) and b.view.made.isSet(15));
    try testing.expect(!b.view.made.isSet(9));
    const last = rising(1.0);
    // page 2 is frames 64 to 94: 31 of them
    _ = b.page(2, last[0..31]);
    _ = b.page(1, &rising(1.0));
    try testing.expect(b.view.made.isSet(9));
    try testing.expectEqual(@as(u8, 248), b.view.columns[9].peak);
    try testing.expect(!b.wants(3));
    b.clear();
    try testing.expectEqual(@as(?arena.Loaded, null), b.view.of);
    try testing.expect(!b.page(0, &rising(1.0)));
    try testing.expect(!b.follow(40));
}
