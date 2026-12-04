//! The deck on the network: its own 9P server and pairing (docs/components/deck/spec/
//! net.md). This file is the map: one line a file. The thread is
//! `threads/Net.zig`.
//!
//!   identity  the deck's uid, from the unit's identity as the supervisor records it
//!   pairing   the code shown, the session keys kept, and what the screen draws of them
//!   tree      the tree served, as zlktr-core's server machine asks it of a host
//!   request   what the network thread is asked, and the ring it is asked on
//!   found     a device discovery heard, as it is published: with the key kept for it
//!   outgoing  the outgoing 9P connection, as the disk thread publishes it
//!   plays     plays to report to the device that holds the file: the list, and the ask on its ctl
//!   multicast the mDNS group's socket and the interface it is joined on
//!
//! Discovery is zlktr-core's (`core.discovery`); the network thread gives it the time, the
//! deck's addresses and each datagram, and sends what it gives back.
pub const identity = @import("identity.zig");
pub const pairing = @import("pairing.zig");
pub const tree = @import("tree.zig");
pub const found = @import("found.zig");
pub const request = @import("request.zig");
pub const outgoing = @import("outgoing.zig");
pub const plays = @import("plays.zig");
pub const multicast = @import("multicast.zig");

pub const Request = request.Request;
pub const Found = found.Found;
pub const Outgoing = outgoing.Outgoing;

test {
    _ = identity;
    _ = pairing;
    _ = tree;
    _ = request;
    _ = outgoing;
    _ = plays;
}
