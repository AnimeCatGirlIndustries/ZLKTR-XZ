//! A track's detail waveform around a deck's playhead as it is published: a window of rows,
//! 200 a second of the track, made by zlktr-core's `audio.waveform.Detail`
//! as the disk thread makes the track's pages and as the playhead moves, and read by
//! whatever draws the track scrolling past it, with the load it is of beside it. One type
//! below both, as the overview is.
const std = @import("std");
const core = @import("zlktr_core");
const config = @import("config");
const arena = @import("../arena/root.zig");
const scene = @import("../screen.zig").scene;

const Column = core.model.waveform.Column;

const rows_per_second = core.constants.waveform.detail_rows_per_second;

/// The first of the arena's frames that is in a track's row, and the row that a frame is in. No
/// row's length is anywhere: at 44,100 Hz one is 221 or 220 frames.
pub fn frameOf(row: u32) u64 {
    return core.model.waveform.rowFrame(row, config.arena.rate, rows_per_second);
}
pub fn rowOf(frame: u32) u32 {
    return @intCast(core.model.waveform.rowAt(frame, config.arena.rate, rows_per_second));
}

/// The rows a lane shows beside its playhead's: what the window is moved to hold.
pub const sight: core.audio.waveform.Sight = .{ .behind = scene.decks.rows_behind, .ahead = scene.decks.rows_ahead };

comptime {
    std.debug.assert(sight.behind + 1 + sight.ahead < config.waveform.detail_rows);
}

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

test "a row's first frame is in it and the frame before in the one before, a page's edge inside a row among them" {
    const page = config.arena.page_frames;
    try std.testing.expectEqual(@as(u32, 18), rowOf(page - 1));
    try std.testing.expectEqual(@as(u32, 18), rowOf(page));
    for (1..2_000) |row| {
        const first: u32 = @intCast(frameOf(@intCast(row)));
        try std.testing.expectEqual(@as(u32, @intCast(row)), rowOf(first));
        try std.testing.expectEqual(@as(u32, @intCast(row - 1)), rowOf(first - 1));
    }
}
