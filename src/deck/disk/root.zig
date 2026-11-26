//! Drives and what is loaded from them: a drive's life in a socket, a lane's from a load to
//! its unload, a file written whole. This file is the map: one line a file. Most of it is
//! not here yet (docs/components/deck/notes/files-plan.md, steps T4 to T10).
//!
//!   drive   what a block device in a socket holds, by its first sector
//!   volume  a drive's life in one socket: found, checked, mounted, pulled, ejected
//!   Mounter the helper thread: a drive mounted and unmounted, off the disk thread
//!   lane    what the disk thread says of the track a lane holds, and which lane is a deck's
//!   request what the disk thread is asked, and the ring it is asked on
//!   io      who asks an op of the thread's files, and which volume is which
//!   Loader  a lane's load: which file, read whole into the load region, its pages made in the arena, its overview, what it says
//!   whole   a file written whole on a drive by core's rule
//!   preferences a DJ's settings kept on a drive's deck.conf: written 5 s after the last change a hand made
//!   convert which of a file's frames a page needs, and the page made from them: stored, or converted from another rate
pub const drive = @import("drive.zig");
pub const volume = @import("volume.zig");
pub const Mounter = @import("Mounter.zig");
pub const lane = @import("lane.zig");
pub const request = @import("request.zig");
pub const io = @import("io.zig");
pub const Loader = @import("Loader.zig");
pub const convert = @import("convert.zig");
pub const whole = @import("whole.zig");
pub const preferences = @import("preferences.zig");
pub const browser = @import("browser.zig");

pub const Request = request.Request;

test {
    _ = drive;
    _ = volume;
    _ = Mounter;
    _ = lane;
    _ = request;
    _ = io;
    _ = Loader;
    _ = convert;
    _ = whole;
    _ = preferences;
    _ = browser;
}
