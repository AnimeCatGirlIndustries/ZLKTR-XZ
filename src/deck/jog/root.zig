//! The jog wheel, read on the deck's own thread (spec/controls.md, "The jog's reply" and
//! "The jog tracker"). This file is the map: one line a file.
//!
//!   reply     a jog's reply: the one table of what its bytes say
//!   tracker   the platter's model from every reply: where it is and how fast it turns, at any time
pub const reply = @import("reply.zig");
pub const tracker = @import("tracker.zig");

test {
    _ = reply;
    _ = tracker;
}
