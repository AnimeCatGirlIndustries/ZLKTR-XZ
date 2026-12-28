//! The draw thread: the one thread that has the display. It reads what the decks and the
//! disk thread publish, makes the screen's frame from it, and gives the frame to the
//! display; then it waits, in one place, for the frame to be shown or for a frame's time
//! to pass, and looks then whether it was told to stop. With the panel dark it gives none,
//! and waits for the stop alone. Nothing waits on it: whatever time the graphics core's
//! kernel calls take is spent here and nowhere else.
//!
//! A frame is drawn when the one before was shown, and at no other time (`draw.pace`). What
//! it reads is read once a frame, one attempt each; a read that meets a write keeps last
//! frame's. The display is opened and the first frame shown before the thread says it is
//! in place, so the panel goes from what it showed before to a true frame. A display that
//! cannot be opened, or that shows nothing for a run of periods, ends the thread, and the
//! program with it.
//!
//! In the scheduler's default class on the program's core: it has no deadline the audio
//! depends on, and runs when the threads that have one wait.
//! docs/components/deck/spec/screen.md, "The draw thread".
const std = @import("std");
const os = @import("os");
const board = @import("board");
const draw = @import("zlktr_core").draw;
const rt = @import("zlktr_core").rt;
const config = @import("config");
/// The arena's lanes: a stem of a deck each.
const lane_count = @import("../arena/root.zig").Deck.lanes;
const Thread = @import("../app/Thread.zig");
const engine = @import("../engine/root.zig");
const loader = @import("../disk/root.zig");
const scene = @import("../screen.zig").scene;
const waveform = @import("../waveform/overview.zig");
const detail = @import("../waveform/detail.zig");
const Display = @import("../display/root.zig").xdj_xz.Display;
const Backlight = @import("../display/root.zig").xdj_xz.Backlight;
const Controls = @import("Controls.zig");
const screen_model = @import("screen_model.zig");
const menus = @import("../control/menu.zig");
const info = @import("../app/info.zig");
const links = @import("../links/root.zig");
const Outgoing = @import("../net/outgoing.zig").Outgoing;

const linux = std.os.linux;
const log = std.log.scoped(.draw);

const Draw = @This();

/// The thread's name, as the kernel shows it.
pub const name = "deck-draw";

/// What the thread is handed of a deck: the report it reads, and the points of its track's
/// marks.
pub const FromDeck = struct {
    report: *rt.Published(engine.Report),
    points: *rt.Published(engine.report.Points),
};

/// What the thread is handed of the disk thread: each lane's state, the marks of the track
/// it holds (its file's grid), and its overview and its rows about the playhead, as it
/// publishes them.
pub const Disk = struct {
    lanes: *[lane_count]rt.Published(loader.lane.Said),
    marks: *[lane_count]rt.Published(loader.lane.Marks),
    overviews: *[lane_count]rt.Published(waveform.Overview),
    details: *[lane_count]rt.Published(detail.Detail),
    browser: *rt.Published(loader.browser.View),
    peer: *rt.Published(Outgoing),
};

/// What the thread says of itself, published as it changes.
pub const Said = struct {
    /// Frames given to the display.
    frames: u32 = 0,
    /// Of those, the frames the panel has shown. One fewer than `frames` while one is on its
    /// way to it.
    shown: u32 = 0,
    /// Refreshes on which the panel showed a frame again because the next was not ready.
    repeated: u64 = 0,
    /// Periods that passed with the frame given not yet shown.
    late: u32 = 0,
    /// Commands a frame's list had no room for: 0, since the frame at its largest fits.
    dropped: u32 = 0,
    /// Reads of what a deck or a lane publishes that met a write: last frame's was drawn.
    missed: u32 = 0,
    /// The parts of a frame, each the longest yet: the display's (`Display.Times`).
    times: Display.Times = .{},
    /// The panel's refresh, in microseconds: 0 until the display is open.
    refresh_us: u32 = 0,
    /// The panel dark, as the controls thread's `dark` asks: the backlight out and the ground
    /// alone on the panel, no frame given after it. Or the display lost, and the backlight
    /// out. Not undone in a run.
    dark: bool = false,

    /// Whether this is to be logged, `logged` being what the log last said: a count of
    /// trouble moved, a longest time grew, or the reads missed since then are
    /// `config.heartbeat.draw_missed_said`. A missed read alone is expected and harmless, so one
    /// is not a line.
    pub fn toSay(now: Said, logged: Said) bool {
        return now.repeated != logged.repeated or now.late != logged.late or now.dropped != logged.dropped or
            !std.meta.eql(now.times, logged.times) or now.missed -% logged.missed >= config.heartbeat.draw_missed_said;
    }
};

test "the draw line: a count of trouble or a longer time is said at once, reads missed only once they are many" {
    const logged: Said = .{ .frames = 100, .missed = 9 };
    var now = logged;
    now.frames = 700;
    try std.testing.expect(!now.toSay(logged));
    now.missed = 10;
    try std.testing.expect(!now.toSay(logged));
    now.missed = 9 + config.heartbeat.draw_missed_said - 1;
    try std.testing.expect(!now.toSay(logged));
    now.missed += 1;
    try std.testing.expect(now.toSay(logged));
    // the count wraps
    try std.testing.expect((Said{ .missed = config.heartbeat.draw_missed_said - 2 }).toSay(.{ .missed = std.math.maxInt(u32) - 1 }));
    inline for (.{ "repeated", "late", "dropped" }) |count| {
        var moved = logged;
        @field(moved, count) += 1;
        try std.testing.expect(moved.toSay(logged));
    }
    var longer = logged;
    longer.times.paint_us += 1;
    try std.testing.expect(longer.toSay(logged));
}

/// What the thread is handed of INFO: the versions, read before it starts and never changed,
/// and the status the main thread publishes at each beat.
pub const Info = struct {
    versions: *const info.Versions,
    status: *rt.Published(info.Status),
};

/// What every other thread reaches of this one. Placed once, by whoever starts it.
pub const Shared = struct {
    said: rt.Published(Said) = .{},
    /// The counter `stop` adds to, which the thread waits on while the panel is dark.
    wake: i32,

    pub fn init(self: *Shared) error{NoCounter}!void {
        self.* = .{ .wake = os.sys.eventfd() orelse return error.NoCounter };
    }

    pub fn deinit(self: *Shared) void {
        os.sys.close(self.wake);
    }
};

/// The ring's words.
const card_tag = 0;
const watch_tag = 1;
/// The stop, waited for with the panel dark.
const stop_tag = 2;
/// The card's wait taken back at the end, and the longest that is given.
const let_go_tag = 3;
const let_go_limit_tag = 4;
/// A power of two, as io_uring asks.
const ring_entries = 4;

/// What a wait on the card's descriptor ended with (the kernel's poll events, or an error
/// below 0) says there is to read. One that ends otherwise would end so at once for ever.
fn readable(result: i32) error{EventsLost}!void {
    if (result < 0 or result & linux.POLL.IN == 0) return error.EventsLost;
}

test "a wait on the card that ends with nothing to read is a lost display" {
    try readable(linux.POLL.IN);
    try readable(linux.POLL.IN | linux.POLL.ERR);
    for ([_]i32{ linux.POLL.ERR, linux.POLL.HUP, linux.POLL.NVAL, 0, -@as(i32, @backingInt(linux.E.BADF)) }) |result| try std.testing.expectError(error.EventsLost, readable(result));
}

shared: *Shared,
decks: [board.decks]FromDeck,
disk: Disk,
/// What the controls thread publishes: each deck's brake and start, which its overlay shows,
/// and the settings menu's state.
controls: *rt.Published(Controls.Said),
/// What the settings menu's INFO says, as the main thread has it.
of_info: Info,
/// What the deck-net thread publishes of pairing: null when the deck does not serve.
pairing: ?*rt.Published(scene.pairing.Pairing),
thread: Thread = .init(.{ .name = name, .cpu = board.cores.program, .class = .default, .stack_bytes = config.display.stack_bytes }),
/// Each deck's report and its lane's state, as last read whole: what a frame is made from.
/// A deck is empty and its lane says nothing until each has published.
reports: [board.decks]?engine.Report = @splat(null),
lanes: [board.decks]loader.lane.Said = @splat(.{}),
/// Each deck's points as last read whole, and the generation that read was of: read again
/// only when it has moved, a pad's press or a loop's begin and end.
points: [board.decks]engine.report.Points = @splat(.{}),
points_seen: [board.decks]u32 = @splat(0),
/// Each deck's lane's marks, its file's grid among them, read as the overview is: once a
/// load.
marks: [board.decks][2]loader.lane.Marks = @splat(@splat(.{})),
marks_now: [board.decks]u1 = @splat(0),
marks_generation: [board.decks]u32 = @splat(0),
/// Each deck's lane's overview, two copies: the one last read whole, which the frame draws,
/// and the one the next read goes into, so a read that meets a write costs nothing kept.
/// Read again only when its generation has moved: at most a column's worth of times a load.
overviews: [board.decks][2]waveform.Overview = @splat(@splat(.{})),
overview_now: [board.decks]u1 = @splat(0),
overview_generation: [board.decks]u32 = @splat(0),
/// Each deck's lane's rows about its playhead, read as the overview is.
details: [board.decks][2]detail.Detail = @splat(@splat(.{})),
detail_now: [board.decks]u1 = @splat(0),
detail_generation: [board.decks]u32 = @splat(0),
/// Each deck's overlay as the controls thread last published it, read whole.
overlays: [board.decks]scene.overlay.PanelView = @splat(.{}),
/// The settings menu as the controls thread last published it: null while it is closed. And
/// INFO's status as last read whole, read while the menu is open.
menu: ?menus.Menu = null,
browser: ?scene.targets.Browser = null,
browser_page: loader.browser.View = .{},
browser_seen: ?u32 = null,
connection: Outgoing = .{},
/// The jogs' display's mode, as the controls thread last published it: DECK's row.
jog_display: links.jog_display.Mode = .simple,
/// The mixer's settings, as the controls thread last said them: MIXER's rows.
mixer: links.mixer_frame.Settings = .{},
/// The shown tab's rows, made each frame while the menu is open.
menu_rows: screen_model.Rows = .{},
/// The browser's rows, made each frame while it is open.
browser_rows: screen_model.BrowserRows = undefined,
/// The panel's light: put out at the stop's dark step, as the controls thread publishes it.
backlight: Backlight = .{},
dark: bool = false,
/// Dark, the ground shown: no frame is drawn, and none is waited for, from then on.
asleep: bool = false,
status: info.Status = .{},
/// The pairing as the deck-net thread last published it, read whole. A publication
/// pointer alone is not readiness: startup may still be pending or have failed.
code: ?scene.pairing.Pairing = null,
/// The refresh the display last said it showed a frame on: what the blink is counted from.
last_shown: ?draw.display.Shown = null,
pace: draw.pace.State = .{},
/// Why the body ended by itself: set before it returns, so read once the thread's state
/// says it has ended.
failure: ?anyerror = null,
/// The display, while the thread has it: in the thread's value and not on its stack, since
/// it holds a frame's command stream.
display: Display = undefined,
/// Frames of the display's the panel has shown.
shown: u32 = 0,
dropped: u32 = 0,
missed: u32 = 0,

/// Make the thread's value, in place. Nothing runs until `start`.
pub fn init(self: *Draw, shared: *Shared, decks: [board.decks]FromDeck, of_disk: Disk, controls: *rt.Published(Controls.Said), of_info: Info, pairing: ?*rt.Published(scene.pairing.Pairing)) void {
    self.* = .{ .shared = shared, .decks = decks, .disk = of_disk, .controls = controls, .of_info = of_info, .pairing = pairing };
}

pub fn start(self: *Draw) std.Thread.SpawnError!void {
    try self.thread.start(Draw, self, body);
}

/// Ask the thread to stop and wait for it: it looks once a turn, and a turn is a frame
/// shown or the watch's time at the longest; with the panel dark, this wakes it. A frame on
/// its way to the panel is waited for, until it is late. The display is given
/// back, and the panel keeps nothing of the program's.
pub fn stop(self: *Draw) void {
    self.thread.askToStop();
    os.sys.signal(self.shared.wake);
    self.thread.join();
}

fn body(self: *Draw, thread: *Thread) Thread.Ended {
    self.run(thread) catch |e| {
        // the main thread, whose program this ends, says it as an error (`cause`), unless it is
        // stopping already
        log.warn("the display is lost ({t}): nothing is drawn from now", .{e});
        self.failure = e;
        return .failed;
    };
    return .requested;
}

fn run(self: *Draw, thread: *Thread) !void {
    var io = try linux.IoUring.init(ring_entries, 0);
    defer io.deinit();
    try self.display.open(&scene.face.face, scene.face.page, &scene.palette.built_in);
    defer self.display.close();
    const display = &self.display;

    var list: scene.screen.List = .empty;
    var waves: [scene.decks.sources]draw.wave.Source = undefined;
    self.frame(&list, &waves);
    try display.show(&list, &waves);
    self.shown = display.frames;
    // a stop before this program left the light out; one asked for since the frame was made
    // leaves it so
    self.readControls();
    if (!self.dark) self.backlight.lit();
    self.publish(display);
    // the display lost from here on: no ground will be shown, and the stop waits for the word
    errdefer {
        self.backlight.off();
        self.asleep = true;
        self.publish(display);
    }
    thread.inPlace();
    log.info("started: a frame every {d} us", .{display.periodNs() / std.time.ns_per_us});

    // a frame is given this long to be shown before the wait is counted as late
    const watch_ns = display.periodNs() * config.display.watch_frames;
    const watch: linux.kernel_timespec = .{ .sec = @intCast(watch_ns / std.time.ns_per_s), .nsec = @intCast(watch_ns % std.time.ns_per_s) };
    var armed: struct { card: bool = false, watch: bool = false, stop: bool = false } = .{};
    defer if (armed.card) letGo(&io);
    // whether a frame was shown since the watch was last set: a watch that ends with none is late
    var shown_since = false;
    // the frame given last was the ground alone, made while the panel was dark
    var drawn_dark = false;
    // the first frame is on the panel: the next is drawn at once
    var next: draw.pace.Action = .draw;
    // told to stop, it draws nothing more, and leaves once the frame given is shown or late
    while (!thread.stopAsked() or (self.shown != display.frames and self.pace.late_run == 0)) {
        switch (next) {
            .draw => {
                self.frame(&list, &waves);
                drawn_dark = self.dark;
                try display.draw(&list, &waves);
            },
            .wait => {},
            .lost => return error.NothingShown,
        }
        next = .wait;

        if (self.asleep) {
            if (!armed.stop) {
                _ = try io.poll_add(stop_tag, self.shared.wake, linux.POLL.IN);
                armed.stop = true;
            }
        } else {
            if (!armed.card) {
                _ = try io.poll_add(card_tag, display.fd(), linux.POLL.IN);
                armed.card = true;
            }
            if (!armed.watch) {
                _ = try io.timeout(watch_tag, &watch, 0, 0);
                armed.watch = true;
                shown_since = false;
            }
        }

        var cqes: [ring_entries]linux.io_uring_cqe = undefined;
        const n = try os.uring.wait(&io, &cqes);
        for (cqes[0..n]) |cqe| switch (cqe.user_data) {
            card_tag => {
                armed.card = false;
                try readable(cqe.res);
                if (try display.shown()) |s| {
                    self.last_shown = s;
                    self.shown = display.frames;
                    shown_since = true;
                    next = draw.pace.turn(&self.pace, .shown, config.display.late_limit);
                    // the ground is on the dark panel: nothing more is drawn
                    if (next == .draw and drawn_dark and self.dark) {
                        self.asleep = true;
                        next = .wait;
                    }
                }
            },
            watch_tag => {
                armed.watch = false;
                // asleep, no frame is given, so none is late
                if (!self.asleep and !shown_since and draw.pace.turn(&self.pace, .period, config.display.late_limit) == .lost) next = .lost;
            },
            stop_tag => armed.stop = false,
            else => unreachable,
        };
        self.publish(display);
    }
    // the dark word, if it came after the last frame was made
    self.readControls();
    log.info("stopped: {d} frames, {d} refreshes repeated, {d} periods late", .{ display.frames, display.repeated(), self.pace.late });
}

/// The ring lets go of the card before it is closed: a poll that still waits on it keeps it
/// open, and the display with it, until the ring is gone, which the kernel sees to in its own
/// time (`Controls.letGo`). The poll is taken back and its end waited for, within a limit.
fn letGo(io: *linux.IoUring) void {
    const limit: linux.kernel_timespec = .{ .sec = 0, .nsec = config.control.let_go_within_ms * std.time.ns_per_ms };
    _ = io.poll_remove(let_go_tag, card_tag) catch return;
    _ = io.timeout(let_go_limit_tag, &limit, 0, 0) catch return;
    while (true) {
        var cqes: [ring_entries]linux.io_uring_cqe = undefined;
        const n = os.uring.wait(io, &cqes) catch return;
        for (cqes[0..n]) |cqe| switch (cqe.user_data) {
            card_tag => return,
            let_go_limit_tag => return log.warn("the wait on the display's card was not taken back within {d} ms: it may not open again at once", .{config.control.let_go_within_ms}),
            else => {},
        };
    }
}

/// The frame as things stand: each deck's report, its lane's state and its overview read
/// once, and the screen built from what was last read whole; the frame's waveforms, by the
/// deck's number, into `waves`.
fn frame(self: *Draw, list: *scene.screen.List, waves: *[scene.decks.sources]draw.wave.Source) void {
    // each deck is drawn where it will be heard when its playhead's row is lit
    const lit_ns = self.display.litNs(@intCast(scene.decks.playhead_y)) orelse os.sys.monotonicNs();
    // each deck's overlay and the settings menu, as the controls thread last said them
    self.readControls();
    var decks: [board.decks]scene.decks.DeckView = undefined;
    for (std.enums.values(board.Deck), &decks, &self.reports, &self.lanes, &self.points, &self.points_seen, self.decks) |which, *shown, *report, *said, *points, *points_seen, deck| {
        var read_report: engine.Report = undefined;
        if (deck.report.read(&read_report) != null) {
            report.* = read_report;
        } else if (deck.report.generation() != 0) self.missed +%= 1;
        if (deck.points.generation() != points_seen.*) {
            var read_points: engine.report.Points = undefined;
            if (deck.points.read(&read_points)) |generation| {
                points.* = read_points;
                points_seen.* = generation;
            } else self.missed +%= 1;
        }
        const of_lane = &self.disk.lanes[loader.lane.of(which)];
        var read_said: loader.lane.Said = undefined;
        if (of_lane.read(&read_said) != null) {
            said.* = read_said;
        } else if (of_lane.generation() != 0) self.missed +%= 1;
        const overview = self.overviewOf(which);
        waves[scene.decks.overviewSource(which)] = .{ .whole = .{ .filled = overview.filled, .columns = &overview.columns } };
        const rows = self.detailOf(which);
        // the window's key is its load: a made row of one load and one number does not change
        const key: u64 = if (rows.of) |o| @as(u32, @bitCast(o)) + @as(u64, 1) else 0;
        waves[scene.decks.scrollSource(which)] = .{ .window = .{ .key = key, .first = rows.first, .columns = &rows.columns, .made = &rows.made.masks } };
        shown.* = if (report.*) |*r| screen_model.deckView(r, said, points, self.marksOf(which), overview.of, rows.of, lit_ns) else .{};
    }
    // INFO's status, while the menu is open
    if (self.menu != null) {
        var read_status: info.Status = undefined;
        if (self.of_info.status.read(&read_status) != null) {
            self.status = read_status;
        } else if (self.of_info.status.generation() != 0) self.missed +%= 1;
        var peer: Outgoing = undefined;
        if (self.disk.peer.read(&peer) != null) self.connection = peer;
    }
    if (self.browser != null and self.browser_seen != self.disk.browser.generation()) {
        var page: loader.browser.View = undefined;
        if (self.disk.browser.read(&page)) |generation| {
            self.browser_page = page;
            self.browser_seen = generation;
        }
    }
    // the pairing, when the deck serves
    if (self.pairing) |published| {
        var read_code: scene.pairing.Pairing = undefined;
        if (published.read(&read_code) != null) {
            self.code = read_code;
        } else if (published.generation() != 0) self.missed +%= 1;
    }
    const pairing = if (self.code) |*code| code else null;
    const open: ?scene.menu.Shown = if (self.menu) |m| .{ .tabs = &menus.tab_names, .tab = @backingInt(m.tab), .scroll = m.scroll, .rows = screen_model.menuRows(m.tab, .{ .versions = self.of_info.versions, .status = &self.status, .pairing = pairing, .jog_display = self.jog_display, .mixer = self.mixer, .connection = &self.connection }, &self.menu_rows) } else null;
    var page: scene.browser.Page = undefined;
    const browsing: ?scene.browser.Shown = if (self.browser) |b| shown: {
        page = screen_model.browserPage(&self.browser_page, &self.browser_rows);
        break :shown .{ .selection = b, .page = &page };
    } else null;
    const at: scene.screen.Frame = .{ .lit_ns = lit_ns, .refresh = scene.screen.refreshOf(self.last_shown, self.display.periodNs(), lit_ns) };
    // nothing is drawn behind the dark panel: the ground alone
    if (self.dark) scene.screen.ground(list) else scene.screen.build(list, &decks, open, browsing, pairing, &self.overlays, at);
    self.dropped +%= list.dropped;
}

/// Each deck's overlay, the menu, the browser and the panel's light, as the controls
/// thread last said them; the light put out when they say dark.
fn readControls(self: *Draw) void {
    var controls: Controls.Said = undefined;
    if (self.controls.read(&controls) != null) {
        self.overlays = controls.overlays;
        self.menu = controls.menu;
        self.browser = controls.browser;
        self.jog_display = controls.jog_display;
        self.mixer = controls.mixer;
        // dark is the stop's and is not undone
        if (controls.dark and !self.dark) {
            self.dark = true;
            self.backlight.off();
        }
    } else if (self.controls.generation() != 0) self.missed +%= 1;
}

/// Why the thread is not drawing, in words, for whoever says so, once it has ended.
pub fn cause(self: *const Draw) []const u8 {
    std.debug.assert(self.thread.current() == .ended);
    const e = self.failure orelse return "it was asked to stop";
    return switch (e) {
        error.HeldByAnotherProgram => "the display is held by another program",
        error.NoDisplayCard => "there is no display's card",
        error.NoGpuCard, error.No3dCore => "there is no graphics core",
        error.FirstFrameNotDrawn => "its first frame was not drawn in time",
        error.NothingShown => "the display showed nothing for a run of periods",
        error.EventsLost => "the display's card could no longer be read",
        else => @errorName(e),
    };
}

/// A deck's lane's marks as last read whole, read as the overview is.
fn marksOf(self: *Draw, which: board.Deck) *const loader.lane.Marks {
    const d = @backingInt(which);
    const published = &self.disk.marks[loader.lane.of(which)];
    const generation = published.generation();
    if (generation != self.marks_generation[d]) {
        const into = self.marks_now[d] +% 1;
        if (published.read(&self.marks[d][into])) |read| {
            self.marks_now[d] = into;
            self.marks_generation[d] = read;
        } else self.missed +%= 1;
    }
    return &self.marks[d][self.marks_now[d]];
}

/// A deck's lane's overview as last read whole: read again into the other copy when its
/// generation has moved, and that copy taken when the read met no write.
fn overviewOf(self: *Draw, which: board.Deck) *const waveform.Overview {
    const d = @backingInt(which);
    const published = &self.disk.overviews[loader.lane.of(which)];
    const generation = published.generation();
    if (generation != self.overview_generation[d]) {
        const into = self.overview_now[d] +% 1;
        if (published.read(&self.overviews[d][into])) |read| {
            self.overview_now[d] = into;
            self.overview_generation[d] = read;
        } else self.missed +%= 1;
    }
    return &self.overviews[d][self.overview_now[d]];
}

/// A deck's lane's rows about its playhead as last read whole, read as the overview is.
fn detailOf(self: *Draw, which: board.Deck) *const detail.Detail {
    const d = @backingInt(which);
    const published = &self.disk.details[loader.lane.of(which)];
    const generation = published.generation();
    if (generation != self.detail_generation[d]) {
        const into = self.detail_now[d] +% 1;
        if (published.read(&self.details[d][into])) |read| {
            self.detail_now[d] = into;
            self.detail_generation[d] = read;
        } else self.missed +%= 1;
    }
    return &self.details[d][self.detail_now[d]];
}

fn publish(self: *Draw, display: *const Display) void {
    self.shared.said.publish(&.{
        .frames = display.frames,
        .shown = self.shown,
        .repeated = display.repeated(),
        .late = self.pace.late,
        .dropped = self.dropped,
        .missed = self.missed,
        .times = display.times,
        .refresh_us = @intCast(display.periodNs() / std.time.ns_per_us),
        .dark = self.asleep,
    });
}
