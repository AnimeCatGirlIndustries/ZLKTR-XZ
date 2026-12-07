//! What the disk thread is asked: one union on one ring, sent by the controls thread and by
//! nobody else, with the thread's wake after it (docs/components/deck/notes/files-plan.md,
//! What it is asked, and what it says). The disk thread loads nothing unasked.
const std = @import("std");
const board = @import("board");
const rt = @import("zlktr_core").rt;
const browser = @import("browser.zig");

pub const Request = union(enum) {
    /// Load the file a row of the browser's page names into the deck's lane: exactly that
    /// file, or a refusal with why. `request` is the asker's number for it, and comes back in
    /// the lane's state. A lane that holds a track lets it go first.
    load: struct { deck: board.Deck, request: u32, choice: browser.Selection },
    /// Move the browser: its sources, then a source's folders. A row names the page shown.
    browse: browser.Action,
    /// The deck's lane lets its track go: its state is `empty`.
    unload: struct { deck: board.Deck },
    /// The socket's drive let go and left in its socket, to be pulled: what is owed it
    /// written first, then its files closed and it unmounted.
    eject: struct { socket: board.usb.Socket },
};

comptime {
    // a ring's element is small and fixed
    std.debug.assert(@sizeOf(Request) <= 32);
}

/// A choice: requests that may wait for the thread. A deck asks one thing at a time, and
/// the thread takes every one that waits at each turn.
pub const waiting = 8;

/// The ring the requests are sent on: the controls thread pushes, the disk thread pops.
pub const Ring = rt.Ring(Request, .{ .capacity = waiting, .element_bytes = @sizeOf(Request) });

const testing = std.testing;

test "requests are taken in the order they were asked; a full ring refuses and keeps what it had" {
    var ring: Ring = .{};
    for (0..waiting) |i| {
        const request: Request = .{ .load = .{ .deck = .left, .request = @intCast(i), .choice = .{ .generation = 1, .row = 0 } } };
        try testing.expect(ring.push(&request));
    }
    const one_more: Request = .{ .unload = .{ .deck = .right } };
    try testing.expect(!ring.push(&one_more));
    var taken: Request = undefined;
    for (0..waiting) |i| {
        try testing.expect(ring.pop(&taken));
        try testing.expectEqual(@as(u32, @intCast(i)), taken.load.request);
    }
    try testing.expect(!ring.pop(&taken));
}
