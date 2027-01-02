//! The display's card over the kernel's real driver, on the emulator's machine, whose
//! display unit is a model.
//!
//! What is shown: the card is found by its driver's name and has the panel's mode; three
//! buffers for it are made; the mode is set. What is not: a picture, which the graphics
//! cores draw and the runner looks at (display_test.zig, picture_test.zig).
const std = @import("std");
const board = @import("board");
const devices = @import("devices");

const testing = std.testing;
const Card = devices.display.kms.Card;

test "the display's card is found by its driver's name, with the panel's mode and three buffers for it" {
    var card = try Card.open();
    defer card.close();
    try testing.expectEqual(@as(u16, board.panel.width), card.mode.hdisplay);
    try testing.expectEqual(@as(u16, board.panel.height), card.mode.vdisplay);
    // the mode carries the device tree's timing, which a frame's period is worked from: a
    // 30 MHz pixel clock, in the mode's kHz, over 928 by 525
    try testing.expectEqual(@as(u32, 30_000), card.mode.clock);
    try testing.expectEqual(@as(u16, 928), card.mode.htotal);
    try testing.expectEqual(@as(u16, 525), card.mode.vtotal);
    for (card.buffers, 0..) |b, i| {
        // a row is its pixels at four bytes each, at least; the whole is every row
        try testing.expect(b.pitch >= @as(u32, board.panel.width) * 4);
        try testing.expect(b.fb_id != 0 and b.handle != 0);
        for (card.buffers[i + 1 ..]) |other| try testing.expect(b.fb_id != other.fb_id and b.handle != other.handle);
    }
}

test "the panel's mode is set, on the first buffer; and again by a card opened anew" {
    {
        var card = try Card.open();
        defer card.close();
        try card.modeSet(.nothing);
    }
    // the card let go, another open takes it and sets the mode as the first did
    var card = try Card.open();
    defer card.close();
    try card.modeSet(.nothing);
}
