//! The screen as data: what the deck program shows, as a list of draw commands made from
//! what it is given and from nothing else, so the same inputs are the same list every time.
//! No device and no thread is known here: a display draws the list (the `draw` module says
//! what a list is), and the draw thread gives this what it reads of the decks.
//! docs/components/deck/spec/screen.md.
//!
//!   palette   the inks the screen draws in, by what each is for
//!   face      the face its text is set in
//!   screen    the whole frame: its list, the decks' view and the overlays over it, the blink
//!   decks     the decks' view: each deck's band, with its track's name, whether it plays and its tempo
//!   overlay   each deck's brake and start overlay: its flank's block and its panel
//!   menu      the settings menu, its tabs and INFO's rows
//!   pairing   the pairing code's box, the code large, CANCEL
//!   targets   the brake and start overlay's places and times, which the controller reads too
//!   cell      a cell's text and mark, as every panel draws them
//!   overlay_times  when a deck's panel is out, from the controller's two times
pub const palette = @import("palette.zig");
pub const face = @import("face.zig");
pub const screen = @import("screen.zig");
pub const decks = @import("decks.zig");
pub const overlay = @import("overlay.zig");
pub const menu = @import("menu.zig");
pub const browser = @import("browser.zig");
pub const pairing = @import("pairing.zig");
pub const targets = @import("targets.zig");
pub const overlay_times = @import("overlay_times.zig");
pub const cell = @import("cell.zig");

test {
    _ = palette;
    _ = face;
    _ = screen;
    _ = decks;
    _ = overlay;
    _ = menu;
    _ = browser;
    _ = pairing;
    _ = targets;
    _ = overlay_times;
    _ = cell;
}
