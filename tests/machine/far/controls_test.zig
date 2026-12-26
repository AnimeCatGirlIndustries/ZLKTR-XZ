//! The controls thread on the machine, started as the program will start it: a slider moved
//! at the power controller's far end is the tempo its deck is sent; the
//! outputs are brought up once the decks' streams are running and silent and the kernel has
//! been up long enough for them to come up clean; a
//! stop takes them down; LOAD is a load asked of the disk thread; each jog is written its
//! display; the knob shows its overlay and a touch locks it; a pad, a loop key and QUANTIZE
//! pressed are a deck's events, and SLIP and QUANTIZE are shown and kept as the deck's
//! report says them. The jog's reading is the
//! deck's, and its case is the deck's (tests/machine/far/jog_test.zig). It runs after the
//! links' own cases and the charting probe's, on links they have closed.
const std = @import("std");
const os = @import("os");
const board = @import("board");
const deck = @import("deck");
const far = @import("far");
const jog_far = @import("jog_far.zig");

const testing = std.testing;
const links = board.links;
const rt = deck.core.rt;
const engine = deck.engine;
const Controls = deck.threads.Controls;

/// The power controller's reply with the left TEMPO slider at `left` and the right at
/// `right`, the power switch on, and nothing else in it.
fn sliders(left: u16, right: u16) [links.of(.power).read]u8 {
    var frame: [links.of(.power).read]u8 = @splat(0);
    std.mem.writeInt(u16, frame[2..4], left, .big);
    std.mem.writeInt(u16, frame[14..16], right, .big);
    frame[links.power_switch_byte] = 1;
    // the controller's 01 00 at bytes 28 and 29, as every reply of its carries
    frame[28] = 0x01;
    links.stamp(&frame);
    return frame;
}

/// A deck's report as its thread publishes it once a block, at `phase`.
/// A playing deck's lights, which stand still: PLAY, CUE, LOOP IN and LOOP OUT lit.
const playing_lights = deck.control.jog_view.lightsAt(&(deck.control.jog_view.DeckLights.State{}).seen(&.{ .of = .{ .lane = 0, .load = 1 }, .transport = .playing }, false, 0), 0);

fn reportAt(phase: engine.report.Phase) engine.Report {
    return .{ .view = .{ .at = .{ .frame = 0 }, .of = null, .frames = 0, .tempo = 0, .transport = .stopped }, .clock = .{ .stream = 1, .edge_frames = 4096, .edge_ns = 1 }, .written = 0, .step = 0, .starved = 0, .phase = phase };
}

/// The levels a deck was last sent as events, null where none was.
const Levels = struct {
    slider: ?i32 = null,
    quantize_kept: ?bool = null,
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

fn liftAt(levels: Levels, want: i32) bool {
    return levels.lift_ms != null and levels.lift_ms.? == want;
}

/// The thread with what the program's start hands it: a ring and a report a deck, and the
/// disk thread's ring, its wake and its lanes' states.
const Running = struct {
    rings: [board.decks]engine.command.Ring = @splat(.{}),
    /// What each deck's thread would be told of its stream.
    told: [board.decks]deck.threads.deck_phase.Told = @splat(.{}),
    levels: [board.decks]Levels = @splat(.{}),
    events: [board.decks]Events = @splat(.{}),
    reports: [board.decks]rt.Published(engine.Report) = @splat(.{}),
    points: [board.decks]rt.Published(engine.report.Points) = @splat(.{}),
    requests: deck.disk.request.Ring = .{},
    lanes: [deck.arena.Deck.lanes]rt.Published(deck.disk.lane.Said) = @splat(.{}),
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

    fn begin(self: *Running) !void {
        try self.shared.init();
        self.disk_wake = os.sys.eventfd() orelse return error.TestUnexpectedResult;
        var decks: [board.decks]Controls.Deck = undefined;
        for (&decks, &self.rings, &self.told, &self.reports, &self.points) |*d, *ring, *told, *report, *points| d.* = .{ .commands = ring, .told = told, .report = report, .points = points };
        self.controls.init(&self.shared, decks, .{ .requests = &self.requests, .wake = self.disk_wake, .lanes = &self.lanes, .read = &self.read, .overviews = &self.overviews, .artworks = &self.artworks, .marks = &self.marks, .browser = &self.browser }, &self.screen);
        try self.controls.start();
        try testing.expectEqual(deck.Thread.Placed.in_place, self.controls.thread.awaitInPlace(5 * std.time.ns_per_s));
    }

    /// Every event on each deck's ring taken, as a deck's thread takes them: no deck's thread
    /// runs in these cases. A level's event is kept as the level it sets; any other is kept
    /// in its order, for the case to read.
    fn take(self: *Running) void {
        for (&self.rings, &self.levels, &self.events) |*ring, *levels, *events| {
            var event: engine.command.Sent = undefined;
            while (ring.pop(&event)) switch (event.command) {
                .slide => |place| levels.slider = place,
                .quantize_kept => |on| levels.quantize_kept = on,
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
        const until = os.sys.monotonicNs() + 15 * std.time.ns_per_s;
        while (os.sys.monotonicNs() < until) {
            self.take();
            if (is(self.levels[@backingInt(of)], want)) return;
            far.sleepMs(1);
        }
        std.debug.print("deck {t} was not sent the level waited for ({d}); the last: {any}\n", .{ of, want, self.levels[@backingInt(of)] });
        return error.TestUnexpectedResult;
    }

    /// Whether no event but a level's is held for either deck.
    fn quiet(self: *Running) bool {
        self.take();
        for (self.events) |events| if (events.len != 0) return false;
        return true;
    }

    /// What the thread last said of itself. A read is one attempt and gives nothing when it
    /// meets the thread publishing, which on a machine that stalls can be for a while: it
    /// is read until it is whole.
    /// Until the thread has written `id` `frames` frames: a link takes a frame only once the
    /// one written before it has gone out, and a jog's transfers come at the link's own pace
    /// (the firmware's ready line and the driver's hold), not at a far end's word. What the
    /// thread wrote is judged at the run's end, so it must all be written before the case
    /// stops the thread.
    fn written(self: *Running, id: links.Id, frames: u32) !void {
        const until = os.sys.monotonicNs() + 30 * std.time.ns_per_s;
        while (true) {
            const now = (try self.said()).written[@backingInt(id)];
            if (now >= frames) return;
            if (os.sys.monotonicNs() >= until) {
                std.debug.print("{s}: the thread wrote {d} frames of {d}\n", .{ links.of(id).label, now, frames });
                return error.TestUnexpectedResult;
            }
            far.sleepMs(10);
        }
    }

    fn said(self: *Running) !Controls.Said {
        const until = os.sys.monotonicNs() + 15 * std.time.ns_per_s;
        while (os.sys.monotonicNs() < until) {
            var value: Controls.Said = undefined;
            if (self.shared.said.read(&value) != null) return value;
            far.sleepMs(1);
        }
        return error.TestUnexpectedResult;
    }

    /// The thread stopped as the program's stop does it: the owner tells each deck to fade,
    /// and here, with no deck thread, each deck's report says its fade is done.
    fn stop(self: *Running) void {
        for (&self.reports) |*report| report.publish(&reportAt(.done));
        self.controls.stop();
    }

    fn awaitMachine(self: *Running, want: deck.machine.State, within_ms: u64) !void {
        const until = os.sys.monotonicNs() + within_ms * std.time.ns_per_ms;
        while (os.sys.monotonicNs() < until) {
            if ((try self.said()).machine == want) return;
            far.sleepMs(5);
        }
        return error.TestUnexpectedResult;
    }

    fn awaitOutputs(self: *Running, want: deck.threads.Controls.Outputs, within_ms: u64) !void {
        const until = os.sys.monotonicNs() + within_ms * std.time.ns_per_ms;
        while (os.sys.monotonicNs() < until) {
            if ((try self.said()).outputs == want) return;
            far.sleepMs(5);
        }
        return error.TestUnexpectedResult;
    }
};

test "the controls thread: a slider moved at the power controller's far end is where it stands, sent its deck and no other; the outputs come up as soon as the decks are running and silent, and go down at the stop" {
    var running: Running = .{};
    try running.begin();
    // a failure below must not leave the thread running on this case's stack
    var stopped = false;
    errdefer if (!stopped) running.stop();

    // The left slider at its top stop (16,354), the right at rest in its centre (7,678):
    // the left deck sent the whole of its travel, slower; the right 0, the track's own speed
    far.reply(.power, &sliders(16354, 7678));
    try running.awaitLevels(.left, sliderAt, -1_000_000);
    try running.awaitLevels(.right, sliderAt, 0);
    // The left slider to its bottom stop (17): the whole of its travel, faster, to the left
    // deck alone
    far.reply(.power, &sliders(17, 7678));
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
    running.reports[@backingInt(board.Deck.left)].publish(&reportAt(.trying));
    running.reports[@backingInt(board.Deck.right)].publish(&playing);
    far.sleepMs(100);
    try testing.expectEqual(deck.threads.Controls.Outputs.down, (try running.said()).outputs);
    // both running and silent, but neither stream's clock seen taking frames: still down
    var unclocked = reportAt(.running);
    unclocked.clock = .{};
    for (&running.reports) |*report| report.publish(&unclocked);
    far.sleepMs(300);
    try testing.expectEqual(deck.threads.Controls.Outputs.down, (try running.said()).outputs);
    // their clocks taking frames: the outputs asked at the first tick the conditions hold
    // with the mixer's frame gone out, with no wait of a fixed time (the bound here is the
    // test's patience, not the program's)
    for (&running.reports) |*report| report.publish(&reportAt(.running));
    try running.awaitOutputs(.up, 3_000);

    // A stop: the owner tells each deck's thread to fade; with each saying it is done, the
    // outputs are taken down and the thread ends. The right deck's ring is full when the
    // stop comes, as a deck's is whose thread has not turned: it is told all the same, for
    // the fade is told outside the ring
    const full = &running.rings[@backingInt(board.Deck.right)];
    var filled: u32 = 0;
    while (full.push(&.at(os.sys.monotonicNs(), .{ .shift = false }))) filled += 1;
    try testing.expect(filled != 0 and full.len() == engine.command.Ring.capacity);
    for (&running.reports) |*report| report.publish(&reportAt(.done));
    running.stop();
    stopped = true;
    const last = try running.said();
    try testing.expectEqual(deck.threads.Controls.Outputs.down, last.outputs);
    try testing.expectEqual(@as(u32, 0), last.events_dropped);
    // each deck's thread told to fade, the one whose ring was full among them, and no
    // event sent a deck by the stop: the full ring holds what filled it and no more
    for (&running.told) |*told| try testing.expect(told.read().fade and !told.read().start);
    try testing.expectEqual(engine.command.Ring.capacity, full.len());
    running.take();
    for (&running.events) |*events| try testing.expectEqual(@as(u32, 0), events.len);
    // no control here asks the disk thread anything: no row of the map is LOAD yet
    try testing.expectEqual(@as(u32, 0), running.requests.len());
    running.shared.deinit();
    os.sys.close(running.disk_wake);

    // The thread has let go of its links: each can be opened again at once, by a thread
    // it is lent to or, as here, by whoever comes after. (A poll left waiting in the
    // thread's ring keeps a node open past its close, and the driver gives a node to one
    // opener: unless the ring lets go first, this open is refused one run in three.)
    var power = deck.links.Link.init(.power, .read_write);
    try testing.expect(power.open());
    // and the driver holds no release asked: the thread took it back at its stop, and its
    // close left the node to the next opener unheld
    defer power.close();
    try testing.expect(!power.outputsState().?.up);
}

/// A reply of a link with one row's bits set, or none: the power controller's with its
/// switch on, as every reply of it is in these cases.
fn replyWith(link: links.Id, row: ?deck.links.control_map.Row) [links.max_read]u8 {
    var frame: [links.max_read]u8 = @splat(0);
    if (link == .power) {
        frame[links.power_switch_byte] = 1;
        frame[28] = 0x01;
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
fn press(running: *Running, row: deck.links.control_map.Row, seen: *const fn (*Running, board.Deck) bool, of: board.Deck) !void {
    const len = links.of(row.link).read;
    var tries: u32 = 0;
    while (tries < 4) : (tries += 1) {
        const before = try repliesOf(running, row.link);
        far.reply(row.link, replyWith(row.link, null)[0..len]);
        // the reply at rest read; a polled link that already stood at it gives nothing new,
        // so the wait has a limit and is not a failure
        const rest_until = os.sys.monotonicNs() + 2 * std.time.ns_per_s;
        while (os.sys.monotonicNs() < rest_until and try repliesOf(running, row.link) == before) far.sleepMs(2);
        far.reply(row.link, replyWith(row.link, row)[0..len]);
        const until = os.sys.monotonicNs() + 5 * std.time.ns_per_s;
        while (os.sys.monotonicNs() < until) {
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
    while (running.requests.pop(&request)) {
        if (request == .load and request.load.deck == of) return os.sys.taken(running.disk_wake) != 0;
    }
    return false;
}

test "LOAD pressed at its link's far end opens the browser when it is closed, and with it open on a file is a load asked of the disk thread, with its wake: for every row the map binds to it" {
    var bound: u32 = 0;
    for (deck.links.control_map.map) |row| {
        if (row.reads != .control) continue;
        switch (row.reads.control) {
            .load => bound += 1,
            .tempo, .browse, .browse_push, .browse_open, .menu, .shift, .jog_mode, .tempo_reset, .tempo_range, .loop_in, .loop_out, .reloop, .slip, .vinyl_speed, .standby => {},
            .pad_mode, .pad, .four_beat, .call_next, .call_previous, .memory, .delete, .quantize, .reverse, .search_forward, .search_back => {},
        }
    }
    if (bound == 0) {
        std.debug.print("no row of the control map is bound to LOAD yet: it is bound from the sitting's log\n", .{});
        return error.TestUnexpectedResult;
    }

    var running: Running = .{};
    // a page of files for the browser to open on
    var page: deck.disk.browser.View = .{ .generation = 6, .state = .ready, .place = .{ .drive = .usb_1 }, .count = 1 };
    page.rows[0] = .{ .name = .of("tone.wav"), .directory = false, .bytes = 100 };
    running.browser.publish(&page);
    try running.begin();
    defer {
        running.stop();
        running.shared.deinit();
        os.sys.close(running.disk_wake);
    }
    // the browser closed: the first LOAD opens it and asks no load
    for (deck.links.control_map.map) |row| {
        if (row.reads != .control or row.reads.control != .load) continue;
        try press(&running, row, &browserOpened, row.reads.control.load);
        break;
    }
    var request: deck.disk.Request = undefined;
    while (running.requests.pop(&request)) try testing.expect(request != .load);
    for (deck.links.control_map.map) |row| {
        if (row.reads != .control) continue;
        switch (row.reads.control) {
            .load => |of| try press(&running, row, &loadAsked, of),
            .tempo, .browse, .browse_push, .browse_open, .menu, .shift, .jog_mode, .tempo_reset, .tempo_range, .loop_in, .loop_out, .reloop, .slip, .vinyl_speed, .standby => {},
            .pad_mode, .pad, .four_beat, .call_next, .call_previous, .memory, .delete, .quantize, .reverse, .search_forward, .search_back => {},
        }
    }
}

/// A reply of the power controller sent and read by the thread. The frame must differ from
/// the one standing at the far end, which an earlier case may have left there: the driver
/// hands over a polled link's reply when it changes, and once after an open, so a frame
/// the same as the one standing is read or not by whether the thread's open came after
/// it, and the wait below meets that race (one whole run in three).
fn powerRead(running: *Running, frame: []const u8) !void {
    const before = try repliesOf(running, .power);
    far.reply(.power, frame);
    const until = os.sys.monotonicNs() + 15 * std.time.ns_per_s;
    while (os.sys.monotonicNs() < until) {
        if (try repliesOf(running, .power) != before) return;
        far.sleepMs(2);
    }
    return error.TestUnexpectedResult;
}

test "the standby key (REC) at the power controller's far end: alone it does nothing; with a deck's SHIFT held, standby is asked of the supervisor, and the machine runs on until its stop" {
    var running: Running = .{};
    try running.begin();
    defer {
        running.stop();
        running.shared.deinit();
        os.sys.close(running.disk_wake);
    }
    for (&running.reports) |*report| report.publish(&reportAt(.running));
    try running.awaitMachine(.running, 20_000);
    const key = try rowOf(.standby);
    const shift = try rowOf(.{ .shift = .left });
    const len = links.of(.power).read;
    // the key alone, pressed and let go: nothing asked
    try powerRead(&running, replyWith(.power, null)[0..len]);
    try powerRead(&running, replyWith(.power, key)[0..len]);
    try powerRead(&running, replyWith(.power, null)[0..len]);
    try testing.expect(!(try running.said()).standby_asked);
    // SHIFT down, then the key with it
    var held = replyWith(.power, shift);
    try powerRead(&running, held[0..len]);
    held[key.offset] |= key.field.bits;
    links.stamp(held[0..len]);
    try powerRead(&running, held[0..len]);
    const until = os.sys.monotonicNs() + 2_000 * std.time.ns_per_ms;
    while (!(try running.said()).standby_asked) {
        if (os.sys.monotonicNs() > until) return error.TestUnexpectedResult;
        far.sleepMs(2);
    }
    // the test has no supervisor: the machine runs on, its outputs up
    try testing.expectEqual(deck.machine.State.running, (try running.said()).machine);
    // SHIFT is not left held at the far end for the cases after
    try powerRead(&running, replyWith(.power, null)[0..len]);
}

test "each jog is written its deck's display: the left, holding a track, the records of a load and then its status; the right, empty, the status of no track" {
    var running: Running = .{};
    // the left deck holds a track before the thread starts: 90 s long, playing at 2 s, its
    // tempo +0.25%; the right deck has published nothing. Playing, so that its lights stand
    // still: a stopped deck's blink in a frame cannot be told from here
    const load: deck.arena.Loaded = .{ .lane = 0, .load = 5 };
    var held = reportAt(.running);
    held.view.of = load;
    held.view.frames = 90 * deck.config.arena.rate;
    held.view.at = .{ .frame = 2 * deck.config.arena.rate };
    held.view.tempo = 25_000;
    held.view.transport = .playing;
    running.reports[@backingInt(board.Deck.left)].publish(&held);
    try running.begin();
    defer {
        running.stop();
        running.shared.deinit();
        os.sys.close(running.disk_wake);
    }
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
    var shown: deck.links.jog_display.View = .{ .tempo = 250, .track = .{ .loaded = .{
        .id = @bitCast(load),
        .transport = .playing,
        .playhead = 2000,
        .length = 90_000,
        .cue = 0,
    } } };
    var sender: deck.links.jog_display.Sender = .{};
    var buf: [links.of(.jog_l).write]u8 = undefined;
    for (0..frames) |k| {
        // no overview is published: no strip
        const record = sender.next(shown, .{});
        try testing.expectEqual(@as(u16, @intCast(k)), record.number);
        deck.links.jog_display.frame(record, .left, mode, playing_lights, false, &buf);
        far.sent(.jog_l, &buf);
    }
    shown = .{};
    deck.links.jog_display.frame(.{ .number = 0, .held = false, .body = .{ .status = shown } }, .right, mode, deck.control.jog_view.lightsAt(&.{}, 0), false, &buf);
    far.sent(.jog_r, &buf);
}

test "a deck whose track's marks hold a grid has its jog written its tempo, the grid's where the deck is heard; marks of another load are no tempo" {
    var running: Running = .{};
    // both decks hold a track and play, so that their lights stand still. The left's lane has
    // published its track's marks, a grid of 128 beats a minute; the right's lane still holds
    // the marks of the load before, whose grid is not this track's
    const left: deck.arena.Loaded = .{ .lane = deck.disk.lane.of(.left), .load = 7 };
    const right: deck.arena.Loaded = .{ .lane = deck.disk.lane.of(.right), .load = 8 };
    const before: deck.arena.Loaded = .{ .lane = deck.disk.lane.of(.right), .load = 3 };
    for ([_]deck.arena.Loaded{ left, right }, [_]board.Deck{ .left, .right }) |load, which| {
        var held = reportAt(.running);
        held.view.of = load;
        held.view.frames = 60 * deck.config.arena.rate;
        held.view.transport = .playing;
        running.reports[@backingInt(which)].publish(&held);
    }
    const tempo = deck.core.units.beatFramesFromMicroBpm(deck.config.arena.rate, 128_000_000);
    running.marks[left.lane].publish(&.{ .of = left, .marks = .{ .grid = .{ .tempo = tempo } } });
    running.marks[right.lane].publish(&.{ .of = before, .marks = .{ .grid = .{ .tempo = tempo } } });
    try running.begin();
    defer {
        running.stop();
        running.shared.deinit();
        os.sys.close(running.disk_wake);
    }
    const frames = 9;
    try running.written(.jog_l, frames);
    try running.written(.jog_r, frames);
    // the left jog's every status says 128.00 beats a minute; the right's says none
    const jd = deck.links.jog_display;
    const mode = (deck.control.step.State{}).jog_display;
    var buf: [links.of(.jog_l).write]u8 = undefined;
    inline for (.{ .{ left, board.Deck.left, links.Id.jog_l, @as(?u16, 12_800) }, .{ right, board.Deck.right, links.Id.jog_r, @as(?u16, null) } }) |one| {
        const shown: jd.View = .{ .track = .{ .loaded = .{ .id = @bitCast(one[0]), .transport = .playing, .playhead = 0, .length = 60_000, .cue = 0, .bpm = one[3] } } };
        var sender: jd.Sender = .{};
        for (0..frames) |_| {
            jd.frame(sender.next(shown, .{}), one[1], mode, playing_lights, false, &buf);
            far.sent(one[2], &buf);
        }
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
    for ([_]deck.arena.Loaded{ left, right }, [_]board.Deck{ .left, .right }) |load, which| {
        var held = reportAt(.running);
        held.view.of = load;
        held.view.frames = 60 * deck.config.arena.rate;
        held.view.transport = .playing;
        running.reports[@backingInt(which)].publish(&held);
    }
    var said: engine.report.Points = .{ .of = left };
    said.hot[1] = 12 * deck.config.arena.rate;
    said.hot[7] = 45 * deck.config.arena.rate + deck.config.arena.rate / 2;
    running.points[@backingInt(board.Deck.left)].publish(&said);
    said.of = before;
    running.points[@backingInt(board.Deck.right)].publish(&said);
    try running.begin();
    defer {
        running.stop();
        running.shared.deinit();
        os.sys.close(running.disk_wake);
    }
    // the load's five records, then two rounds: each round's last record is the list
    const frames = 13;
    try running.written(.jog_l, frames);
    try running.written(.jog_r, frames);
    const jd = deck.links.jog_display;
    const mode = (deck.control.step.State{}).jog_display;
    var at: jd.HotCues = @splat(null);
    at[1] = 12_000;
    at[7] = 45_500;
    var buf: [links.of(.jog_l).write]u8 = undefined;
    inline for (.{ .{ left, board.Deck.left, links.Id.jog_l, @as(?jd.Sender.Hot, .{ .of = @bitCast(left), .at = at }) }, .{ right, board.Deck.right, links.Id.jog_r, @as(?jd.Sender.Hot, null) } }) |one| {
        const shown: jd.View = .{ .track = .{ .loaded = .{ .id = @bitCast(one[0]), .transport = .playing, .playhead = 0, .length = 60_000, .cue = 0 } } };
        var sender: jd.Sender = .{};
        var lists: u32 = 0;
        for (0..frames) |_| {
            const record = sender.next(shown, .{ .hot_cues = one[3] });
            switch (record.body) {
                .hot_cues => |list| if (list) |l| {
                    lists += 1;
                    try testing.expectEqual(jd.HotList{ .whole = 60_000, .at = if (one[3]) |h| h.at else @splat(null) }, l);
                },
                else => {},
            }
            jd.frame(record, one[1], mode, playing_lights, false, &buf);
            far.sent(one[2], &buf);
        }
        try testing.expectEqual(@as(u32, 2), lists);
    }
}

test "a deck whose track's overview is whole has its jog sent the strip made of it, fragment by fragment between the statuses" {
    var running: Running = .{};
    // the left deck holds a track, and its lane's overview is whole before the thread starts:
    // a rising line of peaks
    const load: deck.arena.Loaded = .{ .lane = 0, .load = 6 };
    var held = reportAt(.running);
    held.view.of = load;
    held.view.frames = 60 * deck.config.arena.rate;
    // playing, so that its lights stand still
    held.view.transport = .playing;
    running.reports[@backingInt(board.Deck.left)].publish(&held);
    const Overview = deck.waveform.overview.Overview;
    var overview: Overview = .{ .of = load, .filled = deck.waveform.overview.columns };
    for (&overview.columns, 0..) |*c, i| c.peak = @intCast(i * 255 / (deck.waveform.overview.columns - 1));
    running.overviews[deck.disk.lane.of(.left)].publish(&overview);
    try running.begin();
    defer {
        running.stop();
        running.shared.deinit();
        os.sys.close(running.disk_wake);
    }
    // the load's records, the first round, and the strip's 73 fragments three a round: about
    // 105 frames, each taken out by a transfer; all of them written before the case ends
    const jd = deck.links.jog_display;
    const mode = (deck.control.step.State{}).jog_display;
    const shown: jd.View = .{ .track = .{ .loaded = .{ .id = @bitCast(load), .transport = .playing, .playhead = 0, .length = 60_000, .cue = 0 } } };
    var strip: jd.Strip = undefined;
    try testing.expect(deck.control.jog_view.stripOf(&overview, &strip));
    var sender: jd.Sender = .{};
    var buf: [links.of(.jog_l).write]u8 = undefined;
    var k: u16 = 0;
    var fragments: u32 = 0;
    while (fragments < jd.strip_fragments) : (k += 1) {
        const record = sender.next(shown, .{ .strip = &strip });
        if (record.body == .strip) fragments += 1;
        jd.frame(record, .left, mode, playing_lights, false, &buf);
        far.sent(.jog_l, &buf);
    }
    try running.written(.jog_l, k);
}

test "a deck whose loaded file holds a picture of the jog's form has its jog sent it as artwork, after the load's records, between the statuses" {
    var running: Running = .{};
    // the left deck holds a track, and its lane's slot holds the picture found in its file:
    // the head of a baseline JPEG of 240 x 240, YCbCr 4:2:0, then a few bytes of scan and its
    // end. The jog never decodes it; what is judged is that its bytes are what was sent
    const load: deck.arena.Loaded = .{ .lane = 0, .load = 7 };
    var held = reportAt(.running);
    held.view.of = load;
    held.view.frames = 30 * deck.config.arena.rate;
    // playing, so that its lights stand still
    held.view.transport = .playing;
    running.reports[@backingInt(board.Deck.left)].publish(&held);
    const head = [_]u8{
        0xff, 0xd8, 0xff, 0xc0, 0x00, 17, 8, 0x00, 240,  0x00, 240,  3, 1,    0x22, 0,    2,    0x11, 1,    3,    0x11, 1,
        0xff, 0xda, 0x00, 0x0c, 3,    1,  0, 2,    0x11, 3,    0x11, 0, 0x3f, 0,    0x12, 0x34, 0x56, 0xff, 0xd9,
    };
    var slot: deck.disk.lane.Artwork = .{ .of = load, .len = head.len };
    @memcpy(slot.bytes[0..head.len], &head);
    running.artworks[deck.disk.lane.of(.left)].publish(&slot);
    try running.begin();
    defer {
        running.stop();
        running.shared.deinit();
        os.sys.close(running.disk_wake);
    }
    // the records the sender gives with that picture, the first taken (its number 1), up to
    // and with its one fragment, in the default mode
    const jd = deck.links.jog_display;
    const shown: jd.View = .{ .track = .{ .loaded = .{ .id = @bitCast(load), .transport = .playing, .playhead = 0, .length = 30_000, .cue = 0 } } };
    const picture: jd.Picture = .{ .of = @bitCast(load), .serial = 1, .jpeg = &head };
    try testing.expect(jd.pictureFits(picture.jpeg));
    var sender: jd.Sender = .{};
    var buf: [links.of(.jog_l).write]u8 = undefined;
    var k: u16 = 0;
    while (true) : (k += 1) {
        const record = sender.next(shown, .{ .picture = picture });
        jd.frame(record, .left, .simple, playing_lights, false, &buf);
        far.sent(.jog_l, &buf);
        if (record.body == .artwork) break;
    }
    try running.written(.jog_l, k + 1);
}

test "the right jog's device removed while its display's frame waits to go out, and added again: the thread opens its node again, write-only, and writes it its display; the node's reader stays free for the deck" {
    var running: Running = .{};
    try running.begin();
    defer {
        running.stop();
        running.shared.deinit();
        os.sys.close(running.disk_wake);
    }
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
    var reads = deck.links.Link.init(.jog_r, .read_write);
    try testing.expect(reads.open());
    reads.close();
}

test "a jog read by its deck while the controls thread writes it its display: the deck's open beside the thread's, each reply read through the jog's own table, the display written all the while" {
    var running: Running = .{};
    try running.begin();
    defer {
        running.stop();
        running.shared.deinit();
        os.sys.close(running.disk_wake);
    }
    const jog_l = @backingInt(links.Id.jog_l);
    // the deck's open: the node's one reader, beside the thread's write-only open
    var reads = deck.links.Link.init(.jog_l, .read_write);
    try testing.expect(reads.open());
    defer reads.close();
    // a platter turned at the record's own speed, then backwards, then through the wrap,
    // touched and let go, each reply at the far end; what the deck reads is that platter
    var platter: jog_far.Platter = .{ .count = 0xfff0 };
    const moves = [_]struct { counts: i32, speed: jog_far.Speed, touched: bool }{
        .{ .counts = 4, .speed = 1000, .touched = true },
        .{ .counts = 4, .speed = 1000, .touched = true },
        .{ .counts = 12, .speed = 2000, .touched = true },
        .{ .counts = -3, .speed = -500, .touched = true },
        .{ .counts = 0, .speed = 0, .touched = false },
    };
    const written_before = (try running.said()).written[jog_l];
    for (moves) |m| {
        if (m.speed == 0) platter.rest() else platter.turn(m.counts, m.speed);
        platter.touched = m.touched;
        platter.send(.jog_l);
        const want = deck.jog.reply.read(&platter.bytes());
        // the replies before it, the one an earlier case left among them, are passed over
        const until = os.sys.monotonicNs() + 15 * std.time.ns_per_s;
        while (true) {
            if (os.sys.monotonicNs() >= until) return error.TestUnexpectedResult;
            switch (reads.next()) {
                .record => |r| switch (r) {
                    .frame => |frame| if (std.meta.eql(deck.jog.reply.read(frame.bytes[0..deck.jog.reply.len]), want)) break,
                    .state => {},
                },
                .skipped => {},
                .nothing => far.sleepMs(1),
                .gone => return error.TestUnexpectedResult,
            }
        }
    }
    // through the wrap: 0xfff0 + 4 + 4 + 12 - 3
    try testing.expectEqual(@as(u16, 0x0001), platter.count);
    // the thread wrote the display while the deck read: each reply was a transfer, which
    // took a frame out and made room for the next
    try testing.expect((try running.said()).written[jog_l] > written_before);
    try testing.expectEqual(@as(u32, 0), (try running.said()).replies[jog_l]);
}

/// The power controller's reply with the left deck's VINYL SPEED ADJUST at `reading`, its
/// switch on, the rest at 0.
fn knobReply(reading: u16) [links.of(.power).read]u8 {
    var frame: [links.of(.power).read]u8 = @splat(0);
    std.mem.writeInt(u16, frame[0..2], reading, .big);
    frame[links.power_switch_byte] = 1;
    // the controller's 01 00 at bytes 28 and 29, as every reply of its carries
    frame[28] = 0x01;
    links.stamp(&frame);
    return frame;
}

/// The touch controller's raw X and Y for a pixel of the panel: the measured line run
/// backwards. Held to what the pixel is: the line forwards gives it back.
fn rawOf(x: i32, y: i32) struct { u16, u16 } {
    const t = deck.config.touch;
    const raw_x: u16 = @intFromFloat(@round((@as(f32, @floatFromInt(x)) - t.x_at_zero) / t.x_per_raw));
    const raw_y: u16 = @intFromFloat(@round((@as(f32, @floatFromInt(y)) - t.y_at_zero) / t.y_per_raw));
    return .{ raw_x, raw_y };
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
    while (running.requests.pop(&request)) {
        if (request != .load or request.load.deck != of) continue;
        const choice = request.load.choice;
        return choice.generation == 17 and choice.row == 2 and os.sys.taken(running.disk_wake) != 0;
    }
    return false;
}

fn awaitSelection(running: *Running, row: u8) !void {
    const until = os.sys.monotonicNs() + 5 * std.time.ns_per_s;
    while (os.sys.monotonicNs() < until) {
        if ((try running.said()).browser) |browser| {
            if (browser.generation == 17 and browser.selected == row) return;
        }
        far.sleepMs(2);
    }
    return error.TestUnexpectedResult;
}

test "MENU and BROWSE at the mixer open their screens; selector and pressure-bearing touch select the file that LOAD asks for" {
    var running: Running = .{};
    var page: deck.disk.browser.View = .{ .generation = 17, .state = .ready, .place = .peer, .count = 3 };
    for (page.rows[0..page.count]) |*row| row.* = .{ .name = .of("track.wav"), .directory = false, .bytes = 100 };
    running.browser.publish(&page);
    try running.begin();
    defer {
        far.touchUp();
        running.stop();
        running.shared.deinit();
        os.sys.close(running.disk_wake);
    }
    for (deck.links.control_map.map) |row| {
        if (row.reads == .control and row.reads.control == .menu) try press(&running, row, &menuOpened, .left);
    }
    for (deck.links.control_map.map) |row| {
        if (row.reads == .control and row.reads.control == .browse_open) try press(&running, row, &browserOpened, .left);
    }
    try awaitSelection(&running, 0);
    // The rotary selector's count, big endian, increases by one clockwise.
    var mixer: [links.of(.mixer).read]u8 = @splat(0);
    std.mem.writeInt(u16, mixer[20..22], 1, .big);
    links.stamp(&mixer);
    far.reply(.mixer, &mixer);
    try awaitSelection(&running, 1);
    try testing.expect((try running.said()).touch);
    const target = deck.scene.targets.browserRow(2);
    const raw = rawOf(target.x + @as(i32, target.w / 2), target.y + @as(i32, target.h / 2));
    far.touch(raw[0], raw[1], 300);
    try awaitSelection(&running, 2);
    far.touchUp();
    // Keep the selector's count at one while pressing LOAD: a button must not
    // fabricate a reverse turn of the independent counter.
    mixer[17] = 0x10;
    links.stamp(&mixer);
    far.reply(.mixer, &mixer);
    const until = os.sys.monotonicNs() + 5 * std.time.ns_per_s;
    while (!selectedLoadAsked(&running, .left)) {
        if (os.sys.monotonicNs() >= until) return error.TestUnexpectedResult;
        far.sleepMs(2);
    }
}

test "the left deck's knob turned at the power controller's far end shows its overlay; a touch on its lock at the touch controller locks it" {
    const targets = deck.scene.targets;
    var running: Running = .{};
    try running.begin();
    defer {
        running.stop();
        running.shared.deinit();
        os.sys.close(running.disk_wake);
    }
    // the knob at 1, and turned to 512: the overlay up. Neither is the frame an earlier case
    // may leave standing (`powerRead`)
    try powerRead(&running, &knobReply(1));
    try powerRead(&running, &knobReply(512));
    const until = os.sys.monotonicNs() + 15 * std.time.ns_per_s;
    while ((try running.said()).overlays[0].overlay.adjusted_ns == 0) {
        if (os.sys.monotonicNs() >= until) return error.TestUnexpectedResult;
        far.sleepMs(2);
    }
    try testing.expectEqual(deck.core.control.vinyl.Knob.brake, (try running.said()).overlays[0].knob);
    // the emulator's machine has the touch controller: the thread says its device is open
    try testing.expect((try running.said()).touch);

    const lock = targets.box(.left, .lock);
    const cx = lock.x + @as(i32, lock.w / 2);
    const cy = lock.y + @as(i32, lock.h / 2);
    const raw = rawOf(cx, cy);
    try testing.expectEqual(deck.links.touch.Point{ .x = cx, .y = cy }, deck.links.touch.calibrate(raw[0], raw[1]));
    // The panel whole when the finger goes down: a pop's time after the last turn, well
    // before it hides. A machine slowed past that by its host is turned once more first
    var times = (try running.said()).overlays[0].overlay;
    if (os.sys.monotonicNs() + 500 * std.time.ns_per_ms > times.adjusted_ns + deck.scene.overlay_times.hide_ns) {
        // past the knob's dead band: a change
        try powerRead(&running, &knobReply(512 + deck.config.control.knob_dead_band + 1));
        while ((try running.said()).overlays[0].overlay.adjusted_ns == times.adjusted_ns) far.sleepMs(2);
        times = (try running.said()).overlays[0].overlay;
    }
    while (os.sys.monotonicNs() < times.adjusted_ns + deck.scene.overlay_times.pop_ns) far.sleepMs(2);
    far.touch(raw[0], raw[1], 300);
    const press_until = os.sys.monotonicNs() + 5 * std.time.ns_per_s;
    while (os.sys.monotonicNs() < press_until and !(try running.said()).overlays[0].vinyl.locked) far.sleepMs(5);
    far.touchUp();
    if (!(try running.said()).overlays[0].vinyl.locked) {
        std.debug.print("a touch at the left deck's lock did not lock it\n", .{});
        return error.TestUnexpectedResult;
    }
    try testing.expect(!(try running.said()).overlays[1].vinyl.locked);
}

/// The power controller's reply with the left deck's SHIFT, JOG MODE and TEMPO RESET as
/// given, its VINYL SPEED ADJUST at `knob`, its switch on, the rest at 0. Each key's place
/// is the map's own row for it, found by the control it reads.
fn leftKeys(shift: bool, jog_mode: bool, tempo_reset: bool, knob: u16) [links.of(.power).read]u8 {
    var frame: [links.of(.power).read]u8 = @splat(0);
    std.mem.writeInt(u16, frame[0..2], knob, .big);
    for (deck.links.control_map.map) |row| {
        if (row.link != .power or row.reads != .control) continue;
        const down = switch (row.reads.control) {
            .shift => |of| of == .left and shift,
            .jog_mode => |of| of == .left and jog_mode,
            .tempo_reset => |of| of == .left and tempo_reset,
            else => false,
        };
        if (down) frame[row.offset] |= row.field.bits;
    }
    frame[links.power_switch_byte] = 1;
    // the controller's 01 00 at bytes 28 and 29, as every reply of its carries
    frame[28] = 0x01;
    links.stamp(&frame);
    return frame;
}

test "at the power controller's far end: JOG MODE held, the left knob turned past the lift sends that deck the lift; SHIFT held, TEMPO RESET pressed is a reset on that deck's ring after SHIFT down" {
    var running: Running = .{};
    try running.begin();
    defer {
        running.controls.stop();
        running.shared.deinit();
        os.sys.close(running.disk_wake);
    }
    const lift = (deck.core.control.vinyl.Times{}).lift_ms;
    // JOG MODE held, the knob well above the lift's value on the lift's line, then below it:
    // caught on the way down, and the lift is where the knob stands
    try powerRead(&running, &leftKeys(false, true, false, 600));
    try powerRead(&running, &leftKeys(false, true, false, 100));
    const want = deck.core.control.catchup.value(deck.control.deck_controls.knob_line, deck.core.control.Vinyl.curve(.lift), 100);
    try testing.expect(want < lift);
    try running.awaitLevels(.left, liftAt, @intCast(want));
    // the right deck was sent no lift: its own stands
    try testing.expectEqual(@as(?u16, null), running.levels[1].lift_ms);

    // JOG MODE let go; SHIFT held, then TEMPO RESET pressed with it
    try powerRead(&running, &leftKeys(true, false, false, 100));
    try powerRead(&running, &leftKeys(true, false, true, 100));
    try testing.expectEqual(engine.Command.tempo_reset, try nextEvent(&running, .left));
    try testing.expectEqual(@as(?bool, true), running.levels[0].shift);
    try testing.expectEqual(@as(u32, 0), running.events[1].len);
    // every key let go before the case ends: the reply stands at the far end for the cases
    // after it, and SHIFT left down there would have the left jog scrub where they hold it
    try powerRead(&running, &leftKeys(false, false, false, 100));
}

/// The map's row for a control.
fn rowOf(control: deck.links.control_map.Control) !deck.links.control_map.Row {
    for (deck.links.control_map.map) |row| {
        if (row.reads == .control and std.meta.eql(row.reads.control, control)) return row;
    }
    return error.TestUnexpectedResult;
}

/// The power controller's reply with one control's key down and nothing else, sent and read
/// by the thread; with none, the reply at rest.
fn powerKey(running: *Running, control: ?deck.links.control_map.Control) !void {
    const row = if (control) |c| try rowOf(c) else null;
    try powerRead(running, replyWith(.power, row)[0..links.of(.power).read]);
}

/// Whether a deck was sent an event that is no level's.
fn eventSent(running: *Running, of: board.Deck) bool {
    running.take();
    return running.events[@backingInt(of)].len != 0;
}

/// The next event a deck was sent that is no level's, waited for.
fn nextEvent(running: *Running, of: board.Deck) !engine.Command {
    const until = os.sys.monotonicNs() + 15 * std.time.ns_per_s;
    while (os.sys.monotonicNs() < until) {
        running.take();
        if (running.events[@backingInt(of)].first()) |command| return command;
        far.sleepMs(2);
    }
    std.debug.print("no event came on the {t} deck's ring\n", .{of});
    return error.TestUnexpectedResult;
}

test "at the power controller's far end: a pad going down and coming up are each its deck's event by its number, and a pad mode key its mode's; the right deck's pad is the right deck's" {
    var running: Running = .{};
    try running.begin();
    defer {
        running.stop();
        running.shared.deinit();
        os.sys.close(running.disk_wake);
    }
    // the left deck's pad 1, pressed as a change (`press`): a hot cue at a start, with no
    // SHIFT; let go, its let-go
    try press(&running, try rowOf(.{ .pad = .{ .deck = .left, .n = 0 } }), &eventSent, .left);
    try testing.expectEqual(engine.Command{ .pad = 0 }, try nextEvent(&running, .left));
    try powerKey(&running, null);
    try testing.expectEqual(engine.Command{ .pad_up = 0 }, try nextEvent(&running, .left));
    // the right deck's pad 8: the left's byte plus 12, its top bit
    try powerKey(&running, .{ .pad = .{ .deck = .right, .n = 7 } });
    try testing.expectEqual(engine.Command{ .pad = 7 }, try nextEvent(&running, .right));
    try powerKey(&running, null);
    try testing.expectEqual(engine.Command{ .pad_up = 7 }, try nextEvent(&running, .right));

    // BEAT LOOP pressed and let go, then the left deck's pad 3: a loop of one beat, and no
    // let-go after it
    try powerKey(&running, .{ .pad_mode = .{ .deck = .left, .key = .beat_loop } });
    try testing.expectEqual(engine.Command{ .pad_mode = .beat_loop }, try nextEvent(&running, .left));
    try powerKey(&running, null);
    try powerKey(&running, .{ .pad = .{ .deck = .left, .n = 2 } });
    try testing.expectEqual(engine.Command{ .pad = 2 }, try nextEvent(&running, .left));
    try powerKey(&running, null);
    try testing.expectEqual(engine.Command{ .pad_up = 2 }, try nextEvent(&running, .left));
    // BEAT JUMP's key: its mode's event
    try powerKey(&running, .{ .pad_mode = .{ .deck = .left, .key = .beat_jump } });
    try testing.expectEqual(engine.Command{ .pad_mode = .beat_jump }, try nextEvent(&running, .left));
    try powerKey(&running, null);
    // the right deck's pads are hot cues still, and the left deck's ring holds nothing more
    try powerKey(&running, .{ .pad = .{ .deck = .right, .n = 0 } });
    try testing.expectEqual(engine.Command{ .pad = 0 }, try nextEvent(&running, .right));
    try powerKey(&running, null);
    try testing.expectEqual(engine.Command{ .pad_up = 0 }, try nextEvent(&running, .right));
    running.take();
    try testing.expectEqual(@as(u32, 0), running.events[@backingInt(board.Deck.left)].len);
}

test "at the power controller's far end: 4 BEAT, LOOP IN and LOOP OUT are each its event going down and its let-go coming up, and no hold's time sends more; REV and each SEARCH key its event going down and its let-go coming up; RELOOP/EXIT, CALL, MEMORY and DELETE each its event" {
    var running: Running = .{};
    try running.begin();
    defer {
        running.stop();
        running.shared.deinit();
        os.sys.close(running.disk_wake);
    }
    // 4 BEAT pressed as a change (`press`) and let go: its two events, and nothing between
    // them however long it is down, for the hold is the deck's to time
    try press(&running, try rowOf(.{ .four_beat = .left }), &eventSent, .left);
    try testing.expectEqual(engine.Command.four_beat, try nextEvent(&running, .left));
    try powerKey(&running, null);
    try testing.expectEqual(engine.Command.four_beat_up, try nextEvent(&running, .left));
    // LOOP IN down and up: its two
    try powerKey(&running, .{ .loop_in = .left });
    try testing.expectEqual(engine.Command.loop_in, try nextEvent(&running, .left));
    try powerKey(&running, null);
    try testing.expectEqual(engine.Command.loop_in_up, try nextEvent(&running, .left));
    // LOOP OUT, RELOOP/EXIT, CALL next and previous, MEMORY, DELETE, REV and SEARCH, on the right deck:
    // bits of bytes 20 and 21
    const keys = [_]struct { deck.links.control_map.Control, engine.Command }{
        .{ .{ .loop_out = .right }, .loop_out },
        .{ .{ .reloop = .right }, .reloop },
        .{ .{ .call_next = .right }, .{ .loop_call = .next } },
        .{ .{ .call_previous = .right }, .{ .loop_call = .previous } },
        .{ .{ .memory = .right }, .loop_store },
        .{ .{ .delete = .right }, .loop_delete },
        .{ .{ .reverse = .right }, .reverse },
        .{ .{ .search_forward = .right }, .{ .search = .forward } },
        .{ .{ .search_back = .right }, .{ .search = .back } },
    };
    for (keys) |key| {
        try powerKey(&running, key[0]);
        try testing.expectEqual(key[1], try nextEvent(&running, .right));
        try powerKey(&running, null);
        // LOOP OUT is held by its deck: its let-go is an event too
        if (key[1] == .loop_out) try testing.expectEqual(engine.Command.loop_out_up, try nextEvent(&running, .right));
        // REV's let-go ends a censor: the deck's to read, sent whatever the press was
        if (key[1] == .reverse) try testing.expectEqual(engine.Command.reverse_up, try nextEvent(&running, .right));
        // a SEARCH key's let-go is what makes its tap
        if (key[1] == .search) try testing.expectEqual(engine.Command{ .search_up = key[1].search }, try nextEvent(&running, .right));
    }
    // nothing else reached either ring
    try testing.expect(running.quiet());
}

test "at the power controller's far end: SLIP is its deck's event alone; once the deck reports it on, its jog is written it; SLIP LOOP's key is its mode's event, and a pad after it the pad's own, down and up" {
    var running: Running = .{};
    try running.begin();
    defer {
        running.stop();
        running.shared.deinit();
        os.sys.close(running.disk_wake);
    }
    // the left deck's SLIP, pressed as a change (`press`): its event, the deck's own to turn
    // over; the deck's report then says it on
    try press(&running, try rowOf(.{ .slip = .left }), &eventSent, .left);
    try testing.expectEqual(engine.Command.slip, try nextEvent(&running, .left));
    running.reports[@backingInt(board.Deck.left)].publish(&reportWith(true, true));
    try powerKey(&running, null);
    // SLIP LOOP pressed and let go, then the left deck's pad 3: a slip loop of one beat; let
    // go, its let-go, by the same beats
    try powerKey(&running, .{ .pad_mode = .{ .deck = .left, .key = .slip_loop } });
    try testing.expectEqual(engine.Command{ .pad_mode = .slip_loop }, try nextEvent(&running, .left));
    try powerKey(&running, null);
    try powerKey(&running, .{ .pad = .{ .deck = .left, .n = 2 } });
    try testing.expectEqual(engine.Command{ .pad = 2 }, try nextEvent(&running, .left));
    try powerKey(&running, null);
    try testing.expectEqual(engine.Command{ .pad_up = 2 }, try nextEvent(&running, .left));
    // the right deck was sent nothing
    try testing.expect(running.quiet());
    // the left jog's display is written SLIP on. The deck's report is of no track, so each
    // frame is the status of no track, its record's number the count of frames written
    // before it on the link this thread opened. The report was published once, above, and
    // nothing writes it again, so no read of it after that is torn: every tick that began
    // after the publish read SLIP on before it wrote. A tick under way at the publish may
    // have read the report before it; two ticks' frames on from the count read now, every
    // frame is of a later tick
    const from = (try running.said()).written[@backingInt(links.Id.jog_l)] + 2 * deck.config.control.jog_frames_a_tick;
    try running.written(.jog_l, from);
    const frames = 3;
    try running.written(.jog_l, from + frames);
    const mode = (deck.control.step.State{}).jog_display;
    var buf: [links.of(.jog_l).write]u8 = undefined;
    for (0..frames) |k| {
        deck.links.jog_display.frame(.{ .number = @intCast(from + k), .held = false, .body = .{ .status = .{} } }, .left, mode, deck.control.jog_view.lightsAt(&.{}, 0), true, &buf);
        far.sent(.jog_l, &buf);
    }
}

test "at the power controller's far end: TEMPO RANGE is its deck's event alone; once the deck reports its next range it is kept on a drive, and its jog is written it" {
    var running: Running = .{};
    try running.begin();
    defer {
        running.stop();
        running.shared.deinit();
        os.sys.close(running.disk_wake);
    }
    // the right deck's TEMPO RANGE, pressed as a change (`press`): its event, the range the
    // deck's own to change; let go, nothing
    try press(&running, try rowOf(.{ .tempo_range = .right }), &eventSent, .right);
    try testing.expectEqual(engine.Command.tempo_range, try nextEvent(&running, .right));
    try powerKey(&running, null);
    // the deck's report then says the next range, the widest
    const tempo = deck.core.control.tempo;
    var report = reportAt(.trying);
    report.view.range = tempo.next(tempo.range_default);
    try testing.expectEqual(@as(u32, 500_000), tempo.ranges_ppm[report.view.range]);
    running.reports[@backingInt(board.Deck.right)].publish(&report);
    // the left deck was sent nothing, and the right nothing more
    try testing.expect(running.quiet());
    // a hand's change, published for the disk thread as the deck reports it: the right
    // deck's range the widest, the left's as it began
    const kept_until = os.sys.monotonicNs() + 15 * std.time.ns_per_s;
    while (true) {
        var kept: deck.disk.preferences.Preferences = undefined;
        if (running.shared.preferences.read(&kept) != null and std.mem.eql(u8, &kept.tempo_range, &.{ tempo.range_default, report.view.range })) break;
        if (os.sys.monotonicNs() >= kept_until) return error.TestUnexpectedResult;
        far.sleepMs(2);
    }
    // the right jog's display is written WIDE, two ticks' frames on from the count read
    // now, as SLIP's case waits: every frame from there is of a tick that read the report
    const from = (try running.said()).written[@backingInt(links.Id.jog_r)] + 2 * deck.config.control.jog_frames_a_tick;
    try running.written(.jog_r, from);
    const frames = 3;
    try running.written(.jog_r, from + frames);
    const mode = (deck.control.step.State{}).jog_display;
    var buf: [links.of(.jog_r).write]u8 = undefined;
    for (0..frames) |k| {
        deck.links.jog_display.frame(.{ .number = @intCast(from + k), .held = false, .body = .{ .status = .{ .range = .wide } } }, .right, mode, deck.control.jog_view.lightsAt(&.{}, 0), false, &buf);
        far.sent(.jog_r, &buf);
    }
}

/// A report of a deck with no device yet, its SLIP and QUANTIZE as given: what the deck's
/// thread would say after the key's event.
fn reportWith(slip: bool, quantize: bool) engine.Report {
    var report = reportAt(.trying);
    report.view.slip_on = slip;
    report.view.quantize = quantize;
    return report;
}

test "QUANTIZE at the mixer's far end is both decks' event; what the decks then report is kept on a drive; pressed again, back" {
    var running: Running = .{};
    try running.begin();
    defer {
        running.stop();
        running.shared.deinit();
        os.sys.close(running.disk_wake);
    }
    const row = try rowOf(.quantize);
    try press(&running, row, &eventSent, .left);
    for (std.enums.values(board.Deck)) |of| try testing.expectEqual(engine.Command.quantize, try nextEvent(&running, of));
    // the decks turn theirs over and report it off: a hand's change, published for the disk
    // thread, off
    for (&running.reports) |*report| report.publish(&reportWith(false, false));
    const kept_until = os.sys.monotonicNs() + 15 * std.time.ns_per_s;
    while (true) {
        var kept: deck.disk.preferences.Preferences = undefined;
        if (running.shared.preferences.read(&kept) != null and !kept.quantize) break;
        if (os.sys.monotonicNs() >= kept_until) return error.TestUnexpectedResult;
        far.sleepMs(2);
    }
    // then on again, kept the same
    try press(&running, row, &eventSent, .left);
    for (std.enums.values(board.Deck)) |of| try testing.expectEqual(engine.Command.quantize, try nextEvent(&running, of));
    for (&running.reports) |*report| report.publish(&reportWith(false, true));
    while (true) {
        var kept: deck.disk.preferences.Preferences = undefined;
        if (running.shared.preferences.read(&kept) != null and kept.quantize) break;
        if (os.sys.monotonicNs() >= kept_until) return error.TestUnexpectedResult;
        far.sleepMs(2);
    }
    // the key let go before the case ends
    far.reply(.mixer, replyWith(.mixer, null)[0..links.of(.mixer).read]);
    try testing.expect(running.quiet());
}
