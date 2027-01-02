//! A track's detail waveform around a deck's playhead as it is published: a window of rows,
//! each a hundredth of a second of the track, made by zlktr-core's `audio.waveform.Detail`
//! as the disk thread makes the track's pages and as the playhead moves, and read by
//! whatever draws the track scrolling past it, with the load it is of beside it. One type
//! below both, as the overview is.
const std = @import("std");
const core = @import("zlktr_core");
const config = @import("config");
const arena = @import("../arena/root.zig");
const scene = @import("../screen.zig").scene;

const Column = core.model.waveform.Column;

/// Frames of the arena in a row: a hundredth of a second at its rate, whatever the file's.
pub const row_frames: u32 = core.model.waveform.detailRowFrames(config.arena.rate).?;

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
