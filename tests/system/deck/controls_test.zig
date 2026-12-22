//! What the controls thread carries out of what its step says, with no thread running and
//! no link read: an input fed, and what lands on a deck's ring and on the
//! disk thread's ring.
//! The thread's wait and its links are its machine case's (tests/machine/far/); the step's
//! own rules are beside it (src/deck/control/step.zig).
const std = @import("std");
const os = @import("os");
const board = @import("board");
const deck = @import("deck");

const testing = std.testing;
const rt = deck.core.rt;
const engine = deck.engine;
const lane = deck.disk.lane;
const Controls = deck.threads.Controls;

/// The thread's value with what it is handed, as the program's start will hand it.
pub const Made = struct {
    rings: [board.decks]engine.command.Ring = @splat(.{}),
    reports: [board.decks]rt.Published(engine.Report) = @splat(.{}),
    points: [board.decks]rt.Published(engine.report.Points) = @splat(.{}),
    requests: deck.disk.request.Ring = .{},
    lanes: [deck.arena.Deck.lanes]rt.Published(lane.Said) = @splat(.{}),
    read: rt.Published(deck.disk.preferences.Preferences) = .{},
    overviews: [deck.arena.Deck.lanes]rt.Published(deck.waveform.overview.Overview) = @splat(.{}),
    artworks: [deck.arena.Deck.lanes]rt.Published(deck.disk.lane.Artwork) = @splat(.{}),
    marks: [deck.arena.Deck.lanes]rt.Published(deck.disk.lane.Marks) = @splat(.{}),
    browser: rt.Published(deck.disk.browser.View) = .{},
    disk_wake: i32 = undefined,
    shared: Controls.Shared = undefined,
    /// The draw thread's state as the machine reads it: never published, as no draw thread
    /// runs here, so the stop has no screen to darken.
    screen: rt.Published(deck.threads.Draw.Said) = .{},
    controls: Controls = undefined,

    pub fn begin(self: *Made) !void {
        try self.shared.init();
        self.disk_wake = os.sys.eventfd() orelse return error.TestUnexpectedResult;
        var decks: [board.decks]Controls.Deck = undefined;
        for (&decks, &self.rings, &self.reports, &self.points) |*d, *ring, *report, *points| d.* = .{ .commands = ring, .report = report, .points = points };
        self.controls.init(&self.shared, decks, .{ .requests = &self.requests, .wake = self.disk_wake, .lanes = &self.lanes, .read = &self.read, .overviews = &self.overviews, .artworks = &self.artworks, .marks = &self.marks, .browser = &self.browser }, &self.screen);
    }

    pub fn end(self: *Made) void {
        os.sys.close(self.disk_wake);
        self.shared.deinit();
    }

    /// The next command on a deck's ring, or null when it holds none.
    fn sent(self: *Made, of: board.Deck) ?engine.Command {
        var command: engine.Command = undefined;
        return if (self.rings[@backingInt(of)].pop(&command)) command else null;
    }
};

/// A control's change as the decoder tells it.
fn changed(control: deck.links.control_map.Control, value: u16) deck.control.step.Input {
    return .{ .control = .{ .control = control, .value = value, .t_ns = 0, .level = false } };
}

test "the navigator publication reaches controls and the chosen row reaches disk; a full ring leaves navigation usable" {
    var made: Made = .{};
    try made.begin();
    defer made.end();
    var page: deck.disk.browser.View = .{ .generation = 9, .state = .ready, .place = .{ .drive = .usb_1 }, .count = 2 };
    page.rows[0] = .{ .name = .of("folder"), .directory = true, .bytes = 0 };
    page.rows[1] = .{ .name = .of("chosen.wav"), .directory = false, .bytes = 100 };
    made.browser.publish(&page);
    made.controls.look();
    made.controls.feed(changed(.browse_open, 1));
    made.controls.feed(.{ .control = .{ .control = .browse, .value = 10, .level = true, .t_ns = 0 } });
    made.controls.feed(changed(.browse, 11));
    made.controls.feed(changed(.{ .load = .right }, 1));
    var request: deck.disk.Request = undefined;
    try testing.expect(made.requests.pop(&request));
    try testing.expectEqual(deck.disk.Request{ .load = .{ .deck = .right, .request = 1, .choice = .{ .generation = 9, .row = 1 } } }, request);
    try testing.expectEqual(@as(u64, 1), os.sys.taken(made.disk_wake));
    const filler: deck.disk.Request = .{ .browse = .up };
    while (made.requests.push(&filler)) {}
    const refresh = deck.scene.targets.browserButton(.refresh);
    for (0..deck.config.control.touch_settle) |_| made.controls.feed(.{ .touch = .{ .at = .{ .x = refresh.x + 5, .y = refresh.y + 5 }, .t_ns = 1 } });
    try testing.expect(!made.controls.state.browser.?.pending);
    try testing.expectEqual(@as(u32, 1), made.controls.requests_dropped);
    try testing.expectEqual(@as(u64, 0), os.sys.taken(made.disk_wake));
}

test "NETWORK PAIR and the dialog CANCEL reach the network ring and wake it" {
    var made: Made = .{};
    try made.begin();
    defer made.end();
    var requests: deck.net.request.Ring = .{};
    var pairing: rt.Published(deck.net.pairing.Pairing) = .{};
    const wake = os.sys.eventfd() orelse return error.TestUnexpectedResult;
    defer os.sys.close(wake);
    made.controls.net = .{ .requests = &requests, .wake = wake, .pairing = &pairing };
    pairing.publish(&.{});
    made.controls.look();
    made.controls.feed(changed(.menu, 1));
    const targets = deck.scene.targets;
    const tab = deck.control.menu.tabBox(.system);
    for (0..deck.config.control.touch_settle) |_| made.controls.feed(.{ .touch = .{ .at = .{ .x = tab.x + 5, .y = tab.y + 5 }, .t_ns = 1 } });
    made.controls.feed(.{ .touch = .{ .at = null, .t_ns = 2 } });
    const pair = targets.rowBox(@backingInt(deck.control.menu.SystemRow.pair));
    for (0..deck.config.control.touch_settle) |_| made.controls.feed(.{ .touch = .{ .at = .{ .x = pair.x + 5, .y = pair.y + 5 }, .t_ns = 3 } });
    var request: deck.net.Request = undefined;
    try testing.expect(requests.pop(&request));
    try testing.expectEqual(deck.net.Request.pair, request);
    try testing.expectEqual(@as(u64, 1), os.sys.taken(wake));
    pairing.publish(&.{ .code = .{ 1, 2, 3, 4, 5, 6 }, .until_ns = 100 * std.time.ns_per_s });
    made.controls.look();
    made.controls.feed(.{ .touch = .{ .at = null, .t_ns = 4 } });
    const cancel = targets.pairingBox(.cancel);
    for (0..deck.config.control.touch_settle) |_| made.controls.feed(.{ .touch = .{ .at = .{ .x = cancel.x + 5, .y = cancel.y + 5 }, .t_ns = 5 } });
    try testing.expect(requests.pop(&request));
    try testing.expectEqual(deck.net.Request.cancel, request);
    try testing.expectEqual(@as(u64, 1), os.sys.taken(wake));
}

test "LOAD pressed is a request on the disk thread's ring and its wake; its lane ready is a load on that deck's ring, once" {
    var made: Made = .{};
    try made.begin();
    defer made.end();
    const controls = &made.controls;
    var page: deck.disk.browser.View = .{ .generation = 4, .state = .ready, .place = .{ .drive = .usb_1 }, .count = 1 };
    page.rows[0] = .{ .name = .of("tone.wav"), .directory = false, .bytes = 100 };
    made.browser.publish(&page);
    controls.look();

    // LOAD with the browser closed opens it and asks nothing; again, with its first row
    // chosen, one request, numbered, and the disk thread woken once
    var request: deck.disk.Request = undefined;
    controls.feed(changed(.{ .load = .left }, 1));
    try testing.expect(!made.requests.pop(&request));
    try testing.expect(controls.state.browser != null);
    controls.feed(changed(.{ .load = .left }, 0));
    controls.feed(changed(.{ .load = .left }, 1));
    try testing.expect(made.requests.pop(&request));
    try testing.expectEqual(deck.disk.Request{ .load = .{ .deck = .left, .request = 1, .choice = .{ .generation = 4, .row = 0 } } }, request);
    try testing.expect(!made.requests.pop(&request));
    try testing.expectEqual(@as(u64, 1), os.sys.taken(made.disk_wake));

    // the disk thread says the lane is loading: nothing reaches the deck
    made.lanes[lane.of(.left)].publish(&.{ .asked = .{ .loading = .{ .request = 1, .name = .of("tone.wav") } } });
    controls.look();
    try testing.expectEqual(@as(?engine.Command, null), made.sent(.left));

    // ready, with that number: the left deck is sent the load, with the lane's handle and
    // the track's length, and the right deck nothing
    const loaded: deck.arena.Loaded = .{ .lane = lane.of(.left), .load = 3 };
    made.lanes[lane.of(.left)].publish(&.{ .held = .{ .ready = .{ .request = 1, .loaded = loaded, .frames = 441_000, .name = .of("tone.wav") } } });
    controls.look();
    try testing.expectEqual(@as(?engine.Command, .{ .load = .{ .of = loaded, .frames = 441_000 } }), made.sent(.left));
    try testing.expectEqual(@as(?engine.Command, null), made.sent(.right));
    // looked at again, tick after tick, the same state sends nothing more
    controls.look();
    controls.look();
    try testing.expectEqual(@as(?engine.Command, null), made.sent(.left));

    // the lane lets the track go: the deck is told to
    made.lanes[lane.of(.left)].publish(&.{});
    controls.look();
    try testing.expectEqual(@as(?engine.Command, .unload), made.sent(.left));
}

test "a request the disk thread's ring has no room for is counted and wakes nobody" {
    var made: Made = .{};
    try made.begin();
    defer made.end();
    const controls = &made.controls;
    // the browser open on a file, so that each LOAD asks the disk thread for a load
    var page: deck.disk.browser.View = .{ .generation = 6, .state = .ready, .place = .{ .drive = .usb_1 }, .count = 1 };
    page.rows[0] = .{ .name = .of("tone.wav"), .directory = false, .bytes = 100 };
    made.browser.publish(&page);
    controls.look();
    controls.feed(changed(.browse_open, 1));
    // LOAD pressed and let go more times than the ring holds, with the disk thread not running
    var presses: u32 = 0;
    while (presses < deck.disk.request.waiting + 3) : (presses += 1) {
        controls.feed(changed(.{ .load = .right }, 1));
        controls.feed(changed(.{ .load = .right }, 0));
    }
    try testing.expectEqual(@as(u32, deck.disk.request.waiting), made.requests.len());
    try testing.expectEqual(@as(u32, 3), controls.requests_dropped);
    try testing.expectEqual(@as(u64, deck.disk.request.waiting), os.sys.taken(made.disk_wake));
}

test "the events a deck's ring had no room for are sent at the next look, in the order they happened: the slider, a key and SHIFT alike" {
    var made: Made = .{};
    try made.begin();
    defer made.end();
    const controls = &made.controls;
    // the left deck's ring is full: its thread has not run
    const filler: engine.Command = .unload;
    while (made.rings[0].push(&filler)) {}

    // the left slider to its top stop, a tenth slower; then TEMPO RESET, SHIFT down and
    // TEMPO RESET again: four events with no room
    controls.feed(changed(.{ .tempo = .left }, 16354));
    controls.feed(changed(.{ .tempo_reset = .left }, 1));
    controls.feed(changed(.{ .tempo_reset = .left }, 0));
    controls.feed(changed(.{ .shift = .left }, 1));
    controls.feed(changed(.{ .tempo_reset = .left }, 1));
    try testing.expectEqual(@as(u32, 0), controls.events_dropped);

    // a look with the ring still full sends nothing, and drops nothing
    controls.look();
    try testing.expectEqual(engine.command.Ring.capacity, made.rings[0].len());
    try testing.expectEqual(@as(u32, 0), controls.events_dropped);

    // the deck's thread takes what its ring held; at the next look the four are sent, as they
    // happened, and once
    while (made.sent(.left) != null) {}
    controls.look();
    try testing.expectEqual(@as(?engine.Command, .{ .slider = -100_000 }), made.sent(.left));
    try testing.expectEqual(@as(?engine.Command, .tempo_reset), made.sent(.left));
    try testing.expectEqual(@as(?engine.Command, .{ .shift = true }), made.sent(.left));
    try testing.expectEqual(@as(?engine.Command, .tempo_reset), made.sent(.left));
    try testing.expectEqual(@as(?engine.Command, null), made.sent(.left));
    controls.look();
    try testing.expectEqual(@as(?engine.Command, null), made.sent(.left));
}

test "past the events kept for a deck whose ring is full, one more is dropped and counted; the kept are still sent" {
    var made: Made = .{};
    try made.begin();
    defer made.end();
    const controls = &made.controls;
    const filler: engine.Command = .unload;
    while (made.rings[1].push(&filler)) {}

    // TEMPO RESET pressed once more than is kept
    var presses: u32 = 0;
    while (presses < deck.config.control.owed_events + 1) : (presses += 1) {
        controls.feed(changed(.{ .tempo_reset = .right }, 1));
        controls.feed(changed(.{ .tempo_reset = .right }, 0));
    }
    try testing.expectEqual(@as(u32, 1), controls.events_dropped);

    while (made.sent(.right) != null) {}
    controls.look();
    for (0..deck.config.control.owed_events) |_| try testing.expectEqual(@as(?engine.Command, .tempo_reset), made.sent(.right));
    // and after them the deck's levels afresh, as the controls hold them: what was dropped
    // may have been one
    for (deck.control.step.levels(&controls.state, .right, true).slice()) |level| try testing.expectEqual(@as(?engine.Command, level), made.sent(.right));
    try testing.expectEqual(@as(?engine.Command, null), made.sent(.right));
}

test "a level's event dropped does not stay wrong: SHIFT let go with no room for its event is sent the deck afresh, with its other levels, once there is room" {
    var made: Made = .{};
    try made.begin();
    defer made.end();
    const controls = &made.controls;
    // SHIFT down and the slider read reach the deck; then its ring fills and its kept list
    controls.feed(changed(.{ .shift = .left }, 1));
    controls.feed(changed(.{ .tempo = .left }, 16354));
    const filler: engine.Command = .unload;
    while (made.rings[0].push(&filler)) {}
    var presses: u32 = 0;
    while (presses < deck.config.control.owed_events) : (presses += 1) {
        controls.feed(changed(.{ .reloop = .left }, 1));
        controls.feed(changed(.{ .reloop = .left }, 0));
    }
    try testing.expectEqual(@as(u32, 0), controls.events_dropped);
    // SHIFT let go, LOOP OUT held and the slider moved: no room for any, each dropped
    controls.feed(changed(.{ .shift = .left }, 0));
    controls.feed(.{ .control = .{ .control = .{ .loop_out = .left }, .value = 1, .t_ns = 0, .level = true } });
    controls.feed(changed(.{ .tempo = .left }, 17));
    try testing.expectEqual(@as(u32, 3), controls.events_dropped);

    // the deck takes what its ring held; the kept go first, then every level as it stands:
    // SHIFT up, OUT held, the times, QUANTIZE as reported, the slider where it is
    while (made.sent(.left) != null) {}
    controls.look();
    for (0..deck.config.control.owed_events) |_| try testing.expectEqual(@as(?engine.Command, .reloop), made.sent(.left));
    const want = [_]engine.Command{ .{ .shift = false }, .{ .adjust = .out }, .{ .brake_ms = 0 }, .{ .start_ms = 0 }, .{ .lift_ms = (deck.core.control.vinyl.Times{}).lift_ms }, .{ .quantize_kept = true }, .{ .slider = 100_000 } };
    for (want) |level_sent| try testing.expectEqual(@as(?engine.Command, level_sent), made.sent(.left));
    try testing.expectEqual(@as(?engine.Command, null), made.sent(.left));
    // once, and the right deck was sent nothing
    controls.look();
    try testing.expectEqual(@as(?engine.Command, null), made.sent(.left));
    try testing.expectEqual(@as(?engine.Command, null), made.sent(.right));
}

test "the settings kept on a drive: published, and the disk thread woken, at a hand's change and not at a level; a drive's file applied while no hand has changed anything, once" {
    var made: Made = .{};
    try made.begin();
    defer made.end();
    const controls = &made.controls;
    const knob = deck.links.control_map.Control{ .vinyl_speed = .left };
    const top = deck.config.control.vinyl_top;

    // the knob's first reading, at 0, a level: on the brake it holds, so caught, and nothing
    // moved: no event, nothing published
    controls.feed(.{ .control = .{ .control = knob, .value = 0, .t_ns = 1, .level = true } });
    try testing.expectEqual(@as(?engine.Command, null), made.sent(.left));
    var held: deck.disk.preferences.Preferences = undefined;
    try testing.expectEqual(@as(?u32, null), made.shared.preferences.read(&held));
    try testing.expectEqual(@as(u64, 0), os.sys.taken(made.disk_wake));

    // a drive's file read: applied, the left deck sent its brake and start, each deck
    // QUANTIZE as kept, the right deck locked
    var file: deck.disk.preferences.Preferences = .{};
    file.deck[0].brake_ms = 700;
    file.deck[0].start_ms = 700;
    file.deck[1].locked = true;
    made.read.publish(&file);
    controls.look();
    try testing.expectEqual(@as(?engine.Command, .{ .brake_ms = 700 }), made.sent(.left));
    try testing.expectEqual(@as(?engine.Command, .{ .start_ms = 700 }), made.sent(.left));
    try testing.expectEqual(@as(?engine.Command, .{ .quantize_kept = true }), made.sent(.left));
    try testing.expectEqual(@as(?engine.Command, .{ .quantize_kept = true }), made.sent(.right));
    try testing.expect(controls.state.controls[1].vinyl.locked);
    // applying it is no hand's change: nothing published for the drive
    try testing.expectEqual(@as(?u32, null), made.shared.preferences.read(&held));
    // read again at the next tick, the same generation: nothing more
    controls.look();
    try testing.expectEqual(@as(?engine.Command, null), made.sent(.left));

    // the knob turned: it catches up to the file's 700 first, then sets the brake, a hand's
    // change: published, and the disk thread woken
    controls.feed(.{ .control = .{ .control = knob, .value = top, .t_ns = 2, .level = false } });
    try testing.expect(made.shared.preferences.read(&held) != null);
    try testing.expectEqual(@as(u32, deck.config.control.vinyl_most_ms), held.deck[0].brake_ms);
    try testing.expect(held.deck[1].locked);
    try testing.expectEqual(@as(u64, 1), os.sys.taken(made.disk_wake));
    try testing.expectEqual(@as(?engine.Command, .{ .brake_ms = deck.config.control.vinyl_most_ms }), made.sent(.left));

    // another drive's file now: not applied, a hand has changed something
    file.deck[0].brake_ms = 0;
    made.read.publish(&file);
    controls.look();
    try testing.expectEqual(@as(u32, deck.config.control.vinyl_most_ms), controls.state.controls[0].vinyl.times.brake_ms);
}
