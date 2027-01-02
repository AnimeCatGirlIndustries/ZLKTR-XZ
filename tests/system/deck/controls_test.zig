//! What the controls thread carries out of what its step says, with no thread running and
//! no link read: an input fed, and what lands on a deck's ring and on the
//! disk thread's ring; what it publishes of the trouble at the links it reads, with the
//! lines said of it; and a pointing device's reports given it with their own times, as the
//! motions, clicks and notches the step is given of them and the mark it publishes, and a
//! keyboard's keys among them.
//! The thread's wait and its links are its machine case's (tests/machine/far/); the step's
//! own rules are beside it (src/deck/control/step.zig).
const std = @import("std");
const os = @import("os");
const board = @import("board");
const deck = @import("deck");
const devices = @import("devices");
const far = @import("far");

const testing = std.testing;
const rt = deck.core.rt;
const engine = deck.engine;
const lane = deck.disk.lane;
const Controls = deck.threads.Controls;

/// The thread's value with what it is handed, as the program's start will hand it
/// (tests/emulator/controls.zig).
const Made = far.controls.Made;

/// The next command on a deck's ring, or null when it holds none.
fn sent(made: *Made, of: board.Deck) ?engine.Command {
    var event: engine.command.Sent = undefined;
    return if (made.rings[@backingInt(of)].pop(&event)) event.command else null;
}

/// A control's change as the decoder tells it.
fn changed(control: devices.links.control_map.Control, value: u16) deck.control.step.Input {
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

test "a deck held away from its place underneath: its SLIP goes by that place in its track's grid, and by itself where the grid is another load's" {
    var made: Made = .{};
    try made.begin();
    defer made.end();
    const controls = &made.controls;
    const Shown = struct {
        fn slip(of: *Controls, which: board.Deck, now_ms: u64) bool {
            of.viewJogs(now_ms * std.time.ns_per_ms);
            return of.lights.rules[@backingInt(which)].at(of.lights.blinks, now_ms).slip;
        }
    };
    // beats half a second apart from the track's start; the right's lane holds the marks of
    // the load before
    const grid: deck.core.model.grid.Grid = .{ .grid = try .of(&.{0}, &.{0}, deck.core.units.beatFramesFromMicroBpm(deck.config.arena.rate, 120_000_000)) };
    const beat = deck.config.arena.rate / 2;
    var reports: [board.decks]engine.Report = undefined;
    for (&reports, std.enums.values(board.Deck)) |*report, which| {
        const at = lane.of(which);
        report.* = reportOf(1);
        report.view.of = .{ .lane = at, .load = 3 };
        made.marks[at].publish(&.{ .of = .{ .lane = at, .load = if (which == .left) 3 else 2 }, .marks = .{ .grid = grid } });
    }
    // the place underneath goes on, a look each half beat, from the second half of one
    const away = deck.config.lights.blinks.away_ms;
    const began: u64 = 10_000;
    for (0..4) |n| {
        for (&reports, &made.reports) |*report, *to| {
            report.view.slip = @intCast(n * beat + beat * 3 / 4);
            to.publish(report);
        }
        const now = began + n * 2 * away;
        try testing.expect(!Shown.slip(controls, .left, now));
        try testing.expect(Shown.slip(controls, .right, now));
        for (&reports, &made.reports) |*report, *to| {
            report.view.slip = @intCast((n + 1) * beat + beat / 4);
            to.publish(report);
        }
        try testing.expect(Shown.slip(controls, .left, now + away));
        try testing.expect(!Shown.slip(controls, .right, now + away));
    }
}

test "a socket's STOP key kept down is that drive's eject on the disk thread's ring, and its wake, at the thread's tick two seconds on" {
    var made: Made = .{};
    try made.begin();
    defer made.end();
    const controls = &made.controls;
    const hold_ms = deck.core.constants.ui.eject_hold_ms;
    var request: deck.disk.Request = undefined;
    controls.feed(.{ .control = .{ .control = .{ .usb_stop = .usb_2 }, .value = 1, .t_ns = 1_000 * std.time.ns_per_ms, .level = false } });
    controls.seeDecks(999 + hold_ms);
    try testing.expect(!made.requests.pop(&request));
    controls.seeDecks(1_000 + hold_ms);
    try testing.expect(made.requests.pop(&request));
    try testing.expectEqual(deck.disk.Request{ .eject = .{ .socket = .usb_2 } }, request);
    controls.seeDecks(1_020 + hold_ms);
    try testing.expect(!made.requests.pop(&request));
    try testing.expectEqual(@as(u64, 1), os.sys.taken(made.disk_wake));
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
    for (0..levels.len) |_| try testing.expectEqual(@as(?engine.Command, filler.command), sent(&made, .left));
    controls.look();
    controls.feed(changed(.{ .tempo_reset = .left }, 1));
    controls.feed(changed(.{ .tempo_reset = .left }, 0));
    try testing.expectEqual(engine.command.Ring.capacity - levels.len, made.rings[0].len());
    try testing.expectEqual(@as(u32, 5), controls.events_dropped);

    // the deck's thread takes what its ring held; at the next look it is told to let go
    // what it holds, then every level: SHIFT down and the slider where it stands among them
    while (sent(&made, .left) != null) {}
    controls.look();
    try testing.expectEqual(@as(?engine.Command, .released), sent(&made, .left));
    const want = [_]engine.Command{ .{ .shift = true }, .{ .brake_ms = 0 }, .{ .start_ms = 0 }, .{ .lift_ms = (deck.core.control.vinyl.Times{}).lift_ms }, .{ .quantize = true }, .{ .slide = -1_000_000 } };
    for (want) |level| try testing.expectEqual(@as(?engine.Command, level), sent(&made, .left));
    try testing.expectEqual(@as(?engine.Command, null), sent(&made, .left));
    // once; a key pressed after it is sent as ever, and nothing more is dropped
    controls.look();
    try testing.expectEqual(@as(?engine.Command, null), sent(&made, .left));
    controls.feed(changed(.{ .tempo_reset = .left }, 1));
    try testing.expectEqual(@as(?engine.Command, .tempo_reset), sent(&made, .left));
    try testing.expectEqual(@as(u32, 5), controls.events_dropped);
    try testing.expectEqual(@as(?engine.Command, null), sent(&made, .right));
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

    while (sent(&made, .left) != null) {}
    controls.look();
    const want = [_]engine.Command{ .released, .{ .shift = false }, .{ .brake_ms = 0 }, .{ .start_ms = 0 }, .{ .lift_ms = (deck.core.control.vinyl.Times{}).lift_ms }, .{ .quantize = true }, .{ .slide = 1_000_000 } };
    for (want) |told| try testing.expectEqual(@as(?engine.Command, told), sent(&made, .left));
    try testing.expectEqual(@as(?engine.Command, null), sent(&made, .left));
    try testing.expectEqual(@as(?engine.Command, null), sent(&made, .right));
}

test "the settings kept on a drive: published, and the disk thread woken, at a hand's change and not at a level; a drive's file applied while no hand has changed anything, once" {
    var made: Made = .{};
    try made.begin();
    defer made.end();
    const controls = &made.controls;
    const knob = devices.links.control_map.Control{ .vinyl_speed = .left };
    const top = deck.config.control.vinyl_top;

    // the knob's first reading, at 0, a level: on the brake it holds, so caught, and nothing
    // moved: no event, nothing published
    controls.feed(.{ .control = .{ .control = knob, .value = 0, .t_ns = 1, .level = true } });
    try testing.expectEqual(@as(?engine.Command, null), sent(&made, .left));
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
    try testing.expectEqual(@as(?engine.Command, .{ .brake_ms = 700 }), sent(&made, .left));
    try testing.expectEqual(@as(?engine.Command, .{ .start_ms = 700 }), sent(&made, .left));
    try testing.expectEqual(@as(?engine.Command, .{ .quantize = true }), sent(&made, .left));
    try testing.expectEqual(@as(?engine.Command, .{ .tempo_range_kept = 1 }), sent(&made, .left));
    try testing.expectEqual(@as(?engine.Command, .{ .quantize = true }), sent(&made, .right));
    try testing.expectEqual(@as(?engine.Command, .{ .tempo_range_kept = 3 }), sent(&made, .right));
    try testing.expect(controls.state.controls[1].vinyl.locked);
    // applying it is no hand's change: nothing published for the drive
    try testing.expectEqual(@as(?u32, null), made.shared.preferences.read(&held));
    // read again at the next tick, the same generation: nothing more
    controls.look();
    try testing.expectEqual(@as(?engine.Command, null), sent(&made, .left));

    // the knob turned: it catches up to the file's 700 first, then sets the brake, a hand's
    // change: published, and the disk thread woken
    controls.feed(.{ .control = .{ .control = knob, .value = top, .t_ns = 2, .level = false } });
    try testing.expect(made.shared.preferences.read(&held) != null);
    try testing.expectEqual(@as(u32, deck.config.control.vinyl_most_ms), held.deck[0].times.brake_ms);
    try testing.expect(held.deck[1].locked);
    try testing.expectEqual(@as(u64, 1), os.sys.taken(made.disk_wake));
    try testing.expectEqual(@as(?engine.Command, .{ .brake_ms = deck.config.control.vinyl_most_ms }), sent(&made, .left));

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
    const knob = devices.links.control_map.Control{ .vinyl_speed = .left };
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
    for (0..engine.command.Ring.capacity - 1) |_| try testing.expectEqual(@as(?engine.Command, filler.command), sent(&made, .left));
    try testing.expectEqual(@as(?engine.Command, .tempo_range), sent(&made, .left));
    // and is told to let go and sent its levels: nothing of its range, which is its own
    controls.look();
    const want = [_]engine.Command{ .released, .{ .shift = false }, .{ .brake_ms = 0 }, .{ .start_ms = 0 }, .{ .lift_ms = (deck.core.control.vinyl.Times{}).lift_ms }, .{ .quantize = true } };
    for (want) |told| try testing.expectEqual(@as(?engine.Command, told), sent(&made, .left));
    try testing.expectEqual(@as(?engine.Command, null), sent(&made, .left));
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
    try testing.expectEqual(@as(?engine.Command, .{ .quantize = true }), sent(&made, .left));
    try testing.expectEqual(@as(?engine.Command, .{ .tempo_range_kept = 1 }), sent(&made, .left));
    try testing.expectEqual(@as(u32, 2), controls.events_dropped);
    // room: released, its levels, and the range it is owed; then nothing more of it
    while (sent(&made, .right) != null) {}
    controls.look();
    const want = [_]engine.Command{ .released, .{ .shift = false }, .{ .brake_ms = 0 }, .{ .start_ms = 0 }, .{ .lift_ms = (deck.core.control.vinyl.Times{}).lift_ms }, .{ .quantize = true }, .{ .tempo_range_kept = 3 } };
    for (want) |told| try testing.expectEqual(@as(?engine.Command, told), sent(&made, .right));
    try testing.expectEqual(@as(?engine.Command, null), sent(&made, .right));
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
    while (sent(&again, .right) != null) {}
    again.controls.look();
    const kept = [_]engine.Command{ .released, .{ .shift = false }, .{ .brake_ms = 0 }, .{ .start_ms = 0 }, .{ .lift_ms = (deck.core.control.vinyl.Times{}).lift_ms }, .{ .quantize = true } };
    for (kept) |told| try testing.expectEqual(@as(?engine.Command, told), sent(&again, .right));
    try testing.expectEqual(@as(?engine.Command, null), sent(&again, .right));
}

test "TEMPO RANGE's change is kept as its deck reports it, the left deck's and the right's each its own; until it reports, and when it reports nothing new, what it last said is" {
    var made: Made = .{};
    try made.begin();
    defer made.end();
    const controls = &made.controls;
    var held: deck.disk.preferences.Preferences = undefined;
    // each deck reports the range it begins at: nothing is published
    for (&made.reports) |*report| report.publish(&reportOf(1));
    controls.look();
    try testing.expectEqual(@as(?u32, null), made.shared.preferences.read(&held));
    // the left deck's key: the range is as the deck last said it until it says another
    controls.feed(changed(.{ .tempo_range = .left }, 1));
    try testing.expectEqual(@as(?engine.Command, .tempo_range), sent(&made, .left));
    try testing.expect(made.shared.preferences.read(&held) != null);
    try testing.expectEqual([board.decks]u8{ 1, 1 }, held.tempo_range);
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
    // looks): kept as it is held, and published by the press alone
    controls.feed(changed(.{ .tempo_range = .left }, 0));
    const before = made.shared.preferences.generation();
    controls.feed(changed(.{ .tempo_range = .left }, 1));
    const pressed = made.shared.preferences.generation();
    try testing.expect(pressed != before);
    for (0..3) |_| controls.look();
    try testing.expectEqual(pressed, made.shared.preferences.generation());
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
    for (std.enums.values(board.Deck)) |which| try testing.expectEqual(@as(?engine.Command, .{ .quantize = !began }), sent(&made, which));
    // not yet as either deck has it, nor by the right deck's word
    turned.view.quantize = !began;
    made.reports[1].publish(&turned);
    controls.look();
    try testing.expect(made.shared.preferences.read(&held) != null);
    try testing.expectEqual(began, held.quantize);
    made.reports[0].publish(&turned);
    controls.look();
    try testing.expect(made.shared.preferences.read(&held) != null);
    try testing.expectEqual(!began, held.quantize);
    // the right ring full, and a key dropped: what it is told once it has room says the same
    const filler: engine.command.Sent = .at(0, .reloop);
    while (made.rings[1].push(&filler)) {}
    controls.feed(changed(.{ .tempo_range = .right }, 1));
    while (sent(&made, .right) != null) {}
    controls.look();
    var said: ?bool = null;
    while (sent(&made, .right)) |command| switch (command) {
        .quantize => |on| said = on,
        else => {},
    };
    try testing.expectEqual(@as(?bool, !began), said);
}

test "a drive's settings already read at the first tick of a start with the mute open say where the master attenuator stands" {
    var made: Made = .{};
    try made.begin();
    defer made.end();
    var kept: deck.disk.preferences.Preferences = .{};
    kept.mixer.master_attenuator = .minus12db;
    made.read.publish(&kept);
    // no erp controller's node here to say the mute is closed: it is taken as open
    made.controls.look();
    try testing.expect(made.controls.owner.warm);
    try testing.expect(!made.controls.state.attenuator_left);
    try testing.expectEqual(.minus12db, made.controls.state.mixer.master_attenuator);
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
    // erp controller's has read what was no record. A jog's reader is not this thread's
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

const pointer = devices.links.pointer;

/// What the thread last published.
fn saidBy(made: *Made) !Controls.Said {
    var said: Controls.Said = undefined;
    made.controls.publish();
    try testing.expect(made.shared.said.read(&said) != null);
    return said;
}

/// The counts that move the selection one place.
const stride: i32 = deck.core.constants.ui.motion_step;

const Target = deck.core.ui.Target;

/// A row of the menu, by its count from the top of those shown.
fn rowAt(n: u8) ?Target {
    return .{ .kind = .menu_row, .index = n };
}

test "a pointing device's reports a millisecond apart for 100 ms of their own time are 7 motions given the step, one every 16 ms, and what is summed after the last goes when its time has come: no count of them is lost" {
    var made: Made = .{};
    try made.begin();
    defer made.end();
    const controls = &made.controls;
    const ms: u64 = std.time.ns_per_ms;
    // the menu on INFO, its mark shown by a notch
    controls.feed(changed(.menu, 1));
    try testing.expectEqual(@as(?Target, null), (try saidBy(&made)).focused);
    controls.pointed(&.{.{ .at_ns = 1_000 * ms, .wheel = 1 }});
    try testing.expectEqual(rowAt(0), (try saidBy(&made)).focused);

    // 100 reports from 5 s of the device's clock, each a count down
    const from = 5_000 * ms;
    var reports: [100]pointer.Report = undefined;
    for (&reports, 0..) |*report, i| report.* = .{ .at_ns = from + i * ms, .dy = 1 };
    // as a device's reads give them: 32 at the most at once
    var given: usize = 0;
    while (given < reports.len) : (given += 32) controls.pointed(reports[given..@min(given + 32, reports.len)]);
    // the first at once, then one at each report 16 ms after the last sent: those of 0, 16,
    // 32, 48, 64, 80 and 96 ms. They carry the 97 reports up to that of 96 ms, which at 24
    // counts a place are four places and a count over
    try testing.expectEqual(@as(i32, 24), stride);
    var said = try saidBy(&made);
    try testing.expectEqual(@as(u32, 101), said.pointer_reports);
    try testing.expectEqual(@as(u32, 7), said.pointer_motions);
    try testing.expectEqual(rowAt(4), said.focused);

    // the three reports after are summed, due 16 ms after the last motion: at 112 ms. Before
    // that time nothing goes; at it the sum does, once
    controls.motionAt(from + 111 * ms);
    try testing.expectEqual(@as(u32, 7), (try saidBy(&made)).pointer_motions);
    controls.motionAt(from + 112 * ms);
    try testing.expectEqual(@as(u32, 8), (try saidBy(&made)).pointer_motions);
    // nothing is summed: the time come again sends no motion
    controls.motionAt(from + 500 * ms);
    try testing.expectEqual(@as(u32, 8), (try saidBy(&made)).pointer_motions);
    // all 100 counts reached the step: 4 past the fourth place, so 20 more are the fifth and
    // 19 are not
    controls.pointed(&.{.{ .at_ns = from + 600 * ms, .dy = 19 }});
    try testing.expectEqual(rowAt(4), (try saidBy(&made)).focused);
    controls.pointed(&.{.{ .at_ns = from + 700 * ms, .dy = 1 }});
    said = try saidBy(&made);
    try testing.expectEqual(rowAt(5), said.focused);
    // no deck was sent anything of it
    for (std.enums.values(board.Deck)) |of| try testing.expectEqual(@as(?engine.Command, null), sent(&made, of));
}

test "a pointing device's button goes at once, after the motion summed before it, and a notch after the button; a report of no motion sends none; the press is of what the motion selected" {
    var made: Made = .{};
    try made.begin();
    defer made.end();
    const controls = &made.controls;
    const ms: u64 = std.time.ns_per_ms;
    controls.feed(changed(.menu, 1));
    try testing.expectEqual(deck.control.menu.Menu{ .tab = .info }, (try saidBy(&made)).menu.?);

    // the secondary button alone, from INFO: NETWORK, DECK and MIXER, no motion sent
    const from = 9_000 * ms;
    for (0..3) |i| controls.pointed(&.{
        .{ .at_ns = from + i * ms, .changed = .{ .secondary = true }, .held = .{ .secondary = true } },
        .{ .at_ns = from + i * ms, .changed = .{ .secondary = true }, .held = .{} },
    });
    var said = try saidBy(&made);
    try testing.expectEqual(deck.control.menu.Menu{ .tab = .mixer }, said.menu.?);
    try testing.expectEqual(@as(u32, 6), said.pointer_reports);
    try testing.expectEqual(@as(u32, 0), said.pointer_motions);
    try testing.expectEqual(rowAt(0), said.focused);

    // a count short of the second row; then, a millisecond on and long before a motion is
    // due again, one report of the last count with the primary button down: the motion goes
    // first, and the press is of the second row. A hand's change, published for the drive
    const before = controls.published_changed;
    controls.pointed(&.{.{ .at_ns = from + 10 * ms, .dy = @intCast(stride - 1) }});
    try testing.expectEqual(rowAt(0), (try saidBy(&made)).focused);
    controls.pointed(&.{.{ .at_ns = from + 11 * ms, .dy = 1, .changed = .{ .primary = true }, .held = .{ .primary = true } }});
    said = try saidBy(&made);
    try testing.expectEqual(@as(u32, 2), said.pointer_motions);
    try testing.expectEqual(rowAt(1), said.focused);
    // MIXER's second row is the crossfader's curve, its third the master attenuator
    const MixerRow = deck.control.menu.MixerRow;
    try testing.expect(@backingInt(MixerRow.crossfader_curve) == 1 and @backingInt(MixerRow.master_attenuator) == 2);
    const defaults: devices.links.mixer_frame.Settings = .{};
    var want = defaults;
    want.crossfader_curve = said.mixer.crossfader_curve;
    try testing.expectEqual(want, said.mixer);
    try testing.expect(want.crossfader_curve != defaults.crossfader_curve);
    try testing.expect(controls.published_changed != before);

    // let go; then one report that carries all three: a place down, the primary button and a
    // notch. The motion first, so the press is of the third row; the button before the notch,
    // which moves the selection on to the fourth
    controls.pointed(&.{
        .{ .at_ns = from + 12 * ms, .changed = .{ .primary = true }, .held = .{} },
        .{ .at_ns = from + 13 * ms, .dy = @intCast(stride), .changed = .{ .primary = true }, .held = .{ .primary = true }, .wheel = 1 },
    });
    said = try saidBy(&made);
    try testing.expectEqual(@as(u32, 10), said.pointer_reports);
    try testing.expectEqual(@as(u32, 3), said.pointer_motions);
    try testing.expectEqual(rowAt(3), said.focused);
    want.master_attenuator = said.mixer.master_attenuator;
    try testing.expectEqual(want, said.mixer);
    try testing.expect(want.master_attenuator != defaults.master_attenuator);
}

test "a pointing device whose buttons' levels are owed is read at the tick's call with no word of its node from the ring; one that owes none is left" {
    var made: Made = .{};
    try made.begin();
    defer made.end();
    const controls = &made.controls;
    const linux = std.os.linux;
    // a socket stands for the node: nothing waits on it, and it refuses the levels' call,
    // which is the device gone
    var fds: [2]i32 = undefined;
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.socketpair(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.NONBLOCK, 0, &fds)));
    defer for (fds) |fd| os.sys.close(fd);
    const slot = &controls.inputs.slots[1];
    slot.device = .{ .pointer = .{ .fd = fds[0] } };
    controls.inputs.readOwed(controls);
    try testing.expectEqual(@as(?i32, fds[0]), slot.device.fd());

    slot.device.pointer.levels_owed = true;
    controls.inputs.readOwed(controls);
    // it was read: nothing waited, so the levels were asked for, and the socket's refusal is
    // the device gone, its descriptor the slot's to have closed
    try testing.expectEqual(@as(?i32, null), slot.device.fd());
    try testing.expect(!slot.device.pointer.levels_owed);
    switch (slot.closing) {
        .wanted => |fd| try testing.expectEqual(fds[0], fd),
        .none, .asked => return error.TestUnexpectedResult,
    }
    // closed by this case, with the socket's other end
    slot.closing = .none;
}

test "a pointing device that goes with its secondary button held is no click, with another still open or none; what it rolled before goes first, while the button is still held" {
    const linux = std.os.linux;
    const held: pointer.Buttons = .{ .secondary = true };
    for ([_][2]bool{ .{ false, false }, .{ false, true }, .{ true, false }, .{ true, true } }) |way| {
        const another, const rolled = way;
        var made: Made = .{};
        try made.begin();
        defer made.end();
        const controls = &made.controls;
        const ms: u64 = std.time.ns_per_ms;
        // a socket stands for each node; the far end of the first is closed, which is that
        // device gone
        var fds: [2][2]i32 = undefined;
        for (&fds, controls.inputs.slots[1..3], 0..) |*ends, *slot, i| {
            try testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.socketpair(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.NONBLOCK, 0, ends)));
            if (i == 0 or another) slot.device = .{ .pointer = .{ .fd = ends[0] } };
        }
        defer {
            os.sys.close(fds[0][0]);
            for (fds[1]) |fd| os.sys.close(fd);
            for (controls.inputs.slots[1..3]) |*slot| slot.* = .{};
        }
        controls.feed(changed(.menu, 1));
        // the mark on INFO's first row, the button down and a count across; then, sooner
        // than a motion is due, a place's counts across, which are only summed
        controls.pointed(&.{
            .{ .at_ns = 1_000 * ms, .wheel = 1 },
            .{ .at_ns = 1_001 * ms, .changed = held, .held = held },
            .{ .at_ns = 1_002 * ms, .dx = 1, .held = held },
        });
        if (rolled) controls.pointed(&.{.{ .at_ns = 1_003 * ms, .dx = @intCast(stride), .held = held }});
        try testing.expectEqual(deck.control.menu.Menu{ .tab = .info }, (try saidBy(&made)).menu.?);

        // the kernel's own release of the button, which it writes before the node goes
        controls.inputs.slots[1].device.pointer.decoder = .start(held);
        const release = [_]os.input.Event{
            .{ .sec = 1, .usec = 4_000, .type = os.input.EV_KEY, .code = os.input.BTN_RIGHT, .value = 0 },
            .{ .sec = 1, .usec = 4_000, .type = os.input.EV_SYN, .code = os.input.SYN_REPORT, .value = 1 },
        };
        const bytes = std.mem.sliceAsBytes(&release);
        try testing.expectEqual(bytes.len, linux.write(fds[0][1], bytes.ptr, bytes.len));
        os.sys.close(fds[0][1]);
        controls.inputs.slots[1].device.pointer.levels_owed = true;
        controls.inputs.readOwed(controls);
        try testing.expectEqual(@as(?i32, null), controls.inputs.slots[1].device.fd());
        var said = try saidBy(&made);
        try testing.expectEqual(@as(u8, @intFromBool(another)), said.pointers);
        // no click; what was rolled is a roll with the button held, a tab to the right
        const tab: deck.control.menu.Tab = if (rolled) .network else .info;
        try testing.expectEqual(deck.control.menu.Menu{ .tab = tab }, said.menu.?);

        // the button is held no more: a roll across is the selection's, no section's; and its
        // release, if another device still gives one, is no click
        controls.pointed(&.{
            .{ .at_ns = 9_000_000 * ms, .dx = @intCast(stride) },
            .{ .at_ns = 9_000_001 * ms, .changed = held, .held = .{} },
        });
        said = try saidBy(&made);
        try testing.expectEqual(deck.control.menu.Menu{ .tab = tab }, said.menu.?);
    }
}

test "the touch screen's device that goes with a finger down makes no press of it, and is said open no more; a finger still there makes its press by the kernel's time of its report" {
    const linux = std.os.linux;
    const targets = deck.scene.targets;
    const settle_ns: u64 = deck.config.control.touch_settle_ms * std.time.ns_per_ms;
    for ([_]bool{ false, true }) |goes| {
        var made: Made = .{};
        try made.begin();
        defer made.end();
        const controls = &made.controls;
        controls.feed(changed(.menu, 1));
        // a socket stands for the node, with one report of a finger on the DECK tab
        var fds: [2]i32 = undefined;
        try testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.socketpair(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.NONBLOCK, 0, &fds)));
        defer for (fds) |fd| os.sys.close(fd);
        const slot = &controls.inputs.slots[0];
        slot.device = .{ .touch = .{ .fd = fds[0] } };
        defer slot.* = .{};
        const tab = targets.tabBox(@backingInt(deck.control.menu.Tab.deck));
        const raw = far.controls.touchRaw(tab.x + 10, tab.y + 10);
        const input = os.input;
        const press = [_]input.Event{
            .{ .sec = 1, .usec = 0, .type = input.EV_KEY, .code = input.BTN_TOUCH, .value = 1 },
            .{ .sec = 1, .usec = 0, .type = input.EV_ABS, .code = input.ABS_X, .value = raw[0] },
            .{ .sec = 1, .usec = 0, .type = input.EV_ABS, .code = input.ABS_Y, .value = raw[1] },
            .{ .sec = 1, .usec = 0, .type = input.EV_SYN, .code = input.SYN_REPORT, .value = 0 },
        };
        const bytes = std.mem.sliceAsBytes(&press);
        try testing.expectEqual(bytes.len, linux.write(fds[1], bytes.ptr, bytes.len));
        if (goes) {
            // the read asks for the levels after the report, which the socket refuses: that is
            // the device gone
            slot.device.touch.levels_owed = true;
            controls.inputs.readOwed(controls);
            try testing.expectEqual(@as(?i32, null), slot.device.fd());
        } else {
            controls.touched(&.{.{ .at_ns = std.time.ns_per_s, .finger = .{ .held = .{ .x = raw[0], .y = raw[1] } } }});
        }
        try testing.expectEqual(deck.control.menu.Tab.info, (try saidBy(&made)).menu.?.tab);
        // the press of a finger still there is made by the time since the report's own
        controls.feed(.{ .decks = .{ .since_start_ms = (std.time.ns_per_s + settle_ns) / std.time.ns_per_ms, .kept = controls.state.kept } });
        const said = try saidBy(&made);
        try testing.expectEqual(!goes, said.touch);
        try testing.expectEqual(if (goes) deck.control.menu.Tab.info else .deck, said.menu.?.tab);
    }
}

test "an open that gives no device frees its slot and notes its node, and a descriptor of a node that is no pointing device is closed and not read" {
    var made: Made = .{};
    try made.begin();
    defer made.end();
    const inputs = &made.controls.inputs;
    const InputDevices = devices.links.InputDevices;
    // the last slot's node asked and refused by the kernel (ENODEV), a device refused meanwhile
    const slot = &inputs.slots[inputs.slots.len - 1];
    slot.* = .{ .device = .{ .pointer = .{} }, .node = 7, .opening = .asked };
    inputs.refused = true;
    // the word of an open follows the polls'
    inputs.completed(.{ .user_data = inputs.first + InputDevices.polls, .res = -@as(i32, @backingInt(std.os.linux.E.NODEV)), .flags = 0 }, &made.controls);
    try testing.expectEqual(.none, slot.opening);
    try testing.expectEqual(null, slot.device.fd());
    try testing.expect(!inputs.refused);
    try testing.expect(inputs.failed.isSet(7));
    // the kernel's word of the node while its open was out is a later one, and is not undone
    inputs.failed = .empty;
    slot.* = .{ .device = .{ .pointer = .{} }, .node = 7, .opening = .asked, .said_again = true };
    inputs.completed(.{ .user_data = inputs.first + InputDevices.polls, .res = -@as(i32, @backingInt(std.os.linux.E.NODEV)), .flags = 0 }, &made.controls);
    try testing.expect(!inputs.failed.isSet(7));
    // and a descriptor of a node that is no pointing device any more is not read as one: the
    // host has no node of the last number looked at
    var ends: [2]i32 = undefined;
    try testing.expectEqual(std.os.linux.E.SUCCESS, std.os.linux.errno(std.os.linux.pipe2(&ends, .{ .CLOEXEC = true })));
    defer for (ends) |fd| os.sys.close(fd);
    slot.* = .{ .device = .{ .pointer = .{} }, .node = os.input.looked_through - 1, .opening = .asked };
    inputs.completed(.{ .user_data = inputs.first + InputDevices.polls, .res = ends[0], .flags = 0 }, &made.controls);
    try testing.expectEqual(null, slot.device.fd());
    try testing.expectEqual(ends[0], slot.closing.wanted);
    try testing.expect(!inputs.failed.isSet(os.input.looked_through - 1));
    slot.* = .{};
}

test "a key acts after the motion summed before it, at the kernel's time, and a keyboard that goes leaves the menu as it is" {
    const ms: u64 = std.time.ns_per_ms;
    var made: Made = .{};
    try made.begin();
    defer made.end();
    const controls = &made.controls;
    controls.keyed(&.{ .{ .at_ns = 1_000 * ms, .key = .f1 }, .{ .at_ns = 1_001 * ms, .key = .f1, .down = false } });
    try testing.expectEqual(deck.control.menu.Menu{ .tab = .info }, (try saidBy(&made)).menu.?);
    // the mark, and sooner than another motion is due a place down, which is only summed
    controls.pointed(&.{ .{ .at_ns = 1_010 * ms, .dy = @intCast(stride) }, .{ .at_ns = 1_011 * ms, .dy = @intCast(stride) } });
    try testing.expectEqual(rowAt(0), (try saidBy(&made)).focused);
    controls.keyed(&.{.{ .at_ns = 1_012 * ms, .key = .down }});
    try testing.expectEqual(rowAt(2), (try saidBy(&made)).focused);
    controls.went(.keyboard, 0);
    try testing.expectEqual(deck.control.menu.Menu{ .tab = .info }, (try saidBy(&made)).menu.?);
}

test "a keyboard that goes with ESCAPE down in a folder asks for no first page; one that stays does, a second on" {
    const ms: u64 = std.time.ns_per_ms;
    for ([_]bool{ true, false }) |goes| {
        var made: Made = .{};
        try made.begin();
        defer made.end();
        const controls = &made.controls;
        var page: deck.disk.browser.View = .{ .generation = 3, .state = .ready, .place = .{ .drive = .usb_1 }, .up = true };
        controls.feed(.{ .listing = &page });
        controls.keyed(&.{ .{ .at_ns = 1_000 * ms, .key = .f2 }, .{ .at_ns = 1_010 * ms, .key = .escape } });
        var request: deck.disk.Request = undefined;
        try testing.expect(made.requests.pop(&request));
        try testing.expectEqual(deck.disk.Request{ .browse = .{ .up = 3 } }, request);
        page.generation = 4;
        controls.feed(.{ .listing = &page });
        if (goes) controls.went(.keyboard, 0);
        controls.seeDecks(1_010 + deck.core.constants.ui.back_hold_ms);
        try testing.expectEqual(!goes, made.requests.pop(&request));
        if (!goes) try testing.expectEqual(deck.disk.Request{ .browse = .{ .sources = 4 } }, request);
    }
}

test "a control and a touch act after the motion summed before them" {
    const ms: u64 = std.time.ns_per_ms;
    var made: Made = .{};
    try made.begin();
    defer made.end();
    const controls = &made.controls;
    controls.feed(changed(.menu, 1));
    // the mark on INFO's first row, a motion of a place, and sooner than another is due a
    // place more, which is only summed
    controls.pointed(&.{
        .{ .at_ns = 1_000 * ms, .wheel = 1 },
        .{ .at_ns = 1_001 * ms, .dy = @intCast(stride) },
        .{ .at_ns = 1_002 * ms, .dy = @intCast(stride) },
    });
    var said = try saidBy(&made);
    try testing.expectEqual(@as(u32, 1), said.pointer_motions);
    try testing.expectEqual(rowAt(1), said.focused);
    // any control's change sends it, at the change's time
    controls.feed(.{ .control = .{ .control = .{ .tempo_reset = .left }, .value = 1, .t_ns = 1_002 * ms, .level = false } });
    said = try saidBy(&made);
    try testing.expectEqual(@as(u32, 2), said.pointer_motions);
    try testing.expectEqual(rowAt(2), said.focused);
    // and so does a touch
    controls.pointed(&.{.{ .at_ns = 1_003 * ms, .dy = 1 }});
    try testing.expectEqual(@as(u32, 2), (try saidBy(&made)).pointer_motions);
    controls.feed(.{ .touch = .{ .at = null, .t_ns = 1_004 * ms } });
    try testing.expectEqual(@as(u32, 3), (try saidBy(&made)).pointer_motions);
}

test "the selection's mark is published while it shows: gone at a touch, shown again by the next motion where the touch put the selection" {
    var made: Made = .{};
    try made.begin();
    defer made.end();
    const controls = &made.controls;
    const s: u64 = std.time.ns_per_s;
    // the decks: a count short of a place shows nothing, the count that makes one the mark
    controls.pointed(&.{.{ .at_ns = 20 * s, .dx = @intCast(stride - 1) }});
    try testing.expectEqual(@as(?Target, null), (try saidBy(&made)).focused);
    controls.pointed(&.{.{ .at_ns = 21 * s, .dx = 1 }});
    try testing.expectEqual(@as(?Target, .{ .kind = .opener, .deck = 0 }), (try saidBy(&made)).focused);
    // the menu by its key keeps it, on its first row; a finger on the third row takes it away
    controls.feed(changed(.menu, 1));
    try testing.expectEqual(rowAt(0), (try saidBy(&made)).focused);
    const row = deck.scene.targets.boxOf(rowAt(2).?);
    for (0..deck.config.control.touch_settle) |_| controls.feed(.{ .touch = .{ .at = .{ .x = @intCast(row.x + 5), .y = @intCast(row.y + 5) }, .t_ns = 21 * s + 1 } });
    try testing.expectEqual(@as(?Target, null), (try saidBy(&made)).focused);
    controls.pointed(&.{.{ .at_ns = 22 * s, .dy = @intCast(stride) }});
    try testing.expectEqual(rowAt(2), (try saidBy(&made)).focused);
}
