//! What a deck's thread is sent by the controls thread: events on one ring, one tagged union,
//! and the levels it publishes beside it, the surface (spec/deck.md, "What a deck is sent,
//! and what it reads"). Defined here once; the deck's thread and the thread that sends
//! import this file, and each switches on every case. The deck reads its jog itself.
//!
//! A command is small and holds no pointer: a load is a handle and a number, never the
//! track. A case is here when something sends it.
const std = @import("std");
const rt = @import("zlktr_core").rt;
const vinyl = @import("zlktr_core").control.vinyl;
const config = @import("../config.zig");
const Loaded = @import("../arena/arena.zig").Loaded;

/// A track the disk thread has made ready: the load of its lane, which the deck reads the
/// arena by, and the track's length in the arena's frames.
pub const Load = struct {
    of: Loaded,
    frames: u32,
};

/// TEMPO RESET pressed (spec/deck.md, "What a deck is sent"; the deck's rule is "The
/// tempo"): whether SHIFT was down when it was pressed, not cooling.
pub const TempoReset = struct {
    shift: bool,
};

/// What the controls thread publishes a deck, levels the deck reads once a turn, one attempt
/// (spec/deck.md, "The surface"): the latest is the truth, so none is owed again when one is
/// missed. Written by the controls thread alone.
pub const Surface = struct {
    /// SHIFT held: the jog scrubs only while it is, with no cool-down.
    shift: bool = false,
    /// The brake's and the start's times, and the lift ramp, the let-go's own ramp back to
    /// the tempo on a playing deck: each a speed of one in that time. Each defaults to its
    /// row's in zlktr-core's settings table, as a deck's vinyl does.
    brake_ms: u16 = (vinyl.Times{}).brake_ms,
    start_ms: u16 = (vinyl.Times{}).start_ms,
    lift_ms: u16 = (vinyl.Times{}).lift_ms,
    /// LOOP IN or LOOP OUT held: the end of a looping deck's loop that the jog moves.
    adjust: Adjust = .none,
    /// The tempo the TEMPO slider asks where it stands; null before it is read.
    slider: ?Slider = null,
};

/// The loop's end the jog moves while its key is held (spec/deck.md, "IN and OUT ADJUST"):
/// IN's while LOOP IN is down, else OUT's while LOOP OUT is down.
pub const Adjust = enum(u8) { none, in, out };

/// The TEMPO slider's reading as the tempo it asks.
pub const Slider = struct {
    /// Parts a million of the track's own speed.
    ppm: i32,
    /// Its readings counted, so that the deck sees a reading as new.
    readings: u32,
};

/// What the jog's keys did at a reply (spec/deck.md, "What a deck is sent"): PLAY or CUE
/// went down; CUE came up, or the link stopped answering while it was down.
pub const Pressed = struct {
    play: bool = false,
    cue: bool = false,
    cue_up: bool = false,
};

/// The ring's events: each happened once. PLAY is the deck's own, from its jog's reply; the
/// tempo, the brake and start and SHIFT are levels on the surface (spec/controls.md, "What
/// is removed").
pub const Command = union(enum) {
    load: Load,
    /// The deck holds nothing from here.
    unload,
    tempo_reset: TempoReset,
    /// IN pressed: the loop's start where the deck is (spec/deck.md, "Cues and loops").
    loop_in,
    /// OUT pressed: the loop's end where the deck is, and the deck loops.
    loop_out,
    /// RELOOP/EXIT pressed: out of the loop, or back into it at its start.
    reloop,
    /// The deck's sound faded to silence and its thread ended, as the owner of the machine's
    /// state tells every deck at a stop: the deck's thread takes it (`threads/deck_phase.zig`),
    /// and the deck itself is unchanged by it.
    fade,
    /// The deck's stream begun: its thread, `opened` until now, writes from here. Sent by the
    /// owner of the machine's state once the mixer holds its frame, and by whatever runs a
    /// deck with no owner (a test, a measuring program). The thread's, like `fade`.
    start,
};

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
