//! The controls thread on the machine, started as the program will start it: a slider moved
//! at the erp controller's far end is the tempo its deck is sent; the
//! outputs are brought up once the decks' streams are running and silent, and stay up over a
//! stop; LOAD is a load asked of the disk thread; each jog is written its
//! display; the knob shows its overlay and a touch locks it; a pad and TEMPO RANGE
//! pressed are a deck's events, and its range and SLIP are shown, and the range kept, as the
//! deck's report says them; a USB pointing device plugged, moved, clicked and pulled at the
//! runner is the mark the thread says and what its buttons do, and a USB keyboard's keys are
//! what core's table says of them. The jog's reading is the
//! deck's, and its case is the deck's (tests/machine/far/jog_test.zig). It runs after the
//! links' own cases and the charting probe's, on links they have closed.
const std = @import("std");
const os = @import("os");
const board = @import("board");
const deck = @import("deck");
const devices = @import("devices");
const far = @import("far");

const testing = std.testing;
const links = board.links;
const engine = deck.engine;
const Controls = deck.threads.Controls;

/// A playing deck's lights, which stand still: PLAY, CUE, LOOP IN and LOOP OUT lit, its SLIP off.
const playing_lights: devices.lights.jog.Jog = .{ .keys = .{ .play = true, .cue = true, .loop_in = true, .loop_out = true } };

/// A deck's report as its thread publishes it once a block, at `phase`.
fn reportAt(phase: engine.report.Phase) engine.Report {
    return .{ .view = .{ .at = .{ .frame = 0 }, .of = null, .frames = 0, .tempo = 0, .transport = .stopped }, .clock = .{ .stream = 1, .edge_frames = 4096, .edge_ns = 1 }, .written = 0, .step = 0, .phase = phase };
}

/// The report of a deck that runs, holds `load`, a track of `seconds`, and plays it: playing,
/// so that its lights stand still (a stopped deck's blink in a frame cannot be told from here).
fn playingOf(load: deck.arena.Loaded, seconds: u32) engine.Report {
    var report = reportAt(.running);
    report.view.of = load;
    report.view.frames = seconds * deck.config.arena.rate;
    report.view.transport = .playing;
    return report;
}

/// What a deck's jog's far end is to have been sent, judged by the runner at the run's end:
/// `record`'s frame in `mode`, with its lights as `lights` has them. The frame counter and
/// the check are the driver's, which the runner does not compare.
fn jogSent(which: board.Deck, mode: devices.links.jog_display.Mode, lights: devices.lights.jog.Jog, record: devices.links.jog_display.Record) void {
    var buf: [devices.links.jog_display.frame_len]u8 = undefined;
    devices.links.jog_display.frame(record, which, mode, lights, &buf);
    far.sent(links.jogOf(which), &buf);
}

/// The levels a deck was last sent as events, null where none was.
const Levels = struct {
    slider: ?i32 = null,
    quantize: ?bool = null,
    shift: ?bool = null,
    brake_ms: ?u16 = null,
    start_ms: ?u16 = null,
    lift_ms: ?u16 = null,
};

/// A deck's events taken off its ring, in their order.
const Events = struct {
    list: [2 * engine.command.Ring.capacity]engine.Command = undefined,
    len: u32 = 0,
    /// LOOP IN, LOOP OUT, 4 BEAT, REV and the two SEARCH keys as their events left them. A key found up is sent as its
    /// let-go, at a link's first reply too; a deck that holds no such key passes it over,
    /// and so does this.
    down: [6]bool = @splat(false),
    /// The pads as their events left them, a bit a pad: a pad found up is sent as its let-go
    /// the same way.
    pads: u8 = 0,

    /// Whether a key's event is one a deck would pass over: the let-go of a key not down.
    fn passedOver(self: *Events, command: engine.Command) bool {
        switch (command) {
            .pad => |n| {
                self.pads |= @as(u8, 1) << @intCast(n);
                return false;
            },
            .pad_up => |n| {
                const bit = @as(u8, 1) << @intCast(n);
                const was = self.pads & bit != 0;
                self.pads &= ~bit;
                return !was;
            },
            else => {},
        }
        const key: usize, const goes_down = switch (command) {
            .loop_in => .{ 0, true },
            .loop_in_up => .{ 0, false },
            .loop_out => .{ 1, true },
            .loop_out_up => .{ 1, false },
            .four_beat => .{ 2, true },
            .four_beat_up => .{ 2, false },
            .reverse => .{ 3, true },
            .reverse_up => .{ 3, false },
            .search => |way| .{ 4 + @as(usize, @backingInt(way)), true },
            .search_up => |way| .{ 4 + @as(usize, @backingInt(way)), false },
            else => return false,
        };
        const was = self.down[key];
        self.down[key] = goes_down;
        return !goes_down and !was;
    }

    fn first(self: *Events) ?engine.Command {
        if (self.len == 0) return null;
        const command = self.list[0];
        self.len -= 1;
        std.mem.copyForwards(engine.Command, self.list[0..self.len], self.list[1 .. self.len + 1]);
        return command;
    }
};

fn sliderAt(levels: Levels, want: i32) bool {
    return levels.slider == want;
}

/// The thread started over what the program's start hands it (`far.controls.Made`), and
/// each deck's events as a deck's thread would take them: no deck's thread runs in these cases.
const Running = struct {
    made: far.controls.Made = .{},
    levels: [board.decks]Levels = @splat(.{}),
    events: [board.decks]Events = @splat(.{}),

    fn begin(self: *Running) !void {
        try self.made.begin();
        errdefer self.made.end();
        try self.made.start();
    }

    /// The same with both decks' streams running, a deck the case has published no report of an
    /// empty one: what the lights, the jogs' frames among them, wait for with the mute open.
    fn beginLit(self: *Running) !void {
        for (&self.made.reports) |*report| if (report.generation() == 0) report.publish(&reportAt(.running));
        try self.begin();
    }

    /// The thread stopped (`stop`) and what `begin` opened closed: the end of a case that
    /// judges nothing after its stop.
    fn end(self: *Running) void {
        self.stop();
        self.made.end();
    }

    /// Every event on each deck's ring taken, as a deck's thread takes them: no deck's thread
    /// runs in these cases. A level's event is kept as the level it sets; any other is kept
    /// in its order, for the case to read.
    fn take(self: *Running) void {
        for (&self.made.rings, &self.levels, &self.events) |*ring, *levels, *events| {
            var event: engine.command.Sent = undefined;
            while (ring.pop(&event)) switch (event.command) {
                .slide => |place| levels.slider = place,
                .quantize => |on| levels.quantize = on,
                .shift => |down| levels.shift = down,
                .brake_ms => |ms| levels.brake_ms = ms,
                .start_ms => |ms| levels.start_ms = ms,
                .lift_ms => |ms| levels.lift_ms = ms,
                else => if (!events.passedOver(event.command)) {
                    events.list[events.len] = event.command;
                    events.len += 1;
                },
            };
        }
    }

    /// A deck's levels as `is` says, waited for. What is waited for is the level, not a
    /// time: the limit is only how long a machine that has stalled under a busy host is given.
    fn awaitLevels(self: *Running, of: board.Deck, comptime is: fn (Levels, i32) bool, want: i32) !void {
        const wait: far.Wait = .within(15_000);
        while (true) {
            self.take();
            if (is(self.levels[@backingInt(of)], want)) return;
            wait.again(1) catch |e| {
                std.debug.print("deck {t} was not sent the level waited for ({d}); the last: {any}\n", .{ of, want, self.levels[@backingInt(of)] });
                return e;
            };
        }
    }

    /// Whether no event but a level's is held for either deck.
    fn quiet(self: *Running) bool {
        self.take();
        for (self.events) |events| if (events.len != 0) return false;
        return true;
    }

    /// Until the thread has written `id` `frames` frames: a link takes a frame only once the
    /// one written before it has gone out, and a jog's transfers come at the link's own pace
    /// (the firmware's ready line and the driver's hold), not at a far end's word. What the
    /// thread wrote is judged at the run's end, so it must all be written before the case
    /// stops the thread.
    fn written(self: *Running, id: links.Id, frames: u32) !void {
        const wait: far.Wait = .within(30_000);
        while (true) {
            const now = (try self.said()).written[@backingInt(id)];
            if (now >= frames) return;
            wait.again(10) catch |e| {
                std.debug.print("{s}: the thread wrote {d} frames of {d}\n", .{ links.of(id).label, now, frames });
                return e;
            };
        }
    }

    fn said(self: *Running) !Controls.Said {
        var value: Controls.Said = undefined;
        try far.readWhole(&self.made.shared.said, &value);
        return value;
    }

    /// The thread stopped as the program's stop does it: the owner tells each deck to fade,
    /// and here, with no deck thread, each deck's report says its fade is done.
    fn stop(self: *Running) void {
        for (&self.made.reports) |*report| report.publish(&reportAt(.done));
        self.made.controls.stop();
    }

    fn awaitMachine(self: *Running, want: deck.machine.State, within_ms: u64) !void {
        const wait: far.Wait = .within(within_ms);
        while ((try self.said()).machine != want) try wait.again(5);
    }

    fn awaitOutputs(self: *Running, want: deck.threads.Controls.Outputs, within_ms: u64) !void {
        const wait: far.Wait = .within(within_ms);
        while ((try self.said()).outputs != want) try wait.again(5);
    }
};

test "the controls thread: a slider moved at the erp controller's far end is where it stands, sent its deck and no other; the outputs come up as soon as the decks are running and silent, and stay up over the stop" {
    var running: Running = .{};
    try running.begin();
    // a failure below must not leave the thread running on this case's stack
    var stopped = false;
    errdefer if (!stopped) running.stop();

    // The left slider at its top stop (16,354), the right at rest in its centre (7,678):
    // the left deck sent the whole of its travel, slower; the right 0, the track's own speed
    far.reply(.erp, &far.sliders(16354, 7678));
    try running.awaitLevels(.left, sliderAt, -1_000_000);
    try running.awaitLevels(.right, sliderAt, 0);
    // The left slider to its bottom stop (17): the whole of its travel, faster, to the left
    // deck alone
    far.reply(.erp, &far.sliders(17, 7678));
    try running.awaitLevels(.left, sliderAt, 1_000_000);
    far.sleepMs(50);
    // nothing but the levels reached either ring, and the right deck's slider is as it was
    try testing.expect(running.quiet());
    try testing.expectEqual(@as(?i32, 0), running.levels[@backingInt(board.Deck.right)].slider);

    // The outputs stay down while no deck has published a block
    try testing.expectEqual(deck.threads.Controls.Outputs.down, (try running.said()).outputs);
    // Each deck publishes one, as its thread does once it has its device: one still trying
    // its device, the other running but not silent, and the outputs stay down
    var playing = reportAt(.running);
    playing.step = 1;
    running.made.reports[@backingInt(board.Deck.left)].publish(&reportAt(.trying));
    running.made.reports[@backingInt(board.Deck.right)].publish(&playing);
    far.sleepMs(100);
    try testing.expectEqual(deck.threads.Controls.Outputs.down, (try running.said()).outputs);
    // both running and silent, but neither stream's clock seen taking frames: still down
    var unclocked = reportAt(.running);
    unclocked.clock = .{};
    for (&running.made.reports) |*report| report.publish(&unclocked);
    far.sleepMs(300);
    try testing.expectEqual(deck.threads.Controls.Outputs.down, (try running.said()).outputs);
    // their clocks taking frames: the outputs asked at the first tick the conditions hold
    // with the mixer's frame gone out, with no wait of a fixed time (the bound here is the
    // test's patience, not the program's)
    for (&running.made.reports) |*report| report.publish(&reportAt(.running));
    try running.awaitOutputs(.up, 3_000);

    // A stop: the owner tells each deck's thread to fade; with each saying it is done, the
    // thread ends, and nothing is asked of the outputs. The right deck's ring is full when the
    // stop comes, as a deck's is whose thread has not turned: it is told all the same, for
    // the fade is told outside the ring
    const full = &running.made.rings[@backingInt(board.Deck.right)];
    var filled: u32 = 0;
    while (full.push(&.at(os.sys.monotonicNs(), .{ .shift = false }))) filled += 1;
    try testing.expect(filled != 0 and full.len() == engine.command.Ring.capacity);
    running.stop();
    stopped = true;
    const last = try running.said();
    try testing.expectEqual(deck.threads.Controls.Outputs.up, last.outputs);
    try testing.expectEqual(@as(u32, 0), last.events_dropped);
    // each deck's thread told to fade, the one whose ring was full among them, and no
    // event sent a deck by the stop: the full ring holds what filled it and no more
    for (&running.made.told) |*told| try testing.expect(told.read().fade and !told.read().start);
    try testing.expectEqual(engine.command.Ring.capacity, full.len());
    running.take();
    for (&running.events) |*events| try testing.expectEqual(@as(u32, 0), events.len);
    // no control here asks the disk thread anything
    try testing.expectEqual(@as(u32, 0), running.made.requests.len());
    running.made.end();

    // The thread has let go of its links: each can be opened again at once, by a thread
    // it is lent to or, as here, by whoever comes after. (A poll left waiting in the
    // thread's ring keeps a node open past its close, and the driver gives a node to one
    // opener: unless the ring lets go first, this open is refused one run in three.)
    var erp = devices.links.Link.init(.erp, .read_write);
    try testing.expect(erp.open());
    // and the driver holds no release asked: it drops it when its last writer closes the node
    defer erp.close();
    try testing.expect(!erp.outputsState().?.up);
}

/// The mute open, by the driver's word, waited for: on a machine started cold the erp
/// controller opens it some 12 s after its own start, once asked.
fn awaitMute(running: *Running) !void {
    for (&running.made.reports) |*report| report.publish(&reportAt(.running));
    try running.awaitMachine(.running, 30_000);
}

test "the program started again with the mute open: the mixer's settings are those of the program before, the master attenuator among them, with no drive read" {
    // the program before: a drive's settings have the attenuator at -12 dB and the equalizer an
    // isolator, and the mixer holds them from then on, whether a program runs or not
    var kept: deck.disk.preferences.Preferences = .{};
    kept.mixer.master_attenuator = .minus12db;
    kept.mixer.eq_curve = .isolator;
    const buttons = deck.config.lights.levels.mixer_buttons_less_one;
    const held = devices.links.mixer_frame.of(.{ .settings = kept.mixer, .buttons = buttons });
    {
        var before: Running = .{};
        before.made.read.publish(&kept);
        try before.begin();
        defer before.end();
        try awaitMute(&before);
        try before.written(.mixer, 1);
        far.sleepMs(50);
        far.sent(.mixer, &held);
    }
    // its stop, with the mute open, took both decks' channels off the links: byte 1 bits 6 and 7
    far.sent(.mixer, &devices.links.mixer_frame.of(.{ .settings = kept.mixer, .decks_away = @splat(true), .buttons = buttons }));
    // the program now, with no drive read: what the driver says the mixer was last told, and so
    // the frame it is given is the one it has
    var running: Running = .{};
    try running.begin();
    defer running.end();
    try running.written(.mixer, 1);
    try mixerHolds(.{ .settings = kept.mixer, .decks_away = @splat(true), .buttons = buttons });
    const now = try running.said();
    try testing.expectEqual(kept.mixer, now.mixer);
    try testing.expect(!now.attenuator_left);
}

test "the program started again with the mute open: both decks' channels are off the links before a stream is told to begin and back once each runs; no light moves and the release is not asked before that, but for the light of a drive that is not to be pulled; then the lights come up" {
    var given: devices.lights.Erp.Blocks = undefined;
    {
        // with a drive's settings read, every default, which the mixer then holds
        var before: Running = .{};
        before.made.read.publish(&.{});
        try before.begin();
        errdefer before.end();
        // its decks' SLIP on, a key lit in each block of the erp controller's
        try awaitMute(&before);
        var slipping = reportAt(.running);
        slipping.view.slip_on = true;
        for (&before.made.reports) |*published| published.publish(&slipping);
        try awaitLines(.initOne(.selector));
        // all up: the panel's turn is the last
        const up: far.Wait = .within(5_000);
        while (!(try before.said()).panel_lit) try up.again(5);
        // each deck done, its SLIP on to the last
        slipping.phase = .done;
        for (&before.made.reports) |*published| published.publish(&slipping);
        // USB 1's drive is being let go as it stops, in the second half of its light's blink, the
        // dark one: the light is left lit
        before.made.drives[@backingInt(board.usb.Socket.usb_1)].publish(&.{ .state = .{ .leaving = .{ .name = deck.disk.volume.Name.of("sda1").?, .why = .ejected } } });
        far.sleepMs(deck.config.lights.letting_go_ms + 50);
        before.made.controls.stop();
        before.made.end();
        given = before.made.controls.erp.taken.?.lights;
        try testing.expect(devices.lights.deck_block.usbStopLit(&given[@backingInt(board.Deck.left)]));
    }
    // its stop left every light: the driver holds the state it was last given, the release alone
    // taken back
    {
        var erp = devices.links.Link.init(.erp, .read_write);
        try testing.expect(erp.open());
        defer erp.close();
        const held = erp.erpHeld().?;
        try testing.expect(given[0][devices.lights.deck_block.keys_at] != 0);
        try testing.expectEqual(given, held.lights);
        try testing.expectEqual(@as(u8, 0), held.mute_off);
    }
    // the decks' devices are open and their streams not begun; the left deck's SLIP and
    // QUANTIZE are on, which light a key of its block and a line
    var report = reportAt(.opened);
    report.view.slip_on = true;
    report.view.quantize = true;
    var running: Running = .{};
    for (&running.made.reports) |*published| published.publish(&report);
    try running.begin();
    defer running.end();
    // told to begin once the mixer's first frame, which takes the channels off, has gone out
    const wait: far.Wait = .within(5_000);
    for (&running.made.told) |*told| while (!told.read().start) try wait.again(1);
    try testing.expectEqual(@as(u32, 1), (try running.said()).written[@backingInt(links.Id.mixer)]);
    try mixerHolds(.{ .decks_away = @splat(true), .buttons = deck.config.lights.levels.mixer_buttons_less_one });
    // however long the streams take, nothing else moves: the lines are as the stop left them
    far.sleepMs(300);
    const held = try running.said();
    try testing.expectEqual([board.links.count]u32{ 0, 1, 0, 0 }, writtenInOrder(held));
    try testing.expect(!held.panel_lit);
    try testing.expectEqual(devices.lights.Lines.Set.initOne(.selector), try linesLit());
    // USB 2's drive is mounted meanwhile: its light alone is lit, at once, and the release is
    // not asked with it
    running.made.drives[@backingInt(board.usb.Socket.usb_2)].publish(&.{ .state = .{ .present = deck.disk.volume.Name.of("sdb1").? } });
    try running.written(.erp, 1);
    devices.lights.deck_block.setUsbStop(&given[@backingInt(board.Deck.right)], true);
    far.sleepMs(50);
    far.sent(.erp, &far.erpFrame(&given, 0, false));
    try testing.expectEqual([board.links.count]u32{ 1, 1, 0, 0 }, writtenInOrder(try running.said()));
    // both run silent: the channels go back, and that change ends before a light comes up
    report.phase = .running;
    for (&running.made.reports) |*published| published.publish(&report);
    try running.written(.mixer, 2);
    try mixerHolds(.{ .buttons = deck.config.lights.levels.mixer_buttons_less_one });
    try running.written(.erp, 2);
    try awaitLines(.initMany(&.{ .selector, .quantize }));
    try running.written(.jog_l, 1);
    while (!(try running.said()).panel_lit) try wait.again(5);
}

/// The frame last written to the mixer, by the driver's word, is this one, or soon is: two decks'
/// channels may go back in two frames, a tick apart. What went out in a run is no proof of it: the
/// program before, or another case, may have sent the same.
fn mixerHolds(sent: devices.links.mixer_frame.Sent) !void {
    var link = devices.links.Link.init(.mixer, .write);
    try testing.expect(link.open());
    defer link.close();
    const wanted = devices.links.mixer_frame.of(sent);
    const wait: far.Wait = .within(1_000);
    while (true) {
        const given = link.mixerGiven() orelse return error.NoFrameGiven;
        if (std.mem.eql(u8, &wanted, &given)) return;
        if (wait.over()) return testing.expectEqualSlices(u8, &wanted, &given);
        far.sleepMs(5);
    }
}

/// The frames the thread has written: the erp controller's, the mixer's, the two jogs'.
fn writtenInOrder(said: Controls.Said) [board.links.count]u32 {
    var out: [board.links.count]u32 = undefined;
    for (&out, [_]links.Id{ .erp, .mixer, .jog_l, .jog_r }) |*n, id| n.* = said.written[@backingInt(id)];
    return out;
}

/// A reply of a link with one row's bits set, or none, over what stands in every reply of
/// it (`far.replyOf`).
fn replyWith(link: links.Id, row: ?devices.links.control_map.Row) [links.max_read]u8 {
    var frame: [links.max_read]u8 = @splat(0);
    switch (link) {
        inline else => |id| @memcpy(frame[0..links.of(id).read], &far.replyOf(id, &.{})),
    }
    if (row) |r| switch (r.field) {
        .bits => |mask| frame[r.offset] |= mask,
        .byte => frame[r.offset] = 1,
        .word => std.mem.writeInt(u16, frame[r.offset..][0..2], 1, .big),
    };
    links.stamp(frame[0..links.of(link).read]);
    return frame;
}

/// How many replies of a link the thread has read, as it last said.
fn repliesOf(running: *Running, link: links.Id) !u32 {
    return (try running.said()).replies[@backingInt(link)];
}

/// Press a row's key at its link's far end. A press is a change, so the thread must have
/// read the key up before it reads it down: the reply at rest is sent and waited for as a
/// reply read (or, if the thread already holds it, nothing comes and nothing is owed),
/// and only then the reply with the key down. If the down reply is read as the key as it
/// stands (after a gap) it is let go and pressed again, up to a few times.
fn press(running: *Running, row: devices.links.control_map.Row, seen: *const fn (*Running, board.Deck) bool, of: board.Deck) !void {
    const len = links.of(row.link).read;
    var tries: u32 = 0;
    while (tries < 4) : (tries += 1) {
        const before = try repliesOf(running, row.link);
        far.reply(row.link, replyWith(row.link, null)[0..len]);
        // the reply at rest read; a polled link that already stood at it gives nothing new,
        // so the wait has a limit and is not a failure
        const rest: far.Wait = .within(2_000);
        while (!rest.over() and try repliesOf(running, row.link) == before) far.sleepMs(2);
        far.reply(row.link, replyWith(row.link, row)[0..len]);
        const wait: far.Wait = .within(5_000);
        while (!wait.over()) {
            if (seen(running, of)) return;
            far.sleepMs(2);
        }
    }
    std.debug.print("the key of the map's row at {t} byte {d} was pressed at the far end and the thread did nothing\n", .{ row.link, row.offset });
    return error.TestUnexpectedResult;
}

/// Whether a load for a deck has been asked of the disk thread, with its wake.
fn loadAsked(running: *Running, of: board.Deck) bool {
    var request: deck.disk.Request = undefined;
    while (running.made.requests.pop(&request)) {
        if (request == .load and request.load.deck == of) return os.sys.taken(running.made.disk_wake) != 0;
    }
    return false;
}

test "LOAD pressed at its link's far end opens the browser when it is closed, and with it open on a file is a load asked of the disk thread, with its wake: for every row the map binds to it" {
    var running: Running = .{};
    // a page of files for the browser to open on
    var page: deck.disk.browser.View = .{ .generation = 6, .state = .ready, .place = .{ .drive = .usb_1 }, .count = 1 };
    page.rows[0] = .{ .name = .cut("tone.wav"), .what = .file };
    running.made.browser.publish(&page);
    try running.begin();
    defer running.end();
    // the browser closed: the first LOAD, the left deck's, opens it and asks no load
    try press(&running, try rowOf(.{ .load = .left }), &browserOpened, .left);
    var request: deck.disk.Request = undefined;
    while (running.made.requests.pop(&request)) try testing.expect(request != .load);
    for (devices.links.control_map.map) |row| {
        if (row.reads != .control) continue;
        switch (row.reads.control) {
            .load => |of| try press(&running, row, &loadAsked, of),
            .tempo, .browse, .browse_push, .browse_open, .menu, .shift, .jog_mode, .tempo_reset, .tempo_range, .loop_in, .loop_out, .reloop, .slip, .vinyl_speed, .standby, .back, .usb_source, .usb_stop, .on_air => {},
            .pad_mode, .pad, .four_beat, .call_next, .call_previous, .memory, .delete, .quantize, .reverse, .search_forward, .search_back => {},
        }
    }
}

/// A reply of the erp controller sent and read by the thread. The frame must differ from
/// the one standing at the far end, which an earlier case may have left there: the driver
/// hands over a polled link's reply when it changes, and once after an open, so a frame
/// the same as the one standing is read or not by whether the thread's open came after
/// it, and the wait below meets that race (one whole run in three).
fn erpRead(running: *Running, frame: []const u8) !void {
    const before = try repliesOf(running, .erp);
    far.reply(.erp, frame);
    const wait: far.Wait = .within(15_000);
    while (try repliesOf(running, .erp) == before) try wait.again(2);
}

test "the standby key (REC) at the erp controller's far end: alone it does nothing; with a deck's SHIFT held, standby is asked of the supervisor, and the machine runs on until its stop" {
    var running: Running = .{};
    try running.begin();
    defer running.end();
    for (&running.made.reports) |*report| report.publish(&reportAt(.running));
    try running.awaitMachine(.running, 20_000);
    const key = try rowOf(.standby);
    const shift = try rowOf(.{ .shift = .left });
    const len = links.of(.erp).read;
    // the key alone, pressed and let go: nothing asked
    try erpRead(&running, replyWith(.erp, null)[0..len]);
    try erpRead(&running, replyWith(.erp, key)[0..len]);
    try erpRead(&running, replyWith(.erp, null)[0..len]);
    try testing.expect(!(try running.said()).standby_asked);
    // SHIFT down, then the key with it
    var held = replyWith(.erp, shift);
    try erpRead(&running, held[0..len]);
    held[key.offset] |= key.field.bits;
    links.stamp(held[0..len]);
    try erpRead(&running, held[0..len]);
    const wait: far.Wait = .within(2_000);
    while (!(try running.said()).standby_asked) try wait.again(2);
    // the test has no supervisor: the machine runs on, its outputs up
    try testing.expectEqual(deck.machine.State.running, (try running.said()).machine);
    // SHIFT is not left held at the far end for the cases after
    try erpRead(&running, replyWith(.erp, null)[0..len]);
}

test "each jog is written its deck's display: the left, holding a track, the records of a load and then its status; the right, empty, the status of no track" {
    var running: Running = .{};
    // the left deck holds a track before the thread starts: 90 s long, playing at 2 s, its
    // tempo +0.25%; the right deck has published nothing. Playing, so that its lights stand
    // still: a stopped deck's blink in a frame cannot be told from here
    const load: deck.arena.Loaded = .{ .lane = 0, .load = 5 };
    var held = playingOf(load, 90);
    held.view.at = .{ .frame = 2 * deck.config.arena.rate };
    held.view.tempo = 25_000;
    running.made.reports[@backingInt(board.Deck.left)].publish(&held);
    try running.beginLit();
    defer running.end();
    // each jog's transfers take out the frame written last, and the thread writes the next
    // when the node says it has gone
    const frames = 9;
    try running.written(.jog_l, frames);
    try running.written(.jog_r, 1);
    // what each jog's far end was sent, judged by the runner at the run's end: the records
    // in the sender's order, each with its own number from 0 on a link this thread opened;
    // the frame counter and the check are the driver's, which the runner does not compare
    // the mode the program starts with, which no drive's file has changed here
    const mode = (deck.control.step.State{}).jog_display;
    var shown: devices.links.jog_display.View = .{ .tempo = 250, .track = .{ .loaded = .{
        .id = @bitCast(load),
        .transport = .playing,
        .playhead = 2000,
        .length = 90_000,
        .cue = 0,
    } } };
    var sender: devices.links.jog_display.Sender = .{};
    for (0..frames) |k| {
        // no overview is published: no strip
        const record = sender.next(shown, .{});
        try testing.expectEqual(@as(u16, @intCast(k)), record.number);
        jogSent(.left, mode, playing_lights, record);
    }
    shown = .{};
    jogSent(.right, mode, (deck.lights.Lights{}).jogAt(.right, 0), .{ .number = 0, .body = .{ .status = shown } });
}

test "a deck whose track's marks hold a grid has its jog written its tempo, the grid's where the deck is heard; marks of another load are no tempo" {
    var running: Running = .{};
    // both decks hold a track and play, so that their lights stand still. The left's lane has
    // published its track's marks, a grid of 128 beats a minute; the right's lane still holds
    // the marks of the load before, whose grid is not this track's
    const left: deck.arena.Loaded = .{ .lane = deck.disk.lane.of(.left), .load = 7 };
    const right: deck.arena.Loaded = .{ .lane = deck.disk.lane.of(.right), .load = 8 };
    const before: deck.arena.Loaded = .{ .lane = deck.disk.lane.of(.right), .load = 3 };
    for ([_]deck.arena.Loaded{ left, right }, [_]board.Deck{ .left, .right }) |load, which| running.made.reports[@backingInt(which)].publish(&playingOf(load, 60));
    const tempo = deck.core.units.beatFramesFromMicroBpm(deck.config.arena.rate, 128_000_000);
    running.made.marks[left.lane].publish(&.{ .of = left, .marks = .{ .grid = .{ .tempo = tempo } } });
    running.made.marks[right.lane].publish(&.{ .of = before, .marks = .{ .grid = .{ .tempo = tempo } } });
    try running.beginLit();
    defer running.end();
    const frames = 9;
    try running.written(.jog_l, frames);
    try running.written(.jog_r, frames);
    // the left jog's every status says 128.00 beats a minute; the right's says none
    const jd = devices.links.jog_display;
    const mode = (deck.control.step.State{}).jog_display;
    inline for (.{ .{ left, board.Deck.left, @as(?u16, 12_800) }, .{ right, board.Deck.right, @as(?u16, null) } }) |one| {
        const shown: jd.View = .{ .track = .{ .loaded = .{ .id = @bitCast(one[0]), .transport = .playing, .playhead = 0, .length = 60_000, .cue = 0, .bpm = one[2] } } };
        var sender: jd.Sender = .{};
        for (0..frames) |_| jogSent(one[1], mode, playing_lights, sender.next(shown, .{}));
    }
}

test "a deck that says hot cues has its jog written them: the track's whole time and each hot cue's place in every round's list; points of another load are none" {
    var running: Running = .{};
    // both decks hold a track of a minute and play, so that their lights stand still. The
    // left deck has published its points, its second hot cue at 12 s and its eighth at 45.5 s;
    // the right's points are still those of the load before
    const left: deck.arena.Loaded = .{ .lane = deck.disk.lane.of(.left), .load = 7 };
    const right: deck.arena.Loaded = .{ .lane = deck.disk.lane.of(.right), .load = 8 };
    const before: deck.arena.Loaded = .{ .lane = deck.disk.lane.of(.right), .load = 3 };
    for ([_]deck.arena.Loaded{ left, right }, [_]board.Deck{ .left, .right }) |load, which| running.made.reports[@backingInt(which)].publish(&playingOf(load, 60));
    var said: engine.report.Points = .{ .of = left };
    said.hot[1] = 12 * deck.config.arena.rate;
    said.hot[7] = 45 * deck.config.arena.rate + deck.config.arena.rate / 2;
    running.made.points[@backingInt(board.Deck.left)].publish(&said);
    said.of = before;
    running.made.points[@backingInt(board.Deck.right)].publish(&said);
    try running.beginLit();
    defer running.end();
    // the load's five records, then two rounds: each round's last record is the list
    const frames = 13;
    try running.written(.jog_l, frames);
    try running.written(.jog_r, frames);
    const jd = devices.links.jog_display;
    const mode = (deck.control.step.State{}).jog_display;
    var at: jd.HotCues = @splat(null);
    at[1] = 12_000;
    at[7] = 45_500;
    inline for (.{ .{ left, board.Deck.left, @as(?jd.Sender.Hot, .{ .of = @bitCast(left), .at = at }) }, .{ right, board.Deck.right, @as(?jd.Sender.Hot, null) } }) |one| {
        const shown: jd.View = .{ .track = .{ .loaded = .{ .id = @bitCast(one[0]), .transport = .playing, .playhead = 0, .length = 60_000, .cue = 0 } } };
        var sender: jd.Sender = .{};
        var lists: u32 = 0;
        for (0..frames) |_| {
            const record = sender.next(shown, .{ .hot_cues = one[2] });
            switch (record.body) {
                .hot_cues => |list| if (list) |l| {
                    lists += 1;
                    try testing.expectEqual(jd.HotList{ .whole = 60_000, .at = if (one[2]) |h| h.at else @splat(null) }, l);
                },
                else => {},
            }
            jogSent(one[1], mode, playing_lights, record);
        }
        try testing.expectEqual(@as(u32, 2), lists);
    }
}

test "a deck whose track's overview is whole has its jog sent the strip made of it, fragment by fragment between the statuses" {
    var running: Running = .{};
    // the left deck holds a track, and its lane's overview is whole before the thread starts:
    // a rising line of peaks
    const load: deck.arena.Loaded = .{ .lane = 0, .load = 6 };
    running.made.reports[@backingInt(board.Deck.left)].publish(&playingOf(load, 60));
    const Overview = deck.waveform.overview.Overview;
    var overview: Overview = .{ .of = load, .filled = deck.core.constants.waveform.overview_columns };
    for (&overview.columns, 0..) |*c, i| c.peak = @intCast(i * 255 / (deck.core.constants.waveform.overview_columns - 1));
    running.made.overviews[deck.disk.lane.of(.left)].publish(&overview);
    try running.beginLit();
    defer running.end();
    // the load's records, the first round, and the strip's 73 fragments three a round: about
    // 105 frames, each taken out by a transfer; all of them written before the case ends
    const jd = devices.links.jog_display;
    const mode = (deck.control.step.State{}).jog_display;
    const shown: jd.View = .{ .track = .{ .loaded = .{ .id = @bitCast(load), .transport = .playing, .playhead = 0, .length = 60_000, .cue = 0 } } };
    var strip: jd.Strip = undefined;
    try testing.expect(deck.control.jog_view.stripOf(&overview, &strip));
    var sender: jd.Sender = .{};
    var k: u16 = 0;
    var fragments: u32 = 0;
    while (fragments < jd.strip_fragments) : (k += 1) {
        const record = sender.next(shown, .{ .strip = &strip });
        if (record.body == .strip) fragments += 1;
        jogSent(.left, mode, playing_lights, record);
    }
    try running.written(.jog_l, k);
}

test "a deck whose loaded file holds a picture of the jog's form has its jog sent it as artwork, after the load's records, between the statuses" {
    var running: Running = .{};
    // the left deck holds a track, and its lane's slot holds the picture found in its file:
    // the head of a baseline JPEG of 240 x 240, YCbCr 4:2:0, then a few bytes of scan and its
    // end. The jog never decodes it; what is judged is that its bytes are what was sent
    const load: deck.arena.Loaded = .{ .lane = 0, .load = 7 };
    running.made.reports[@backingInt(board.Deck.left)].publish(&playingOf(load, 60));
    const head = [_]u8{
        0xff, 0xd8, 0xff, 0xc0, 0x00, 17, 8, 0x00, 240,  0x00, 240,  3, 1,    0x22, 0,    2,    0x11, 1,    3,    0x11, 1,
        0xff, 0xda, 0x00, 0x0c, 3,    1,  0, 2,    0x11, 3,    0x11, 0, 0x3f, 0,    0x12, 0x34, 0x56, 0xff, 0xd9,
    };
    var slot: deck.disk.lane.Artwork = .{ .of = load, .len = head.len };
    @memcpy(slot.bytes[0..head.len], &head);
    running.made.artworks[deck.disk.lane.of(.left)].publish(&slot);
    try running.beginLit();
    defer running.end();
    // the records the sender gives with that picture, the first taken (its number 1), up to
    // and with its one fragment, in the default mode
    const jd = devices.links.jog_display;
    const shown: jd.View = .{ .track = .{ .loaded = .{ .id = @bitCast(load), .transport = .playing, .playhead = 0, .length = 60_000, .cue = 0 } } };
    const picture: jd.Picture = .{ .of = @bitCast(load), .serial = 1, .jpeg = &head };
    try testing.expect(jd.pictureFits(picture.jpeg));
    var sender: jd.Sender = .{};
    var k: u16 = 0;
    while (true) : (k += 1) {
        const record = sender.next(shown, .{ .picture = picture });
        jogSent(.left, .simple, playing_lights, record);
        if (record.body == .artwork) break;
    }
    try running.written(.jog_l, k + 1);
}

test "the right jog's device removed while its display's frame waits to go out, and added again: the thread opens its node again, write-only, and writes it its display; the node's reader stays free for the deck" {
    var running: Running = .{};
    try running.beginLit();
    defer running.end();
    const jog_r = @backingInt(links.Id.jog_r);
    // the thread writes the right jog its status records one after another, each once the
    // frame before has gone out: so from its first on, a frame of its waits for the jog's
    // next transfer (the link held between transfers) and the thread's poll for room is
    // armed, nearly all the time. The device is taken away in that state
    try running.written(.jog_r, 2);
    const before = try running.said();
    // the thread reads no jog: none of its replies is counted
    try testing.expectEqual(@as(u32, 0), before.replies[jog_r]);

    // the device goes, under the thread's poll for room, and comes back. A poll that held
    // the node would keep the driver from giving it to the thread's next open
    try far.unbind(.jog_r);
    far.sleepMs(100);
    try far.bind(.jog_r);
    // opened again on a tick, it is written again
    try running.written(.jog_r, before.written[jog_r] + 1);
    // and its one reader is free for the deck, beside the thread's write-only open
    var reads = devices.links.Link.init(.jog_r, .read_write);
    try testing.expect(reads.open());
    reads.close();
}

/// The erp controller's reply with the left deck's VINYL SPEED ADJUST at `reading` and
/// nothing else held.
fn knobReply(reading: u16) [links.of(.erp).read]u8 {
    return far.replyOf(.erp, &.{ .{ 0, @intCast(reading >> 8) }, .{ 1, @truncate(reading) } });
}

fn menuOpened(running: *Running, _: board.Deck) bool {
    const said = running.said() catch return false;
    return said.menu != null;
}

fn browserOpened(running: *Running, _: board.Deck) bool {
    const said = running.said() catch return false;
    return said.browser != null and said.menu == null;
}

fn selectedLoadAsked(running: *Running, of: board.Deck) bool {
    var request: deck.disk.Request = undefined;
    while (running.made.requests.pop(&request)) {
        if (request != .load or request.load.deck != of) continue;
        const choice = request.load.choice;
        return choice.generation == 17 and choice.row == 2 and os.sys.taken(running.made.disk_wake) != 0;
    }
    return false;
}

fn awaitSelection(running: *Running, row: u8) !void {
    const wait: far.Wait = .within(5_000);
    while (true) {
        if ((try running.said()).browser) |browser| {
            if (browser.generation == 17 and browser.selected == row) return;
        }
        try wait.again(2);
    }
}

test "MENU and BROWSE at the mixer open their screens; selector and pressure-bearing touch select the file that LOAD asks for" {
    var running: Running = .{};
    var page: deck.disk.browser.View = .{ .generation = 17, .state = .ready, .place = .peer, .count = 3 };
    for (page.rows[0..page.count]) |*row| row.* = .{ .name = .cut("track.wav"), .what = .file };
    running.made.browser.publish(&page);
    try running.begin();
    defer {
        far.touchUp();
        running.end();
    }
    try press(&running, try rowOf(.menu), &menuOpened, .left);
    try press(&running, try rowOf(.browse_open), &browserOpened, .left);
    try awaitSelection(&running, 0);
    // The rotary selector's count, big endian, increases by one clockwise.
    var mixer = far.replyOf(.mixer, &.{.{ 21, 1 }});
    far.reply(.mixer, &mixer);
    try awaitSelection(&running, 1);
    try awaitTouch(&running);
    const target = deck.scene.targets.browserRow(2);
    const raw = far.controls.touchRaw(target.x + @as(i32, target.w / 2), target.y + @as(i32, target.h / 2));
    far.touch(raw[0], raw[1], 300);
    try awaitSelection(&running, 2);
    far.touchUp();
    // Keep the selector's count at one while pressing LOAD: a button must not
    // fabricate a reverse turn of the independent counter.
    mixer[17] = 0x10;
    links.stamp(&mixer);
    far.reply(.mixer, &mixer);
    const wait: far.Wait = .within(5_000);
    while (!selectedLoadAsked(&running, .left)) try wait.again(2);
}

/// The lights on the SoC's lines that the kernel says are lit.
fn linesLit() !devices.lights.Lines.Set {
    var lit: devices.lights.Lines.Set = .{};
    for (std.enums.values(board.lights.Line)) |line| {
        var buf: [8]u8 = undefined;
        const level = switch (os.sys.readFile(line.path(), &buf)) {
            .whole => |whole| std.mem.trim(u8, whole, " \n"),
            .too_long, .err => return error.NoLight,
        };
        if (!std.mem.eql(u8, level, "0")) lit.insert(line);
    }
    return lit;
}

/// The lines lit are `want` and no other, waited for: the limit is the test's patience.
fn awaitLines(want: devices.lights.Lines.Set) !void {
    const wait: far.Wait = .within(15_000);
    var lit = try linesLit();
    while (!lit.eql(want)) : (lit = try linesLit()) {
        wait.again(2) catch |e| {
            std.debug.print("the lines lit are not those waited for: lit {any}, waited for {any}\n", .{ lit, want });
            return e;
        };
    }
}

/// The states the thread has given the erp controller's driver, once the count has stood
/// still for 100 ms of the machine's time: what is given follows the decks' reports, which
/// the thread reads at its ticks.
fn erpGiven(running: *Running) !u32 {
    const erp = @backingInt(links.Id.erp);
    var given = (try running.said()).written[erp];
    var still: u32 = 0;
    while (still < 50) : (still += 1) {
        far.sleepMs(2);
        const now = (try running.said()).written[erp];
        if (now != given) {
            given = now;
            still = 0;
        }
    }
    return given;
}

test "the lights the program sets beyond the jogs': each deck's block of the erp controller's state is its own deck's lights, sent with the mute's release and only when it changes, and again to a node that came back; a line is lit with what its key says; the stop leaves the lines as they are" {
    var running: Running = .{};
    // the left deck plays a track with SLIP on and its third hot cue set, QUANTIZE on; the
    // right holds one stopped, in reverse, its pads HOT CUE's too. Both run silent and
    // clocked, so the outputs come up
    const left: deck.arena.Loaded = .{ .lane = deck.disk.lane.of(.left), .load = 7 };
    const right: deck.arena.Loaded = .{ .lane = deck.disk.lane.of(.right), .load = 8 };
    var playing = playingOf(left, 60);
    playing.view.slip_on = true;
    playing.view.quantize = true;
    running.made.reports[@backingInt(board.Deck.left)].publish(&playing);
    var reversed = reportAt(.running);
    reversed.view.of = right;
    reversed.view.frames = 60 * deck.config.arena.rate;
    reversed.view.reverse = true;
    running.made.reports[@backingInt(board.Deck.right)].publish(&reversed);
    var points: engine.report.Points = .{ .of = left };
    points.hot[2] = 12 * deck.config.arena.rate;
    running.made.points[@backingInt(board.Deck.left)].publish(&points);
    // the right deck's points are another load's, its third hot cue among them: no pad of
    // the right deck is lit by it
    points.of = .{ .lane = deck.disk.lane.of(.right), .load = 3 };
    running.made.points[@backingInt(board.Deck.right)].publish(&points);
    var page: deck.disk.browser.View = .{ .generation = 17, .state = .ready, .place = .{ .drive = .usb_2 }, .count = 1 };
    page.rows[0] = .{ .name = .cut("track.wav"), .what = .file };
    running.made.browser.publish(&page);
    const stick = deck.disk.volume.Name.of("sdb1").?;
    running.made.drives[@backingInt(board.usb.Socket.usb_2)].publish(&.{ .state = .{ .present = stick } });
    try running.begin();
    var stopped = false;
    errdefer if (!stopped) running.stop();
    try running.awaitOutputs(.up, 15_000);

    const block = devices.lights.deck_block;
    var blocks: [board.decks][block.len]u8 = @splat(block.dark);
    const l = &blocks[@backingInt(board.Deck.left)];
    block.set(l, .hot_cue, .{ .red = 21, .green = 30, .blue = 33 });
    block.set(l, .beat_loop, .{ .red = 5, .green = 3, .dim = true });
    block.set(l, .slip_loop, .{ .blue = 18, .dim = true });
    block.set(l, .beat_jump, .{ .red = 6, .dim = true });
    block.set(l, .pad_3, .{ .red = 21, .green = 30, .blue = 33 });
    block.setKey(l, .slip, true);
    block.setKey(l, .tempo_reset, true);
    const r = &blocks[@backingInt(board.Deck.right)];
    block.set(r, .hot_cue, .{ .red = 21, .green = 30, .blue = 33 });
    block.set(r, .beat_loop, .{ .red = 5, .green = 3, .dim = true });
    block.set(r, .slip_loop, .{ .blue = 18, .dim = true });
    block.set(r, .beat_jump, .{ .red = 6, .dim = true });
    block.setKey(r, .reverse, true);
    block.setKey(r, .tempo_reset, true);
    // USB 2's drive is mounted: its USB STOP light, in the right deck's block
    block.setUsbStop(r, true);
    // the state stands, so the driver sends it at every transfer
    far.sleepMs(50);
    far.sent(.erp, &far.erpFrame(&blocks, 0, true));
    // and the thread gives it no more while nothing changes
    const given = try erpGiven(&running);
    far.sleepMs(100);
    try testing.expectEqual(given, (try running.said()).written[@backingInt(links.Id.erp)]);

    // the controller's device gone and back: the thread opens its node anew, and gives the
    // driver, which holds no state of a program's now, the same state once
    try far.unbind(.erp);
    try far.bind(.erp);
    const wait: far.Wait = .within(15_000);
    while ((try running.said()).written[@backingInt(links.Id.erp)] == given) {
        wait.again(2) catch |e| {
            std.debug.print("the erp controller's node came back and was given no state\n", .{});
            return e;
        };
    }
    try testing.expectEqual(given + 1, try erpGiven(&running));
    // the drive let go, which may be pulled then: that light out, and nothing else moves
    running.made.drives[@backingInt(board.usb.Socket.usb_2)].publish(&.{ .state = .{ .ejected = stick } });
    block.setUsbStop(r, false);
    while ((try running.said()).written[@backingInt(links.Id.erp)] == given + 1) try wait.again(2);
    far.sleepMs(50);
    far.sent(.erp, &far.erpFrame(&blocks, 0, true));

    // the lines: the selector's light and QUANTIZE, which the left deck says is on; MENU
    // with the menu open; BROWSE in its place once the browser is, with the key of the drive it
    // shows, and LOAD's two for the track chosen in it
    try awaitLines(.initMany(&.{ .selector, .quantize }));
    try press(&running, try rowOf(.menu), &menuOpened, .left);
    try awaitLines(.initMany(&.{ .selector, .quantize, .menu }));
    try press(&running, try rowOf(.browse_open), &browserOpened, .left);
    try awaitLines(.initMany(&.{ .selector, .quantize, .browse, .usb_2, .load_1, .load_2 }));
    // QUANTIZE turned off, as the left deck then says: its line out
    playing.view.quantize = false;
    running.made.reports[@backingInt(board.Deck.left)].publish(&playing);
    try awaitLines(.initMany(&.{ .selector, .browse, .usb_2, .load_1, .load_2 }));

    running.stop();
    stopped = true;
    try testing.expectEqual(devices.lights.Lines.Set.initMany(&.{ .selector, .browse, .usb_2, .load_1, .load_2 }), try linesLit());
    running.made.end();
}

test "the left deck's knob turned at the erp controller's far end shows its overlay; a touch on its lock at the touch controller locks it" {
    const targets = deck.scene.targets;
    var running: Running = .{};
    try running.begin();
    defer running.end();
    // the knob at 1, and turned to 512: the overlay up. Neither is the frame an earlier case
    // may leave standing (`erpRead`)
    try erpRead(&running, &knobReply(1));
    try erpRead(&running, &knobReply(512));
    const wait: far.Wait = .within(15_000);
    while ((try running.said()).overlays[0].overlay.adjusted_ns == 0) try wait.again(2);
    try testing.expectEqual(deck.core.control.vinyl.Knob.brake, (try running.said()).overlays[0].knob);
    // the emulator's machine has the touch controller: the thread says its device is open
    try awaitTouch(&running);

    const lock = targets.box(.left, .lock);
    const cx = lock.x + @as(i32, lock.w / 2);
    const cy = lock.y + @as(i32, lock.h / 2);
    // held to what the pixel is: the measured line forwards gives it back
    const raw = far.controls.touchRaw(cx, cy);
    try testing.expectEqual(devices.links.touch.Point{ .x = cx, .y = cy }, devices.links.touch.calibrate(raw[0], raw[1]));
    // The panel whole when the finger goes down: a pop's time after the last turn, well
    // before it hides. A machine slowed past that by its host is turned once more first
    var times = (try running.said()).overlays[0].overlay;
    if (os.sys.monotonicNs() + 500 * std.time.ns_per_ms > times.adjusted_ns + deck.scene.overlay_times.hide_ns) {
        // past the knob's dead band: a change
        try erpRead(&running, &knobReply(512 + deck.config.control.knob_dead_band + 1));
        const turned: far.Wait = .within(15_000);
        while ((try running.said()).overlays[0].overlay.adjusted_ns == times.adjusted_ns) try turned.again(2);
        times = (try running.said()).overlays[0].overlay;
    }
    while (os.sys.monotonicNs() < times.adjusted_ns + deck.scene.overlay_times.pop_ns) far.sleepMs(2);
    far.touch(raw[0], raw[1], 300);
    const locking: far.Wait = .within(5_000);
    while (!locking.over() and !(try running.said()).overlays[0].vinyl.locked) far.sleepMs(5);
    far.touchUp();
    if (!(try running.said()).overlays[0].vinyl.locked) {
        std.debug.print("a touch at the left deck's lock did not lock it\n", .{});
        return error.TestUnexpectedResult;
    }
    try testing.expect(!(try running.said()).overlays[1].vinyl.locked);
}

/// The map's row for a control.
fn rowOf(control: devices.links.control_map.Control) !devices.links.control_map.Row {
    for (devices.links.control_map.map) |row| {
        if (row.reads == .control and std.meta.eql(row.reads.control, control)) return row;
    }
    return error.TestUnexpectedResult;
}

/// The erp controller's reply with one control's key down and nothing else, sent and read
/// by the thread; with none, the reply at rest.
fn erpKey(running: *Running, control: ?devices.links.control_map.Control) !void {
    const row = if (control) |c| try rowOf(c) else null;
    try erpRead(running, replyWith(.erp, row)[0..links.of(.erp).read]);
}

/// Whether a deck was sent an event that is no level's.
fn eventSent(running: *Running, of: board.Deck) bool {
    running.take();
    return running.events[@backingInt(of)].len != 0;
}

/// The next event a deck was sent that is no level's, waited for.
fn nextEvent(running: *Running, of: board.Deck) !engine.Command {
    const wait: far.Wait = .within(15_000);
    while (true) {
        running.take();
        if (running.events[@backingInt(of)].first()) |command| return command;
        wait.again(2) catch |e| {
            std.debug.print("no event came on the {t} deck's ring\n", .{of});
            return e;
        };
    }
}

test "at the erp controller's far end: a pad going down and coming up are each its deck's event by its number, and a pad mode key its mode's; the right deck's pad is the right deck's" {
    var running: Running = .{};
    try running.begin();
    defer running.end();
    // the left deck's pad 1, pressed as a change (`press`): a hot cue at a start, with no
    // SHIFT; let go, its let-go
    try press(&running, try rowOf(.{ .pad = .{ .deck = .left, .n = 0 } }), &eventSent, .left);
    try testing.expectEqual(engine.Command{ .pad = 0 }, try nextEvent(&running, .left));
    try erpKey(&running, null);
    try testing.expectEqual(engine.Command{ .pad_up = 0 }, try nextEvent(&running, .left));
    // the right deck's pad 8: the left's byte plus 12, its top bit
    try erpKey(&running, .{ .pad = .{ .deck = .right, .n = 7 } });
    try testing.expectEqual(engine.Command{ .pad = 7 }, try nextEvent(&running, .right));
    try erpKey(&running, null);
    try testing.expectEqual(engine.Command{ .pad_up = 7 }, try nextEvent(&running, .right));

    // BEAT LOOP pressed and let go, then the left deck's pad 3: a loop of one beat, and no
    // let-go after it
    try erpKey(&running, .{ .pad_mode = .{ .deck = .left, .key = .beat_loop } });
    try testing.expectEqual(engine.Command{ .pad_mode = .beat_loop }, try nextEvent(&running, .left));
    try erpKey(&running, null);
    try erpKey(&running, .{ .pad = .{ .deck = .left, .n = 2 } });
    try testing.expectEqual(engine.Command{ .pad = 2 }, try nextEvent(&running, .left));
    try erpKey(&running, null);
    try testing.expectEqual(engine.Command{ .pad_up = 2 }, try nextEvent(&running, .left));
    // BEAT JUMP's key: its mode's event
    try erpKey(&running, .{ .pad_mode = .{ .deck = .left, .key = .beat_jump } });
    try testing.expectEqual(engine.Command{ .pad_mode = .beat_jump }, try nextEvent(&running, .left));
    try erpKey(&running, null);
    // the right deck's pads are hot cues still, and the left deck's ring holds nothing more
    try erpKey(&running, .{ .pad = .{ .deck = .right, .n = 0 } });
    try testing.expectEqual(engine.Command{ .pad = 0 }, try nextEvent(&running, .right));
    try erpKey(&running, null);
    try testing.expectEqual(engine.Command{ .pad_up = 0 }, try nextEvent(&running, .right));
    running.take();
    try testing.expectEqual(@as(u32, 0), running.events[@backingInt(board.Deck.left)].len);
}

test "at the erp controller's far end: TEMPO RANGE is its deck's event alone; once the deck reports its next range it is kept on a drive, and its jog is written it, and SLIP as the report has it" {
    var running: Running = .{};
    try running.beginLit();
    defer running.end();
    // the right deck's TEMPO RANGE, pressed as a change (`press`): its event, the range the
    // deck's own to change; let go, nothing
    try press(&running, try rowOf(.{ .tempo_range = .right }), &eventSent, .right);
    try testing.expectEqual(engine.Command.tempo_range, try nextEvent(&running, .right));
    try erpKey(&running, null);
    // the deck's report then says the next range, 16 parts a hundred
    const tempo = deck.core.control.tempo;
    var report = reportAt(.running);
    report.view.range = tempo.next(tempo.range_default);
    report.view.slip_on = true;
    try testing.expectEqual(@as(u32, 160_000), tempo.ranges_ppm[report.view.range]);
    running.made.reports[@backingInt(board.Deck.right)].publish(&report);
    // the left deck was sent nothing, and the right nothing more
    try testing.expect(running.quiet());
    // a hand's change, published for the disk thread as the deck reports it: the right
    // deck's range the next, the left's as it began
    const kept_wait: far.Wait = .within(15_000);
    while (true) {
        var kept: deck.disk.preferences.Preferences = undefined;
        if (running.made.shared.preferences.read(&kept) != null and std.mem.eql(u8, &kept.tempo_range, &.{ tempo.range_default, report.view.range })) break;
        try kept_wait.again(2);
    }
    // the right jog's display is written 16 and SLIP on. The report is of no track, so each
    // frame is the status of no track, its record's number the count of frames written before
    // it. A tick under way at the publish may have read the report before it: two ticks'
    // frames on from the count read now, every frame is of a later tick
    const from = (try running.said()).written[@backingInt(links.Id.jog_r)] + 2 * deck.config.control.jog_frames_a_tick;
    try running.written(.jog_r, from);
    const frames = 3;
    try running.written(.jog_r, from + frames);
    const mode = (deck.control.step.State{}).jog_display;
    // its lights a deck's that has shown the lights nothing, with SLIP on, said here and not
    // by the lights' value: that the value carries the report's SLIP is what the frames judge
    var lights = (deck.lights.Lights{}).jogAt(.right, 0);
    lights.slip = true;
    for (0..frames) |k| jogSent(.right, mode, lights, .{ .number = @intCast(from + k), .body = .{ .status = .{ .range = .sixteen } } });
}

const Target = deck.core.ui.Target;

/// The counts that move the selection one place.
const stride: i32 = deck.core.constants.ui.motion_step;

/// A row of the menu, by its count from the top of those shown.
fn rowAt(n: u8) Target {
    return .{ .kind = .menu_row, .index = n };
}

/// The thread's word that the touch screen's device is open, waited for: the ring's worker
/// opens it, after the thread has begun.
fn awaitTouch(running: *Running) !void {
    const wait: far.Wait = .within(15_000);
    while (!(try running.said()).touch) try wait.again(2);
}

/// What the thread says once it says `count` pointing devices open, waited for.
fn awaitPointers(running: *Running, count: u8) !Controls.Said {
    const wait: far.Wait = .within(15_000);
    while (true) {
        const said = try running.said();
        if (said.pointers == count) return said;
        wait.again(2) catch |e| {
            std.debug.print("the thread says {d} pointing devices open, not {d}\n", .{ said.pointers, count });
            return e;
        };
    }
}

/// What the thread says once it has read `count` reports of pointing devices, waited for.
fn awaitReports(running: *Running, count: u32) !Controls.Said {
    const wait: far.Wait = .within(15_000);
    while (true) {
        const said = try running.said();
        if (said.pointer_reports == count) return said;
        wait.again(2) catch |e| {
            std.debug.print("the thread has read {d} reports of a pointing device, not {d}\n", .{ said.pointer_reports, count });
            return e;
        };
    }
}

/// The target the selection's mark is on as the thread says it, waited for; null is no mark.
fn awaitMark(running: *Running, want: ?Target) !void {
    const wait: far.Wait = .within(15_000);
    while (true) {
        const now = (try running.said()).focused;
        if (std.meta.eql(now, want)) return;
        wait.again(2) catch |e| {
            std.debug.print("the mark is on {any}, not on {any}\n", .{ now, want });
            return e;
        };
    }
}

/// A button of the runner's pointing device pressed and let go, each waited for by the
/// reports read.
fn click(running: *Running, button: @TypeOf(.enum_literal)) !void {
    const reports = (try running.said()).pointer_reports;
    far.pointer.button(button, true);
    _ = try awaitReports(running, reports + 1);
    far.pointer.button(button, false);
    _ = try awaitReports(running, reports + 2);
}

test "a pointing device plugged while the controls thread runs is opened at the kernel's word of it, with no mark before its first motion; a motion shows the mark and then moves it; a long motion's reports are fewer motions given the step; the secondary button goes through the menu's tabs and the primary on a row does what a touch there does; pulled with the secondary held, none is open and no click is made; plugged again, the selection goes on from where it was" {
    const targets = deck.scene.targets;
    const menus = deck.control.menu;
    _ = try far.pointer.awaitFound(0);
    var running: Running = .{};
    try running.begin();
    var plugged = false;
    defer {
        if (plugged) far.pointer.pull();
        far.touchUp();
        running.end();
    }
    // none is in: none open and no mark; the touch screen's device was found at the start
    try awaitTouch(&running);
    var said = try running.said();
    try testing.expectEqual(@as(u8, 0), said.pointers);
    try testing.expectEqual(@as(?Target, null), said.focused);

    // plugged: opened at the kernel's event, and still no mark
    far.pointer.plug();
    plugged = true;
    said = try awaitPointers(&running, 1);
    try testing.expectEqual(@as(?Target, null), said.focused);
    try testing.expectEqual(@as(u32, 0), said.pointer_reports);

    // a place's counts across, one report: the mark, on the left deck's block. And again:
    // the right deck's
    far.pointer.move(stride, 0);
    try awaitMark(&running, .{ .kind = .opener, .deck = 0 });
    said = try running.said();
    try testing.expectEqual(@as(u32, 1), said.pointer_reports);
    try testing.expectEqual(@as(u32, 1), said.pointer_motions);
    far.pointer.move(stride, 0);
    try awaitMark(&running, .{ .kind = .opener, .deck = 1 });

    // 3,000 counts more across, which the device reports 127 at a time: 24 reports, 10 ms
    // of the machine's clock apart by the device's own interval. Then a button's press, which
    // goes after the motion summed before it: once it is read, all of the motion has been
    // given. The motions given are fewer than the reports, one in 16 ms (13 of these 24 as
    // the emulator's device spaces them), and the selection is held at the last deck
    far.pointer.move(3000, 0);
    _ = try awaitReports(&running, 2 + 24);
    far.pointer.button(.middle, true);
    said = try awaitReports(&running, 2 + 24 + 1);
    try testing.expectEqual(@as(?Target, .{ .kind = .opener, .deck = 1 }), said.focused);
    const motions = said.pointer_motions - 2;
    if (motions == 0 or motions >= 24) {
        std.debug.print("24 reports of one motion were {d} motions given the step\n", .{motions});
        return error.TestUnexpectedResult;
    }
    far.pointer.button(.middle, false);
    _ = try awaitReports(&running, 2 + 24 + 2);

    // the menu by its key, on INFO, its first row marked; the secondary button to NETWORK
    // and round to DECK, whose JOG DISPLAY row the primary button steps from SIMPLE to
    // ARTWORK
    try press(&running, try rowOf(.menu), &menuOpened, .left);
    try testing.expectEqual(menus.Menu{ .tab = .info }, (try running.said()).menu.?);
    try awaitMark(&running, rowAt(0));
    for ([_]menus.Tab{ .network, .deck }) |to| {
        try click(&running, .secondary);
        try testing.expectEqual(menus.Menu{ .tab = to }, (try running.said()).menu.?);
    }
    try testing.expectEqual(@as(?Target, rowAt(@backingInt(menus.DeckRow.jog_display))), (try running.said()).focused);
    try testing.expectEqual(devices.links.jog_display.Mode.simple, (try running.said()).jog_display);
    try click(&running, .primary);
    try testing.expectEqual(devices.links.jog_display.Mode.artwork, (try running.said()).jog_display);

    // a finger on the same row does the same, the next step round to INFO, and takes the
    // mark away
    const row = targets.rowBox(@backingInt(menus.DeckRow.jog_display));
    const raw = far.controls.touchRaw(@intCast(row.x + 5), @intCast(row.y + 5));
    far.touch(raw[0], raw[1], 300);
    const stepping: far.Wait = .within(15_000);
    while ((try running.said()).jog_display != .info) try stepping.again(2);
    try testing.expectEqual(@as(?Target, null), (try running.said()).focused);
    far.touchUp();

    // to NETWORK again by a roll with the button held, with no mark showing, and two rows down
    // it. Each of the three is read before the next is made: a mouse that is asked for its
    // report late says a press and the motion after it in one, which is the motion and then
    // the press
    const before = (try running.said()).pointer_reports;
    far.pointer.button(.secondary, true);
    _ = try awaitReports(&running, before + 1);
    far.pointer.move(-stride, 0);
    _ = try awaitReports(&running, before + 2);
    far.pointer.button(.secondary, false);
    said = try awaitReports(&running, before + 3);
    try testing.expectEqual(menus.Menu{ .tab = .network }, said.menu.?);
    far.pointer.move(0, 2 * stride);
    try awaitMark(&running, rowAt(2));
    // pulled with the secondary button held: none is open, no click, so the tab stays, and the
    // mark stands
    const reports = (try running.said()).pointer_reports;
    far.pointer.button(.secondary, true);
    _ = try awaitReports(&running, reports + 1);
    far.pointer.pull();
    plugged = false;
    said = try awaitPointers(&running, 0);
    try testing.expectEqual(menus.Tab.network, said.menu.?.tab);
    try testing.expectEqual(@as(?Target, rowAt(2)), said.focused);

    // plugged again: open again, and the selection goes on from where it was
    far.pointer.plug();
    plugged = true;
    _ = try awaitPointers(&running, 1);
    far.pointer.move(0, -stride);
    try awaitMark(&running, rowAt(1));
}

/// Waits until the thread says `count` keyboards open.
fn awaitKeyboards(running: *Running, count: u8) !void {
    const wait: far.Wait = .within(15_000);
    while (true) {
        const open = (try running.said()).keyboards;
        if (open == count) return;
        wait.again(2) catch |e| {
            std.debug.print("the thread says {d} keyboards open, not {d}\n", .{ open, count });
            return e;
        };
    }
}

/// Waits until the menu shows a tab, or, null, is closed.
fn awaitTab(running: *Running, want: ?deck.control.menu.Tab) !void {
    const wait: far.Wait = .within(15_000);
    while (true) {
        const now = if ((try running.said()).menu) |menu| menu.tab else null;
        if (now == want) return;
        wait.again(2) catch |e| {
            std.debug.print("the menu shows {?t}, not {?t}\n", .{ now, want });
            return e;
        };
    }
}

test "a keyboard plugged while the controls thread runs is opened at the kernel's word of it: F1 opens the menu and closes it, CONTROL with PAGE DOWN goes to its next tab; pulled with a key held, none is open; plugged again, its keys act again" {
    const keyboard = far.keyboard;
    var running: Running = .{};
    try running.begin();
    var plugged = false;
    defer {
        if (plugged) keyboard.pull();
        running.end();
    }
    try awaitKeyboards(&running, 0);
    keyboard.plug();
    plugged = true;
    try awaitKeyboards(&running, 1);

    // none of these is asked again by a repeat, so how long each is held changes nothing
    keyboard.key(.f1, true);
    try awaitTab(&running, .info);
    keyboard.key(.f1, false);
    keyboard.key(.ctrl, true);
    keyboard.key(.pgdn, true);
    try awaitTab(&running, .network);
    keyboard.key(.pgdn, false);
    keyboard.key(.pgdn, true);
    try awaitTab(&running, .deck);
    // pulled with both held: the menu stands
    keyboard.pull();
    plugged = false;
    try awaitKeyboards(&running, 0);
    try awaitTab(&running, .deck);

    // plugged again, with CONTROL no longer held: F1 is F1 and closes the menu
    keyboard.plug();
    plugged = true;
    try awaitKeyboards(&running, 1);
    keyboard.key(.f1, true);
    try awaitTab(&running, null);
    keyboard.key(.f1, false);
}

test "a pointing device in before the controls thread starts is found by the thread's look at its start, and read" {
    _ = try far.pointer.awaitFound(0);
    far.pointer.plug();
    defer far.pointer.pull();
    // its node in the kernel's list, and made in /dev a moment after (drivers/base/core.c,
    // `device_add`): opened here once, so that the thread's look finds it whole
    const node = try far.pointer.awaitFound(1);
    const made: far.Wait = .within(5_000);
    while (true) {
        if (os.input.open(node)) |fd| {
            os.sys.close(fd);
            break;
        }
        try made.again(1);
    }
    var running: Running = .{};
    try running.begin();
    defer running.end();
    const said = try awaitPointers(&running, 1);
    try testing.expectEqual(@as(?Target, null), said.focused);
    far.pointer.move(0, stride);
    try awaitMark(&running, .{ .kind = .opener, .deck = 0 });
}
