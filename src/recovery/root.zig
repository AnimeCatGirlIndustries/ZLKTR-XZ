//! The recovery image's own tools: the two programs the controller's software runs over
//! SSH on a unit booted into recovery, beside the packaged flash tools
//! (docs/components/recovery/spec/README.md). Each is its decisions here, pure, and a
//! program that joins them to the kernel's calls (src/os/). This file is the map: one line
//! a file.
//!
//!   block               what `mtd-block-write` decides: its arguments, the device and place
//!                       accepted, a raw erase block's length and pages
//!   restart             what `recovery-reboot` decides: its word, and whether this machine
//!                       may be restarted so
//!   mtd_block_write     the program: one raw erase block written to a NAND partition
//!   recovery_reboot     the program: the kernel asked to restart with a word
pub const block = @import("block.zig");
pub const restart = @import("restart.zig");

test {
    _ = block;
    _ = restart;
}
