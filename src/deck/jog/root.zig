//! The jog wheel, read on the deck's own thread (spec/controls.md, "The jog's reply" and
//! "The jog tracker"). This file is the map: one line a file.
//!
//!   reply     a jog's reply: the one table of what its bytes say
pub const reply = @import("reply.zig");

test {
    _ = reply;
}
