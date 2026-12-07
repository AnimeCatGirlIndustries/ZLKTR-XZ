//! What the network thread is asked: one union on one ring, sent by the controls thread and
//! by nobody else, with the thread's wake after it (docs/components/deck/spec/net.md, "What
//! the controls ask"). A code is shown only when a person at the deck asks: never because of
//! anything on the network (zlktr-core's pairing).
const std = @import("std");
const config = @import("config");
const rt = @import("zlktr_core").rt;

pub const Request = union(enum) {
    /// Show a pairing code, a new one in place of any shown.
    pair,
    /// End the code shown, if one is (CANCEL).
    cancel,
};

comptime {
    std.debug.assert(@sizeOf(Request) <= 16);
}

/// A choice: requests that may wait for the thread. A person asks one thing at a time.
pub const waiting = config.net.requests_waiting;

/// The ring the requests are sent on: the controls thread pushes, the network thread pops.
pub const Ring = rt.Ring(Request, .{ .capacity = waiting, .element_bytes = @sizeOf(Request) });
