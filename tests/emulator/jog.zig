//! A hand at a deck's jog, for the cases that play a track.
const std = @import("std");
const board = @import("board");
const deck = @import("deck");
const far = @import("far.zig");

/// The jog's link of a deck.
pub fn linkOf(which: board.Deck) board.links.Id {
    return switch (which) {
        .left => .jog_l,
        .right => .jog_r,
    };
}

/// The deck's jog answering at its far end with PLAY down or up, its platter still at one
/// count and untouched: what a hand on PLAY makes the jog's link say (spec/controls.md, "The
/// jog's reply"). The deck's thread reads its own jog.
pub fn play(which: board.Deck, down: bool) void {
    var frame: [deck.jog.reply.len]u8 = @splat(0);
    frame[4] = @intFromBool(down);
    std.mem.writeInt(u16, frame[8..10], 1000, .big);
    board.links.stamp(&frame);
    far.reply(linkOf(which), &frame);
}

/// PLAY pressed and let go: up first, so that the press is an edge and not a key found down
/// at the link's first reply.
pub fn pressPlay(which: board.Deck) !void {
    for ([_]bool{ false, true, false }) |down| {
        play(which, down);
        try far.replied(linkOf(which));
    }
}
