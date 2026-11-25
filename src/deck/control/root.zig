//! What a control means: the controller's half of the deck program. This file is the map:
//! one line a file. The thread that feeds the step and carries out what it says is
//! `threads/Controls.zig` (docs/components/deck/notes/controls-plan.md).
//!
//!   tempo    a TEMPO slider's reading as the tempo it asks
//!   settings a deck's brake, start and lift, the knob that sets them and the overlay
//!   surface  a deck's controls: SHIFT, the jog's top as reported, the settings, the slider
//!   step     what every input means: the one function that decides, and the controls' state
//!   jog_view what a jog's display is to show of a deck, made from its report
pub const tempo = @import("tempo.zig");
pub const settings = @import("settings.zig");
pub const surface = @import("surface.zig");
pub const step = @import("step.zig");
pub const jog_view = @import("jog_view.zig");

test {
    _ = tempo;
    _ = settings;
    _ = surface;
    _ = step;
    _ = jog_view;
}
