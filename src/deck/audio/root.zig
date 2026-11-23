//! The deck's audio out: the kernel's PCM device a deck's blocks are written to. This file
//! is the map: one line a file. The deck's thread that writes a device is not here yet
//! (docs/components/deck/notes/deck-thread-plan.md, DS5).
//!
//!   pcm     the kernel's PCM interface as data: its records, its requests, what a deck asks of a device
//!   words   a deck's block as the device's 24-bit words; clips counted
//!   Output  one deck's device, owned: found, opened, prepared, written, asked where it is
pub const pcm = @import("pcm.zig");
pub const words = @import("words.zig");
pub const Output = @import("Output.zig");

test {
    _ = pcm;
    _ = words;
    _ = Output;
}
