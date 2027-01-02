//! The controls thread (`deck-controls`): the thread that reads the control surface's
//! links but the jogs, and sends each deck its events and levels. It waits in its own ring
//! and nowhere else. On that ring: each link's node it reads, readable when a record waits;
//! each jog's, writable for its display; the touch screen's input device; the kernel's
//! device events, by which an input device that comes is found; each pointing device's
//! node, and the open of one; a tick; the time the pointing devices' summed motion is due
//! at; and its own wake.
//!
//! What decides is `control/step.zig`, one pure function; this file feeds it each input and
//! carries out each effect. A link's reply goes to the control map's decoder, each change
//! it tells to the step. An event the step names goes onto that deck's ring, of which this
//! thread is the one producer: a key, SHIFT, the slider and each vinyl time alike, in the
//! order they happened. A deck's SLIP and the decks' QUANTIZE are the decks' own, shown and
//! kept from their reports (`seeDecks`). A load the step names is asked of the disk
//! thread, on that thread's ring, of which this thread is the one sender too. On the tick it
//! reads the decks' reports, and of each deck's lane whether it is loading, for its jog's
//! lights, and opens again a link whose node went.
//!
//! The touch screen's device and the pointing devices are found by one look at the kernel's
//! input nodes at the start, and after it by the kernel's word of each node it adds: no
//! timer looks for one. A pointing device is a node with relative X and Y, and as many as
//! `config.control.input_devices` are open at once. Its node is opened by the ring's worker
//! and never in this thread's turn: the kernel's open of a USB input device sleeps 50 ms,
//! and the pads, the keys, the sliders, the jogs' displays and the lights wait on this
//! thread (`wantPointer`, `pointerOpened`). Their reports move one cursor, so their
//! motion is summed together and given the step as one motion no more often than core's
//! `constants.ui.motion_ms`; a button or a notch goes at once, after the motion before it
//! (`pointed`).
//!
//! It opens the four links (board/links.zig), each once: the erp controller's and the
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
const core = @import("zlktr_core");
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
const pointer_input = control_links.pointer;
const PointerDevice = control_links.PointerDevice;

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
    report: *core.rt.Published(engine.Report),
    points: *core.rt.Published(engine.report.Points),
};

/// What the thread is handed of the disk thread: the ring its requests go on and the
/// counter that wakes it, each lane's state as it publishes it, and the settings it read
/// from a drive.
pub const Disk = struct {
    requests: *loader.request.Ring,
    wake: i32,
    lanes: *[lanes]core.rt.Published(loader.lane.Said),
    read: *core.rt.Published(loader.preferences.Preferences),
    /// Each lane's overview as the loader makes it: what a jog's strip is made from.
    overviews: *[lanes]core.rt.Published(waveform.Overview),
    /// Each lane's embedded picture as the loader found it: what a jog's artwork is.
    artworks: *[lanes]core.rt.Published(loader.lane.Artwork),
    /// Each lane's marks as the loader read them: their grid gives a jog its track's tempo.
    marks: *[lanes]core.rt.Published(loader.lane.Marks),
    browser: *core.rt.Published(loader.browser.View),
};

pub const Net = struct {
    requests: *network.request.Ring,
    wake: i32,
    pairing: *core.rt.Published(network.pairing.Pairing),
};

/// The analogue outputs, as the machine's owner last confirmed them: `up` when open.
pub const Outputs = enum { down, up };

/// What the thread says of itself, published at each tick.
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
    /// The pixel of the panel a pointing device's cursor is on, its tip: null while none is
    /// shown. What the screen draws its arrow at.
    cursor: ?core.ui.Input.Place = null,
    /// Pointing devices open. And their reports read, and the motions of them given the step,
    /// the fewer for the summing: running totals from the program's start, which wrap.
    pointers: u8 = 0,
    pointer_reports: u32 = 0,
    pointer_motions: u32 = 0,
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
    /// Frames written, a link; the erp controller's, the states its driver took.
    written: [board.links.count]u32 = @splat(0),
    /// What went wrong at each link this thread reads (`read_links`), by its reader's counts:
    /// running totals from the program's start, which wrap. A link's line is said at the beat
    /// when one of its counts moves.
    trouble: [read_links.len]Trouble = @splat(.{}),

    /// The links this thread reads: the erp controller's and the mixer's. A jog's replies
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
    said: core.rt.Published(Said) = .{},
    /// What the controller holds of the settings kept on a drive, which the disk thread
    /// writes there: published at the thread's start, and after each change a hand makes.
    preferences: core.rt.Published(loader.preferences.Preferences) = .{},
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
/// the deck's index, then the kernel's device events, then each pointing device's node, by
/// its slot: the polls, `open_tag` of them, taken back at the stop. Then the open of a
/// pointing device's node and the close of one's descriptor, one of each at a time, which
/// are out or not as a poll is armed or not: they are no polls, so the stop waits for them
/// (`endAsides`) and takes nothing back. Then these.
const touch_tag = board.links.count;
const jog_write_tag = touch_tag + 1;
const devices_tag = jog_write_tag + board.decks;
const pointer_tag = devices_tag + 1;
const open_tag = pointer_tag + config.control.input_devices;
const close_tag = open_tag + 1;
/// The words that are armed or not: the polls, the open and the close.
const polls = close_tag + 1;
const wake_tag = polls;
const tick_tag = polls + 1;
/// The time the pointing devices' summed motion is due at.
const motion_tag = polls + 2;
/// The taking back of a poll, at the stop.
const let_go_tag = polls + 3;
/// The limit of the taking back, at the stop.
const let_go_limit_tag = polls + 4;
/// The limit of the wait for an open or a close still out, at the stop. A word of its own:
/// it can complete while the polls are taken back, whose own limit's word ends that.
const asides_limit_tag = polls + 5;
const ring_entries = config.control.ring_entries;

comptime {
    // the most requests out at once: every poll and its taking back, the open, the close,
    // the wake, the tick, the motion's time and the stop's two limits. With 12 polls,
    // 2 * 12 + 1 + 1 + 1 + 1 + 1 + 2 = 31
    std.debug.assert(ring_entries >= 2 * open_tag + 1 + 1 + 1 + 1 + 1 + 2);
}

/// A pointing device's slot: the device while one is open in it, the number of its node
/// (`eventN`), by which the kernel's word of a node is known to be of it, where the node's
/// open stands while the device is not open, and a descriptor of the slot's still to be
/// closed.
///
/// A slot is free when its device is not open, no open of its node is wanted or asked and
/// nothing of it is being closed. One that is not free is given to no other node. So the
/// completion of the open that is out finds the one slot that is `asked` as the asking
/// left it: the node's number is the one the open was asked with, and a descriptor is never
/// taken into a slot that was freed or given to another device meanwhile. The close's
/// completion finds its slot the same way.
const Pointer = struct {
    device: PointerDevice = .{},
    node: u32 = 0,
    opening: Opening = .none,
    closing: Closing = .none,
    /// The kernel named the node again while the slot held it and had no open device: its
    /// open was out (`asked`), or the descriptor of the device that went was still to be
    /// closed. The kernel gives a node's number to the next device as soon as the one that
    /// had it has gone, whoever still holds its node open (drivers/input/evdev.c,
    /// `evdev_disconnect`, `input_free_minor`), so that word is the next device's, and no
    /// other word of it comes: the node is wanted again, once, when the open has given no
    /// device or the close is done.
    said_again: bool = false,
    /// The node's path as its open is asked with it, which the kernel reads when the request
    /// is handed over: written at the asking, and as it is until then.
    path: [os.input.node_path_max]u8 = undefined,

    const Opening = enum {
        /// No open is wanted: the device is open, or the slot is free.
        none,
        /// The node is to be opened: its open is asked of the ring when no other is out.
        wanted,
        /// Its open is on the ring: the completion is this slot's.
        asked,
    };

    const Closing = union(enum) {
        /// Nothing of the slot's is to be closed.
        none,
        /// A descriptor that a device that went gave up, or that would not be taken as a
        /// device: its close is asked of the ring once the slot's poll has answered and no
        /// other close is out.
        wanted: i32,
        /// Its close is on the ring: the completion is this slot's.
        asked,
    };

    fn free(slot: *const Pointer) bool {
        return slot.device.fd == null and slot.opening == .none and slot.closing == .none;
    }

    /// At the thread's end, its polls taken back: the device closed, and a descriptor whose
    /// close was never asked. Here the close may wait.
    fn end(slot: *Pointer) void {
        slot.device.close();
        switch (slot.closing) {
            .wanted => |fd| os.sys.close(fd),
            .none, .asked => {},
        }
        slot.closing = .none;
    }
};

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
    grid: core.model.grid.Grid = .{ .none = .no_source },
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

shared: *Shared,
decks: [board.decks]Deck,
disk: Disk,
net: ?Net = null,
thread: Thread = .init(.{ .name = name, .cpu = board.cores.program, .class = .default, .stack_bytes = config.control.stack_bytes }),
links: [board.links.count]Link = undefined,
touch: TouchDevice = .{},
/// The pointing devices open, being opened or being closed, a slot each: as many at once as
/// there are slots.
pointers: [config.control.input_devices]Pointer = @splat(.{}),
/// A pointing device was refused for want of a slot, and it was said (`said`): said once
/// until a device that was open goes. Then, and when one is refused while a slot's
/// descriptor is still being closed, the nodes are to be looked at again (`look_owed`),
/// since the kernel says nothing more of the one refused: the loop looks once no descriptor
/// is still to be closed.
pointers_refused: enum { none, said, look_owed } = .none,
decoder: control_map.Decoder = .{},
state: step.State = .{},
/// The owner of the machine's state, which this thread runs.
owner: machine.Machine = .{},
/// The draw thread's published state, for the screen's step.
screen: *core.rt.Published(Draw.Said),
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
/// The lights: each deck's as its view was last seen, on the controls' clock in
/// milliseconds, the levels, and dark, as the owner last said at the stop: the screen and the
/// jogs' displays with them.
lights: Lights = .{},
/// The erp controller's state as the driver last took it from this thread: both decks'
/// light blocks, and the mute's release as the machine's owner last had it taken.
erp: deck_lights.Erp = .{},
/// The twelve key lights on the SoC's lines, as they were last written.
lines: deck_lights.Lines = .{},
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
read_seen: u32 = 0,
browser_seen: u32 = 0,
/// The pointing devices' motion summed since the last motion given the step: all of them
/// together, since they move one cursor.
motion: pointer_input.Summed = .{},
/// A pointing device's reports read, and the motions of them given the step: published.
pointer_reports: u32 = 0,
pointer_motions: u32 = 0,
/// The inputs of pointing devices given the step, a running total that wraps: a read
/// publishes when it moved.
pointer_given: u32 = 0,

/// Make the thread's value, in place. Nothing runs until `start`.
/// `screen` is the draw thread's published state, read for the machine's screen step.
pub fn init(self: *Controls, shared: *Shared, decks: [board.decks]Deck, of_disk: Disk, screen: *core.rt.Published(Draw.Said)) void {
    self.* = .{ .shared = shared, .decks = decks, .disk = of_disk, .screen = screen };
    for (&self.links, board.links.table) |*link, of| link.* = .init(of.id, useOf(of.id));
}

pub fn start(self: *Controls) std.Thread.SpawnError!void {
    try self.thread.start(Controls, self, body);
}

/// Ask the thread to stop and wait for it: the outputs are taken down first, once every
/// deck has said its fade is done.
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
    // however the thread ends, no light of the lines is left lit by it
    defer self.lines.show(.{});
    // the kernel's device events first, so that no input device that comes from here on is
    // missed; then one look at those that are there
    const devices = try os.uevent.open(null);
    defer os.sys.close(devices);
    defer self.touch.close();
    defer for (&self.pointers) |*slot| slot.end();
    self.seekDevices();
    if (self.touch.fd == null) log.warn("no input device \"{s}\" opens: touches are not read until the kernel says it has come", .{config.touch.name});
    self.viewJogs();
    self.publish();
    self.publishPreferences();
    thread.inPlace();
    log.info("started", .{});

    var armed: struct { poll: [polls]bool = @splat(false), wake: bool = false, tick: bool = false, motion: bool = false } = .{};
    const tick: linux.kernel_timespec = .{ .sec = 0, .nsec = config.control.tick_ms * std.time.ns_per_ms };
    // when the summed motion is due, on the monotonic clock: read by the kernel when the
    // request is handed over
    var motion_due: linux.kernel_timespec = undefined;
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
            const node = self.links[@backingInt(board.links.jogOf(deck))].node orelse continue;
            _ = try io.poll_add(tag, node, linux.POLL.OUT);
            armed.poll[tag] = true;
        }
        if (!armed.poll[devices_tag]) {
            _ = try io.poll_add(devices_tag, devices, linux.POLL.IN);
            armed.poll[devices_tag] = true;
        }
        // a device refused for want of a slot is looked for once the slot of one that went
        // is free, which is when its descriptor has been closed
        if (self.pointers_refused == .look_owed and !self.pointerClosing()) {
            self.pointers_refused = .none;
            self.seekDevices();
        }
        // a pointing device's node is opened by the ring's worker and never in this thread's
        // turn (`os.uring.openAside`): read-only, never to wait at a read, closed on exec.
        // One open is out at a time, so its completion is of the one slot asked
        if (!armed.poll[open_tag]) if (self.wantedPointer()) |slot| {
            try os.uring.openAside(&io, open_tag, os.input.nodePath(&slot.path, slot.node), os.input.open_flags);
            slot.opening = .asked;
            armed.poll[open_tag] = true;
        };
        // and a descriptor is closed by it, since the close of a node's last descriptor waits
        // in the kernel (`os.uring.closeAside`): once the slot's poll has answered, so that
        // the close and not the poll's answer is the last to let the node go. One at a time
        if (!armed.poll[close_tag]) for (&self.pointers, pointer_tag..) |*slot, tag| {
            if (armed.poll[tag]) continue;
            const fd = switch (slot.closing) {
                .wanted => |fd| fd,
                .none, .asked => continue,
            };
            try os.uring.closeAside(&io, close_tag, fd);
            slot.closing = .asked;
            armed.poll[close_tag] = true;
            break;
        };
        for (&self.pointers, pointer_tag..) |*slot, tag| {
            if (armed.poll[tag]) continue;
            const fd = slot.device.fd orelse continue;
            _ = try io.poll_add(tag, fd, linux.POLL.IN);
            armed.poll[tag] = true;
        }
        // one time for the motion summed and not yet due, and none while nothing is summed
        if (!armed.motion) if (self.motion.dueAt(motion_every_ns)) |due_ns| {
            motion_due = .{ .sec = @intCast(due_ns / std.time.ns_per_s), .nsec = @intCast(due_ns % std.time.ns_per_s) };
            _ = try io.timeout(motion_tag, &motion_due, 0, linux.IORING_TIMEOUT_ABS);
            armed.motion = true;
        };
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
            } else if (cqe.user_data == motion_tag) {
                armed.motion = false;
                self.motionAt(os.sys.monotonicNs());
                self.publish();
            } else if (cqe.user_data == touch_tag) {
                armed.poll[touch_tag] = false;
                self.readTouch();
            } else if (cqe.user_data == devices_tag) {
                armed.poll[devices_tag] = false;
                self.readDevices(devices);
            } else if (cqe.user_data == open_tag) {
                armed.poll[open_tag] = false;
                self.pointerOpened(cqe);
            } else if (cqe.user_data == close_tag) {
                armed.poll[close_tag] = false;
                self.pointerClosed(cqe);
            } else if (cqe.user_data >= pointer_tag and cqe.user_data < open_tag) {
                armed.poll[@intCast(cqe.user_data)] = false;
                self.readPointer(&self.pointers[@intCast(cqe.user_data - pointer_tag)]);
            } else if (cqe.user_data >= jog_write_tag and cqe.user_data < devices_tag) {
                armed.poll[@intCast(cqe.user_data)] = false;
                self.writeJog(@fromBackingInt(@intCast(cqe.user_data - jog_write_tag)));
            } else {
                armed.poll[@intCast(cqe.user_data)] = false;
                self.read(@intCast(cqe.user_data));
            }
        }
    }
    // the owner's stop has run, and the loop ended on its word that the machine is off: the
    // decks faded, the lights dark, the release taken back. Only now, and never in place of
    // any of it, is an open or a close still out waited for
    if (armed.poll[open_tag] or armed.poll[close_tag]) try self.endAsides(&io, &armed.poll);
    try letGo(&io, armed.poll[0..open_tag]);
    self.publish();
    log.info("stopped", .{});
}

/// A pointing device's open or close still out when the thread stops: the completions are
/// waited for, `config.control.let_go_within_ms` at the most, and a descriptor the open
/// gives is closed, so that none is left that nobody closes. One that has not come in that
/// time is said, once; a descriptor such an open gives after, or such a close has not
/// closed, stays open until the process ends, which is after the program's threads have
/// stopped (`app/lifecycle.zig`). A poll that answers meanwhile is armed no longer, and has
/// nothing to be taken back.
fn endAsides(self: *Controls, io: *linux.IoUring, armed: *[polls]bool) !void {
    const within_ns = config.control.let_go_within_ms * std.time.ns_per_ms;
    const limit: linux.kernel_timespec = .{ .sec = @intCast(within_ns / std.time.ns_per_s), .nsec = @intCast(within_ns % std.time.ns_per_s) };
    _ = try io.timeout(asides_limit_tag, &limit, 0, 0);
    var over = false;
    while ((armed[open_tag] or armed[close_tag]) and !over) {
        var cqes: [ring_entries]linux.io_uring_cqe = undefined;
        for (cqes[0..try os.uring.wait(io, &cqes)]) |cqe| {
            if (cqe.user_data == open_tag) {
                armed[open_tag] = false;
                if (cqe.res >= 0) os.sys.close(cqe.res);
            } else if (cqe.user_data == close_tag) {
                armed[close_tag] = false;
            } else if (cqe.user_data == asides_limit_tag) {
                over = true;
            } else if (cqe.user_data < open_tag) {
                armed[@intCast(cqe.user_data)] = false;
            }
        }
    }
    for (&self.pointers) |*slot| {
        if (slot.opening == .asked) {
            slot.opening = .none;
            if (armed[open_tag]) log.warn("the open of a pointing device (event{d}) did not end within {d} ms of the stop: a descriptor it gives is left open", .{ slot.node, config.control.let_go_within_ms });
        }
        if (slot.closing == .asked) {
            slot.closing = .none;
            if (armed[close_tag]) log.warn("the close of a pointing device (event{d}) did not end within {d} ms of the stop: its descriptor may be left open", .{ slot.node, config.control.let_go_within_ms });
        }
    }
}

/// The ring lets go of every link, its reading and its writing, the touch screen's device,
/// the kernel's device events and each pointing device's node, before they are closed
/// (`os.uring.takeBack`): the driver gives a link's node to one opener, so a node closed with
/// its poll still waiting cannot be opened again at once, by a thread it is lent to or by
/// whoever opens it after this thread has stopped. `armed` is the polls alone: an open and a
/// close are none, and are not among them.
fn letGo(io: *linux.IoUring, armed: *const [open_tag]bool) !void {
    var words: [open_tag]u64 = undefined;
    var n: usize = 0;
    for (armed, 0..) |is, i| if (is) {
        words[n] = i;
        n += 1;
    };
    const left = try os.uring.takeBack(io, words[0..n], .{ let_go_tag, let_go_limit_tag }, config.control.let_go_within_ms * std.time.ns_per_ms);
    for (words[0..left]) |i| log.warn("the poll of {s} was not taken back within {d} ms: its node may not open again at once", .{ pollName(@intCast(i)), config.control.let_go_within_ms });
}

/// What a poll of the ring waits on, by its place: a link's node, the touch screen's device,
/// a jog's node for its display's frame, the kernel's device events, or a pointing device's
/// node.
fn pollName(i: usize) []const u8 {
    if (i < board.links.count) return board.links.table[i].node;
    if (i == touch_tag) return "the touch screen's device";
    if (i == devices_tag) return "the kernel's device events";
    if (i >= pointer_tag) return "a pointing device's node";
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
                    for (self.decoder.feed(of.id, frame, link.reader.fresh, &changes)) |change| {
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
                log.warn("the touch screen's device has gone: it is opened again when the kernel says it has come", .{});
                break;
            },
        }
    }
    self.publish();
}

/// One look at the kernel's input nodes: the touch screen's device, by its name, when it
/// is not open; and every node that is a pointing device, whose open is wanted. At the
/// thread's start, after the kernel has said it lost a device's event, and after a pointing
/// device went while one was refused for want of its slot. A read of each node's axes, 32
/// at the most.
fn seekDevices(self: *Controls) void {
    self.seekTouch();
    for (0..os.input.looked_through) |n| {
        if (os.input.isPointer(os.input.relativeAxes(@intCast(n)))) self.wantPointer(@intCast(n));
    }
}

/// The touch screen's device opened when it is not open and there is one of its name.
fn seekTouch(self: *Controls) void {
    if (self.touch.fd == null and self.touch.open()) log.info("the touch screen's device is open", .{});
}

/// The kernel's device events, to a count a wake: an input node added may be the touch
/// screen's, looked for by its name while it is not open, and its open is wanted when it is
/// a pointing device. An event of anything else is passed over. Events the kernel dropped
/// may have been an input node's: every node is looked at.
fn readDevices(self: *Controls, fd: i32) void {
    var buf: [os.uevent.max_message]u8 = undefined;
    var taken: u32 = 0;
    while (taken < config.control.records_a_wake) : (taken += 1) {
        switch (os.uevent.next(fd, &buf)) {
            .event => |event| {
                if (event.action != .add or !std.mem.eql(u8, event.subsystem, "input")) continue;
                const n = os.input.nodeNumber(event.devname) orelse continue;
                self.seekTouch();
                if (os.input.isPointer(os.input.relativeAxes(n))) self.wantPointer(n);
            },
            .none => break,
            .lost => self.seekDevices(),
        }
    }
    self.publish();
}

/// How many pointing devices are open.
fn pointersOpen(self: *const Controls) u8 {
    var open: u8 = 0;
    for (&self.pointers) |*slot| open += @intFromBool(slot.device.fd != null);
    return open;
}

/// The kernel has said that node `n` (`eventN`) is a pointing device that is there: a free
/// slot is given it and its open wanted. Nothing is opened here: the thread's loop asks the
/// open of its ring, one at a time (`run`), and its completion is `pointerOpened`. A node
/// that is open, or whose open is wanted, is this node found twice and is left. A slot that
/// holds the number with its open out or a descriptor to be closed keeps the word
/// (`Pointer.said_again`). With every slot taken the node is refused, which is said once
/// until a device that was open goes.
fn wantPointer(self: *Controls, n: u32) void {
    var free: ?*Pointer = null;
    for (&self.pointers) |*slot| {
        if (slot.node == n and !slot.free()) {
            // the kernel gives a number again once the device that had it has gone: what is
            // left of an open one is read, which finds it gone. One that stays open is this
            // node, found twice
            if (slot.device.fd != null) self.readPointer(slot);
            if (slot.device.fd == null and slot.opening != .wanted) slot.said_again = true;
            return;
        }
        if (free == null and slot.free()) free = slot;
    }
    const slot = free orelse {
        if (self.pointers_refused == .none) log.warn("a pointing device (event{d}) is not opened: {d} are open, being opened or being closed, the most at once", .{ n, self.pointers.len });
        // refused with a slot's descriptor still being closed, a slot is about to be free:
        // the look for the one refused is owed already, and is not taken back
        self.pointers_refused = if (self.pointers_refused == .look_owed or self.pointerClosing()) .look_owed else .said;
        return;
    };
    slot.node = n;
    slot.opening = .wanted;
}

/// A slot whose node's open is wanted, the first; null when none is.
fn wantedPointer(self: *Controls) ?*Pointer {
    for (&self.pointers) |*slot| {
        if (slot.opening == .wanted) return slot;
    }
    return null;
}

/// The slot whose node's open is out. One open is out at a time, and the slot asked stays
/// asked, with its node's number, until the open's completion has been handled here: it is
/// given to no other node meanwhile (`Pointer`).
fn askedPointer(self: *Controls) *Pointer {
    for (&self.pointers) |*slot| {
        if (slot.opening == .asked) return slot;
    }
    unreachable;
}

/// The completion of the open that was out, for the slot it was asked for. A descriptor is
/// taken by the slot's device (`PointerDevice.adopt`): the node is open, which is said, the
/// step is told that a device is there when it is the first open, and the loop arms its
/// poll. A button held at the open is not told.
///
/// An open the kernel refuses is said with its error, and the slot is free. A descriptor
/// that will not be taken is said, and is closed as a device's that went is
/// (`Pointer.Closing`): the slot is free when that is done. Nothing tries the node again by
/// a timer: it is wanted again only at the kernel's word that a device has come, which is
/// an event of the node added, or a look at the nodes (`seekDevices`). A word that came
/// while the open was out is that word already, and the node is wanted again, once, as
/// soon as the slot has nothing left of the open (`leftFree`).
fn pointerOpened(self: *Controls, cqe: linux.io_uring_cqe) void {
    const slot = self.askedPointer();
    slot.opening = .none;
    if (cqe.res < 0) {
        log.warn("a pointing device (event{d}) does not open ({t}): it is opened when the kernel says the device has come", .{ slot.node, cqe.err() });
        leftFree(slot);
        return;
    }
    const first = self.pointersOpen() == 0;
    if (slot.device.adopt(cqe.res)) {
        slot.said_again = false;
        log.info("a pointing device is open (event{d})", .{slot.node});
        if (first) self.point(.{ .device = true }, os.sys.monotonicNs());
        self.publish();
        return;
    }
    log.warn("a pointing device (event{d}) opens and will not take the clock or say its buttons' levels: it is opened when the kernel says the device has come", .{slot.node});
    slot.closing = .{ .wanted = cqe.res };
}

/// The completion of the close that was out, for the slot it was asked for: the slot has
/// nothing left in it (`leftFree`). A close the kernel refuses is said; its descriptor is
/// the kernel's to have closed or not, and is not tried again.
fn pointerClosed(self: *Controls, cqe: linux.io_uring_cqe) void {
    const slot = for (&self.pointers) |*slot| {
        if (slot.closing == .asked) break slot;
    } else unreachable;
    slot.closing = .none;
    if (cqe.res < 0) log.warn("a pointing device's descriptor (event{d}) does not close ({t})", .{ slot.node, cqe.err() });
    leftFree(slot);
}

/// A slot has no device, no open and nothing to close: it is free, unless the kernel named
/// its node again meanwhile, whose open is then wanted (`Pointer.said_again`).
fn leftFree(slot: *Pointer) void {
    if (!slot.said_again) return;
    slot.said_again = false;
    slot.opening = .wanted;
}

/// Whether a slot has a descriptor still to be closed.
fn pointerClosing(self: *const Controls) bool {
    for (&self.pointers) |*slot| {
        if (slot.closing != .none) return true;
    }
    return false;
}

/// A pointing device's reports, to a count of reads a wake, each read's through the sum to
/// the step (`pointed`). One that has gone has what it held released, and when it was the
/// last one open the step is told that none is there, after the motion still summed: the
/// step is told so only of a device it was told of, since only an open device is read. Its
/// descriptor is the slot's to have closed (`Pointer.Closing`), and the slot is free when
/// that is done: when a device was refused for want of a slot the nodes are looked at again
/// then.
fn readPointer(self: *Controls, slot: *Pointer) void {
    if (slot.device.fd == null) return;
    const given = self.pointer_given;
    var taken: u32 = 0;
    while (taken < config.control.records_a_wake) : (taken += 1) {
        var reports: [PointerDevice.reports_a_read]pointer_input.Report = undefined;
        switch (slot.device.read(&reports)) {
            .reports => |got| self.pointed(got),
            .nothing => break,
            .gone => |gone| {
                self.pointed(gone.released);
                slot.closing = .{ .wanted = gone.fd };
                log.info("a pointing device has gone (event{d})", .{slot.node});
                if (self.pointers_refused == .said) self.pointers_refused = .look_owed;
                if (self.pointersOpen() == 0) {
                    const now = os.sys.monotonicNs();
                    self.sendMotion(now);
                    self.point(.{ .device = false }, now);
                }
                break;
            },
        }
    }
    // a wake whose reports were only summed changed nothing that is said but the count of
    // them, which the tick says
    if (self.pointer_given != given) self.publish();
}

/// Each pointing device whose buttons' levels are owed is read, with no word from the ring
/// that its node is readable. The levels are asked for by a read that leaves nothing queued
/// (`PointerDevice.read`), and a wake that spent its reads with the last of them emptying
/// the queue has no such read to come before the device's next event: a button let go in
/// the loss would stay held until then. At the tick.
pub fn readOwed(self: *Controls) void {
    for (&self.pointers) |*slot| {
        if (slot.device.levels_owed) self.readPointer(slot);
    }
}

/// An input of a pointing device given the step, and counted.
fn point(self: *Controls, what: step.Pointer, t_ns: u64) void {
    self.pointer_given +%= 1;
    self.feed(.{ .pointer = .{ .what = what, .t_ns = t_ns } });
}

/// The least time between two motions given the step for motion alone, in nanoseconds:
/// core's, a panel's refresh (`constants.ui.motion_ms`).
const motion_every_ns = core.constants.ui.motion_ms * std.time.ns_per_ms;

/// A pointing device's reports, in the order they were read, each with the kernel's time of
/// it: its motion is summed, and the sum given the step as one motion when a report comes
/// `motion_every_ns` or more after the last was (the first at once). A button's change or a
/// notch goes at once, after the motion summed before it: the motion, each button that
/// changed, then the wheel, all at the report's time. What is left summed goes when its time
/// has come (`motionAt`). At most five inputs a report.
pub fn pointed(self: *Controls, reports: []const pointer_input.Report) void {
    for (reports) |report| {
        self.pointer_reports +%= 1;
        self.motion.add(report.dx, report.dy);
        const at_once = report.changed != pointer_input.Buttons{} or report.wheel != 0;
        if (at_once or self.motion.due(report.at_ns, motion_every_ns)) self.sendMotion(report.at_ns);
        inline for (.{ "primary", "secondary", "middle" }) |button| {
            if (@field(report.changed, button)) self.point(.{ .button = .{ .button = @field(core.ui.Input.Button, button), .down = @field(report.held, button) } }, report.at_ns);
        }
        if (report.wheel != 0) self.point(.{ .wheel = report.wheel }, report.at_ns);
    }
}

/// The time the motion summed is due at has come, `now_ns` of the monotonic clock: it is
/// given the step, at that time. Nothing when none is due: the sum went with a button, or is
/// nothing.
pub fn motionAt(self: *Controls, now_ns: u64) void {
    if (self.motion.due(now_ns, motion_every_ns)) self.sendMotion(now_ns);
}

/// The motion summed given the step as one motion at `now_ns`, from when the next is timed:
/// none when the sum is nothing.
fn sendMotion(self: *Controls, now_ns: u64) void {
    const by = self.motion.take(now_ns) orelse return;
    self.pointer_motions +%= 1;
    self.point(.{ .motion = .{ .dx = by.dx, .dy = by.dy } }, now_ns);
}

/// The step given the time alone, `now_ns` of the monotonic clock, once it has reached the
/// time the step says it needs it at: the cursor's hiding.
pub fn tickAt(self: *Controls, now_ns: u64) void {
    const due_ns = step.pointerDue(&self.state) orelse return;
    if (now_ns >= due_ns) self.point(.tick, now_ns);
}

/// Whether a change is the machine's owner's and not the step's: the standby key. Pressed
/// with a deck's SHIFT held it asks standby; alone it does nothing. SHIFT is the step's: the
/// hold it keeps for each deck is what is read here.
fn takenByMachine(self: *Controls, change: control_map.Change) bool {
    if (change.control != .standby) return false;
    const pressed = !change.level and change.value != 0;
    const shifted = for (&self.state.controls) |*deck| {
        if (deck.down()) break true;
    } else false;
    if (pressed and shifted) self.runMachine(.{ .standby_key = change.t_ns / std.time.ns_per_ms });
    return true;
}

/// One input to the step, and what it says carried out: the one way anything this thread
/// reads becomes something done.
pub fn feed(self: *Controls, input: step.Input) void {
    // what an input makes a deck's event of happened when the input did: a control's change
    // and a touch at the time they were read at, a pointing device's at its own, the rest now
    const ns = switch (input) {
        .control => |change| change.t_ns,
        .touch => |t| t.t_ns,
        .pointer => |p| p.t_ns,
        .decks, .preferences, .listing, .pairing, .browse_refused, .mixer_answers, .play_asked => os.sys.monotonicNs(),
    };
    const effects = step.step(&self.state, input);
    self.apply(effects, ns);
    if (self.state.changed != self.published_changed) self.publishPreferences();
}

/// Each deck as its last report says, kept for the owner, and given the step with the time,
/// `now_ms` of the monotonic clock. A deck is being played while its thread writes, its motor
/// is asked to turn and its track moves: one held still under a hand is not, nor is a paused
/// one a hand turns. With them what the decks hold that a drive keeps, the decks' own:
/// QUANTIZE as the left deck has it, its key one for both, and each deck's tempo range.
pub fn seeDecks(self: *Controls, now_ms: u64) void {
    var kept = self.state.kept;
    for (self.decks, &self.decks_seen, &self.playing, &kept.tempo_range, std.enums.values(board.Deck)) |deck, *seen, *playing, *range, which| {
        var report: engine.Report = undefined;
        if (deck.report.read(&report) == null) continue;
        seen.* = .{
            .phase = report.phase,
            .silent = report.step == 0,
            .clocked = report.clock.edge_frames > 0,
            .playing = report.view.transport == .playing,
        };
        playing.* = .{ .of = report.view.of, .playing = report.phase == .running and seen.playing and !seen.silent };
        range.* = report.view.range;
        if (which == .left) kept.quantize = report.view.quantize;
    }
    self.feed(.{ .decks = .{ .since_start_ms = now_ms, .playing = self.playing, .kept = kept } });
}

/// The settings kept on a drive, as the step holds them and the decks report, published
/// for the disk thread, and the thread woken to see them.
fn publishPreferences(self: *Controls) void {
    const held = step.preferences(&self.state);
    self.shared.preferences.publish(&held);
    self.published_changed = self.state.changed;
    os.sys.signal(self.disk.wake);
}

/// What is looked at on a period: a link to open again; each deck's lane and the decks'
/// reports, for the step; what is owed; a pointing device's levels still owed; and the time,
/// which the step is given when it has said it needs it.
fn onTick(self: *Controls) void {
    for (&self.links) |*link| {
        if (!link.isOpen() and link.open()) switch (link.reader.link) {
            // a jog opened again is told what its deck holds afresh, its records numbered on
            .jog_l, .jog_r => |id| {
                const jog_of = &self.jogs[@backingInt(board.links.deckOf(id).?)];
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
            .erp => self.erp.forget(),
        };
    }
    // a mixer setting changed since its frame was taken: written again, one write that the
    // driver then repeats; one not taken yet is tried again at the next tick
    if (self.mixer_sent) |sent| if (!std.meta.eql(sent, self.state.mixer)) {
        _ = self.writeMixer();
    };
    self.viewJogs();
    self.look();
    self.readOwed();
    self.tickAt(os.sys.monotonicNs());
    self.showLights();
    self.publish();
}

/// The lights that are not the jogs' or the mixer's, each carrier written when what it is to
/// show differs from what it last took: the erp controller's state, and the twelve lines.
fn showLights(self: *Controls) void {
    self.lights.surface = .{ .quantize = self.state.kept.quantize, .browser = step.browserShown(&self.state) != null, .menu = step.menuShown(&self.state) != null };
    const erp = &self.links[@backingInt(board.links.Id.erp)];
    // a node not open is given nothing; once it opens, the state as it then stands
    if (erp.isOpen()) _ = self.erp.show(erp, self.erpLights());
    self.lines.show(self.lights.linesAt());
}

/// Each deck's block of the erp controller's state as it is to stand now.
fn erpLights(self: *const Controls) deck_lights.Erp.Blocks {
    return self.lights.erpAt(os.sys.monotonicNs() / std.time.ns_per_ms);
}

/// A deck that lost events told so once it has room; whether each deck's lane is
/// loading, as the disk thread last published it; the decks as their reports say, fed to the
/// step; then what the machine sees, and what is owed the outputs.
pub fn look(self: *Controls) void {
    for (std.enums.values(board.Deck)) |deck| self.recover(deck);
    var page: loader.browser.View = undefined;
    if (self.disk.browser.news(&self.browser_seen, &page) == .read) self.feed(.{ .listing = &page });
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
    if (self.disk.read.news(&self.read_seen, &kept) == .read) self.feed(.{ .preferences = kept });
    const now_ms = os.sys.monotonicNs() / std.time.ns_per_ms;
    // its node gone, until the driver of one added again says that it answers
    if (!self.links[@backingInt(board.links.Id.mixer)].isOpen()) self.feed(.{ .mixer_answers = false });
    self.seeDecks(now_ms);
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
        if (self.links[@backingInt(board.links.jogOf(deck))].isOpen() and !j.dark_written) jogs_dark = false;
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
        if (self.disk.marks[loader.lane.of(which)].news(&jog_of.marks_seen, &self.marks_read) == .read) {
            jog_of.grid = self.marks_read.marks.grid;
            jog_of.grid_of = self.marks_read.of;
        }
        // the deck's hot cues, taken when it has published its points anew
        var points: engine.report.Points = undefined;
        if (deck.points.news(&jog_of.points_seen, &points) == .read) {
            jog_of.hot = jog_view.hotCuesOf(&points);
            jog_of.hot_of = points.of;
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
        if (self.disk.overviews[loader.lane.of(which)].news(&jog_of.overview_seen, &self.overview_read) == .read) {
            jog_of.strip_made = jog_view.stripOf(&self.overview_read, &jog_of.strip);
        }
    }
    for (&self.jogs, std.enums.values(board.Deck)) |*jog_of, which| self.takeArt(jog_of, which);
}

/// The deck's lane's picture, read when its slot has moved: taken when it is a JPEG of the
/// form the jog shows, and nothing shown otherwise (the owner's; spec/jog-display.md, "The
/// artwork (`33`)").
fn takeArt(self: *Controls, jog_of: *JogDisplay, deck: board.Deck) void {
    if (self.disk.artworks[loader.lane.of(deck)].news(&jog_of.art_seen, &self.artwork_read) != .read) return;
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

/// What this thread does with each link: it reads and writes the erp controller's and the
/// mixer's; a jog's it only writes, the display's frames, since the jog is
/// read by its deck (spec/controls.md, "The node's two opens").
fn useOf(id: board.links.Id) Link.Use {
    return switch (id) {
        .erp, .mixer => .read_write,
        .jog_l, .jog_r => .write,
    };
}

/// The deck's jog's node has said it takes a frame: the next one, from the view as it
/// stands, written without waiting. One refused because the last still waits is kept and
/// written first next time; each try spends one of the tick's frames, so a node that keeps
/// refusing costs the thread a count of wakes a tick and no more.
fn writeJog(self: *Controls, deck: board.Deck) void {
    const jog_of = &self.jogs[@backingInt(deck)];
    const link = &self.links[@backingInt(board.links.jogOf(deck))];
    if (jog_of.budget == 0) return;
    jog_of.budget -= 1;
    const picture: ?jog_display.Picture = if (jog_of.art.of) |of| .{ .of = @bitCast(of), .serial = jog_of.art_taken, .jpeg = jog_of.art.jpeg() } else null;
    const hot: ?jog_display.Sender.Hot = if (jog_of.hot_of) |of| .{ .of = @bitCast(of), .at = jog_of.hot } else null;
    var record = jog_of.pending orelse jog_of.sender.next(jog_of.view, .{ .strip = if (jog_of.strip_made) &jog_of.strip else null, .picture = picture, .hot_cues = hot });
    // a status kept from a refused write says the view as it is now
    switch (record.body) {
        .status => record.body = .{ .status = jog_of.view },
        .cue_points, .memory_hot_cues, .hot_cues, .strip_clear, .artwork_clear, .strip, .artwork => {},
    }
    const mode = self.state.jog_display;
    const now_ms = os.sys.monotonicNs() / std.time.ns_per_ms;
    var frame: [jog_display.frame_len]u8 = undefined;
    jog_display.frame(record, deck, mode, self.lights.jogAt(deck, now_ms), &frame);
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
        .deck => |to| self.send(to.deck, .at(ns, to.command)),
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
        // one the driver did not take yet is asked again at the next tick
        .write_mixer => if (self.writeMixer()) self.runMachine(.mixer_taken),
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
    const levels = step.levels(&self.state, deck);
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
    const erp = &self.links[@backingInt(board.links.Id.erp)];
    // a call not made, for a node not open or a driver that refuses, leaves the release as
    // it stood: the lights shown later carry none the owner has not had taken
    if (erp.isOpen() and self.erp.ask(erp, self.erpLights(), open)) {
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
        .cursor = step.cursor(&self.state),
        .pointers = self.pointersOpen(),
        .pointer_reports = self.pointer_reports,
        .pointer_motions = self.pointer_motions,
        .menu = step.menuShown(&self.state),
        .browser = step.browserShown(&self.state),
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
    const now: core.units.MonoNs = .from(os.sys.monotonicNs());
    for (&said.overlays, self.state.controls, std.enums.values(board.Deck)) |*o, d, deck| o.* = .{ .vinyl = d.vinyl, .overlay = step.panelTimes(&self.state, deck), .knob = d.knob(now) };
    self.shared.said.publish(&said);
}
