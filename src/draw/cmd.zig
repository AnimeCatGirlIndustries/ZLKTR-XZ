//! A draw command: one thing a display is asked to draw, as plain data of one fixed size
//! with no pointer and no float. A list of them is a frame (list.zig).
//!
//! So far there are two things to draw, a filled rectangle and a run of placed glyphs; a
//! waveform arrives with what makes it. A command takes an ink, which is an index into the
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
};

pub const Cmd = extern struct {
    op: Op,
    ink: Ink,
    cover: u8,
    rect: Rect,
    /// `glyphs`: the run's first glyph in the list's store of placed glyphs, and how many.
    /// 0 for a fill.
    first: u16,
    count: u16,
};

comptime {
    // one size, stated where the type is. One byte of it is no field's yet: the waveform's
    // source takes it
    std.debug.assert(@sizeOf(Cmd) == 16);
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
}

test "a part of a cover: the whole of either leaves the other, and none of either leaves none" {
    try testing.expectEqual(@as(u8, 200), under(whole, 200));
    try testing.expectEqual(@as(u8, 200), under(200, whole));
    try testing.expectEqual(@as(u8, 0), under(0, 200));
    try testing.expectEqual(@as(u8, 0), under(200, 0));
    // half of a half is a quarter, to the nearest: 128 * 128 / 255 is 64.25
    try testing.expectEqual(@as(u8, 64), under(128, 128));
}
