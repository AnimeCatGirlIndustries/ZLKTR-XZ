//! A waveform's arithmetic: which of a track's columns or rows a pixel row of a strip
//! shows, and what a row looks like at a width. It is here so that every display draws the same
//! waveform from the same command.
//!
//! A whole track's waveform is a run of columns from its start (zlktr-core's `Column`: a
//! peak and three bands). A strip shows the whole track down its height, its start at the
//! top, one pixel row a share of the columns; a row is a bar about the strip's middle, as
//! wide as the greatest peak among them. Whole numbers throughout; every function's work is
//! a few sums or, for a row, the columns it shows, at most the columns over the height.
//!
//! A scrolling strip shows a track's detail rows (zlktr-core's: a hundredth of a second
//! each), one a pixel row, with time running up the picture (what comes later is above) or
//! down it. A place in the track is a count of rows in 256ths, signed: row `r` is from
//! `r * 256` up to `(r + 1) * 256`. A pixel row shows the row its middle lies in.
//! docs/components/deck/notes/ui-plan.md, A waveform.
const std = @import("std");
const core = @import("zlktr_core");

pub const Column = core.model.waveform.Column;

/// A whole track's waveform, as a display is given it for a frame: its columns, and how
/// many of them from the start are made. A view: the columns are the caller's and stay as
/// they are while the frame is drawn.
pub const Whole = struct {
    filled: u16,
    columns: []const Column,

    /// No waveform: a strip of it draws nothing.
    pub const none: Whole = .{ .filled = 0, .columns = &.{} };
};

/// A window of a track's detail rows, as a display is given it for a frame: the rows from
/// the track's row `first`, and a bit a row that says it is made (in words of `usize`, the
/// first row in the first word's lowest bit). `key` names the load the rows are of: a made
/// row of one key and one number is the same from frame to frame, so a display may keep
/// what it drew of it. A view: the caller's, unchanged while the frame is drawn.
pub const Window = struct {
    key: u64,
    first: u32,
    columns: []const Column,
    made: []const usize,

    pub const none: Window = .{ .key = 0, .first = 0, .columns = &.{}, .made = &.{} };

    fn isMade(w: Window, i: usize) bool {
        const bits = @bitSizeOf(usize);
        return (w.made[i / bits] >> @intCast(i % bits)) & 1 != 0;
    }
};

/// A frame's waveform, of either kind, as a display is given it by its source's number.
pub const Source = union(enum) {
    whole: Whole,
    window: Window,
};

/// 256ths in a row.
pub const one = 256;

/// Which way time runs on a scrolling strip.
pub const Way = enum { up, down };

/// The place in the track at a strip's top edge, for a strip whose pixel row `at_y` shows
/// the place `playhead`: the strip's top is the picture's row `y`. Time running up, the
/// playhead is at the foot of row `at_y`; running down, at its top. So a playhead on a
/// whole row puts exactly that row on `at_y`, either way.
pub fn top(playhead: i32, y: i16, at_y: i16, way: Way) i32 {
    const rows: i64 = @as(i64, at_y) - y;
    const place: i64 = switch (way) {
        .up => @as(i64, playhead) + (rows + 1) * one,
        .down => @as(i64, playhead) - rows * one,
    };
    return std.math.lossyCast(i32, place);
}

/// The track's row pixel row `k` of a strip shows, counted from its top, for the place
/// `top_place` at its top edge: the row its middle lies in. May be before the track's start.
pub fn rowAt(top_place: i32, way: Way, k: u16) i64 {
    const down: i64 = @as(i64, k) * one + one / 2;
    const middle: i64 = switch (way) {
        .up => @as(i64, top_place) - down,
        .down => @as(i64, top_place) + down,
    };
    return @divFloor(middle, one);
}

/// The row a scrolling strip shows at its pixel row `k`: the window's row there when it is
/// made; not read yet when the window does not hold it, or holds it unmade; no track before
/// the track's start.
pub fn windowRow(top_place: i32, way: Way, k: u16, w: Window) Row {
    const row = rowAt(top_place, way, k);
    if (row < 0) return .outside;
    if (row < w.first) return .unread;
    const i: u64 = @intCast(row - w.first);
    if (i >= w.columns.len) return .unread;
    return if (w.isMade(@intCast(i))) .{ .read = w.columns[@intCast(i)] } else .unread;
}

/// A row of a waveform, as it is drawn.
pub const Row = union(enum) {
    /// What its columns say: the greatest of each field among them.
    read: Column,
    /// A row of the track whose audio has not been read yet.
    unread,
    /// No track there.
    outside,
};

/// What a row looks like across a strip: lit from the strip's middle `reach` pixels each
/// way, at `cover` of the command's ink, under the command's own cover. Nothing else of the
/// pixel row is touched.
pub const Look = struct {
    reach: u16,
    cover: u8,
};

/// The cover of a row not read yet: an even faint band the whole width, so a track that is
/// loading shows where it will be (xzii display/Painter.zig:401, `unread_coverage`).
pub const unread_cover: u8 = 0x30;
/// A read row's cover with nothing in its high band, and the most the band adds: a bar is
/// brighter where the track has more treble (xzii display/Painter.zig:423).
pub const read_cover: u8 = 160;
pub const high_adds: u8 = 95;

comptime {
    std.debug.assert(@as(u32, read_cover) + high_adds == 255);
}

/// The look of `row` across a strip `w` pixels wide. A read row is a bar about the middle
/// as wide as its peak, rounded up so that any sound at all shows: a peak of full scale
/// reaches both edges. An odd width's last pixel is outside the two halves.
pub fn look(row: Row, w: u16) Look {
    const half: u32 = w / 2;
    return switch (row) {
        .read => |c| .{
            .reach = @intCast((@as(u32, c.peak) * half + 254) / 255),
            .cover = @intCast(read_cover + @as(u32, c.high) * high_adds / 255),
        },
        .unread => .{ .reach = @intCast(half), .cover = unread_cover },
        .outside => .{ .reach = 0, .cover = 0 },
    };
}

/// Whether the pixel `x` of a strip `w` wide is lit by a row that reaches `reach` each way
/// from the middle: the two halves are `w / 2` each, the middle between them.
pub fn lit(x: u16, w: u16, reach: u16) bool {
    const half = w / 2;
    const from_middle = if (x >= half) x - half else half - 1 - x;
    return from_middle < reach;
}

/// The columns of a whole track that pixel row `k` of a strip `h` rows tall shows: `first`
/// and the `count` from it, at least one and at most the columns over the height, rounded up.
pub const Columns = struct {
    first: u16,
    count: u16,
};

pub fn columnsOf(k: u16, h: u16, columns: u16) Columns {
    std.debug.assert(k < h and columns != 0);
    const first: u32 = @as(u32, k) * columns / h;
    const end: u32 = @max(first + 1, (@as(u32, k) + 1) * columns / h);
    return .{ .first = @intCast(first), .count = @intCast(end - first) };
}

/// The row a strip `h` rows tall shows at `k` of the whole track `w`: the greatest of each
/// field among its columns while all of them are made; not read yet while any is not.
pub fn wholeRow(k: u16, h: u16, w: Whole) Row {
    if (w.columns.len == 0) return .outside;
    const of = columnsOf(k, h, @intCast(w.columns.len));
    if (of.first + of.count > w.filled) return .unread;
    var most: Column = .{ .peak = 0, .low = 0, .mid = 0, .high = 0 };
    for (w.columns[of.first..][0..of.count]) |c| {
        most = .{ .peak = @max(most.peak, c.peak), .low = @max(most.low, c.low), .mid = @max(most.mid, c.mid), .high = @max(most.high, c.high) };
    }
    return .{ .read = most };
}

const testing = std.testing;

/// A column with this peak and this much in its high band, and nothing in the others.
fn column(peak: u8, high: u8) Column {
    return .{ .peak = peak, .low = 0, .mid = 0, .high = high };
}

test "a read row is a bar as wide as its peak: full scale reaches the edges, silence is nothing, any sound shows" {
    try testing.expectEqual(@as(u16, 16), look(.{ .read = column(255, 0) }, 32).reach);
    try testing.expectEqual(@as(u16, 0), look(.{ .read = column(0, 0) }, 32).reach);
    try testing.expectEqual(@as(u16, 1), look(.{ .read = column(1, 0) }, 32).reach);
    // half of full scale across 20 pixels: 10 a side, 5.02 of them, rounded up
    try testing.expectEqual(@as(u16, 6), look(.{ .read = column(128, 0) }, 20).reach);
    // an odd width's two halves leave its last pixel out
    try testing.expectEqual(@as(u16, 7), look(.{ .read = column(255, 0) }, 15).reach);
}

test "a read row's cover is from its high band" {
    try testing.expectEqual(read_cover, look(.{ .read = column(200, 0) }, 32).cover);
    try testing.expectEqual(@as(u8, 255), look(.{ .read = column(200, 255) }, 32).cover);
    try testing.expectEqual(@as(u8, 160 + 47), look(.{ .read = column(200, 128) }, 32).cover);
}

test "a row not read is a faint band the whole width, and no track is nothing" {
    try testing.expectEqual(Look{ .reach = 16, .cover = unread_cover }, look(.unread, 32));
    try testing.expectEqual(Look{ .reach = 0, .cover = 0 }, look(.outside, 32));
}

test "the pixels a reach lights: from the middle out, the same each side" {
    // 20 wide: the middle is between 9 and 10
    for (0..20) |x| try testing.expectEqual(x == 9 or x == 10, lit(@intCast(x), 20, 1));
    for (0..20) |x| try testing.expectEqual(x >= 7 and x <= 12, lit(@intCast(x), 20, 3));
    for (0..20) |x| try testing.expect(lit(@intCast(x), 20, 10));
    for (0..20) |x| try testing.expect(!lit(@intCast(x), 20, 0));
}

test "a whole track down a strip: every column is shown once, in order, by some pixel row" {
    // 1,024 columns down 424 rows: two or three a row
    var next: u32 = 0;
    for (0..424) |k| {
        const c = columnsOf(@intCast(k), 424, 1_024);
        try testing.expectEqual(next, @as(u32, c.first));
        try testing.expect(c.count == 2 or c.count == 3);
        next += c.count;
    }
    try testing.expectEqual(@as(u32, 1_024), next);
}

test "a whole track down a strip taller than its columns: a column a row, some shown twice" {
    for (0..2_048) |k| {
        const c = columnsOf(@intCast(k), 2_048, 1_024);
        try testing.expectEqual(@as(u16, 1), c.count);
        try testing.expectEqual(@as(u16, @intCast(k / 2)), c.first);
    }
}

test "a row is the greatest of its columns while all are made, not read while any is not, nothing with no track" {
    // four columns down two rows: two a row
    const columns = [4]Column{ column(10, 0), column(200, 3), column(50, 9), column(60, 1) };
    const all: Whole = .{ .filled = 4, .columns = &columns };
    try testing.expectEqual(Row{ .read = column(200, 3) }, wholeRow(0, 2, all));
    try testing.expectEqual(Row{ .read = column(60, 9) }, wholeRow(1, 2, all));
    // three made: the second row's last is not
    const loading: Whole = .{ .filled = 3, .columns = &columns };
    try testing.expectEqual(Row{ .read = column(200, 3) }, wholeRow(0, 2, loading));
    try testing.expectEqual(Row.unread, wholeRow(1, 2, loading));
    try testing.expectEqual(Row.outside, wholeRow(0, 2, .none));
}

test "a playhead on a whole row puts that row on its pixel row, time running either way" {
    // a strip from the picture's row 56 down, its row 360 showing the track's row 1,000
    for ([_]Way{ .up, .down }) |way| {
        const t = top(1_000 * one, 56, 360, way);
        try testing.expectEqual(@as(i64, 1_000), rowAt(t, way, 360 - 56));
    }
}

test "time running up, the rows above the playhead's are later, one a pixel row; down, earlier" {
    const up = top(1_000 * one, 56, 360, .up);
    try testing.expectEqual(@as(i64, 1_001), rowAt(up, .up, 360 - 56 - 1));
    try testing.expectEqual(@as(i64, 999), rowAt(up, .up, 360 - 56 + 1));
    try testing.expectEqual(@as(i64, 1_000 + 304), rowAt(up, .up, 0));
    const down = top(1_000 * one, 56, 360, .down);
    try testing.expectEqual(@as(i64, 999), rowAt(down, .down, 360 - 56 - 1));
    try testing.expectEqual(@as(i64, 1_000 - 304), rowAt(down, .down, 0));
}

test "a pixel row shows the row its middle lies in: a playhead part way into a row moves the strip a row at the half" {
    // a quarter in: each pixel row still shows the row it showed on the whole row
    const quarter = top(1_000 * one + 64, 0, 100, .up);
    try testing.expectEqual(@as(i64, 1_000), rowAt(quarter, .up, 100));
    // three quarters in: the next row has come to it
    const most = top(1_000 * one + 192, 0, 100, .up);
    try testing.expectEqual(@as(i64, 1_001), rowAt(most, .up, 100));
}

test "a place at the ends of what a count of rows can say does not overflow" {
    _ = top(std.math.maxInt(i32), -100, 400, .up);
    _ = top(std.math.minInt(i32), 400, -100, .down);
    _ = rowAt(std.math.minInt(i32), .up, std.math.maxInt(u16));
    _ = rowAt(std.math.maxInt(i32), .down, std.math.maxInt(u16));
}

test "a scrolling row: the window's when made, not read when outside it or unmade, nothing before the track" {
    // a window of four rows from row 10: rows 10, 11 and 13 made, 12 not
    const columns = [4]Column{ column(1, 0), column(2, 0), column(3, 0), column(4, 0) };
    const made = [1]usize{0b1011};
    const w: Window = .{ .key = 1, .first = 10, .columns = &columns, .made = &made };
    // time running down from row 9 at the strip's top: pixel row k shows row 9 + k
    const t = top(9 * one, 0, 0, .down);
    try testing.expectEqual(Row.unread, windowRow(t, .down, 0, w));
    try testing.expectEqual(Row{ .read = column(1, 0) }, windowRow(t, .down, 1, w));
    try testing.expectEqual(Row{ .read = column(2, 0) }, windowRow(t, .down, 2, w));
    try testing.expectEqual(Row.unread, windowRow(t, .down, 3, w));
    try testing.expectEqual(Row{ .read = column(4, 0) }, windowRow(t, .down, 4, w));
    try testing.expectEqual(Row.unread, windowRow(t, .down, 5, w));
    // before the track's start: the strip's top a row before it, and three
    try testing.expectEqual(Row.outside, windowRow(-one, .down, 0, w));
    try testing.expectEqual(Row.outside, windowRow(-3 * one, .down, 0, w));
}
