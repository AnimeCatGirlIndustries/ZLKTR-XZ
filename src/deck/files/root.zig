//! Files, whatever holds them: a drive in one of the unit's sockets, or another device.
//! One vocabulary of what is asked and what comes back, a table of what is in flight, and
//! the thread's ring under them; nothing here waits. This file is the map: one line a file.
//! What reads through it (the containers' headers, the reader, a lane's load, the disk
//! thread) is not here yet (docs/components/deck/notes/files-plan.md).
//!
//!   op       what is asked of a file and what comes back: `Op`, `Done`, `Fault`, a path
//!   Flights  the ops in flight: who asked, of which volume, by when
//!   Files    the files in hand and the ring: an op queued, a completion as its result
//!   Window   what has arrived of a file, for a header's parser to read through
pub const op = @import("op.zig");
pub const flights = @import("Flights.zig");
pub const files = @import("Files.zig");
pub const Window = @import("Window.zig").Window;

pub const Op = op.Op;
pub const Done = op.Done;
pub const Fault = op.Fault;
pub const Volume = op.Volume;
pub const File = op.File;
pub const Path = op.Path;
pub const Files = files.Files;

test {
    _ = op;
    _ = flights;
    _ = files;
    _ = @import("Window.zig");
}
