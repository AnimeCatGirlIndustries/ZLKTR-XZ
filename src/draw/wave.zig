//! A waveform's arithmetic: which of a track's columns a pixel row of a strip shows, and
//! what a row looks like at a width. It is here so that every display draws the same
//! waveform from the same command.
//!
//! A whole track's waveform is a run of columns from its start (zlktr-core's `Column`: a
//! peak and three bands). A strip shows the whole track down its height, its start at the
//! top, one pixel row a share of the columns; a row is a bar about the strip's middle, as
//! wide as the greatest peak among them. Whole numbers throughout; every function's work is
//! a few sums or, for a row, the columns it shows, at most the columns over the height.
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
