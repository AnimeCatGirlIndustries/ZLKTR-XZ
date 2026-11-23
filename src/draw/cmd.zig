//! A draw command: one thing a display is asked to draw, as plain data of one fixed size
//! with no pointer and no float. A list of them is a frame (list.zig).
//!
//! There are three things to draw: a filled rectangle, a run of placed glyphs and a
//! waveform down a strip, the whole track or scrolling past a place. A command takes an ink, which is an index into the
//! palette the display was given, and a cover, which is how much of that ink is laid over
//! what is already there. What a command looks like is said here and where it is made,
//! never left to a display: every display draws the same picture from the same list.
//! docs/components/deck/notes/ui-plan.md, The primitives.
const std = @import("std");

/// An index into the palette a display was given. Which colour an index is, and what it is
/// for, is the application's.
pub const Ink = u8;

/// The whole of a cover: the ink replaces what is there.
pub const whole: u8 = 255;

/// A rectangle of the picture, in pixels from its top left. It may lie partly or wholly off
/// the picture; a display draws the part that is on it.
pub const Rect = extern struct {
    x: i16,
    y: i16,
    w: u16,
    h: u16,
};

/// What a command draws. The numbers are a list's own: a case is retired, never
/// renumbered.
pub const Op = enum(u8) {
    /// Every pixel of the rectangle takes the ink over what is there, at the cover.
    fill = 0,
    /// A run of glyphs of the face the display was given, each at its place from the
    /// rectangle's top left (text.zig): a glyph's own coverage at a pixel, from the face's
    /// page, is the ink's cover there, under the command's. The rectangle is the run's
    /// line: as wide as the pen moved, as tall as the face's line.
    glyphs = 1,
    /// A whole track's waveform down the rectangle, its start at the top (wave.zig says
    /// what each pixel row is), in the ink: a pixel a row lights is the ink at the row's
    /// cover, under the command's. `source` says which of the frame's waveforms.
    wave_whole = 2,
    /// A track's detail rows scrolling down the rectangle, one a pixel row, time running up
    /// the picture: what comes later is above. `arg` is the place at the rectangle's top
    /// edge (wave.zig says what each pixel row is); `source` which of the frame's waveforms.
    wave_up = 3,
    /// The same with time running down the picture.
    wave_down = 4,
};

pub const Cmd = extern struct {
    op: Op,
    ink: Ink,
    cover: u8,
    /// `wave_whole`: which of the frame's waveforms it draws. 0 for any other command.
    source: u8,
    rect: Rect,
    /// `glyphs`: the run's first glyph in the list's store of placed glyphs in its low half,
    /// and how many in its high (`run`). A scrolling waveform: the place in the track at
    /// the rectangle's top edge, in 256ths of a row, signed (`place`). Otherwise 0.
    arg: u32,

    pub const Run = struct { first: u16, count: u16 };

    /// A `glyphs` command's run.
    pub fn run(c: Cmd) Run {
        return .{ .first = @truncate(c.arg), .count = @truncate(c.arg >> 16) };
    }

    pub fn ofRun(r: Run) u32 {
        return @as(u32, r.count) << 16 | r.first;
    }

    /// A scrolling waveform's place at its top edge.
    pub fn place(c: Cmd) i32 {
        return @bitCast(c.arg);
    }
};

comptime {
    // one size, stated where the type is, and every byte of it a field's
    std.debug.assert(@sizeOf(Cmd) == 16);
    std.debug.assert(@sizeOf(Op) + @sizeOf(Ink) + 2 + @sizeOf(Rect) + 4 == @sizeOf(Cmd));
    std.debug.assert(@sizeOf(Rect) == 8);
}

/// `part` of a cover: both are parts of 255, and so is what they come to, to the nearest.
pub fn under(cover: u8, part: u8) u8 {
    return @intCast((@as(u32, cover) * part + 127) / 255);
}

const testing = std.testing;

test "the cases keep their numbers" {
    try testing.expectEqual(@as(u8, 0), @backingInt(Op.fill));
    try testing.expectEqual(@as(u8, 1), @backingInt(Op.glyphs));
    try testing.expectEqual(@as(u8, 2), @backingInt(Op.wave_whole));
    try testing.expectEqual(@as(u8, 3), @backingInt(Op.wave_up));
    try testing.expectEqual(@as(u8, 4), @backingInt(Op.wave_down));
}

test "a part of a cover: the whole of either leaves the other, and none of either leaves none" {
    try testing.expectEqual(@as(u8, 200), under(whole, 200));
    try testing.expectEqual(@as(u8, 200), under(200, whole));
    try testing.expectEqual(@as(u8, 0), under(0, 200));
    try testing.expectEqual(@as(u8, 0), under(200, 0));
    // half of a half is a quarter, to the nearest: 128 * 128 / 255 is 64.25
    try testing.expectEqual(@as(u8, 64), under(128, 128));
}
