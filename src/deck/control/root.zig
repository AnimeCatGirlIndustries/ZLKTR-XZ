//! What a control means: the controller's half of the deck program. This file is the map:
//! one line a file. The function that decides what every control does, and the thread that
//! feeds it, are not here yet (docs/components/deck/notes/controls-plan.md).
//!
//!   tempo   a TEMPO slider's reading as a deck's tempo
pub const tempo = @import("tempo.zig");

test {
    _ = tempo;
}
