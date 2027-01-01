//! What the disk thread is asked: one union on one ring, sent by the controls thread and by
//! nobody else, with the thread's wake after it (docs/components/deck/spec/files.md, "What
//! the thread is asked, and what a lane says"). The disk thread loads nothing unasked.
const std = @import("std");
const board = @import("board");
const rt = @import("zlktr_core").rt;
const config = @import("config");
const Loaded = @import("../arena/root.zig").Loaded;
const browser = @import("browser.zig");

pub const Request = union(enum) {
    /// Load the file a row of the browser's page names into the deck's lane: exactly that
    /// file, or a refusal with why. `request` is the asker's number for it, and comes back in
    /// the lane's state. The track a lane holds stays until the file is known to load.
    load: struct { deck: board.Deck, request: u32, choice: browser.Selection },
    /// Move the browser: its sources, then a source's folders. A row names the page shown.
    browse: browser.Action,
    /// The socket's drive let go and left in its socket, to be pulled: what is owed it
    /// written first, then its files closed and it unmounted.
    eject: struct { socket: board.usb.Socket },
    /// The load the deck says it holds has been heard for as long as counts as a play: asked
    /// once a load. A file of another device's is reported to that device (spec/net.md); a
    /// stick's file makes nothing.
    played: struct { deck: board.Deck, loaded: Loaded },
};

comptime {
    // a ring's element is small and fixed
    std.debug.assert(@sizeOf(Request) <= 32);
}

/// Requests that may wait for the thread (`config.disk.requests`).
pub const waiting = config.disk.requests;

/// The ring the requests are sent on: the controls thread pushes, the disk thread pops.
pub const Ring = rt.Ring(Request, .{ .capacity = waiting, .element_bytes = @sizeOf(Request) });

const testing = std.testing;

test "requests are taken in the order they were asked; a full ring refuses and keeps what it had" {
    var ring: Ring = .{};
    for (0..waiting) |i| {
        const request: Request = .{ .load = .{ .deck = .left, .request = @intCast(i), .choice = .{ .generation = 1, .row = 0 } } };
        try testing.expect(ring.push(&request));
    }
    const one_more: Request = .{ .browse = .{ .refresh = 0 } };
    try testing.expect(!ring.push(&one_more));
    var taken: Request = undefined;
    for (0..waiting) |i| {
        try testing.expect(ring.pop(&taken));
        try testing.expectEqual(@as(u32, @intCast(i)), taken.load.request);
    }
    try testing.expect(!ring.pop(&taken));
}
