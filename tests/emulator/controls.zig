//! The controls thread's value with what the program's start hands it, each part the case's
//! own in place of the thread that has it in the program: a ring, a word and a report a deck,
//! the disk thread's ring, its wake and what it publishes, and the draw thread's word. It is
//! in the module the system suite and the machine suites both import (`far`): the system
//! suite's cases feed the value with no thread running (tests/system/deck/controls_test.zig),
//! and a machine case starts its thread (`start`). And two things the thread's cases say of
//! what is round it: the mixer's frame as it first writes it, and the raw place a pixel is
//! touched at.
const std = @import("std");
const os = @import("os");
const board = @import("board");
const deck = @import("deck");
const devices = @import("devices");

const rt = deck.core.rt;
const engine = deck.engine;
const Controls = deck.threads.Controls;

pub const Made = struct {
    rings: [board.decks]engine.command.Ring = @splat(.{}),
    /// What each deck's thread would be told of its stream.
    told: [board.decks]deck.threads.deck_phase.Told = @splat(.{}),
    reports: [board.decks]rt.Published(engine.Report) = @splat(.{}),
    points: [board.decks]rt.Published(engine.report.Points) = @splat(.{}),
    requests: deck.disk.request.Ring = .{},
    lanes: [deck.arena.Deck.lanes]rt.Published(deck.disk.lane.Said) = @splat(.{}),
    read: rt.Published(deck.disk.preferences.Preferences) = .{},
    overviews: [deck.arena.Deck.lanes]rt.Published(deck.waveform.overview.Overview) = @splat(.{}),
    artworks: [deck.arena.Deck.lanes]rt.Published(deck.disk.lane.Artwork) = @splat(.{}),
    marks: [deck.arena.Deck.lanes]rt.Published(deck.disk.lane.Marks) = @splat(.{}),
    browser: rt.Published(deck.disk.browser.View) = .{},
    drives: [board.usb.sockets]rt.Published(deck.threads.Disk.Drive) = @splat(.{}),
    disk_wake: i32 = undefined,
    shared: Controls.Shared = undefined,
    /// The draw thread's state as the machine reads it: no draw thread runs, so no frame is
    /// ever shown but in a case that publishes one.
    screen: rt.Published(deck.threads.Draw.Said) = .{},
    /// A deck whose thread the case runs: that thread's own ring, word, report and points,
    /// handed the controls in place of this value's for the deck.
    decks: [board.decks]?Controls.Deck = @splat(null),
    /// The draw thread's own word in a case that runs one, handed in place of `screen`.
    drawn: ?*rt.Published(deck.threads.Draw.Said) = null,
    controls: Controls = undefined,

    /// The thread's value made over these, as the program's start makes it. Nothing runs.
    pub fn begin(self: *Made) !void {
        try self.shared.init();
        self.disk_wake = os.sys.eventfd() orelse return error.TestUnexpectedResult;
        var decks: [board.decks]Controls.Deck = undefined;
        for (&decks, self.decks, &self.rings, &self.told, &self.reports, &self.points) |*d, given, *ring, *told, *report, *points| d.* = given orelse .{ .commands = ring, .told = told, .report = report, .points = points };
        self.controls.init(&self.shared, decks, .{ .requests = &self.requests, .wake = self.disk_wake, .lanes = &self.lanes, .read = &self.read, .overviews = &self.overviews, .artworks = &self.artworks, .marks = &self.marks, .browser = &self.browser, .drives = &self.drives }, self.drawn orelse &self.screen);
    }

    /// The thread started as the program starts it, and in its place; stopped again if it
    /// is not. The case stops it (`controls.stop`).
    pub fn start(self: *Made) !void {
        try self.controls.start();
        errdefer self.controls.stop();
        try std.testing.expectEqual(os.Thread.Placed.in_place, self.controls.thread.awaitInPlace(5 * std.time.ns_per_s));
    }

    /// What `begin` opened, closed.
    pub fn end(self: *Made) void {
        os.sys.close(self.disk_wake);
        self.shared.deinit();
    }
};

/// The mixer's frame as the machine's owner first has it written: no setting changed, its
/// buttons at the configuration's level.
pub fn mixerAtRest() [board.links.of(.mixer).write]u8 {
    return devices.links.mixer_frame.of(.{ .buttons = deck.config.lights.levels.mixer_buttons_less_one });
}

/// The touch controller's raw X and Y for a pixel of the panel: the measured line run
/// backwards.
pub fn touchRaw(x: i32, y: i32) struct { u16, u16 } {
    const t = deck.config.touch;
    const raw_x: u16 = @intFromFloat(@round((@as(f32, @floatFromInt(x)) - t.x_at_zero) / t.x_per_raw));
    const raw_y: u16 = @intFromFloat(@round((@as(f32, @floatFromInt(y)) - t.y_at_zero) / t.y_per_raw));
    return .{ raw_x, raw_y };
}
