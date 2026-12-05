//! The controls thread (`deck-controls`): the thread that reads the control surface's
//! links but the jogs, and sends each deck its events and levels. It waits in its own ring
//! and nowhere else. On that ring: each link's node it reads, readable when a record waits;
//! each jog's, writable for its display; the touch screen's input device; a tick; and its
//! own wake.
//!
//! What decides is `control/step.zig`, one pure function; this file feeds it each input and
//! carries out each effect. A link's reply goes to the control map's decoder, each change
//! it tells to the step. An event the step names goes onto that deck's ring, of which this
//! thread is the one producer; a deck's levels (SHIFT, its times, the slider) are published
//! in its surface, which this thread alone writes; a load it names is asked of the disk
//! thread, on that thread's ring, of which this thread is the one sender too. On the tick it
//! reads each deck's lane as the disk thread published it and the decks' reports, for the
//! step's sake, and opens again a link whose node went.
//!
//! It opens all five links, each once, with its idle frame written at the open: the power
//! controller's, the panel's and the mixer's to read and write, and each jog's write-only.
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
const config = @import("../config.zig");
const Thread = @import("../app/Thread.zig");
const engine = @import("../engine/root.zig");
const loader = @import("../disk/root.zig");
const network = @import("../net/root.zig");
const control_links = @import("../links/root.zig");
const step = @import("../control/step.zig");
const settings = @import("../control/settings.zig");
const targets = @import("../scene/targets.zig");
const jog_view = @import("../control/jog_view.zig");
const waveform = @import("../waveform/overview.zig");
const touch_input = control_links.touch;
const TouchDevice = control_links.TouchDevice;

const linux = std.os.linux;
const log = std.log.scoped(.controls);
const Link = control_links.Link;
const control_map = control_links.control_map;
const jog_display = control_links.jog_display;

const Controls = @This();

/// The thread's name, as the kernel shows it.
pub const name = "deck-controls";

/// What the thread is handed of a deck, and all it holds of one: the ring it sends events
/// on, the surface it publishes the deck's levels in, and the report it reads.
pub const Deck = struct {
    commands: *engine.command.Ring,
    surface: *rt.Published(engine.command.Surface),
    report: *rt.Published(engine.Report),
};

/// What the thread is handed of the disk thread: the ring its requests go on and the
/// counter that wakes it, each lane's state as it publishes it, and the settings it read
/// from a drive.
pub const Disk = struct {
    requests: *loader.request.Ring,
    wake: i32,
    lanes: *[lane_count]rt.Published(loader.lane.Said),
    read: *rt.Published(loader.preferences.Preferences),
    /// Each lane's overview as the loader makes it: what a jog's strip is made from.
    overviews: *[lane_count]rt.Published(waveform.Overview),
    /// Each lane's embedded picture as the loader found it: what a jog's artwork is.
    artworks: *[lane_count]rt.Published(loader.lane.Artwork),
    browser: *rt.Published(loader.browser.View),

    /// The arena's lanes: a stem of a deck each.
    pub const lane_count = board.decks * config.deck.stems;
};

pub const Net = struct {
    requests: *network.request.Ring,
    wake: i32,
    pairing: *rt.Published(network.pairing.Pairing),
};

/// What the thread says of itself, published at each tick.
pub const Said = struct {
    /// Each deck's brake, start and lift, BEAT, the lock, the knob's place and the overlay's
    /// times: what the screen's overlay is drawn from. The tempo and its lock are the deck's,
    /// in its report.
    settings: [board.decks]settings.Settings = @splat(.{}),
    /// Which each deck's VINYL SPEED ADJUST sets as this was published.
    knob: [board.decks]settings.Knob = @splat(.brake),
    /// The settings menu and file navigator, null while closed.
    menu: ?targets.Menu = null,
    browser: ?targets.Browser = null,
    /// What the jogs' displays show.
    jog_display: control_links.jog_display.Mode = .simple,
    /// Whether the touch screen's input device is open.
    touch: bool = false,
    /// What was last asked of the analogue outputs.
    outputs: step.Outputs = .down,
    /// Events put on a deck's ring, and events a ring had no room for.
    sent: u32 = 0,
    dropped: u32 = 0,
    /// Requests put on the disk thread's ring, and requests it had no room for.
    asked: u32 = 0,
    refused: u32 = 0,
    /// Changes of a control the step has no rule for.
    unruled: u32 = 0,
    /// Replies in which a byte no row of the map reads changed.
    uncharted: u32 = 0,
    /// Replies read, a link: what the stats print as each link's frames.
    replies: [board.links.count]u32 = @splat(0),
    /// Frames written, a link: what the stats print as each link's `written`.
    written: [board.links.count]u32 = @splat(0),
};

/// What every other thread reaches of this one. Placed once, by whoever starts it.
pub const Shared = struct {
    said: rt.Published(Said) = .{},
    /// What the controller holds of the settings kept on a drive, which the disk thread
    /// writes there: published at the thread's start, and after each change a hand makes.
    preferences: rt.Published(loader.preferences.Preferences) = .{},
    /// The counter the thread's ring wakes on: added to when it is asked to stop.
    wake: i32,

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
const ring_entries = 32;

comptime {
    // every poll and its taking back at once, with the wake and the tick
    std.debug.assert(ring_entries >= 2 * polls + 2);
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
    /// The strip of the deck's load, once its overview was whole; and the overview's
    /// generation last read, so it is read again only when it has moved.
    strip: jog_display.Strip = undefined,
    has_strip: bool = false,
    overview_seen: u32 = 0,
    /// The picture of the deck's load when it is of the form the jog shows; the count of
    /// pictures taken, which tells the sender one has come; the slot's generation last read.
    art: loader.lane.Artwork = .{},
    has_art: bool = false,
    art_taken: u32 = 0,
    art_seen: u32 = 0,
};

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
/// What is still to be asked of the outputs: the power controller's node was not open.
outputs_owed: ?step.Outputs = null,
/// Each deck's phase as its report last gave it; null until it has published one.
phase: [board.decks]?engine.report.Phase = @splat(null),
/// Whether each deck's last report was of a silent block: its step 0.
silent: [board.decks]bool = @splat(false),
jogs: [board.decks]JogDisplay = @splat(.{}),
/// Where a lane's overview is read to, whole, before a strip is made of it: a read can meet
/// the loader publishing, and then what it copied is not used.
overview_read: waveform.Overview = .{},
/// Where a lane's picture is read to, whole, before it is taken: 32 KiB, in the thread's
/// value and not on its stack.
artwork_read: loader.lane.Artwork = .{},
sent: u32 = 0,
dropped: u32 = 0,
asked: u32 = 0,
refused: u32 = 0,
/// The step's count of a hand's changes when the settings were last published.
published_changed: u32 = 0,
/// The generation of the disk thread's settings last given to the step.
read_seen: ?u32 = null,
browser_seen: ?u32 = null,

/// Make the thread's value, in place. Nothing runs until `start`.
pub fn init(self: *Controls, shared: *Shared, decks: [board.decks]Deck, of_disk: Disk) void {
    self.* = .{ .shared = shared, .decks = decks, .disk = of_disk };
    for (&self.links, board.links.table) |*link, of| link.* = .init(of.id, useOf(of.id));
}

pub fn start(self: *Controls) std.Thread.SpawnError!void {
    try self.thread.start(Controls, self, null, body);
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
    for (std.enums.values(board.Deck)) |deck| self.publishSurface(deck);
    thread.inPlace();
    log.info("started", .{});

    var armed: struct { poll: [polls]bool = @splat(false), wake: bool = false, tick: bool = false } = .{};
    const tick: linux.kernel_timespec = .{ .sec = 0, .nsec = config.control.tick_ms * std.time.ns_per_ms };
    var stop_by: ?u64 = null;
    while (true) {
        if (thread.stopAsked() and stop_by == null) stop_by = os.sys.monotonicNs() + config.control.stop_within_ms * std.time.ns_per_ms;
        if (stop_by) |by| {
            const late = os.sys.monotonicNs() >= by;
            if (self.decksDone() or late) {
                if (late) log.warn("the decks did not say they were done within {d} ms: the outputs are taken down without it", .{config.control.stop_within_ms}) else log.info("stopping: the decks are done", .{});
                self.feed(.stopped);
                log.info("stopping: the outputs taken down; the links let go", .{});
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
    // each poll answers once, taken back or with a record that came meanwhile, and each
    // taking back answers too: no more completions than that are waited through
    var turns: u32 = 0;
    while (waiting != 0 and turns < 2 * polls + 2) : (turns += 1) {
        var cqes: [ring_entries]linux.io_uring_cqe = undefined;
        const n = try os.uring.wait(io, &cqes);
        for (cqes[0..n]) |cqe| {
            if (cqe.user_data >= polls) continue;
            const i: usize = @intCast(cqe.user_data);
            if (!armed[i]) continue;
            armed[i] = false;
            waiting -= 1;
        }
    }
    if (waiting != 0) log.warn("{d} polls were not taken back: their nodes may not open again at once", .{waiting});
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
                    for (self.decoder.feed(of.id, frame, &changes)) |change| self.feed(.{ .control = change });
                },
                // whether a device answers is the driver's to say and the links' to count
                .state => {},
            },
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

/// One input to the step, and what it says carried out: the one way anything this thread
/// reads becomes something done.
pub fn feed(self: *Controls, input: step.Input) void {
    self.apply(step.step(&self.state, input));
    if (self.state.changed != self.published_changed) self.publishPreferences();
}

/// The settings kept on a drive, as the step holds them, published for the disk thread,
/// and the thread woken to see them.
fn publishPreferences(self: *Controls) void {
    const held = step.preferences(&self.state);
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
            .power, .panel, .mixer => {},
        };
    }
    self.viewJogs();
    // the device is found by reading the kernel's input devices' names: not at every tick
    const now = os.sys.monotonicNs();
    if (self.touch.fd == null and now -% self.touch_sought_ns >= config.control.touch_seek_ms * std.time.ns_per_ms) {
        self.touch_sought_ns = now;
        if (self.touch.open()) log.info("the touch screen's device is open", .{});
    }
    self.look();
    self.publish();
}

/// Each deck's lane as the disk thread last published it, and the decks as their reports
/// say, each fed to the step; then what is owed the outputs.
pub fn look(self: *Controls) void {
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
        if (self.disk.lanes[loader.lane.of(deck, 0)].read(&said) != null) self.feed(.{ .lane = .{ .deck = deck, .said = said } });
    }
    // the settings a drive held, once each time the disk thread reads a drive's
    var kept: loader.preferences.Preferences = undefined;
    if (self.disk.read.read(&kept)) |generation| if (self.read_seen != generation) {
        self.read_seen = generation;
        self.feed(.{ .preferences = kept });
    };
    var ready = true;
    for (self.decks, &self.phase, &self.silent) |deck, *phase, *silent| {
        var report: engine.Report = undefined;
        if (deck.report.read(&report) != null) {
            phase.* = report.phase;
            silent.* = report.step == 0;
        }
        if (phase.* != .running or !silent.*) ready = false;
    }
    self.feed(.{ .decks = .{ .ready = ready, .since_start_ms = os.sys.monotonicNs() / std.time.ns_per_ms } });
    if (self.outputs_owed) |owed| self.outputs(owed);
}

/// Each deck's jog view made from its report, and each jog given this tick's frames. A
/// report that cannot be read whole this time leaves the view as it was.
fn viewJogs(self: *Controls) void {
    for (self.decks, &self.jogs, std.enums.values(board.Deck)) |deck, *jog_of, which| {
        var report: engine.Report = undefined;
        if (deck.report.read(&report) != null) jog_of.view = jog_view.of(report);
        jog_of.budget = config.control.jog_frames_a_tick;
        // the strip, made again only when the overview has moved and is whole
        const published = &self.disk.overviews[loader.lane.of(which, 0)];
        const generation = published.generation();
        if (generation == jog_of.overview_seen) continue;
        if (published.read(&self.overview_read)) |read_at| {
            jog_of.overview_seen = read_at;
            jog_of.has_strip = jog_view.stripOf(&self.overview_read, &jog_of.strip);
        }
    }
    for (&self.jogs, std.enums.values(board.Deck)) |*jog_of, which| self.takeArt(jog_of, which);
}

/// The deck's lane's picture, read when its slot has moved: taken when it is a JPEG of the
/// form the jog shows, and nothing shown otherwise (Colin, JDQ3).
fn takeArt(self: *Controls, jog_of: *JogDisplay, deck: board.Deck) void {
    const published = &self.disk.artworks[loader.lane.of(deck, 0)];
    if (published.generation() == jog_of.art_seen) return;
    const read_at = published.read(&self.artwork_read) orelse return;
    jog_of.art_seen = read_at;
    const got = &self.artwork_read;
    jog_of.has_art = got.of != null and got.len != 0 and jog_display.pictureFits(got.jpeg());
    if (!jog_of.has_art) return;
    @memcpy(jog_of.art.bytes[0..got.len], got.jpeg());
    jog_of.art.len = got.len;
    jog_of.art.of = got.of;
    jog_of.art_taken +%= 1;
}

/// What this thread does with each link: it reads and writes the power controller's, the
/// panel's and the mixer's; a jog's it only writes, the display's frames, since the jog is
/// read by its deck (spec/controls.md, "The node's two opens").
fn useOf(id: board.links.Id) Link.Use {
    return switch (id) {
        .power, .panel, .mixer => .read_write,
        .jog_l, .jog_r => .write,
    };
}

fn deckOfJog(id: board.links.Id) board.Deck {
    return switch (id) {
        .jog_l => .left,
        .jog_r => .right,
        .power, .panel, .mixer => unreachable,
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
    const picture: ?jog_display.Picture = if (jog_of.has_art) .{ .of = @bitCast(jog_of.art.of.?), .serial = jog_of.art_taken, .jpeg = jog_of.art.jpeg() } else null;
    var record = jog_of.pending orelse jog_of.sender.next(jog_of.view, .{ .strip = if (jog_of.has_strip) &jog_of.strip else null, .picture = picture });
    // a status kept from a refused write says the view as it is now
    switch (record.body) {
        .status => {
            record.body = .{ .status = jog_of.view };
            record.held = jog_of.view.track == .loaded;
        },
        .zeros_2d, .zeros_30, .length, .strip_clear, .artwork_clear, .strip, .artwork => {},
    }
    const mode = self.state.jog_display;
    var frame: [jog_display.frame_len]u8 = undefined;
    jog_display.frame(record, deck, mode, link.counter, &frame);
    switch (link.write(&frame)) {
        .wrote => {
            jog_of.pending = null;
            jog_of.fault_said = false;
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

/// Whether every deck that has ever published has said its last: nothing is waited for
/// from a deck that never ran.
fn decksDone(self: *const Controls) bool {
    for (self.phase) |phase| {
        const at = phase orelse continue;
        if (at != .done and at != .failed) return false;
    }
    return true;
}

fn apply(self: *Controls, effects: step.Effects) void {
    for (effects.slice()) |effect| switch (effect) {
        .deck => |to| self.send(to.deck, to.command),
        .surface => |deck| self.publishSurface(deck),
        .disk => |request| self.ask(request),
        .net => |request| if (self.net) |n| {
            if (n.requests.push(&request)) {
                os.sys.signal(n.wake);
            } else self.refused +%= 1;
        },
        .outputs => |up_or_down| self.outputs(up_or_down),
    };
}

/// An event onto its deck's ring. One it has no room for is counted: an event happened
/// once, and is not sent again.
fn send(self: *Controls, deck: board.Deck, command: engine.Command) void {
    if (self.decks[@backingInt(deck)].commands.push(&command)) self.sent +%= 1 else self.dropped +%= 1;
}

/// A deck's levels, as the step holds them, published for its thread.
fn publishSurface(self: *Controls, deck: board.Deck) void {
    const surface = step.surfaceOf(&self.state, deck);
    self.decks[@backingInt(deck)].surface.publish(&surface);
}

/// A request onto the disk thread's ring, and the thread woken. One the ring has no room
/// for is counted: the press that asked it is lost, and LOAD is pressed again.
fn ask(self: *Controls, request: loader.Request) void {
    if (self.disk.requests.push(&request)) {
        self.asked +%= 1;
        os.sys.signal(self.disk.wake);
    } else {
        self.refused +%= 1;
        if (request == .browse) self.feed(.browse_refused);
    }
}

/// The outputs asked of the power controller's link, and said, with how long the call took;
/// owed when its node is not open or the driver refuses, and said once until it is done.
fn outputs(self: *Controls, up_or_down: step.Outputs) void {
    const power = &self.links[@backingInt(board.links.Id.power)];
    const began = os.sys.monotonicNs();
    if (power.isOpen() and power.outputs(up_or_down == .up)) {
        const took_ms = (os.sys.monotonicNs() - began) / std.time.ns_per_ms;
        switch (up_or_down) {
            .up => log.info("the outputs are up ({d} ms)", .{took_ms}),
            .down => log.info("the outputs are down ({d} ms)", .{took_ms}),
        }
        self.outputs_owed = null;
        return;
    }
    if (self.outputs_owed != up_or_down) log.warn("the outputs could not be brought {s}: asked again at each tick", .{switch (up_or_down) {
        .up => "up",
        .down => "down",
    }});
    self.outputs_owed = up_or_down;
}

fn publish(self: *Controls) void {
    var said: Said = .{
        .settings = undefined,
        .knob = undefined,
        .touch = self.touch.fd != null,
        .menu = self.state.menu,
        .browser = self.state.browser,
        .jog_display = self.state.jog_display,
        .outputs = self.state.outputs,
        .sent = self.sent,
        .dropped = self.dropped,
        .asked = self.asked,
        .refused = self.refused,
        .unruled = self.state.unruled,
        .uncharted = self.decoder.uncharted,
    };
    for (&said.replies, &said.written, &self.links) |*n, *w, *link| {
        n.* = link.reader.frames;
        w.* = link.written;
    }
    const now_ms = os.sys.monotonicNs() / std.time.ns_per_ms;
    for (&said.settings, &said.knob, self.state.surface) |*s, *knob, d| {
        s.* = d.settings;
        knob.* = d.knob(now_ms);
    }
    self.shared.said.publish(&said);
}
