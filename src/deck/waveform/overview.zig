//! A track's overview as it is published: the whole track as a fixed count of columns, made
//! by zlktr-core's `audio.waveform.Overview` as the disk thread makes the track's pages, and
//! read by whatever draws it, with the load it is of beside it
//! (docs/components/deck/spec/files.md, "Waveforms"). One type below both: the screen
//! imports it and adds nothing.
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
