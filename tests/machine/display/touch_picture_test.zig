//! A touch to a picture, through the threads that carry it in the program: the touch
//! controller's far end is touched on the left deck's flank block; the controls thread reads
//! the touch screen's device and its step opens the deck's panel; the draw thread reads what
//! the controls thread publishes and draws the panel; the picture shows it. Nothing between
//! the finger and the panel is published by the case.
const std = @import("std");
const os = @import("os");
const board = @import("board");
const deck = @import("deck");
const far = @import("far");
const rt = deck.core.rt;

const testing = std.testing;
const Controls = deck.threads.Controls;
const Draw = deck.threads.Draw;
const targets = deck.scene.targets;

/// What the controls thread is given in place of the decks and the disk thread: nothing
/// is loaded and nothing answers. The draw thread reads the same, and its word is the
/// controls thread's screen.
var made: far.controls.Made = .{ .drawn = &draw_shared.said };
var details: [deck.arena.Deck.lanes]rt.Published(deck.waveform.Detail) = @splat(.{});
var peer: rt.Published(deck.net.Outgoing) = .{};
var versions: deck.info.Versions = .{ .build = .cut("0123456789ab"), .changed = false, .kernel = .cut("test"), .loader = null };
var status: rt.Published(deck.info.Status) = .{};
var draw_shared: Draw.Shared = undefined;
var drawing: Draw = undefined;

/// The draw thread's frames given to the display.
fn frames() !u32 {
    var said: Draw.Said = undefined;
    try far.readWhole(&draw_shared.said, &said);
    return said.frames;
}

/// Whether the left deck's panel is all there, by what the controls thread last said.
fn panelWhole() !bool {
    var said: Controls.Said = undefined;
    try far.readWhole(&made.shared.said, &said);
    return said.overlays[@backingInt(board.Deck.left)].overlay.whole(os.sys.monotonicNs());
}

test "a finger on the left deck's flank block opens its panel on the picture, through the controls and draw threads" {
    try os.sched.lockPresentMemory();

    draw_shared = .{};
    try made.begin();
    defer made.end();
    try made.start();

    var from_decks: [board.decks]Draw.FromDeck = undefined;
    for (&from_decks, &made.reports, &made.points) |*d, *report, *of_points| d.* = .{ .report = report, .points = of_points };
    drawing.init(&draw_shared, from_decks, .{ .lanes = &made.lanes, .marks = &made.marks, .overviews = &made.overviews, .details = &details, .browser = &made.browser, .peer = &peer }, &made.shared.said, .{ .versions = &versions, .status = &status }, null);
    drawing.start() catch |e| {
        made.controls.stop();
        return e;
    };
    // stopped as the program stops them: the controls first, then the draw thread
    defer {
        made.controls.stop();
        drawing.stop();
    }
    try testing.expectEqual(deck.Thread.Placed.in_place, drawing.thread.awaitInPlace(5 * std.time.ns_per_s));

    // the touch screen's device is opened after the thread has begun
    const opening: far.Wait = .within(15_000);
    while (true) {
        var said: deck.threads.Controls.Said = undefined;
        if (made.shared.said.read(&said) != null and said.touch) break;
        try opening.again(2);
    }
    // the finger down on the block's middle, and held: the panel grows, and stays while the
    // finger is there
    const block = targets.opener(.left);
    const raw = far.controls.touchRaw(block.x + @as(i32, block.w / 2), block.y + @as(i32, block.h / 2));
    far.touch(raw[0], raw[1], 300);
    const growing: far.Wait = .within(15_000);
    while (!try panelWhole()) try growing.again(2);
    // three frames on: the last made after the panel was whole, and the one before it shown
    const from = try frames();
    const wait: far.Wait = .within(15_000);
    while (try frames() < from + 3) try wait.again(2);
    far.picture();
    // the panel's ground in the space round its cells, and its BRAKE cell: drawn, not dark
    far.pixel(122, 62, 0x2C2C2C);
    far.pixel(130, 70, 0x3C3C3C);
    // the finger up once the picture has been taken, and seen to by the runner
    try far.caughtUp();
    far.touchUp();
    try far.caughtUp();
}
