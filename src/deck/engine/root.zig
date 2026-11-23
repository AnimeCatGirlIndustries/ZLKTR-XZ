//! The engine: what a deck plays. This file is the map: one line a file. Every file here is
//! pure: a deck's thread hands in what it has and publishes what comes back; nothing here
//! stores an atomic, reads a clock or writes a device.
//!
//!   block   a track deck's block: a set's stems read from the arena, summed, and made the block by the sinc engine
pub const block = @import("block.zig");

test {
    _ = block;
}
