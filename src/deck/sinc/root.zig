//! The windowed-sinc engine: a track's frames become a block at the deck's speed, forwards
//! or backwards, from a stop to the fastest the wheel is spun, pitch following speed; and a
//! file at a rate that is not the output's plays at its own pitch. This file is the map:
//! one line a file. Every file here is pure; the deck that calls it, and the audio it
//! reads, are not here yet (docs/components/deck/notes/sinc-plan.md, part B). Its numbers
//! are the deck's configuration's (`config.sinc`).
//!
//!   position   a place in a track and a step through it, as whole numbers; a block's walk
//!   reach      which frames of its track a block reads: at most two spans
//!   resample   the block made from those frames
pub const position = @import("position.zig");
pub const reach = @import("reach.zig");
pub const resample = @import("resample.zig");

test {
    _ = position;
    _ = reach;
    _ = resample;
}
