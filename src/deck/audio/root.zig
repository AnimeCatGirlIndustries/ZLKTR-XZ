//! The deck's audio out: the kernel's PCM device a deck's blocks are written to. This file
//! is the map: one line a file. Both files here are pure; the device that is opened and
//! written with them, and the deck's thread that writes it, are not here yet
//! (docs/components/deck/notes/deck-thread-plan.md, DS4 and DS5).
//!
//!   pcm     the kernel's PCM interface as data: its records, its requests, what a deck asks of a device
//!   words   a deck's block as the device's 24-bit words; clips counted
pub const pcm = @import("pcm.zig");
pub const words = @import("words.zig");

test {
    _ = pcm;
    _ = words;
}
