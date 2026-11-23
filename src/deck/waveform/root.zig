//! Waveforms: what is drawn of a track's audio, made as the track is loaded. This file is
//! the map: one line a file.
//!
//!   overview   the whole track as a fixed count of columns, each its frames' largest sample
pub const overview = @import("overview.zig");

pub const Overview = overview.Overview;

test {
    _ = overview;
}
