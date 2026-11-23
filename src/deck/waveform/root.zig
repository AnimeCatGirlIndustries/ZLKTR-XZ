//! Waveforms: what is drawn of a track's audio, made as the track is loaded. This file is
//! the map: one line a file.
//!
//!   overview   the whole track as a fixed count of columns, each its frames' largest sample
//!   detail     a window of rows around a deck's playhead, a hundredth of a second each
pub const overview = @import("overview.zig");
pub const detail = @import("detail.zig");

pub const Overview = overview.Overview;
pub const Detail = detail.Detail;

test {
    _ = overview;
    _ = detail;
}
