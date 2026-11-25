//! The engine: what a deck plays. This file is the map: one line a file. Every file here is
//! pure: a deck's thread hands in what it has and publishes what comes back; nothing here
//! stores an atomic, reads a clock or writes a device.
//!
//!   block     a track deck's block: a set's stems read from the arena, summed, and made the block by the sinc engine
//!   command   what a deck's thread is sent: one union, and the ring it comes by
//!   deck      a deck's state: a command applied, a tempo made a step, a block made of the deck
//!   platter   the platter's state machine: what the platter is doing, gating every input of a deck
//!   report    what a deck says of itself once a block, and what it counts
pub const block = @import("block.zig");
pub const command = @import("command.zig");
pub const deck = @import("deck.zig");
pub const platter = @import("platter.zig");
pub const report = @import("report.zig");

pub const Command = command.Command;
pub const Deck = deck.Deck;
pub const Report = report.Report;

test {
    _ = block;
    _ = command;
    _ = deck;
    _ = platter;
    _ = report;
}
