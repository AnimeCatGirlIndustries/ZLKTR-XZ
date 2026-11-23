//! Drives and what is loaded from them: a drive's life in a socket, a lane's from a load to
//! its unload, a file written whole. This file is the map: one line a file. Most of it is
//! not here yet (docs/components/deck/notes/files-plan.md, steps T4 to T10).
//!
//!   drive   what a block device in a socket holds, by its first sector
//!   volume  a drive's life in one socket: found, checked, mounted, pulled, ejected
//!   Mounter the helper thread: a drive mounted and unmounted, off the disk thread
pub const drive = @import("drive.zig");
pub const volume = @import("volume.zig");
pub const Mounter = @import("Mounter.zig");

test {
    _ = drive;
    _ = volume;
    _ = Mounter;
}
