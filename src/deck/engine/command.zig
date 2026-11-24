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

/// What the jog wheel's movement means to the deck, decided by the thread that reads the
/// surface from its mode (VINYL or CDJ), its touch, SHIFT and whether the count moved. What
/// it does to the sound is the deck's. Three states of the deck's own, though the hand
/// meets two of them at the rim (Colin, 2026-11-23: "internally these are three distinct
/// states").
pub const Meaning = enum(u8) {
    /// Nobody acts with it: its count is noted, so that what acts next starts from where
    /// the platter is, and nothing else.
    free,
    /// VINYL, the top touched: the platter is the position, a record held under the hand.
    hold,
    /// The rim turned, in either mode: the deck's speed bent by how fast it turns, within
    /// a few percent, and the bend gone when it stops.
    nudge,
    /// CDJ, the top touched and turned: the speed bent by the counts turned, summed, so it
    /// grows faster or slower, and held when the wheel stops until `unbend`.
    cdj,
    /// SHIFT held and the wheel turned, in any mode: the position moved on in jumps, many
    /// frames a count. It overrides the others; the top still touched when SHIFT is let go
    /// is `hold` again, from where the deck is then.
    scrub,
};

/// The jog wheel as one reply of its link gave it: its count, which turns with the
/// platter and wraps at 16 bits, and what its movement means now.
pub const Jog = struct {
    count: u16,
    as: Meaning,
};

/// How a deck's speed comes and goes as a record's does, the times from VINYL SPEED
/// ADJUST: in milliseconds, from the track's own speed to a stop at a pause, and from a stop
/// to it at a play or when a held platter is let go. 0 is no time: an exact cut.
pub const Vinyl = struct {
    brake_ms: u16 = 0,
    start_ms: u16 = 0,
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
    /// The jog wheel's count and meaning, at each reply of its link: the latest a turn is
    /// what the block is made from, and a count missed is carried by the next.
    jog: Jog,
    /// A level, like the tempo: the deck's brake and start from here.
    vinyl: Vinyl,
    /// The speed CDJ's wheel has built up is gone: the deck at its tempo again. Which
    /// controls send it is the sending thread's.
    unbend,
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
