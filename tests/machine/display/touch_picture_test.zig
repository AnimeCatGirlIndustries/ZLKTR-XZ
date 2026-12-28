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
const engine = deck.engine;
const targets = deck.scene.targets;
const touch = deck.links.touch;

/// What the controls thread is given in place of the decks and the disk thread: nothing
/// is loaded and nothing answers.
var rings: [board.decks]engine.command.Ring = @splat(.{});
var told: [board.decks]deck.threads.deck_phase.Told = @splat(.{});
var reports: [board.decks]rt.Published(engine.Report) = @splat(.{});
var points: [board.decks]rt.Published(engine.report.Points) = @splat(.{});
var requests: deck.disk.request.Ring = .{};
var lanes: [deck.arena.Deck.lanes]rt.Published(deck.disk.lane.Said) = @splat(.{});
var marks: [deck.arena.Deck.lanes]rt.Published(deck.disk.lane.Marks) = @splat(.{});
var read: rt.Published(deck.disk.preferences.Preferences) = .{};
var overviews: [deck.arena.Deck.lanes]rt.Published(deck.waveform.Overview) = @splat(.{});
var artworks: [deck.arena.Deck.lanes]rt.Published(deck.disk.lane.Artwork) = @splat(.{});
var details: [deck.arena.Deck.lanes]rt.Published(deck.waveform.Detail) = @splat(.{});
var browser: rt.Published(deck.disk.browser.View) = .{};
var peer: rt.Published(deck.net.Outgoing) = .{};
var controls_shared: Controls.Shared = undefined;
var controls: Controls = undefined;
var versions: deck.info.Versions = .{ .build = .of("0123456789ab"), .changed = false, .kernel = .of("test"), .loader = null };
var status: rt.Published(deck.info.Status) = .{};
var draw_shared: Draw.Shared = undefined;
var drawing: Draw = undefined;

/// The touch controller's raw X and Y for a pixel of the panel: the measured line run
/// backwards.
fn rawOf(x: i32, y: i32) struct { u16, u16 } {
    const t = deck.config.touch;
    const raw_x: u16 = @intFromFloat(@round((@as(f32, @floatFromInt(x)) - t.x_at_zero) / t.x_per_raw));
    const raw_y: u16 = @intFromFloat(@round((@as(f32, @floatFromInt(y)) - t.y_at_zero) / t.y_per_raw));
    return .{ raw_x, raw_y };
}

/// The draw thread's frames given to the display, read until whole.
fn frames() u32 {
    var said: Draw.Said = undefined;
    while (draw_shared.said.read(&said) == null) far.sleepMs(1);
    return said.frames;
}

/// What the controls thread last said, read until whole.
fn controlsSaid() Controls.Said {
    var said: Controls.Said = undefined;
    while (controls_shared.said.read(&said) == null) far.sleepMs(1);
    return said;
}

/// Until `ok`, the limit only how long a machine stalled by a busy host is given.
fn awaitTrue(comptime ok: fn () bool) !void {
    const until = os.sys.monotonicNs() + 15 * std.time.ns_per_s;
    while (os.sys.monotonicNs() < until) {
        if (ok()) return;
        far.sleepMs(2);
    }
    return error.TestUnexpectedResult;
}

fn panelWhole() bool {
    return controlsSaid().overlays[@backingInt(board.Deck.left)].overlay.whole(os.sys.monotonicNs());
}

test "a finger on the left deck's flank block opens its panel on the picture, through the controls and draw threads" {
    var device: deck.links.TouchDevice = .{};
    try testing.expect(device.open());
    defer device.close();
    try os.sched.lockAllMemory();

    try controls_shared.init();
    defer controls_shared.deinit();
    const disk_wake = os.sys.eventfd() orelse return error.TestUnexpectedResult;
    defer os.sys.close(disk_wake);
    var of_decks: [board.decks]Controls.Deck = undefined;
    for (&of_decks, &rings, &told, &reports, &points) |*d, *ring, *of_told, *report, *of_points| d.* = .{ .commands = ring, .told = of_told, .report = report, .points = of_points };
    controls.init(&controls_shared, of_decks, .{ .requests = &requests, .wake = disk_wake, .lanes = &lanes, .read = &read, .overviews = &overviews, .artworks = &artworks, .marks = &marks, .browser = &browser }, &draw_shared.said);
    try controls.start();
    if (controls.thread.awaitInPlace(5 * std.time.ns_per_s) != .in_place) {
        controls.stop();
        return error.TestUnexpectedResult;
    }

    var from_decks: [board.decks]Draw.FromDeck = undefined;
    for (&from_decks, &reports, &points) |*d, *report, *of_points| d.* = .{ .report = report, .points = of_points };
    try draw_shared.init();
    defer draw_shared.deinit();
    drawing.init(&draw_shared, from_decks, .{ .lanes = &lanes, .marks = &marks, .overviews = &overviews, .details = &details, .browser = &browser, .peer = &peer }, &controls_shared.said, .{ .versions = &versions, .status = &status }, null);
    drawing.start() catch |e| {
        controls.stop();
        return e;
    };
    // stopped as the program stops them: the controls first, whose stop darkens the screen
    // and waits for the draw thread to say so; then the draw thread
    defer {
        controls.stop();
        drawing.stop();
    }
    try testing.expectEqual(deck.Thread.Placed.in_place, drawing.thread.awaitInPlace(5 * std.time.ns_per_s));

    // the finger down on the block's middle, and held: the panel grows, and stays while the
    // finger is there
    const block = targets.opener(.left);
    const raw = rawOf(block.x + @as(i32, block.w / 2), block.y + @as(i32, block.h / 2));
    far.touch(raw[0], raw[1], 300);
    try awaitTrue(panelWhole);
    // three frames on: the last made after the panel was whole, and the one before it shown
    const from = frames();
    const frames_by = os.sys.monotonicNs() + 15 * std.time.ns_per_s;
    while (frames() < from + 3) {
        if (os.sys.monotonicNs() >= frames_by) return error.TestUnexpectedResult;
        far.sleepMs(2);
    }
    far.picture();
    // the panel's ground in the space round its cells, and its BRAKE cell: drawn, not dark
    far.pixel(122, 62, 0x2C2C2C);
    far.pixel(130, 70, 0x3C3C3C);
    // the finger up after the picture: when its lifting is read, the picture has been taken
    far.touchUp();
    const until = os.sys.monotonicNs() + 20 * std.time.ns_per_s;
    var lifted = false;
    while (!lifted and os.sys.monotonicNs() < until) {
        var out: [deck.links.TouchDevice.events_a_read]touch.Report = undefined;
        switch (device.read(&out)) {
            .reports => |got| for (got) |r| {
                if (r == .lifted) lifted = true;
            },
            .nothing => far.sleepMs(1),
            .gone => return error.TestUnexpectedResult,
        }
    }
    try testing.expect(lifted);
}
