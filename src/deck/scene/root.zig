//! The screen as data: what the deck program shows, as a list of draw commands made from
//! what it is given and from nothing else, so the same inputs are the same list every time.
//! No device and no thread is known here: a display draws the list (the `draw` module says
//! what a list is), and the draw thread gives this what it reads of the decks.
//! docs/components/deck/notes/ui-plan.md.
//!
//!   palette   the inks the screen draws in, by what each is for
//!   face      the face its text is set in
//!   decks     the decks' view: each deck's band, with its track's name, whether it plays and its tempo
//!   targets   the brake and start overlay's places and times, which the controller reads too
pub const palette = @import("palette.zig");
pub const face = @import("face.zig");
pub const decks = @import("decks.zig");
pub const targets = @import("targets.zig");

test {
    _ = palette;
    _ = face;
    _ = decks;
    _ = targets;
}
