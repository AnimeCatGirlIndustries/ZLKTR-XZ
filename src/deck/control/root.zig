//! What a control means: the controller's half of the deck program. This file is the map:
//! one line a file. The thread that feeds the step and carries out what it says is
//! `threads/Controls.zig` (docs/components/deck/spec/controls.md). What the knobs, keys and
//! sliders mean apart from the XDJ-XZ is zlktr-core's `control`.
//!
//!   deck_controls  a deck's controls: SHIFT, JOG MODE, the vinyl and the overlay, the slider; the XDJ-XZ's numbers for core's `control`
//!   step     what every input means: the one function that decides, and the controls' state
//!   jog_view what a jog's display is to show of a deck, made from its report
//!   menu     the settings menu's content: its tabs, each tab's rows, what a touch on a row acts on
pub const deck_controls = @import("deck_controls.zig");
pub const step = @import("step.zig");
pub const jog_view = @import("jog_view.zig");
pub const menu = @import("menu.zig");

test {
    _ = deck_controls;
    _ = step;
    _ = jog_view;
    _ = menu;
}
