//! The program's threads: a body each, where what decides is joined to what it acts on.
//! This file is the map: one line a file.
//!
//!   Disk    the one thread that touches a drive: its ring, the kernel's device events, a
//!           drive's life carried out
pub const Disk = @import("Disk.zig");

test {
    _ = Disk;
}
