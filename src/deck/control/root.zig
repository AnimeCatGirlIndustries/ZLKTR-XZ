//! What a control means: the controller's half of the deck program. This file is the map:
//! one line a file. The thread that feeds the step and carries out what it says is
//! `threads/Controls.zig` (docs/components/deck/notes/controls-plan.md).
//!
//!   tempo   a TEMPO slider's reading as a deck's tempo
//!   jog     a deck's surface around its jog, and what the jog's movement means from it
//!   brakes  a deck's brake and start, as the deck is sent them and the overlay shows them
//!   step    what every input means: the one function that decides, and the controller's state
//!   jog_view what a jog's display is to show of a deck, made from its report
pub const tempo = @import("tempo.zig");
pub const jog = @import("jog.zig");
pub const brakes = @import("brakes.zig");
pub const step = @import("step.zig");
pub const jog_view = @import("jog_view.zig");

test {
    _ = tempo;
    _ = jog;
    _ = brakes;
    _ = step;
    _ = jog_view;
}
