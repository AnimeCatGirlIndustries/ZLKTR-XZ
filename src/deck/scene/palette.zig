//! The inks the screen draws in: every command's ink is one of these, named for what it is
//! for. A display is given a colour for each, once; the scene's commands never name a
//! colour.
const std = @import("std");
const draw = @import("zlktr_core").draw;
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
/// A deck's lane's waveform: the first lane's colour of the design guide's eight.
pub const lane: draw.Ink = 6;
/// The brake and start overlay's panel, behind its cells.
pub const panel: draw.Ink = 7;
/// A cell of the overlay, and the flank's block that opens it.
pub const cell: draw.Ink = 8;
/// Text of what cannot be chosen now.
pub const dim: draw.Ink = 9;
/// The mark on what is chosen, or what the knob sets.
pub const chosen: draw.Ink = 10;
/// A deck's cue point: its tick on the whole-track strip and its line across the lane.
pub const cue: draw.Ink = 11;
/// A deck's loop: its span on the strip and the lane, and its in and out lines.
pub const loop: draw.Ink = 12;

/// The colour of each ink, by its number: the design guide's, and the overlay's, chosen beside them (a grey a step above the columns, a
/// step above that, a grey between the strip's and the columns', and the playhead mark's
/// amber).
pub const built_in = [_]Colour{
    .rgb(0x10, 0x10, 0x10),
    .rgb(0x20, 0x20, 0x20),
    .rgb(0xE0, 0xE0, 0xE0),
    .rgb(0x90, 0x90, 0x90),
    .rgb(0xFF, 0xB3, 0x00),
    .rgb(0xFF, 0xFF, 0xFF),
    .rgb(0x43, 0xA0, 0x47),
    .rgb(0x2C, 0x2C, 0x2C),
    .rgb(0x3C, 0x3C, 0x3C),
    .rgb(0x68, 0x68, 0x68),
    .rgb(0xFF, 0xB3, 0x00),
    // the cue's red, a choice (screen.md, "Cues and loops")
    .rgb(0xE5, 0x39, 0x35),
    // the loop's cyan, a choice (screen.md, "Cues and loops")
    .rgb(0x00, 0xAC, 0xC1),
};

comptime {
    // an ink is its colour's place
    std.debug.assert(background == 0 and column == 1 and label == 2 and overview == 3 and position == 4 and playhead == 5 and lane == 6);
    std.debug.assert(panel == 7 and cell == 8 and dim == 9 and chosen == 10 and cue == 11 and loop == 12 and built_in.len == 13);
}
