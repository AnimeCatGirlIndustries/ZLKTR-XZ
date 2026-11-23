//! Drives and what is loaded from them: a drive's life in a socket, a lane's from a load to
//! its unload, a file written whole. This file is the map: one line a file. Most of it is
//! not here yet (docs/components/deck/notes/files-plan.md, steps T4 to T10).
//!
//!   drive   what a block device in a socket holds, by its first sector
pub const drive = @import("drive.zig");

test {
    _ = drive;
}
