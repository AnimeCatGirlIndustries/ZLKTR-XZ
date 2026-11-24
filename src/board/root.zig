//! The XDJ-XZ as the numbers more than one program here must agree on: which core is whose,
//! and who outranks whom among the real-time threads. One home, read by the deck program
//! and by the supervisor; a number that only one program reads stays in that program.
//!
//! Each value is xzii's, with where xzii held it. When the deck's own configuration moves
//! here from xzii, a number that is already in this file is read from it, never written a
//! second time there: the deck threads' and the timing thread's priorities are such.
const std = @import("std");

pub const cores = struct {
    /// The core the deck threads have to themselves: the kernel's command line keeps the
    /// scheduler, the tick and device interrupts off it, and the supervisor puts the audio
    /// interrupt on it (xzii deck/board.zig:101, `cpu.audio`; supervisor/src/plan.zig:118,
    /// `audio_cpu`).
    pub const audio: u8 = 3;

    /// The core every other thread of the deck program runs on: the controls, the drawing,
    /// the disk thread and its helper (xzii deck/board.zig:101, `cpu.ui`). The supervisor's
    /// group for the program is these two cores and no other.
    pub const program: u8 = 2;
};

/// SCHED_FIFO priorities, highest first. The order is what matters, and is asserted below.
pub const fifo = struct {
    /// The audio interrupt's thread: above the deck threads, or a deck thread woken on the
    /// same core pre-empts it and waits on the stream lock it still holds (xzii
    /// supervisor/src/plan.zig:120).
    pub const audio_interrupt: i32 = 85;
    /// A deck thread (xzii deck/config.zig:347, `audio.thread_priority`).
    pub const deck_thread: i32 = 80;
    /// The timing thread: below the deck threads, above everything else on its core (xzii
    /// deck/config.zig:432, `timing.thread_priority`).
    pub const timing_thread: i32 = 70;
    /// What the kernel gives an interrupt's thread that nobody has moved (xzii
    /// deck/config.zig:67).
    pub const kernel_interrupt_threads: i32 = 50;
};

comptime {
    std.debug.assert(fifo.audio_interrupt > fifo.deck_thread);
    std.debug.assert(fifo.deck_thread > fifo.timing_thread);
    std.debug.assert(fifo.timing_thread > fifo.kernel_interrupt_threads);
}

/// The decks: the surface has two, each with a jog, a TEMPO slider and a stream of its own.
/// One type for which deck is meant, wherever one is.
pub const Deck = enum(u1) { left, right };
pub const decks = std.enums.values(Deck).len;

/// The control surface's microcontrollers and the links to them.
pub const links = @import("links.zig");

/// The kernel's drivers of the interface the network may be on, the first that runs one
/// being it: the SoC's Ethernet controller (`fec`), the unit's one interface and the
/// emulated machine's on both of its starts (xz-emu 7948bad put the direct start's network
/// on it, 2026-11-23, where a virtio card had carried it). The supervisor stands the
/// network up on it; the deck program says its state.
pub const ethernet_drivers = [_][]const u8{"fec"};

/// The two USB-A sockets, and which is which in the kernel's names.
pub const usb = @import("usb.zig");

test {
    _ = links;
    _ = usb;
}
