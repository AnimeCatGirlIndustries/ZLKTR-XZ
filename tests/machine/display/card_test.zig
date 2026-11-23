//! The display's card over the kernel's real driver, on the emulator's machine, whose
//! display unit is a model.
//!
//! What is shown: the card is found by its driver's name and has the panel's mode; three
//! buffers for it are made; the mode is set. What is not: a picture, which needs the
//! graphics core to draw one and the runner to look at it; both come with the core.
const std = @import("std");
const deck = @import("deck");

const testing = std.testing;
const Card = deck.display.xdj_xz.kms.Card;
const config = deck.config;

test "the display's card is found by its driver's name, with the panel's mode and three buffers for it" {
    var card = try Card.open();
    defer card.close();
    try testing.expectEqual(@as(u16, config.panel.width), card.mode.hdisplay);
    try testing.expectEqual(@as(u16, config.panel.height), card.mode.vdisplay);
    // the mode carries its timing: a frame's period is worked from it
    try testing.expect(card.mode.clock != 0 and card.mode.htotal > card.mode.hdisplay and card.mode.vtotal > card.mode.vdisplay);
    for (card.buffers, 0..) |b, i| {
        // a row is its pixels at four bytes each, at least; the whole is every row
        try testing.expect(b.pitch >= @as(u32, config.panel.width) * 4);
        try testing.expect(b.size >= @as(u64, b.pitch) * config.panel.height);
        try testing.expect(b.fb_id != 0 and b.handle != 0);
        for (card.buffers[i + 1 ..]) |other| try testing.expect(b.fb_id != other.fb_id and b.handle != other.handle);
    }
}

test "the panel's mode is set, on the first buffer; and again by a card opened anew" {
    {
        var card = try Card.open();
        defer card.close();
        try card.modeSet();
    }
    // the card let go, another open takes it and sets the mode as the first did
    var card = try Card.open();
    defer card.close();
    try card.modeSet();
}
