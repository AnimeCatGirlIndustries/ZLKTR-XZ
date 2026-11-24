//! The inks the screen draws in: every command's ink is one of these, named for what it is
//! for. A display is given a colour for each, once; the scene's commands never name a
//! colour.
const std = @import("std");
const draw = @import("draw");
const Colour = @import("zlktr_core").units.Colour;

pub const background: draw.Ink = 0;
/// The columns down each side of the screen, and the band at the top of a deck's half.
pub const column: draw.Ink = 1;
/// Text.
pub const label: draw.Ink = 2;
/// The whole-track strip's waveform.
pub const overview: draw.Ink = 3;
/// The mark at the playhead's place on the whole-track strip.
pub const position: draw.Ink = 4;
/// The playhead's line across a deck's lanes.
pub const playhead: draw.Ink = 5;
/// A deck's lane's waveform: the first lane's colour of xzii's eight.
pub const lane: draw.Ink = 6;

/// The colour of each ink, by its number: the design guide's (xzii deck/ui/palette.zig,
/// `built_in`).
pub const built_in = [_]Colour{
    .rgb(0x10, 0x10, 0x10),
    .rgb(0x20, 0x20, 0x20),
    .rgb(0xE0, 0xE0, 0xE0),
    .rgb(0x90, 0x90, 0x90),
    .rgb(0xFF, 0xB3, 0x00),
    .rgb(0xFF, 0xFF, 0xFF),
    .rgb(0x43, 0xA0, 0x47),
};

comptime {
    // an ink is its colour's place
    std.debug.assert(background == 0 and column == 1 and label == 2 and overview == 3 and position == 4 and playhead == 5 and lane == 6 and built_in.len == 7);
}
