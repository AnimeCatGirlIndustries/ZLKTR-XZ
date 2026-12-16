//! What a deck's thread is sent by the controls thread: events on one ring, one tagged union,
//! and the levels it publishes beside it, the surface (spec/deck.md, "What a deck is sent,
//! and what it reads"). The events and the surface are zlktr-core's (`zlktr_core.deck.sent`),
//! named here at the arena's load; the ring is this program's. The deck's thread and the
//! thread that sends import this file, and each switches on every case. The deck reads its
//! jog itself.
//!
//! A command is small and holds no pointer: a load is a handle and a number, never the
//! track.
const std = @import("std");
const rt = @import("zlktr_core").rt;
const sent = @import("zlktr_core").deck.sent;
const config = @import("config");
const Loaded = @import("../arena/arena.zig").Loaded;

/// The ring's events: each happened once (spec/deck.md, "What a deck is sent"). A load is a
/// track the disk thread has made ready: the load of its lane, which the deck reads the arena
/// by, and the track's length in the arena's frames. PLAY is the deck's own, from its jog's
/// reply; the tempo, the brake and start and SHIFT are levels on the surface. `fade` and
/// `start` are the deck's thread's (`threads/deck_phase.zig`): the owner of the machine's
/// state sends them, and whatever runs a deck with no owner (a test, a measuring program)
/// sends `start`; the deck's state is unchanged by either.
pub const Command = sent.Of(Loaded).Command;

/// What the controls thread publishes a deck, levels the deck reads once a turn (spec/deck.md,
/// "The surface").
pub const Surface = sent.Surface;

/// The loop's end the jog moves while its key is held (spec/deck.md, "IN and OUT ADJUST").
pub const Adjust = sent.Adjust;

/// The TEMPO slider's reading as the tempo it asks.
pub const Slider = sent.Slider;

/// The ring a deck's commands come by: pushed by the one thread that sends, popped by the
/// deck's thread. A push it has no room for is refused, and counting it is the sender's.
pub const Ring = rt.Ring(Command, .{ .capacity = config.deck.command_ring, .element_bytes = @sizeOf(Command) });

comptime {
    std.debug.assert(@sizeOf(Command) <= 16);
}

test "a command is 12 bytes, and a ring of them holds the configuration's count" {
    try std.testing.expectEqual(12, @sizeOf(Command));
    try std.testing.expectEqual(config.deck.command_ring, Ring.capacity);
}
