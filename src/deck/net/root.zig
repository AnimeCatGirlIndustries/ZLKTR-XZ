//! The deck on the network: its own 9P server and pairing (docs/components/deck/notes/
//! peer-plan.md). This file is the map: one line a file. The thread is
//! `threads/Net.zig`.
//!
//!   identity  the deck's uid, from the unit's identity as the supervisor records it
//!   pairing   the code shown, the session keys kept, and what the screen draws of them
//!   tree      the tree served, as zlktr-core's server machine asks it of a host
//!   request   what the network thread is asked, and the ring it is asked on
pub const identity = @import("identity.zig");
pub const pairing = @import("pairing.zig");
pub const tree = @import("tree.zig");
pub const request = @import("request.zig");

pub const Request = request.Request;

test {
    _ = identity;
    _ = pairing;
    _ = tree;
    _ = request;
}
