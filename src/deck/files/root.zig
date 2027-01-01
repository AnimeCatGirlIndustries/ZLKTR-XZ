//! Files, whatever holds them: a drive in one of the unit's sockets, or another device. The
//! vocabulary of what is asked and what comes back, the table of what is in flight and a
//! file written whole are zlktr-core's (`core.files`, its docs/spec/files.md); the thread's
//! ring under them, and a drive's directory listed, are the deck's; nothing here waits. This
//! file is the map: one line a file. Another device's session is zlktr-core's link (its
//! docs/spec/ninep.md, The link).
//!
//!   Files    the files in hand and the ring: an op queued, a completion as its result
//!   dir      a drive's directory listed, by the thread that may wait on the drive
pub const files = @import("Files.zig");
pub const dir = @import("dir.zig");

pub const Files = files.Files;

test {
    _ = files;
    _ = dir;
}
