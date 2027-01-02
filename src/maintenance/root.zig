//! The maintenance program's library: the recovery system's menu, for work that stops the music
//! and must be done in order. The spec: docs/components/maintenance/spec/README.md. One line a
//! part.
//!
//!   started   how this kernel came to run, by the words on its command line
//!   screen    what the menu's rows and a tool's progress say
//!   Interface Core's model with no decks: an input to what it asks, a state to its picture
//!   Hands     the touch screen, the keys and what is on USB, as the interface's inputs
//!   Attempt   the display opened and its first picture shown, on a thread of its own
//!   Follow    the running tool: started, noted, heard, told to stop, taken in
//!   Program   all of it on one ring: what the operation's step says is carried out
pub const started = @import("started.zig");
pub const screen = @import("screen.zig");
pub const Interface = @import("Interface.zig");
pub const Hands = @import("Hands.zig");
pub const Attempt = @import("Attempt.zig");
pub const Follow = @import("Follow.zig");
pub const Program = @import("Program.zig");

test {
    _ = started;
    _ = screen;
    _ = Interface;
    _ = Hands;
    _ = Attempt;
    _ = Follow;
    _ = Program;
}
