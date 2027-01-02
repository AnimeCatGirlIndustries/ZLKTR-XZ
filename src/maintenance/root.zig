//! The maintenance program's library: the recovery system's menu, for work that stops the music
//! and must be done in order. The spec: docs/components/maintenance/spec/README.md. One line a
//! part.
//!
//!   started   how this kernel came to run, by the words on its command line
//!   screen    what the menu's rows and a tool's progress say
//!   Interface Core's model with no decks: an input to what it asks, a state to its picture
pub const started = @import("started.zig");
pub const screen = @import("screen.zig");
pub const Interface = @import("Interface.zig");

test {
    _ = started;
    _ = screen;
    _ = Interface;
}
