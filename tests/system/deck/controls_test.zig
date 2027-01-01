//! What the controls thread carries out of what its step says, with no thread running and
//! no link read: an input fed, and what lands on a deck's ring and on the
//! disk thread's ring; and what it publishes of the trouble at the links it reads, with the
//! lines said of it.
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
    /// What each deck's thread would be told of its stream.
    told: [board.decks]deck.threads.deck_phase.Told = @splat(.{}),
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
    /// The draw thread's state as the machine reads it: no draw thread runs here, so there is
    /// no screen for the stop to darken but in the case that publishes one.
    screen: rt.Published(deck.threads.Draw.Said) = .{},
    controls: Controls = undefined,

    pub fn begin(self: *Made) !void {
        try self.shared.init();
        self.disk_wake = os.sys.eventfd() orelse return error.TestUnexpectedResult;
        var decks: [board.decks]Controls.Deck = undefined;
        for (&decks, &self.rings, &self.told, &self.reports, &self.points) |*d, *ring, *told, *report, *points| d.* = .{ .commands = ring, .told = told, .report = report, .points = points };
        self.controls.init(&self.shared, decks, .{ .requests = &self.requests, .wake = self.disk_wake, .lanes = &self.lanes, .read = &self.read, .overviews = &self.overviews, .artworks = &self.artworks, .marks = &self.marks, .browser = &self.browser }, &self.screen);
    }

    pub fn end(self: *Made) void {
        os.sys.close(self.disk_wake);
        self.shared.deinit();
    }

    /// The next command on a deck's ring, or null when it holds none.
    fn sent(self: *Made, of: board.Deck) ?engine.Command {
        var event: engine.command.Sent = undefined;
        return if (self.rings[@backingInt(of)].pop(&event)) event.command else null;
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
    page.rows[0] = .{ .name = .cut("folder"), .what = .folder };
    page.rows[1] = .{ .name = .cut("chosen.wav"), .what = .file };
    made.browser.publish(&page);
    made.controls.look();
    made.controls.feed(changed(.browse_open, 1));
    made.controls.feed(.{ .control = .{ .control = .browse, .value = 10, .level = true, .t_ns = 0 } });
    made.controls.feed(changed(.browse, 11));
    made.controls.feed(changed(.{ .load = .right }, 1));
    var request: deck.disk.Request = undefined;
    try testing.expect(made.requests.pop(&request));
    try testing.expectEqual(deck.disk.Request{ .load = .{ .deck = .right, .choice = .{ .generation = 9, .row = 1 } } }, request);
    try testing.expectEqual(@as(u64, 1), os.sys.taken(made.disk_wake));
    const filler: deck.disk.Request = .{ .browse = .{ .up = 0 } };
    while (made.requests.push(&filler)) {}
    const refresh = deck.scene.targets.browserButton(.refresh);
    for (0..deck.config.control.touch_settle) |_| made.controls.feed(.{ .touch = .{ .at = .{ .x = refresh.x + 5, .y = refresh.y + 5 }, .t_ns = 1 } });
    try testing.expect(!deck.control.step.browserShown(&made.controls.state).?.pending);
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
    const tab = deck.scene.targets.tabBox(@backingInt(deck.control.menu.Tab.system));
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

test "LOAD pressed is a request on the disk thread's ring and its wake" {
    var made: Made = .{};
    try made.begin();
    defer made.end();
    const controls = &made.controls;
    var page: deck.disk.browser.View = .{ .generation = 4, .state = .ready, .place = .{ .drive = .usb_1 }, .count = 1 };
    page.rows[0] = .{ .name = .cut("tone.wav"), .what = .file };
    made.browser.publish(&page);
    controls.look();

    // LOAD with the browser closed opens it and asks nothing; again, with its first row
    // chosen, one request, and the disk thread woken once
    var request: deck.disk.Request = undefined;
    controls.feed(changed(.{ .load = .left }, 1));
    try testing.expect(!made.requests.pop(&request));
    try testing.expect(deck.control.step.browserShown(&controls.state) != null);
    controls.feed(changed(.{ .load = .left }, 0));
    controls.feed(changed(.{ .load = .left }, 1));
    try testing.expect(made.requests.pop(&request));
    try testing.expectEqual(deck.disk.Request{ .load = .{ .deck = .left, .choice = .{ .generation = 4, .row = 0 } } }, request);
    try testing.expect(!made.requests.pop(&request));
    try testing.expectEqual(@as(u64, 1), os.sys.taken(made.disk_wake));
}

test "a track a deck plays is asked of the disk thread as a play once, by the load the deck reports, when its ring has room; one the deck is not playing is not" {
    var made: Made = .{};
    try made.begin();
    defer made.end();
    const controls = &made.controls;
    var request: deck.disk.Request = undefined;
    const loaded: deck.arena.Loaded = .{ .lane = lane.of(.left), .load = 3 };

    // the deck's report names the track its thread took from its lane; time passes as the ticks say it
    const counted = deck.core.constants.play.counted_heard_ms;
    const Ran = struct {
        fn ticks(of: *Controls, now: *u64, for_ms: u32) void {
            for (0..for_ms / deck.config.control.tick_ms) |_| {
                now.* += deck.config.control.tick_ms;
                of.seeDecks(now.*);
            }
        }
    };
    var now: u64 = os.sys.monotonicNs() / std.time.ns_per_ms;
    var report = reportOf(1);
    report.view.of = loaded;
    // each of these is a deck that is not being played: paused and turned by a hand, held
    // still while it plays, and its device's clock away
    for ([_]struct { transport: @TypeOf(report.view.transport), step: @TypeOf(report.step), phase: engine.report.Phase }{
        .{ .transport = .stopped, .step = 1 << 32, .phase = .running },
        .{ .transport = .playing, .step = 0, .phase = .running },
        .{ .transport = .playing, .step = 1 << 32, .phase = .suspended },
    }) |still| {
        report.view.transport = still.transport;
        report.step = still.step;
        report.phase = still.phase;
        made.reports[0].publish(&report);
        Ran.ticks(controls, &now, counted + 1000);
        try testing.expect(!made.requests.pop(&request));
    }
    report.view.transport = .playing;
    report.step = 1 << 32;
    report.phase = .running;
    made.reports[0].publish(&report);
    Ran.ticks(controls, &now, counted - 1000);
    try testing.expect(!made.requests.pop(&request));

    // heard long enough with the ring full: asked when there is room, once
    const filler: deck.disk.Request = .{ .browse = .{ .up = 0 } };
    while (made.requests.push(&filler)) {}
    Ran.ticks(controls, &now, 2000);
    try testing.expectEqual(@as(u32, 0), controls.requests_dropped);
    while (made.requests.pop(&request)) try testing.expectEqual(filler, request);
    _ = os.sys.taken(made.disk_wake);
    Ran.ticks(controls, &now, 2 * counted);
    try testing.expect(made.requests.pop(&request));
    try testing.expectEqual(deck.disk.Request{ .played = .{ .deck = .left, .loaded = loaded } }, request);
    try testing.expect(!made.requests.pop(&request));
    try testing.expectEqual(@as(u64, 1), os.sys.taken(made.disk_wake));

    // the right deck's own report is the right deck's play, and not the left's again
    const other: deck.arena.Loaded = .{ .lane = lane.of(.right), .load = 5 };
    report.view.of = other;
    made.reports[1].publish(&report);
    Ran.ticks(controls, &now, counted + 1000);
    try testing.expect(made.requests.pop(&request));
    try testing.expectEqual(deck.disk.Request{ .played = .{ .deck = .right, .loaded = other } }, request);
    try testing.expect(!made.requests.pop(&request));

    // the thread's own tick is what gives the meters the reports
    const next: deck.arena.Loaded = .{ .lane = lane.of(.right), .load = 6 };
    report.view.of = next;
    made.reports[1].publish(&report);
    controls.look();
    // and what says that a mixer with no device does not answer
    try testing.expect(!controls.state.mixer_answers);
    try testing.expectEqual(@as(?u32, @bitCast(next)), controls.state.plays[1].load);
}

test "a request the disk thread's ring has no room for is counted and wakes nobody" {
    var made: Made = .{};
    try made.begin();
    defer made.end();
    const controls = &made.controls;
    // the browser open on a file, so that each LOAD asks the disk thread for a load
    var page: deck.disk.browser.View = .{ .generation = 6, .state = .ready, .place = .{ .drive = .usb_1 }, .count = 1 };
    page.rows[0] = .{ .name = .cut("tone.wav"), .what = .file };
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

test "an event a deck's ring has no room for is dropped and counted, and every one after it until the ring has room for the deck to be told: released, then its levels as they stand, once; then events go as before" {
    var made: Made = .{};
    try made.begin();
    defer made.end();
    const controls = &made.controls;
    // the left deck's ring is full: its thread has not run
    const filler: engine.command.Sent = .at(0, .reloop);
    while (made.rings[0].push(&filler)) {}

    // the left slider to its top stop, a tenth slower; then TEMPO RESET, SHIFT down and
    // TEMPO RESET again: four events with no room
    controls.feed(changed(.{ .tempo = .left }, 16354));
    controls.feed(changed(.{ .tempo_reset = .left }, 1));
    controls.feed(changed(.{ .tempo_reset = .left }, 0));
    controls.feed(changed(.{ .shift = .left }, 1));
    controls.feed(changed(.{ .tempo_reset = .left }, 1));
    controls.feed(changed(.{ .tempo_reset = .left }, 0));
    try testing.expectEqual(@as(u32, 4), controls.events_dropped);

    // a look with the ring still full sends nothing; nor does room for less than all the
    // deck is to be told, and a key pressed then is dropped too
    controls.look();
    try testing.expectEqual(engine.command.Ring.capacity, made.rings[0].len());
    const levels = deck.control.step.levels(&controls.state, .left);
    for (0..levels.len) |_| try testing.expectEqual(@as(?engine.Command, filler.command), made.sent(.left));
    controls.look();
    controls.feed(changed(.{ .tempo_reset = .left }, 1));
    controls.feed(changed(.{ .tempo_reset = .left }, 0));
    try testing.expectEqual(engine.command.Ring.capacity - levels.len, made.rings[0].len());
    try testing.expectEqual(@as(u32, 5), controls.events_dropped);

    // the deck's thread takes what its ring held; at the next look it is told to let go
    // what it holds, then every level: SHIFT down and the slider where it stands among them
    while (made.sent(.left) != null) {}
    controls.look();
    try testing.expectEqual(@as(?engine.Command, .released), made.sent(.left));
    const want = [_]engine.Command{ .{ .shift = true }, .{ .brake_ms = 0 }, .{ .start_ms = 0 }, .{ .lift_ms = (deck.core.control.vinyl.Times{}).lift_ms }, .{ .quantize = true }, .{ .slide = -1_000_000 } };
    for (want) |level| try testing.expectEqual(@as(?engine.Command, level), made.sent(.left));
    try testing.expectEqual(@as(?engine.Command, null), made.sent(.left));
    // once; a key pressed after it is sent as ever, and nothing more is dropped
    controls.look();
    try testing.expectEqual(@as(?engine.Command, null), made.sent(.left));
    controls.feed(changed(.{ .tempo_reset = .left }, 1));
    try testing.expectEqual(@as(?engine.Command, .tempo_reset), made.sent(.left));
    try testing.expectEqual(@as(u32, 5), controls.events_dropped);
    try testing.expectEqual(@as(?engine.Command, null), made.sent(.right));
}

test "a level's event dropped does not stay wrong: SHIFT let go and the slider moved with no room for their events are sent the deck as they stand once there is room" {
    var made: Made = .{};
    try made.begin();
    defer made.end();
    const controls = &made.controls;
    // SHIFT down and the slider read reach the deck; then its ring fills
    controls.feed(changed(.{ .shift = .left }, 1));
    controls.feed(changed(.{ .tempo = .left }, 16354));
    const filler: engine.command.Sent = .at(0, .reloop);
    while (made.rings[0].push(&filler)) {}
    // SHIFT let go and the slider moved: no room for either, each dropped
    controls.feed(changed(.{ .shift = .left }, 0));
    controls.feed(changed(.{ .tempo = .left }, 17));
    try testing.expectEqual(@as(u32, 2), controls.events_dropped);

    while (made.sent(.left) != null) {}
    controls.look();
    const want = [_]engine.Command{ .released, .{ .shift = false }, .{ .brake_ms = 0 }, .{ .start_ms = 0 }, .{ .lift_ms = (deck.core.control.vinyl.Times{}).lift_ms }, .{ .quantize = true }, .{ .slide = 1_000_000 } };
    for (want) |told| try testing.expectEqual(@as(?engine.Command, told), made.sent(.left));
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
    // QUANTIZE and its own tempo range as kept (the right deck's the widest), the right
    // deck locked
    var file: deck.disk.preferences.Preferences = .{};
    file.deck[0].times.brake_ms = 700;
    file.deck[0].times.start_ms = 700;
    file.deck[1].locked = true;
    file.tempo_range[1] = 3;
    made.read.publish(&file);
    controls.look();
    try testing.expectEqual(@as(?engine.Command, .{ .brake_ms = 700 }), made.sent(.left));
    try testing.expectEqual(@as(?engine.Command, .{ .start_ms = 700 }), made.sent(.left));
    try testing.expectEqual(@as(?engine.Command, .{ .quantize = true }), made.sent(.left));
    try testing.expectEqual(@as(?engine.Command, .{ .tempo_range_kept = 1 }), made.sent(.left));
    try testing.expectEqual(@as(?engine.Command, .{ .quantize = true }), made.sent(.right));
    try testing.expectEqual(@as(?engine.Command, .{ .tempo_range_kept = 3 }), made.sent(.right));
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
    try testing.expectEqual(@as(u32, deck.config.control.vinyl_most_ms), held.deck[0].times.brake_ms);
    try testing.expect(held.deck[1].locked);
    try testing.expectEqual(@as(u64, 1), os.sys.taken(made.disk_wake));
    try testing.expectEqual(@as(?engine.Command, .{ .brake_ms = deck.config.control.vinyl_most_ms }), made.sent(.left));

    // another drive's file now: not applied, a hand has changed something
    file.deck[0].times.brake_ms = 0;
    made.read.publish(&file);
    controls.look();
    try testing.expectEqual(@as(u32, deck.config.control.vinyl_most_ms), controls.state.controls[0].vinyl.times.brake_ms);
}

test "QUANTIZE and a range from a drive's file are no press: a hand's change in the same look is published at once" {
    var made: Made = .{};
    try made.begin();
    defer made.end();
    const controls = &made.controls;
    const knob = deck.links.control_map.Control{ .vinyl_speed = .left };
    controls.feed(.{ .control = .{ .control = knob, .value = 0, .t_ns = 1, .level = true } });
    made.read.publish(&.{});
    controls.look();
    controls.feed(.{ .control = .{ .control = knob, .value = deck.config.control.vinyl_top, .t_ns = 2, .level = false } });
    var held: deck.disk.preferences.Preferences = undefined;
    try testing.expect(made.shared.preferences.read(&held) != null);
    try testing.expectEqual(@as(u64, 1), os.sys.taken(made.disk_wake));
}

/// A deck's report with its tempo range as given, and nothing else of note.
fn reportOf(range: u8) engine.Report {
    var report: engine.Report = .{ .view = .{ .at = .{ .frame = 0 }, .of = null, .frames = 0, .tempo = 0, .transport = .stopped }, .clock = .{}, .written = 0, .step = 0, .phase = .running };
    report.view.range = range;
    return report;
}

test "TEMPO RANGE's press that took its ring's last place is not undone by what the deck is told after an overflow: no range is among its levels" {
    var made: Made = .{};
    try made.begin();
    defer made.end();
    const controls = &made.controls;
    // the left ring full but for one place; TEMPO RANGE takes it, and the key after it is dropped
    const filler: engine.command.Sent = .at(0, .reloop);
    for (0..engine.command.Ring.capacity - 1) |_| try testing.expect(made.rings[0].push(&filler));
    controls.feed(changed(.{ .tempo_range = .left }, 1));
    controls.feed(changed(.{ .tempo_reset = .left }, 1));
    try testing.expectEqual(@as(u32, 1), controls.events_dropped);
    // the deck takes what its ring held, the press last
    for (0..engine.command.Ring.capacity - 1) |_| try testing.expectEqual(@as(?engine.Command, filler.command), made.sent(.left));
    try testing.expectEqual(@as(?engine.Command, .tempo_range), made.sent(.left));
    // and is told to let go and sent its levels: nothing of its range, which is its own
    controls.look();
    const want = [_]engine.Command{ .released, .{ .shift = false }, .{ .brake_ms = 0 }, .{ .start_ms = 0 }, .{ .lift_ms = (deck.core.control.vinyl.Times{}).lift_ms }, .{ .quantize = true } };
    for (want) |told| try testing.expectEqual(@as(?engine.Command, told), made.sent(.left));
    try testing.expectEqual(@as(?engine.Command, null), made.sent(.left));
}

test "a drive's kept tempo range dropped by a full ring is owed the deck: sent with its levels once there is room, once, and not after its key was pressed" {
    var made: Made = .{};
    try made.begin();
    defer made.end();
    const controls = &made.controls;
    const filler: engine.command.Sent = .at(0, .reloop);
    while (made.rings[1].push(&filler)) {}
    // a drive's file: the right deck's range the widest. The left deck is sent its own; the
    // right deck's ring has no room for its events
    var file: deck.disk.preferences.Preferences = .{};
    file.tempo_range[1] = 3;
    made.read.publish(&file);
    controls.look();
    try testing.expectEqual(@as(?engine.Command, .{ .quantize = true }), made.sent(.left));
    try testing.expectEqual(@as(?engine.Command, .{ .tempo_range_kept = 1 }), made.sent(.left));
    try testing.expectEqual(@as(u32, 2), controls.events_dropped);
    // room: released, its levels, and the range it is owed; then nothing more of it
    while (made.sent(.right) != null) {}
    controls.look();
    const want = [_]engine.Command{ .released, .{ .shift = false }, .{ .brake_ms = 0 }, .{ .start_ms = 0 }, .{ .lift_ms = (deck.core.control.vinyl.Times{}).lift_ms }, .{ .quantize = true }, .{ .tempo_range_kept = 3 } };
    for (want) |told| try testing.expectEqual(@as(?engine.Command, told), made.sent(.right));
    try testing.expectEqual(@as(?engine.Command, null), made.sent(.right));
    try testing.expectEqual(@as(?u8, null), controls.state.owed_range[1]);

    // again, with TEMPO RANGE pressed while the range is owed: the key's is the later word,
    // dropped as it is, and the drive's range is not sent after it
    var again: Made = .{};
    try again.begin();
    defer again.end();
    while (again.rings[1].push(&filler)) {}
    again.read.publish(&file);
    again.controls.look();
    again.controls.feed(changed(.{ .tempo_range = .right }, 1));
    while (again.sent(.right) != null) {}
    again.controls.look();
    const kept = [_]engine.Command{ .released, .{ .shift = false }, .{ .brake_ms = 0 }, .{ .start_ms = 0 }, .{ .lift_ms = (deck.core.control.vinyl.Times{}).lift_ms }, .{ .quantize = true } };
    for (kept) |told| try testing.expectEqual(@as(?engine.Command, told), again.sent(.right));
    try testing.expectEqual(@as(?engine.Command, null), again.sent(.right));
}

test "TEMPO RANGE's change is kept as its deck reports it, the left deck's and the right's each its own; gone all the way round, what is held is kept after the wait" {
    var made: Made = .{};
    try made.begin();
    defer made.end();
    const controls = &made.controls;
    var held: deck.disk.preferences.Preferences = undefined;
    // each deck reports the range it begins at: nothing is published
    for (&made.reports) |*report| report.publish(&reportOf(1));
    controls.look();
    try testing.expectEqual(@as(?u32, null), made.shared.preferences.read(&held));
    // the left deck's key: nothing is kept until the deck says what it made of it
    controls.feed(changed(.{ .tempo_range = .left }, 1));
    try testing.expectEqual(@as(?engine.Command, .tempo_range), made.sent(.left));
    try testing.expectEqual(@as(?u32, null), made.shared.preferences.read(&held));
    made.reports[0].publish(&reportOf(2));
    controls.look();
    try testing.expect(made.shared.preferences.read(&held) != null);
    try testing.expectEqual([board.decks]u8{ 2, 1 }, held.tempo_range);
    // the right deck's, its own
    controls.feed(changed(.{ .tempo_range = .right }, 0));
    controls.feed(changed(.{ .tempo_range = .right }, 1));
    made.reports[1].publish(&reportOf(0));
    controls.look();
    try testing.expect(made.shared.preferences.read(&held) != null);
    try testing.expectEqual([board.decks]u8{ 2, 0 }, held.tempo_range);
    // a press the deck reports nothing new of (its range gone all the way round between two
    // looks): kept as it is held once the wait is over, and not before
    const before = made.shared.preferences.generation();
    controls.feed(changed(.{ .tempo_range = .left }, 0));
    controls.feed(changed(.{ .tempo_range = .left }, 1));
    controls.look();
    try testing.expectEqual(before, made.shared.preferences.generation());
    controls.look();
    try testing.expect(made.shared.preferences.generation() != before);
    try testing.expect(made.shared.preferences.read(&held) != null);
    try testing.expectEqual([board.decks]u8{ 2, 0 }, held.tempo_range);
}

test "QUANTIZE's change is kept as the left deck reports it, and is what an overflow's levels say from then; the right deck's report of it changes nothing" {
    var made: Made = .{};
    try made.begin();
    defer made.end();
    const controls = &made.controls;
    var held: deck.disk.preferences.Preferences = undefined;
    // each deck reports what is kept at the start, so what is kept after is the report's doing
    const began = controls.state.kept.quantize;
    var turned = reportOf(1);
    turned.view.quantize = began;
    for (&made.reports) |*report| report.publish(&turned);
    controls.look();
    controls.feed(changed(.quantize, 1));
    for (std.enums.values(board.Deck)) |which| try testing.expectEqual(@as(?engine.Command, .{ .quantize = !began }), made.sent(which));
    // not yet as either deck has it, nor by the right deck's word
    turned.view.quantize = !began;
    made.reports[1].publish(&turned);
    controls.look();
    try testing.expectEqual(@as(?u32, null), made.shared.preferences.read(&held));
    made.reports[0].publish(&turned);
    controls.look();
    try testing.expect(made.shared.preferences.read(&held) != null);
    try testing.expectEqual(!began, held.quantize);
    // the right ring full, and a key dropped: what it is told once it has room says the same
    const filler: engine.command.Sent = .at(0, .reloop);
    while (made.rings[1].push(&filler)) {}
    controls.feed(changed(.{ .tempo_range = .right }, 1));
    while (made.sent(.right) != null) {}
    controls.look();
    var said: ?bool = null;
    while (made.sent(.right)) |command| switch (command) {
        .quantize => |on| said = on,
        else => {},
    };
    try testing.expectEqual(@as(?bool, !began), said);
}

test "the stop goes on waiting for the panel to be dark over a look that meets the draw thread's write" {
    var made: Made = .{};
    try made.begin();
    defer made.end();
    made.controls.owner.state = .stopping;
    made.controls.owner.stop_step = .dark;
    // the thread's first word, met while it is written: a frame has been shown by then
    made.screen.gen.close();
    made.controls.look();
    try testing.expectEqual(.dark, made.controls.owner.stop_step);
    made.screen.gen.open();
    made.screen.publish(&.{ .frames = 3 });
    made.controls.look();
    try testing.expectEqual(.dark, made.controls.owner.stop_step);
    // a write begun and not ended: nothing can be read, which is not a panel that showed nothing
    made.screen.gen.close();
    made.controls.look();
    try testing.expectEqual(.dark, made.controls.owner.stop_step);
    made.screen.gen.open();
    made.screen.publish(&.{ .frames = 4, .dark = true });
    made.controls.look();
    try testing.expectEqual(.off, made.controls.owner.state);
}

test "what went wrong at the links the controls read is published, a link each, and is a reason to speak when it moves" {
    var made: Made = .{};
    try made.begin();
    defer made.end();
    const controls = &made.controls;
    const Said = Controls.Said;
    try testing.expectEqualSlices(board.links.Id, &.{ .erp, .mixer }, &Said.read_links);

    var first: Said = undefined;
    controls.publish();
    try testing.expect(made.shared.said.read(&first) != null);
    try testing.expectEqual(@as([2]Said.Trouble, @splat(.{})), first.trouble);

    // the mixer's reader has lost three replies and met a record of a kind not known; the
    // power controller's has read what was no record. A jog's reader is not this thread's
    controls.links[@backingInt(board.links.Id.mixer)].reader.lost = 3;
    controls.links[@backingInt(board.links.Id.mixer)].reader.unknown = 1;
    controls.links[@backingInt(board.links.Id.erp)].reader.malformed = 2;
    controls.links[@backingInt(board.links.Id.jog_l)].reader.lost = 9;
    var then: Said = undefined;
    controls.publish();
    try testing.expect(made.shared.said.read(&then) != null);
    try testing.expectEqual([2]Said.Trouble{ .{ .malformed = 2 }, .{ .lost = 3, .unknown = 1 } }, then.trouble);

    // each count alone, at either link, is a reason to speak and to say that link's line
    // and not the other's
    try testing.expect(then.movedSince(&first));
    try testing.expect(then.troubleMoved(&first, 0));
    try testing.expect(then.troubleMoved(&first, 1));
    try testing.expect(!then.movedSince(&then));
    inline for (.{ "lost", "malformed", "unknown" }) |count| {
        inline for (.{ 0, 1 }) |link| {
            var more = then;
            @field(more.trouble[link], count) += 1;
            try testing.expect(more.movedSince(&then));
            try testing.expect(more.troubleMoved(&then, link));
            try testing.expect(!more.troubleMoved(&then, 1 - link));
        }
    }
    // a drop of either kind alone is a reason to speak, and no link's line goes with it; an
    // uncharted reply is not a reason
    var more = then;
    more.uncharted += 1;
    try testing.expect(!more.movedSince(&then));
    more.requests_dropped += 1;
    try testing.expect(more.movedSince(&then));
    more = then;
    more.events_dropped += 1;
    try testing.expect(more.movedSince(&then));
    try testing.expect(!more.troubleMoved(&then, 0));
    try testing.expect(!more.troubleMoved(&then, 1));

    // the lines as they are said, and the longest fits
    var line: [Said.trouble_line_max]u8 = undefined;
    try testing.expectEqualStrings("controls: erp: replies lost 0, reads that were no record 2, records of a kind not known 0", then.troubleLine(&line, 0));
    try testing.expectEqualStrings("controls: mixer: replies lost 3, reads that were no record 0, records of a kind not known 1", then.troubleLine(&line, 1));
    const most = std.math.maxInt(u32);
    more.trouble = @splat(.{ .lost = most, .malformed = most, .unknown = most });
    try testing.expectEqualStrings("controls: mixer: replies lost 4294967295, reads that were no record 4294967295, records of a kind not known 4294967295", more.troubleLine(&line, 1));
}
