//! Signal processing with no deck in it: what a resampler, and later resynthesis, are made
//! of. This file is the map: one line a file. Every file here is pure and holds no state of
//! its own: its numbers are the deck's configuration's and its memory is the caller's.
//!
//!   window   windows as functions of a place: the Kaiser window
//!   kernel   a windowed sinc as one table, and the one frame it makes from the frames around a place
pub const window = @import("window.zig");
pub const kernel = @import("kernel.zig");

test {
    _ = window;
    _ = kernel;
}
