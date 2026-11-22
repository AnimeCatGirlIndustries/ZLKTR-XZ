//! Musical time on the deck: the clocks there are, and what follows them. This file is the
//! map: one line a file. Every file here is pure: what it is told goes in as values and what
//! it decides comes out as values; the timing thread that runs them is the runtime's.
//!
//!   timeline    a clock as a level: a tempo, and a beat at a time
//!   midi        MIDI clock out: the time of each tick of a clock
pub const timeline = @import("timeline.zig");
pub const midi = @import("midi.zig");

test {
    _ = timeline;
    _ = midi;
}
