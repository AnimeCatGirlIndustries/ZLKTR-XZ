//! The inks the screen draws in: every command's ink is one of these, named for what it is
//! for. A display is given a colour for each (the built-in colours come with the display
//! that takes them); the scene never names a colour.
const draw = @import("draw");

pub const background: draw.Ink = 0;
/// The columns down each side of the screen, and the band at the top of a deck's half.
pub const column: draw.Ink = 1;
/// Text.
pub const label: draw.Ink = 2;
