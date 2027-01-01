//! The controls thread (`deck-controls`): the thread that reads the control surface's
//! links but the jogs, and sends each deck its events and levels. It waits in its own ring
//! and nowhere else. On that ring: each link's node it reads, readable when a record waits;
//! each jog's, writable for its display; the touch screen's input device; a tick; and its
//! own wake.
//!
//! What decides is `control/step.zig`, one pure function; this file feeds it each input and
//! carries out each effect. A link's reply goes to the control map's decoder, each change
//! it tells to the step. An event the step names goes onto that deck's ring, of which this
//! thread is the one producer: a key, SHIFT, the slider and each vinyl time alike, in the
//! order they happened. A deck's SLIP and the decks' QUANTIZE are the decks' own, shown and
//! kept from their reports (`seeLevels`). A load the step names is asked of the disk
//! thread, on that thread's ring, of which this thread is the one sender too. On the tick it
//! reads the decks' reports, and of each deck's lane whether it is loading, for its jog's
//! lights, and opens again a link whose node went.
//!
//! It opens the four links (board/links.zig), each once: the power controller's and the
//! mixer's to read and write, and each jog's write-only.
//! A jog is read by its deck, the node's one reader, which the driver allows beside a
//! writer (spec/controls.md, "The node's two opens"). This thread writes each jog its
//! display's frames (`links/jog_display.zig`): a view of each deck made from its report at
//! the start and on each tick, and a frame written each time the jog's node says the last
//! has gone out, to a count a tick, never waiting.
//!
//! Not a thread with a deadline: it runs in the default class beside the disk thread. A
//! press reaches a deck within a block of the deck's own, once this thread has run.
const std = @import("std");
const os = @import("os");
const board = @import("board");
const rt = @import("zlktr_core").rt;
const MonoNs = @import("zlktr_core").units.MonoNs;
const Grid = @import("zlktr_core").model.grid.Grid;
const config = @import("config");
/// The arena's lanes, one a deck.
const lanes = @import("../arena/root.zig").Deck.lanes;
const Loaded = @import("../arena/root.zig").Loaded;
const Thread = @import("../app/Thread.zig");
const engine = @import("../engine/root.zig");
const loader = @import("../disk/root.zig");
const network = @import("../net/root.zig");
const control_links = @import("../links/root.zig");
const step = @import("../control/step.zig");
const targets = @import("../screen.zig").scene.targets;
const overlay = @import("../screen.zig").scene.overlay;
const jog_view = @import("../control/jog_view.zig");
const deck_lights = @import("../lights/root.zig");
const Lights = deck_lights.Lights;
const waveform = @import("../waveform/overview.zig");
const machine = @import("../machine/root.zig");
const deck_phase = @import("deck_phase.zig");
const Draw = @import("Draw.zig");
const touch_input = control_links.touch;
const TouchDevice = control_links.TouchDevice;

const linux = std.os.linux;
const log = std.log.scoped(.controls);
/// The owner of the machine's state says its steps under its own name, `machine:`.
const machine_log = std.log.scoped(.machine);
const Link = control_links.Link;
const control_map = control_links.control_map;
const jog_display = control_links.jog_display;

const Controls = @This();

/// The thread's name, as the kernel shows it.
pub const name = "deck-controls";

/// What the thread is handed of a deck, and all it holds of one: the ring it sends events
/// on, the report it reads, and the deck's points, whose hot cues its jog is written.
pub const Deck = struct {
    commands: *engine.command.Ring,
    /// Its thread told to begin its stream and to fade it out.
    told: *deck_phase.Told,
    report: *rt.Published(engine.Report),
    points: *rt.Published(engine.report.Points),
};

/// What the thread is handed of the disk thread: the ring its requests go on and the
/// counter that wakes it, each lane's state as it publishes it, and the settings it read
/// from a drive.
pub const Disk = struct {
    requests: *loader.request.Ring,
    wake: i32,
    lanes: *[lanes]rt.Published(loader.lane.Said),
    read: *rt.Published(loader.preferences.Preferences),
    /// Each lane's overview as the loader makes it: what a jog's strip is made from.
    overviews: *[lanes]rt.Published(waveform.Overview),
    /// Each lane's embedded picture as the loader found it: what a jog's artwork is.
    artworks: *[lanes]rt.Published(loader.lane.Artwork),
    /// Each lane's marks as the loader read them: their grid gives a jog its track's tempo.
    marks: *[lanes]rt.Published(loader.lane.Marks),
    browser: *rt.Published(loader.browser.View),
};

pub const Net = struct {
    requests: *network.request.Ring,
    wake: i32,
    pairing: *rt.Published(network.pairing.Pairing),
};

/// What the thread says of itself, published at each tick.
pub const Outputs = enum { down, up };

pub const Said = struct {
    /// Each deck's brake, start and lift, the lock, the knob's place, what it sets and the
    /// overlay's times: what the screen's overlay is drawn from. The tempo and its lock are the deck's,
    /// in its report.
    overlays: [board.decks]overlay.PanelView = @splat(.{}),
    /// The settings menu and file navigator, null while closed.
    menu: ?@import("../control/menu.zig").Menu = null,
    browser: ?targets.Browser = null,
    /// What the jogs' displays show.
    jog_display: control_links.jog_display.Mode = .simple,
    /// The mixer's settings, as the step holds them: MIXER's rows.
    mixer: control_links.mixer_frame.Settings = .{},
    /// Whether the touch screen's input device is open.
    touch: bool = false,
    /// The analogue outputs as last confirmed.
    outputs: Outputs = .down,
    /// The machine's state, as the owner holds it.
    machine: machine.State = .starting,
    /// The screen and the jogs' displays dark, as the owner says (the stop's last steps):
    /// the draw thread puts the backlight out while it is.
    dark: bool = false,
    /// Standby was asked (SHIFT and the standby key) and the supervisor told, or there was
    /// none to tell.
    standby_asked: bool = false,
    /// Events dropped past those kept for a deck whose ring was full; requests the disk or
    /// the network thread's ring had no room for; replies in which a byte no row of the map
    /// reads changed. Said at the beat when one moves.
    events_dropped: u32 = 0,
    requests_dropped: u32 = 0,
    uncharted: u32 = 0,
    /// Replies read, a link: INFO's replies a second.
    replies: [board.links.count]u32 = @splat(0),
    /// Frames written, a link.
    written: [board.links.count]u32 = @splat(0),
    /// What went wrong at each link this thread reads (`read_links`), by its reader's counts:
    /// running totals from the program's start, which wrap. A link's line is said at the beat
    /// when one of its counts moves.
    trouble: [read_links.len]Trouble = @splat(.{}),

    /// The links this thread reads: the power controller's and the mixer's. A jog's replies
    /// are its deck's thread's to read and to count.
    pub const read_links = [_]board.links.Id{ .erp, .mixer };

    /// A reader's counts of trouble (`links.Reader`).
    pub const Trouble = struct {
        /// Replies the driver dropped because they were not read in time.
        lost: u32 = 0,
        /// Reads that were not a record of the link.
        malformed: u32 = 0,
        /// Records of a kind this program does not know.
        unknown: u32 = 0,
    };

    /// Whether anything worth saying has moved since `last`: an event or a request dropped,
    /// or a count of a link's trouble. The uncharted replies move with any unbound key and
    /// are not a reason to speak.
    pub fn movedSince(now: *const Said, last: *const Said) bool {
        if (now.events_dropped != last.events_dropped or now.requests_dropped != last.requests_dropped) return true;
        for (0..read_links.len) |i| if (now.troubleMoved(last, i)) return true;
        return false;
    }

    /// Whether a count of trouble at link `i` of `read_links` has moved since `last`: its
    /// line is said then, and no other link's.
    pub fn troubleMoved(now: *const Said, last: *const Said, i: usize) bool {
        return !std.meta.eql(now.trouble[i], last.trouble[i]);
    }

    /// The most bytes of a link's line: its longest label and every count at its most.
    pub const trouble_line_max = 128;

    /// The line said of the trouble at link `i` of `read_links`.
    pub fn troubleLine(now: *const Said, buf: *[trouble_line_max]u8, i: usize) []const u8 {
        const trouble = now.trouble[i];
        return std.fmt.bufPrint(buf, "controls: {s}: replies lost {d}, reads that were no record {d}, records of a kind not known {d}", .{ board.links.of(read_links[i]).label, trouble.lost, trouble.malformed, trouble.unknown }) catch unreachable;
    }
};

/// What every other thread reaches of this one. Placed once, by whoever starts it.
pub const Shared = struct {
    said: rt.Published(Said) = .{},
    /// What the controller holds of the settings kept on a drive, which the disk thread
    /// writes there: published at the thread's start, and after each change a hand makes.
    preferences: rt.Published(loader.preferences.Preferences) = .{},
    /// The counter the thread's ring wakes on: added to when it is asked to stop.
    wake: i32,
    /// The process asked for the machine's power-off when standby is asked: the supervisor,
    /// set by whoever starts the program under one. Null: none is asked, and that is said.
    supervisor: ?u32 = null,

    pub fn init(self: *Shared) error{NoCounter}!void {
        self.* = .{ .wake = os.sys.eventfd() orelse return error.NoCounter };
    }

    pub fn deinit(self: *Shared) void {
        os.sys.close(self.wake);
    }
};

/// The ring's words: a link's reading by its place in the board's table, then the touch
/// screen's device, then each deck's jog display waiting for its node to take a frame, by
/// the deck's index (together the polls taken back at the stop), then these.
const touch_tag = board.links.count;
const jog_write_tag = board.links.count + 1;
const polls = jog_write_tag + board.decks;
const wake_tag = polls;
const tick_tag = polls + 1;
/// The taking back of a poll, at the stop.
const let_go_tag = polls + 2;
/// The limit of the taking back, at the stop.
const let_go_limit_tag = polls + 3;
const ring_entries = config.control.ring_entries;

comptime {
    // every poll and its taking back at once, with the wake, the tick and the limit
    std.debug.assert(ring_entries >= 2 * polls + 3);
}

/// What the thread holds of a deck's jog display.
const JogDisplay = struct {
    sender: jog_display.Sender = .{},
    /// What the jog is to show, as the deck's report last gave it.
    view: jog_display.View = .{},
    /// A record a write found the node not ready for: sent before the next.
    pending: ?jog_display.Record = null,
    /// Frames still to write this tick.
    budget: u8 = 0,
    /// A write failed for another reason than the frame before still waiting, and it was
    /// said: said once until a frame is taken again.
    fault_said: bool = false,
    /// A dark frame was taken by the driver since the owner last asked dark.
    dark_written: bool = false,
    /// The strip of the deck's load, made in place once its overview was whole
    /// (`strip_made`); and the overview's generation last read, so it is read again only
    /// when it has moved.
    strip: jog_display.Strip = undefined,
    strip_made: bool = false,
    overview_seen: u32 = 0,
    /// The picture of the deck's load when it is of the form the jog shows, of no load with
    /// none; the count of pictures taken, which tells the sender one has come; the slot's
    /// generation last read. 32 KiB, in the thread's value: filled in place, never copied
    /// and never made on the thread's stack.
    art: loader.lane.Artwork = .{},
    art_taken: u32 = 0,
    art_seen: u32 = 0,
    /// The grid of the track the deck's lane holds and the load it is of, taken when the
    /// lane's marks were last published; their generation last read.
    grid: Grid = .{ .none = .no_source },
    grid_of: ?Loaded = null,
    marks_seen: u32 = 0,
    /// The deck's hot cues and the load they are of, as the deck last published its points;
    /// their generation last read.
    hot: jog_display.HotCues = @splat(null),
    hot_of: ?Loaded = null,
    points_seen: u32 = 0,
    /// The deck's lane is loading, as the disk thread last said.
    loading: bool = false,
    /// The deck as its report last said it.
    deck: engine.deck.View = .{},
};

/// The ticks the settings wait for a deck's report after QUANTIZE's key or TEMPO RANGE's: a
/// deck turns several times a tick, so one is enough for a deck that runs, and a second
/// allows a report read while it was written.
const kept_ticks = 2;

shared: *Shared,
decks: [board.decks]Deck,
disk: Disk,
net: ?Net = null,
thread: Thread = .init(.{ .name = name, .cpu = board.cores.program, .class = .default, .stack_bytes = config.control.stack_bytes }),
links: [board.links.count]Link = undefined,
touch: TouchDevice = .{},
/// When the touch screen's device was last looked for while it was not open.
touch_sought_ns: u64 = 0,
decoder: control_map.Decoder = .{},
state: step.State = .{},
/// The owner of the machine's state, which this thread runs.
owner: machine.Machine = .{},
/// The draw thread's published state, for the screen's step.
screen: *rt.Published(Draw.Said),
/// What it last said whole: whether it has shown a frame, and whether the panel is dark. One
/// that cannot be read whole this time leaves it as it was, but that a frame was shown.
screen_seen: struct { shown: bool = false, dark: bool = false } = .{},
/// Each deck as its last report said, for the owner: its phase, whether its block was
/// silent, and whether the sound processor's clock has taken frames of its stream, which is
/// the stream running in fact (the bit and frame clocks are the processor's; the SoC's port
/// only answers them). A report that cannot be read whole this time leaves it as it was.
decks_seen: [board.decks]machine.DeckSeen = @splat(.{}),
/// The same reports, for the step: the load each deck holds, and whether it is being played.
playing: [board.decks]step.Playing = @splat(.{}),
/// The decks' QUANTIZE as the left deck's last report said, and each deck's tempo range as
/// its own did (`seeLevels`): what a drive is given to keep. It is as the settings have it
/// until a deck reports: a deck begins with the same.
kept: step.Kept = .{},
/// Ticks left before the settings are kept after QUANTIZE's key or TEMPO RANGE's, the deck
/// not yet having said what it made of it; 0 when none is waited for.
kept_due: u8 = 0,
/// The lights: each deck's as its view was last seen, on the controls' clock in
/// milliseconds, the levels, and dark, as the owner last said at the stop: the screen and the
/// jogs' displays with them.
lights: Lights = .{},
/// The erp controller's state the driver last took from this thread: both decks' light
/// blocks and whether the mute's release is asked. Null until one is taken, and again once
/// its node is opened anew, since the driver then holds no state of a program's.
erp_sent: ?Link.ErpState = null,
/// The mute's release asked, as the machine's owner last had it asked.
release_asked: bool = false,
/// The driver refused the state: said once until it takes one.
erp_refused_said: bool = false,
/// The twelve key lights on the SoC's lines, as they were last written.
lines: deck_lights.Lines = .{},
/// Each deck's SHIFT held, as the power controller's reply last had it: what makes the
/// standby key standby.
shift: [board.decks]bool = @splat(false),
/// Standby was asked: published.
standby_asked: bool = false,
/// The mixer's settings its frame last carried, taken by the driver: null until the
/// machine's start has written it. A setting changed since is written again at the tick.
mixer_sent: ?control_links.mixer_frame.Settings = null,
jogs: [board.decks]JogDisplay = @splat(.{}),
/// Where a lane's overview is read to, whole, before a strip is made of it: a read can meet
/// the loader publishing, and then what it copied is not used.
overview_read: waveform.Overview = .{},
/// Where a lane's picture is read to, whole, before it is taken: 32 KiB, in the thread's
/// value and not on its stack.
artwork_read: loader.lane.Artwork = .{},
/// Where a lane's marks are read to, whole, before their grid is taken: about 3 KiB.
marks_read: loader.lane.Marks = .{},
/// A deck whose ring had no room for an event, which was dropped: it is told so, and sent
/// its levels as they stand, once its ring has room for them all (`recover`). Until then
/// it is sent nothing more.
lost: [board.decks]bool = @splat(false),
/// Events a deck's full ring had no room for, and requests a disk or network ring had no
/// room for: published, and said at the beat.
events_dropped: u32 = 0,
requests_dropped: u32 = 0,
/// The step's count of a hand's changes when the settings were last published.
published_changed: u32 = 0,
/// The generation of the disk thread's settings last given to the step.
read_seen: ?u32 = null,
browser_seen: ?u32 = null,

/// Make the thread's value, in place. Nothing runs until `start`.
/// `screen` is the draw thread's published state, read for the machine's screen step.
pub fn init(self: *Controls, shared: *Shared, decks: [board.decks]Deck, of_disk: Disk, screen: *rt.Published(Draw.Said)) void {
    self.* = .{ .shared = shared, .decks = decks, .disk = of_disk, .screen = screen };
    for (&self.links, board.links.table) |*link, of| link.* = .init(of.id, useOf(of.id));
}

pub fn start(self: *Controls) std.Thread.SpawnError!void {
    try self.thread.start(Controls, self, body);
}

/// Ask the thread to stop and wait for it: the outputs are taken down first, once the
/// decks have said they are done or the stop's limit has passed.
pub fn stop(self: *Controls) void {
    self.thread.askToStop();
    os.sys.signal(self.shared.wake);
    self.thread.join();
}

fn body(self: *Controls, thread: *Thread) Thread.Ended {
    self.run(thread) catch |e| {
        log.err("the thread cannot go on ({t}): no control is read from now", .{e});
        return .failed;
    };
    return .requested;
}

fn run(self: *Controls, thread: *Thread) !void {
    var io = try linux.IoUring.init(ring_entries, 0);
    defer io.deinit();

    for (&self.links, board.links.table) |*link, of| {
        if (!link.open()) log.warn("{s} does not open: its controls are not read until it does", .{of.node});
    }
    defer for (&self.links) |*link| link.close();
    if (!self.touch.open()) log.warn("no input device \"{s}\" opens: touches are not read until it does", .{config.touch.name});
    self.touch_sought_ns = os.sys.monotonicNs();
    defer self.touch.close();
    self.viewJogs();
    self.publish();
    self.publishPreferences();
    thread.inPlace();
    log.info("started", .{});

    var armed: struct { poll: [polls]bool = @splat(false), wake: bool = false, tick: bool = false } = .{};
    const tick: linux.kernel_timespec = .{ .sec = 0, .nsec = config.control.tick_ms * std.time.ns_per_ms };
    while (true) {
        // the stop is the owner's: the decks told to fade, the lights once they are done; the
        // links are let go once it says the machine is off
        if (thread.stopAsked()) {
            if (self.owner.state == .starting or self.owner.state == .running) self.runMachine(.{ .stop_asked = os.sys.monotonicNs() / std.time.ns_per_ms });
            if (self.owner.state == .off) {
                log.info("stopping: the links let go", .{});
                break;
            }
        }

        for (&self.links, 0..) |*link, i| {
            if (armed.poll[i] or !link.use.reads()) continue;
            const node = link.node orelse continue;
            _ = try io.poll_add(i, node, linux.POLL.IN);
            armed.poll[i] = true;
        }
        if (!armed.poll[touch_tag]) if (self.touch.fd) |fd| {
            _ = try io.poll_add(touch_tag, fd, linux.POLL.IN);
            armed.poll[touch_tag] = true;
        };
        for (std.enums.values(board.Deck), &self.jogs) |deck, *jog_of| {
            const tag = jog_write_tag + @as(usize, @backingInt(deck));
            if (armed.poll[tag] or jog_of.budget == 0) continue;
            const node = self.links[@backingInt(jog_display.linkOf(deck))].node orelse continue;
            _ = try io.poll_add(tag, node, linux.POLL.OUT);
            armed.poll[tag] = true;
        }
        if (!armed.wake) {
            _ = try io.poll_add(wake_tag, self.shared.wake, linux.POLL.IN);
            armed.wake = true;
        }
        if (!armed.tick) {
            _ = try io.timeout(tick_tag, &tick, 0, 0);
            armed.tick = true;
        }

        var cqes: [ring_entries]linux.io_uring_cqe = undefined;
        const n = try os.uring.wait(&io, &cqes);
        for (cqes[0..n]) |cqe| {
            if (cqe.user_data == wake_tag) {
                armed.wake = false;
                _ = os.sys.taken(self.shared.wake);
            } else if (cqe.user_data == tick_tag) {
                armed.tick = false;
                self.onTick();
            } else if (cqe.user_data == touch_tag) {
                armed.poll[touch_tag] = false;
                self.readTouch();
            } else if (cqe.user_data >= jog_write_tag and cqe.user_data < polls) {
                armed.poll[@intCast(cqe.user_data)] = false;
                self.writeJog(@fromBackingInt(@intCast(cqe.user_data - jog_write_tag)));
            } else {
                armed.poll[@intCast(cqe.user_data)] = false;
                self.read(@intCast(cqe.user_data));
            }
        }
    }
    try letGo(&io, &armed.poll);
    self.publish();
    log.info("stopped", .{});
}

/// The ring lets go of every link, its reading and its writing, and the touch screen's
/// device, before they are closed. A poll that still waits on
/// a link's node keeps the node open in the kernel after this thread has closed it, until
/// the ring itself is gone, which the kernel sees to in its own time; and the driver gives
/// a node to one opener. So a node closed with its poll still waiting cannot be opened
/// again at once: by a thread it is lent to, or by whoever opens it after this thread has
/// stopped. Each poll is taken back here and its completion waited for, which is when the
/// ring holds the node no longer.
fn letGo(io: *linux.IoUring, armed: *[polls]bool) !void {
    var waiting: u32 = 0;
    for (armed, 0..) |is, i| {
        if (!is) continue;
        _ = try io.poll_remove(let_go_tag, i);
        waiting += 1;
    }
    if (waiting == 0) return;
    // each poll answers once, taken back or with a record that came meanwhile; and the
    // waiting has a limit of its own, so that a poll whose answer never comes is said and
    // left and the stop goes on, where an unbounded wait here has held a stop until the
    // supervisor killed the program
    const limit: linux.kernel_timespec = .{ .sec = 0, .nsec = config.control.let_go_within_ms * std.time.ns_per_ms };
    _ = try io.timeout(let_go_limit_tag, &limit, 0, 0);
    var limit_met = false;
    while (waiting != 0 and !limit_met) {
        var cqes: [ring_entries]linux.io_uring_cqe = undefined;
        const n = try os.uring.wait(io, &cqes);
        for (cqes[0..n]) |cqe| {
            if (cqe.user_data == let_go_limit_tag) {
                limit_met = true;
                continue;
            }
            if (cqe.user_data >= polls) continue;
            const i: usize = @intCast(cqe.user_data);
            if (!armed[i]) continue;
            armed[i] = false;
            waiting -= 1;
        }
    }
    if (waiting == 0) return;
    for (armed, 0..) |is, i| {
        if (is) log.warn("the poll of {s} was not taken back within {d} ms: its node may not open again at once", .{ pollName(i), config.control.let_go_within_ms });
    }
}

/// What a poll of the ring waits on, by its place: a link's node, the touch screen's device,
/// or a jog's node for its display's frame.
fn pollName(i: usize) []const u8 {
    if (i < board.links.count) return board.links.table[i].node;
    if (i == touch_tag) return "the touch screen's device";
    return "a jog's node, for its display's frame";
}

/// A link's records, to a count a wake: each reply to the decoder, each change to the step.
fn read(self: *Controls, i: usize) void {
    const link = &self.links[i];
    const of = board.links.table[i];
    var taken: u32 = 0;
    while (taken < config.control.records_a_wake) : (taken += 1) {
        switch (link.next()) {
            .record => |r| switch (r) {
                .frame => |frame| {
                    var changes: [control_map.max_changes]control_map.Change = undefined;
                    for (self.decoder.feed(of.id, frame, &changes)) |change| {
                        if (!self.takenByMachine(change)) self.feed(.{ .control = change });
                    }
                },
                // whether a device answers is the driver's to say and the links' to count; the
                // mixer's word on what is heard stands only while it does
                .state => |said| if (of.id == .mixer) self.feed(.{ .mixer_answers = said.now == .answering }),
            },
            .skipped => {},
            .nothing => break,
            .gone => {
                log.warn("{s} has gone: it is opened again when it is back", .{of.node});
                break;
            },
        }
    }
    self.publish();
}

/// The touch screen's reports, to a count of reads a wake: each a pixel of the panel or a
/// lift, timed as it is read, to the step.
fn readTouch(self: *Controls) void {
    var taken: u32 = 0;
    while (taken < config.control.records_a_wake) : (taken += 1) {
        var reports: [TouchDevice.events_a_read]touch_input.Report = undefined;
        switch (self.touch.read(&reports)) {
            .reports => |got| for (got) |report| {
                const at: ?touch_input.Point = switch (report) {
                    .held => |h| touch_input.calibrate(h.x, h.y),
                    .lifted => null,
                };
                self.feed(.{ .touch = .{ .at = at, .t_ns = os.sys.monotonicNs() } });
            },
            .nothing => break,
            .gone => {
                log.warn("the touch screen's device has gone: it is looked for again", .{});
                break;
            },
        }
    }
    self.publish();
}

/// Whether a change is the machine's owner's and not the step's: the standby key. Pressed
/// with a deck's SHIFT held it asks standby; alone it does nothing. SHIFT itself is the
/// step's too: its level is only noted here.
fn takenByMachine(self: *Controls, change: control_map.Change) bool {
    switch (change.control) {
        .shift => |deck| self.shift[@backingInt(deck)] = change.value != 0,
        .standby => {
            const pressed = !change.level and change.value != 0;
            const shifted = for (self.shift) |held| {
                if (held) break true;
            } else false;
            if (pressed and shifted) self.runMachine(.{ .standby_key = change.t_ns / std.time.ns_per_ms });
            return true;
        },
        else => {},
    }
    return false;
}

/// One input to the step, and what it says carried out: the one way anything this thread
/// reads becomes something done.
pub fn feed(self: *Controls, input: step.Input) void {
    // what an input makes a deck's event of happened when the input did: a control's change
    // and a touch at the time they were read at, the rest now
    const ns = switch (input) {
        .control => |change| change.t_ns,
        .touch => |t| t.t_ns,
        .decks, .preferences, .listing, .pairing, .browse_refused, .mixer_answers, .play_asked => os.sys.monotonicNs(),
    };
    self.apply(step.step(&self.state, input), ns);
    if (self.state.changed != self.published_changed and self.kept_due == 0) self.publishPreferences();
}

/// Each deck as its last report says, kept for the owner, and given the step with the time,
/// `now_ms` of the monotonic clock. A deck is being played while its thread writes, its motor
/// is asked to turn and its track moves: one held still under a hand is not, nor is a paused
/// one a hand turns.
pub fn seeDecks(self: *Controls, now_ms: u64) void {
    for (self.decks, &self.decks_seen, &self.playing) |deck, *seen, *playing| {
        var report: engine.Report = undefined;
        if (deck.report.read(&report) == null) continue;
        seen.* = .{
            .phase = report.phase,
            .silent = report.step == 0,
            .clocked = report.clock.edge_frames > 0,
            .playing = report.view.transport == .playing,
        };
        playing.* = .{ .of = report.view.of, .playing = report.phase == .running and seen.playing and !seen.silent };
    }
    self.feed(.{ .decks = .{ .since_start_ms = now_ms, .playing = self.playing } });
}

/// What the decks hold that a drive keeps, as their reports say: the decks' own, kept from
/// here. QUANTIZE is the left deck's, its key one for both; a tempo range is each deck's.
/// The screen and the jogs read each deck's levels in its report. After either key the
/// settings are kept once the deck says what it made of it, or `kept_ticks` ticks on if it
/// has said nothing new (QUANTIZE pressed twice, TEMPO RANGE gone all the way round, or a
/// press lost).
fn seeLevels(self: *Controls) void {
    var moved = false;
    var report: engine.Report = undefined;
    for (&self.decks, &self.kept.tempo_range, std.enums.values(board.Deck)) |*of, *range, deck| {
        if (of.report.read(&report) == null) continue;
        if (deck == .left and self.kept.quantize != report.view.quantize) {
            self.kept.quantize = report.view.quantize;
            moved = true;
        }
        if (range.* != report.view.range) {
            range.* = report.view.range;
            moved = true;
        }
    }
    if (moved) {
        // what a hand has changed is kept as the deck now says it, whenever it says it
        self.kept_due = 0;
        if (self.state.changed != 0) self.publishPreferences();
    } else if (self.kept_due != 0) {
        self.kept_due -= 1;
        if (self.kept_due == 0 and self.state.changed != self.published_changed) self.publishPreferences();
    }
}

/// The settings kept on a drive, as the step holds them and the decks report, published
/// for the disk thread, and the thread woken to see them.
fn publishPreferences(self: *Controls) void {
    const held = step.preferences(&self.state, self.kept);
    self.shared.preferences.publish(&held);
    self.published_changed = self.state.changed;
    os.sys.signal(self.disk.wake);
}

/// What is looked at on a period: a link to open again; each deck's lane and the decks'
/// reports, for the step; what is owed.
fn onTick(self: *Controls) void {
    for (&self.links) |*link| {
        if (!link.isOpen() and link.open()) switch (link.reader.link) {
            // a jog opened again is told what its deck holds afresh, its records numbered on
            .jog_l, .jog_r => |id| {
                const jog_of = &self.jogs[@backingInt(deckOfJog(id))];
                // a record never sent keeps its number, whichever of the link's polls answered first
                // field by field: the value holds a picture, never to be copied on the stack
                const number = if (jog_of.pending) |kept| kept.number else jog_of.sender.number;
                jog_of.sender = .{ .number = number };
                jog_of.pending = null;
                jog_of.budget = 0;
                jog_of.fault_said = false;
            },
            .mixer => self.runMachine(.mixer_reopened),
            // the driver holds no state of a program's for a node opened anew: sent again
            .erp => self.erp_sent = null,
        };
    }
    // a mixer setting changed since its frame was taken: written again, one write that the
    // driver then repeats; one not taken yet is tried again at the next tick
    if (self.mixer_sent) |sent| if (!std.meta.eql(sent, self.state.mixer)) {
        _ = self.writeMixer();
    };
    self.viewJogs();
    // the device is found by reading the kernel's input devices' names: not at every tick
    const now = os.sys.monotonicNs();
    if (self.touch.fd == null and now -% self.touch_sought_ns >= config.control.touch_seek_ms * std.time.ns_per_ms) {
        self.touch_sought_ns = now;
        if (self.touch.open()) log.info("the touch screen's device is open", .{});
    }
    self.look();
    self.showLights();
    self.publish();
}

/// The lights that are not the jogs' or the mixer's, each carrier written when what it is to
/// show differs from what it last took: the erp controller's state, and the twelve lines.
fn showLights(self: *Controls) void {
    self.lights.surface = .{ .quantize = self.kept.quantize, .browser = self.state.browser != null, .menu = self.state.menu != null };
    _ = self.sendErp();
    self.lines.show(self.lights.linesAt());
}

/// The erp controller's state as it is to stand now: each deck's lights, and the mute's
/// release as the machine's owner last asked it.
fn erpState(self: *const Controls) Link.ErpState {
    return .{
        .lights = self.lights.erpAt(os.sys.monotonicNs() / std.time.ns_per_ms),
        .mute_off = @intFromBool(self.release_asked),
        .standby_light = 0,
    };
}

/// The erp controller's state given to the driver if it differs from the one last taken:
/// one call, which returns at once, and the driver sends it from its next transfer. False
/// while the node is not open or the driver refuses; the next tick tries again.
fn sendErp(self: *Controls) bool {
    const erp = &self.links[@backingInt(board.links.Id.erp)];
    if (!erp.isOpen()) return false;
    const state = self.erpState();
    if (self.erp_sent) |sent| if (std.meta.eql(sent, state)) return true;
    const e = erp.erpSet(&state);
    if (e != .SUCCESS) {
        if (!self.erp_refused_said) log.err("{s}: the lights and the mute's release were not taken: {t}", .{ board.links.of(.erp).node, e });
        self.erp_refused_said = true;
        return false;
    }
    self.erp_refused_said = false;
    self.erp_sent = state;
    return true;
}

/// A deck that lost events told so once it has room; whether each deck's lane is
/// loading, as the disk thread last published it; the decks as their reports say, fed to the
/// step; then what the machine sees, and what is owed the outputs.
pub fn look(self: *Controls) void {
    for (std.enums.values(board.Deck)) |deck| self.recover(deck);
    const page = self.disk.browser;
    if (self.browser_seen != page.generation()) {
        var read_page: loader.browser.View = undefined;
        if (page.read(&read_page)) |generation| {
            self.browser_seen = generation;
            self.feed(.{ .listing = &read_page });
        }
    }
    if (self.net) |n| {
        var p: network.pairing.Pairing = undefined;
        if (n.pairing.read(&p) != null) self.feed(.{ .pairing = p });
    }
    for (std.enums.values(board.Deck)) |deck| {
        var said: loader.lane.Said = undefined;
        // a state that cannot be read whole this time is no news until the next
        if (self.disk.lanes[loader.lane.of(deck)].read(&said) != null) self.jogs[@backingInt(deck)].loading = said.asked == .loading;
    }
    // the settings a drive held, once each time the disk thread reads a drive's
    var kept: loader.preferences.Preferences = undefined;
    if (self.disk.read.read(&kept)) |generation| if (self.read_seen != generation) {
        self.read_seen = generation;
        self.feed(.{ .preferences = kept });
    };
    const now_ms = os.sys.monotonicNs() / std.time.ns_per_ms;
    // its node gone, until the driver of one added again says that it answers
    if (!self.links[@backingInt(board.links.Id.mixer)].isOpen()) self.feed(.{ .mixer_answers = false });
    self.seeDecks(now_ms);
    self.seeLevels();
    const erp = &self.links[@backingInt(board.links.Id.erp)];
    // what the driver holds of the state last given: carried, and the mute open
    const held = if (erp.isOpen()) erp.outputsState() else null;
    var drawn: Draw.Said = undefined;
    if (self.screen.read(&drawn) != null) {
        self.screen_seen = .{ .shown = drawn.frames > 0, .dark = drawn.dark };
    } else if (self.screen.generation() != 0) {
        // its first word comes once a frame was shown, whole yet or not
        self.screen_seen.shown = true;
    }
    // every jog whose node is open written a dark frame, as the stop's dark step asks
    var jogs_dark = true;
    for (self.jogs, std.enums.values(board.Deck)) |j, deck| {
        if (self.links[@backingInt(jog_display.linkOf(deck))].isOpen() and !j.dark_written) jogs_dark = false;
    }
    self.runMachine(.{ .seen = .{
        .now_ms = now_ms,
        .erp_open = erp.isOpen(),
        .erp_carried = if (held) |o| o.carried else false,
        .mute_open = if (held) |o| o.mute_open else false,
        .mixer_gone = self.links[@backingInt(board.links.Id.mixer)].goneOut(),
        .decks = self.decks_seen,
        .screen_shown = self.screen_seen.shown,
        .screen_dark = self.screen_seen.dark,
        .jogs_dark = jogs_dark,
    } });
}

/// Each deck's jog view made from its report, and each jog given this tick's frames. A
/// report that cannot be read whole this time leaves the view as it was.
fn viewJogs(self: *Controls) void {
    const now_ns = os.sys.monotonicNs();
    const now_ms = now_ns / std.time.ns_per_ms;
    for (self.decks, &self.jogs, std.enums.values(board.Deck)) |deck, *jog_of, which| {
        // the track's grid, its file's, taken when the lane's marks have been published anew
        const marks = &self.disk.marks[loader.lane.of(which)];
        if (marks.generation() != jog_of.marks_seen) {
            if (marks.read(&self.marks_read)) |read_at| {
                jog_of.marks_seen = read_at;
                jog_of.grid = self.marks_read.marks.grid;
                jog_of.grid_of = self.marks_read.of;
            }
        }
        // the deck's hot cues, taken when it has published its points anew
        if (deck.points.generation() != jog_of.points_seen) {
            var points: engine.report.Points = undefined;
            if (deck.points.read(&points)) |read_at| {
                jog_of.points_seen = read_at;
                jog_of.hot = jog_view.hotCuesOf(&points);
                jog_of.hot_of = points.of;
            }
        }
        var report: engine.Report = undefined;
        if (deck.report.read(&report) != null) {
            // another load's grid is not this track's
            const known = report.view.of != null and std.meta.eql(jog_of.grid_of, report.view.of);
            jog_of.view = jog_view.of(report, if (known) &jog_of.grid else null, now_ns);
            jog_of.deck = report.view;
        }
        // the lights take the deck as it is seen at this tick, its lane's loading, and the
        // hot cues of the track it holds: another load's points are none of this track's
        var hot: deck_lights.Hot = @splat(false);
        if (jog_of.deck.of != null and std.meta.eql(jog_of.hot_of, jog_of.deck.of)) {
            for (&hot, jog_of.hot) |*set, at| set.* = at != null;
        }
        self.lights.seen(which, &jog_of.deck, hot, jog_of.loading, now_ms);
        jog_of.budget = config.control.jog_frames_a_tick;
        // the strip, made again only when the overview has moved and is whole
        const published = &self.disk.overviews[loader.lane.of(which)];
        const generation = published.generation();
        if (generation == jog_of.overview_seen) continue;
        if (published.read(&self.overview_read)) |read_at| {
            jog_of.overview_seen = read_at;
            jog_of.strip_made = jog_view.stripOf(&self.overview_read, &jog_of.strip);
        }
    }
    for (&self.jogs, std.enums.values(board.Deck)) |*jog_of, which| self.takeArt(jog_of, which);
}

/// The deck's lane's picture, read when its slot has moved: taken when it is a JPEG of the
/// form the jog shows, and nothing shown otherwise (the owner's; spec/jog-display.md, "The
/// artwork (`33`)").
fn takeArt(self: *Controls, jog_of: *JogDisplay, deck: board.Deck) void {
    const published = &self.disk.artworks[loader.lane.of(deck)];
    if (published.generation() == jog_of.art_seen) return;
    const read_at = published.read(&self.artwork_read) orelse return;
    jog_of.art_seen = read_at;
    const got = &self.artwork_read;
    if (got.of == null or got.len == 0 or !jog_display.pictureFits(got.jpeg())) {
        jog_of.art.of = null;
        return;
    }
    const art = &jog_of.art;
    @memcpy(art.bytes[0..got.len], got.jpeg());
    art.len = got.len;
    art.of = got.of;
    jog_of.art_taken +%= 1;
}

/// What this thread does with each link: it reads and writes the power controller's and the
/// mixer's; a jog's it only writes, the display's frames, since the jog is
/// read by its deck (spec/controls.md, "The node's two opens").
fn useOf(id: board.links.Id) Link.Use {
    return switch (id) {
        .erp, .mixer => .read_write,
        .jog_l, .jog_r => .write,
    };
}

fn deckOfJog(id: board.links.Id) board.Deck {
    return switch (id) {
        .jog_l => .left,
        .jog_r => .right,
        .erp, .mixer => unreachable,
    };
}

/// The deck's jog's node has said it takes a frame: the next one, from the view as it
/// stands, written without waiting. One refused because the last still waits is kept and
/// written first next time; each try spends one of the tick's frames, so a node that keeps
/// refusing costs the thread a count of wakes a tick and no more.
fn writeJog(self: *Controls, deck: board.Deck) void {
    const jog_of = &self.jogs[@backingInt(deck)];
    const link = &self.links[@backingInt(jog_display.linkOf(deck))];
    if (jog_of.budget == 0) return;
    jog_of.budget -= 1;
    const picture: ?jog_display.Picture = if (jog_of.art.of) |of| .{ .of = @bitCast(of), .serial = jog_of.art_taken, .jpeg = jog_of.art.jpeg() } else null;
    const hot: ?jog_display.Sender.Hot = if (jog_of.hot_of) |of| .{ .of = @bitCast(of), .at = jog_of.hot } else null;
    var record = jog_of.pending orelse jog_of.sender.next(jog_of.view, .{ .strip = if (jog_of.strip_made) &jog_of.strip else null, .picture = picture, .hot_cues = hot });
    // a status kept from a refused write says the view as it is now
    switch (record.body) {
        .status => {
            record.body = .{ .status = jog_of.view };
            record.held = jog_of.view.track == .loaded;
        },
        .cue_points, .memory_hot_cues, .hot_cues, .strip_clear, .artwork_clear, .strip, .artwork => {},
    }
    const mode = self.state.jog_display;
    const now_ms = os.sys.monotonicNs() / std.time.ns_per_ms;
    var frame: [jog_display.frame_len]u8 = undefined;
    jog_display.frame(record, deck, mode, self.lights.jogAt(deck, now_ms), jog_of.deck.slip_on, &frame);
    switch (link.write(&frame)) {
        .wrote => {
            jog_of.pending = null;
            jog_of.fault_said = false;
            if (self.lights.dark) jog_of.dark_written = true;
        },
        .busy => jog_of.pending = record,
        .failed => |e| {
            jog_of.pending = record;
            jog_of.budget = 0;
            if (!jog_of.fault_said) log.warn("{s}: its display's frame was not written ({t}): tried again at the next tick, the node opened again if it went", .{ board.links.of(link.reader.link).node, e });
            jog_of.fault_said = true;
        },
    }
}

fn apply(self: *Controls, effects: step.Effects, ns: u64) void {
    for (effects.slice()) |effect| switch (effect) {
        .deck => |to| {
            // QUANTIZE or TEMPO RANGE pressed: what is kept waits for the deck's word on it
            if (to.command == .quantize or to.command == .tempo_range) self.kept_due = kept_ticks;
            self.send(to.deck, .at(ns, to.command));
        },
        .disk => |request| self.ask(request),
        .net => |request| if (self.net) |n| {
            if (n.requests.push(&request)) {
                os.sys.signal(n.wake);
            } else self.requests_dropped +%= 1;
        },
    };
}

/// One event to the owner of the machine's state, and what it says carried out: a frame
/// written (and told when the driver took it), the outputs asked, the jogs let write, a
/// line said.
fn runMachine(self: *Controls, event: machine.Event) void {
    const effects = self.owner.next(event);
    for (effects.slice()) |effect| switch (effect) {
        .write => |frame| {
            const link = &self.links[
                @backingInt(switch (frame) {
                    .mixer_settled => board.links.Id.mixer,
                })
            ];
            if (!link.isOpen()) continue;
            // one the driver did not take yet is asked again at the next tick
            if (self.writeMixer()) self.runMachine(.{ .taken = frame });
        },
        .outputs => |open| self.outputs(open),
        .fade => for (self.decks) |deck| deck.told.fade(),
        .start => for (self.decks) |deck| deck.told.start(),
        .dark => {
            self.lights.dark = true;
            for (&self.jogs) |*j| j.dark_written = false;
        },
        .power_off => self.askPowerOff(),
        .say => |line| switch (line.what) {
            .starting, .stopping => machine_log.info("{s}", .{machine.Line.words(line.what)}),
            .erp_waiting, .mixer_waiting, .streams_waiting, .screen_waiting, .release_refused, .decks_waiting => machine_log.warn("{s} ({d} ms)", .{ machine.Line.words(line.what), line.ms }),
            else => machine_log.info("{s} ({d} ms)", .{ machine.Line.words(line.what), line.ms }),
        },
    };
}

/// The mixer written its frame with the step's settings and the lights' level for its
/// buttons, never waiting: true when the driver took it, and those settings are then the ones
/// it carries. A refusal other than the frame before still waiting is said.
fn writeMixer(self: *Controls) bool {
    const link = &self.links[@backingInt(board.links.Id.mixer)];
    if (!link.isOpen()) return false;
    const now = self.state.mixer;
    switch (link.write(&control_links.mixer_frame.of(now, self.lights.mixerButtons()))) {
        .wrote => {
            self.mixer_sent = now;
            return true;
        },
        .busy => return false,
        .failed => |e| {
            log.err("{s}: the mixer's frame was not written: {t}", .{ board.links.of(.mixer).node, e });
            return false;
        },
    }
}

/// An event onto its deck's ring. A ring with no room is a deck whose thread has not turned
/// for at least four of its turns' worth of events (`deck.command_ring` over
/// `deck.commands_a_turn`): the event is dropped and counted, said once, and every event
/// after it until the deck has been told (`recover`).
fn send(self: *Controls, deck: board.Deck, event: engine.command.Sent) void {
    const d = @backingInt(deck);
    self.recover(deck);
    if (!self.lost[d] and self.decks[d].commands.push(&event)) return;
    self.events_dropped +%= 1;
    step.unsent(&self.state, deck, event.command);
    if (!self.lost[d]) log.warn("the {t} deck's ring is full: its events are dropped and counted until it has room, and it is then told to let go what it holds and sent its levels", .{deck});
    self.lost[d] = true;
}

/// A deck that lost events is told so once its ring has room for all of this: `released`,
/// for a key's let-go may have been lost, then every level as it stands, for a level's
/// change may have been, and a drive's kept tempo range that was dropped. A tempo range is
/// its deck's own and is not among the levels: a press of its key that was dropped did
/// nothing, and one that was sent is not undone.
fn recover(self: *Controls, deck: board.Deck) void {
    const d = @backingInt(deck);
    if (!self.lost[d]) return;
    const ring = self.decks[d].commands;
    const levels = step.levels(&self.state, deck, self.kept.quantize);
    if (engine.command.Ring.capacity - ring.len() < 1 + levels.len) return;
    // told now: after every event the deck has been sent
    const now = os.sys.monotonicNs();
    std.debug.assert(ring.push(&.at(now, .released)));
    for (levels.slice()) |level| std.debug.assert(ring.push(&.at(now, level)));
    step.levelsSent(&self.state, deck);
    self.lost[d] = false;
}

/// A request onto the disk thread's ring, and the thread woken. One the ring has no room
/// for is counted: the press that asked it is lost, and LOAD is pressed again. A play is
/// neither: nobody pressed it, and the step asks it again at the next tick.
fn ask(self: *Controls, request: loader.Request) void {
    if (self.disk.requests.push(&request)) {
        os.sys.signal(self.disk.wake);
        if (request == .played) self.feed(.{ .play_asked = request.played.deck });
    } else if (request != .played) {
        self.requests_dropped +%= 1;
        if (request == .browse) self.feed(.browse_refused);
    }
}

/// The outputs asked open or muted of the erp controller, and said, with how long the
/// call took; the owner told whether it was made. Asking again is the owner's. It is the
/// state call, with the lights as they stand: open asks the mute's release; muted takes
/// the request back with the lights dark, which the stop's dark step has made them.
fn outputs(self: *Controls, open: bool) void {
    const began = os.sys.monotonicNs();
    self.release_asked = open;
    if (self.sendErp()) {
        const now = os.sys.monotonicNs();
        // what the state does, by the erp controller's firmware: the release asked opens
        // the mute; the request taken back closes nothing
        log.info("{s} ({d} ms)", .{ if (open) "the running state taken: the mute's release asked" else "the wound-down state taken: the lights dark; the mute is not closed by it", (now - began) / std.time.ns_per_ms });
        self.runMachine(.{ .outputs_done = .{ .open = open, .now_ms = now / std.time.ns_per_ms } });
        return;
    }
    self.runMachine(.outputs_refused);
}

/// Standby asked: the supervisor is sent the signal of a power-off (`os.power.askPowerOff`).
/// Its stop then tells this program to stop, as at any end.
fn askPowerOff(self: *Controls) void {
    self.standby_asked = true;
    const pid = self.shared.supervisor orelse return machine_log.warn("standby: no supervisor to ask for the power-off; nothing is done", .{});
    const e = os.power.askPowerOff(pid);
    if (e != .SUCCESS) machine_log.err("standby: the supervisor (pid {d}) could not be asked for the power-off ({t})", .{ pid, e });
}

/// What this thread says of itself, published whole. The published value has one writer:
/// this is the thread's own to call while it runs, and a test's with no thread running.
pub fn publish(self: *Controls) void {
    var said: Said = .{
        .overlays = undefined,
        .touch = self.touch.fd != null,
        .menu = self.state.menu,
        .browser = self.state.browser,
        .jog_display = self.state.jog_display,
        .mixer = self.state.mixer,
        .outputs = if (self.owner.outputsOpen()) .up else .down,
        .machine = self.owner.state,
        .dark = self.lights.dark,
        .standby_asked = self.standby_asked,
        .events_dropped = self.events_dropped,
        .requests_dropped = self.requests_dropped,
        .uncharted = self.decoder.uncharted,
    };
    for (&said.replies, &said.written, &self.links) |*n, *w, *link| {
        n.* = link.reader.frames;
        w.* = link.written;
    }
    for (&said.trouble, Said.read_links) |*trouble, id| {
        const reader = &self.links[@backingInt(id)].reader;
        trouble.* = .{ .lost = reader.lost, .malformed = reader.malformed, .unknown = reader.unknown };
    }
    const now: MonoNs = .from(os.sys.monotonicNs());
    for (&said.overlays, self.state.controls) |*o, d| o.* = .{ .vinyl = d.vinyl, .overlay = d.overlay, .knob = d.knob(now) };
    self.shared.said.publish(&said);
}
