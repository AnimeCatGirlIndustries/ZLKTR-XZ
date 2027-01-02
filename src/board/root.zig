//! The XDJ-XZ's own facts. First the numbers more than one program here must agree on: which
//! core is whose, and who outranks whom among the real-time threads. One home, read by the
//! deck program and by the supervisor. Then what the unit is, whoever reads it: its links,
//! its USB sockets, its key lights, its panel. A number a program chooses stays in that
//! program.
//!
//! A number that is in this file is read from it, never written a second time in the deck's
//! own configuration: the deck threads' priorities are such.
const std = @import("std");

pub const cores = struct {
    /// The core the deck threads have to themselves: the kernel's command line keeps the
    /// scheduler, the tick and device interrupts off it, and the supervisor puts the audio
    /// interrupt on it.
    pub const audio: u8 = 3;

    /// The core every other thread of the deck program runs on: the controls, the drawing,
    /// the disk thread and its helper. The supervisor's
    /// group for the program is these two cores and no other.
    pub const program: u8 = 2;
};

/// SCHED_FIFO priorities, highest first. The order is what matters, and is asserted below.
pub const fifo = struct {
    /// The audio interrupt's thread: above the deck threads, or a deck thread woken on the
    /// same core pre-empts it and waits on the stream lock it still holds.
    pub const audio_interrupt: i32 = 85;
    /// A deck thread.
    pub const deck_thread: i32 = 80;
    /// What the kernel gives an interrupt's thread that nobody has moved.
    pub const kernel_interrupt_threads: i32 = 50;
};

comptime {
    std.debug.assert(fifo.audio_interrupt > fifo.deck_thread);
    std.debug.assert(fifo.deck_thread > fifo.kernel_interrupt_threads);
}

/// The decks: the surface has two, each with a jog, a TEMPO slider and a stream of its own.
/// One type for which deck is meant, wherever one is.
pub const Deck = enum(u1) { left, right };
pub const decks = std.enums.values(Deck).len;

/// The panel: its pixels. Its mode is the panel's timing in the kernel's device tree
/// (xz-linux, `imx6q-xdj-xz.dts`), which the kernel gives the display's card: a 30 MHz pixel
/// clock over 928 by 525, so a frame every 16.24 ms, 61.58 a second
/// (tests/machine/display/card_test.zig).
pub const panel = struct {
    pub const width = 800;
    pub const height = 480;

    /// Its backlight, through the kernel's backlight class.
    pub const light = struct {
        /// Its level, 0 dark.
        pub const path = "/sys/class/backlight/backlight/brightness";
        /// The greatest level the kernel's tree gives it. The light is the same share of
        /// full at the same share of this, however many levels there are.
        pub const max_path = "/sys/class/backlight/backlight/max_brightness";
        /// Whether the kernel has it on, whatever its level: 0 on. The panel's driver puts it on
        /// with the display's mode and off with it.
        pub const power_path = "/sys/class/backlight/backlight/bl_power";
        /// The light a program raises a backlight it finds below it to, as a share of the greatest
        /// level: the share the kernel's tree gives it at power-on.
        pub const default = .{ .level = 89, .of = 248 };
    };
};

/// The control surface's microcontrollers and the links to them.
pub const links = @import("links.zig");

/// The kernel's drivers of the interface the network may be on, the first that runs one
/// being it: the SoC's Ethernet controller (`fec`), the unit's one interface and the
/// emulated machine's on both of its starts. The supervisor stands the
/// network up on it; the deck program says its state.
pub const ethernet_drivers = [_][]const u8{"fec"};

/// The two USB-A sockets, and which is which in the kernel's names.
pub const usb = @import("usb.zig");

/// The twelve key lights on the SoC's own lines.
pub const lights = @import("lights.zig");

test {
    _ = links;
    _ = usb;
    _ = lights;
}
