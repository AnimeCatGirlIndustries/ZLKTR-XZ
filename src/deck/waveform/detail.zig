//! A track's detail waveform around a deck's playhead as it is published: a window of rows,
//! each a hundredth of a second of the track, made by zlktr-core's `audio.waveform.Detail`
//! as the disk thread makes the track's pages and as the playhead moves, and read by
//! whatever draws the track scrolling past it, with the load it is of beside it. One type
//! below both, as the overview is.
const std = @import("std");
const core = @import("zlktr_core");
const config = @import("../config.zig");
const arena = @import("../arena/root.zig");
const overview = @import("overview.zig");

pub const Column = overview.Column;

/// Frames of the arena in a row: a hundredth of a second at its rate, whatever the file's.
pub const row_frames: u32 = core.model.waveform.detailRowFrames(config.arena.rate).?;

/// What is published of a lane's window: one value, so its rows and the load they are of
/// are never of two loads. `config.waveform.detail_rows` rows.
pub const Detail = struct {
    pub const count = config.waveform.detail_rows;
    /// The load it is of; null for a lane with nothing loaded.
    of: ?arena.Loaded = null,
    /// The track's row that `columns[0]` is: the window is the rows from it.
    first: u32 = 0,
    /// Which rows of the window are made. One that is not is not yet known.
    made: std.StaticBitSet(count) = .empty,
    columns: [count]Column = @splat(.{ .peak = 0, .low = 0, .mid = 0, .high = 0 }),
};

const testing = std.testing;

test "the program's row is a hundredth of a second of the arena's frames" {
    try testing.expectEqual(@as(u32, 441), row_frames);
    try testing.expectEqual(@as(u32, 100), config.arena.rate / row_frames);
}
