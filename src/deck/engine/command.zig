//! What a deck's thread is sent: one tagged union, on one ring, from one thread. Defined
//! here once; the deck's thread and the thread that sends import this file, and each
//! switches on every case.
//!
//! A command is small and holds no pointer: a load is a handle and a number, never the
//! track (zlktr-core's review, R22). A case is here when something sends it: CUE and its
//! letting go arrive with the control that is bound to them.
const std = @import("std");
const rt = @import("zlktr_core").rt;
const config = @import("../config.zig");
const Loaded = @import("../arena/arena.zig").Loaded;

/// A button of a deck's transport.
pub const Button = enum(u8) {
    play,
};

/// A track the disk thread has made ready: the load of its lane, which the deck reads the
/// arena by, and the track's length in the arena's frames.
pub const Load = struct {
    of: Loaded,
    frames: u32,
};

pub const Command = union(enum) {
    load: Load,
    /// The deck holds nothing from here.
    unload,
    press: Button,
    /// The deck's speed against the track's own, in parts a million: 0 is as recorded. A
    /// level, not a change: the last one sent is the deck's tempo, loaded or not.
    tempo: i32,
};

/// The ring a deck's commands come by: pushed by the one thread that sends, popped by the
/// deck's thread. A push it has no room for is refused, and counting it is the sender's.
pub const Ring = rt.Ring(Command, .{ .capacity = config.deck.command_ring, .element_bytes = 12 });

comptime {
    std.debug.assert(@sizeOf(Command) <= 16);
}

test "a command is 12 bytes, and a ring of them holds the configuration's count" {
    try std.testing.expectEqual(12, @sizeOf(Command));
    try std.testing.expectEqual(config.deck.command_ring, Ring.capacity);
}
