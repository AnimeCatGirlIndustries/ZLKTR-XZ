//! What a control means: the controller's half of the deck program. This file is the map:
//! one line a file. The thread that feeds the step and carries out what it says is not here
//! yet (docs/components/deck/notes/controls-plan.md).
//!
//!   tempo   a TEMPO slider's reading as a deck's tempo
//!   step    what every input means: the one function that decides, and the controller's state
pub const tempo = @import("tempo.zig");
pub const step = @import("step.zig");

test {
    _ = tempo;
    _ = step;
}
