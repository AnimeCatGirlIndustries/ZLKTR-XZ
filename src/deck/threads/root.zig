//! The program's threads: a body each, where what decides is joined to what it acts on.
//! This file is the map: one line a file.
//!
//!   Disk    the one thread that touches a drive: its ring, the kernel's device events, a
//!           drive's life carried out
//!   Controls the one thread that reads the control surface: its links, the step fed and
//!           carried out, each deck sent its commands
//!   deck    a deck's thread: its device waited for, what it was sent taken, its block
//!           made and written, where it is said
//!   deck_phase what a deck's thread is at with its device: a turn named, a state moved
//!   Draw    the one thread that has the display: what the decks and the disk thread say read,
//!           the frame built and given to the display, the frame shown waited for
//!   Net     the deck's own 9P server: its connections on core's machine, pairing asked and
//!           what the screen draws of it published
//!   screen_model the screen's model made from what the draw thread reads: the menu's rows'
//!           words
pub const Disk = @import("Disk.zig");
pub const Controls = @import("Controls.zig");
pub const deck = @import("deck.zig");
pub const deck_phase = @import("deck_phase.zig");
pub const Draw = @import("Draw.zig");
pub const Net = @import("Net.zig");
pub const screen_model = @import("screen_model.zig");

test {
    _ = Disk;
    _ = Controls;
    _ = deck;
    _ = deck_phase;
    _ = Draw;
    _ = Net;
    _ = screen_model;
}
