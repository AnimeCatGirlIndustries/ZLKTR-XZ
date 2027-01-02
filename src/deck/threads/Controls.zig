//! The controls thread (`deck-controls`): the thread that reads the control surface's
//! links but the jogs, and sends each deck its events and levels. It waits in its own ring
//! and nowhere else. On that ring: each link's node it reads, readable when a record waits;
//! each jog's, writable for its display; what the input devices wait for
//! (`devices.links.InputDevices`); a tick; the time the pointing devices' summed motion is due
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
//! The touch screen's device, the pointing devices and the keyboards are found, opened and
//! read by `InputDevices`, which gives this thread what they said: nothing of it waits in this
//! thread's turn, on which the pads, the keys, the sliders, the jogs' displays and the lights
//! wait. The pointing devices' reports move one selection, so their motion is summed together
//! and given the step as one motion no more often than core's `constants.ui.motion_ms`; a
//! button or a notch goes at once, after the motion before it (`pointed`), and a control's
//! change, a touch and a key after it too (`feed`).
//!
//! It opens the four links (board/links.zig), each once: the erp controller's and the
//! mixer's to read and write, and each jog's write-only.
//! A jog is read by its deck, the node's one reader, which the driver allows beside a
//! writer (spec/controls.md, "The node's two opens"). This thread writes each jog its
//! display's frames (`devices.links.jog_display`): a view of each deck made from its report at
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
const Thread = os.Thread;
const engine = @import("../engine/root.zig");
const loader = @import("../disk/root.zig");
const Drive = @import("Disk.zig").Drive;
const network = @import("../net/root.zig");
const devices = @import("devices");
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
const touch_input = devices.links.touch;
const pointer_input = devices.links.pointer;
const keyboard_input = devices.links.keyboard;
const InputDevices = devices.links.InputDevices;

const linux = std.os.linux;
const log = std.log.scoped(.controls);
/// The owner of the machine's state says its steps under its own name, `machine:`.
const machine_log = std.log.scoped(.machine);
const Link = devices.links.Link;
const control_map = devices.links.control_map;
const jog_display = devices.links.jog_display;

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
    /// Each socket's drive: what its USB STOP light says.
    drives: *[board.usb.sockets]core.rt.Published(Drive),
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
    jog_display: devices.links.jog_display.Mode = .simple,
    /// The jogs' rings say that a track runs out.
    end_warning: bool = true,
    /// The mixer's settings, as the step holds them: MIXER's rows. Where the master attenuator
    /// stands is not known while `attenuator_left`.
    mixer: devices.links.mixer_frame.Settings = .{},
    attenuator_left: bool = false,
    /// Whether the touch screen's input device is open.
    touch: bool = false,
    /// The target the selection's mark is on, which the screen draws it round: null while
    /// none shows.
    focused: ?core.ui.Target = null,
    /// Pointing devices open. And their reports read, and the motions of them given the step,
    /// the fewer for the summing: running totals from the program's start, which wrap.
    pointers: u8 = 0,
    pointer_reports: u32 = 0,
    pointer_motions: u32 = 0,
    /// Keyboards open.
    keyboards: u8 = 0,
    /// The analogue outputs as last confirmed.
    outputs: Outputs = .down,
    /// The machine's state, as the owner holds it.
    machine: machine.State = .starting,
    /// The panel's light may come up, the last of the lights to: the draw thread raises it.
    panel_lit: bool = false,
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

/// The ring's words: a link's reading by its place in the board's table, then each deck's
/// jog display waiting for its node to take a frame, by the deck's index: this thread's own
/// polls. Then the input devices' words (`InputDevices.words`). Then these.
const jog_write_tag = board.links.count;
const polls = jog_write_tag + board.decks;
const inputs_tag = polls;
const wake_tag = inputs_tag + InputDevices.words;
const tick_tag = wake_tag + 1;
/// The time the pointing devices' summed motion is due at.
const motion_tag = wake_tag + 2;
/// The taking back of a poll, at the stop.
const let_go_tag = wake_tag + 3;
/// The limit of the taking back, at the stop.
const let_go_limit_tag = wake_tag + 4;
/// The limit of the wait for an open or a close still out, at the stop. A word of its own:
/// it can complete while the polls are taken back, whose own limit's word ends that.
const asides_limit_tag = wake_tag + 5;
const ring_entries = config.control.ring_entries;

comptime {
    // the most requests out at once: every poll and its taking back, the input devices' open
    // and close, the wake, the tick, the motion's time and the stop's two limits. With 14
    // polls, 2 * 14 + 2 + 1 + 1 + 1 + 2 = 35
    std.debug.assert(ring_entries >= 2 * (polls + InputDevices.polls) + (InputDevices.words - InputDevices.polls) + 1 + 1 + 1 + 2);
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
/// The touch screen's device, the pointing devices and the keyboards.
inputs: InputDevices = .{},
decoder: control_map.Decoder = .{},
state: step.State = .{},
/// The owner of the machine's state, which this thread runs.
owner: machine.Machine = .{},
/// The draw thread's published state, for the screen's step.
screen: *core.rt.Published(Draw.Said),
/// It has shown a frame, as it last said whole.
screen_shown: bool = false,
/// Each deck as its last report said, for the owner: its phase, whether its block was
/// silent, and whether the sound processor's clock has taken frames of its stream, which is
/// the stream running in fact (the bit and frame clocks are the processor's; the SoC's port
/// only answers them). A report that cannot be read whole this time leaves it as it was.
decks_seen: [board.decks]machine.DeckSeen = @splat(.{}),
/// The same reports, for the step: the load each deck holds, and whether it is being played.
playing: [board.decks]step.Playing = @splat(.{}),
/// The lights: each deck's as its view was last seen, on the controls' clock in
/// milliseconds, the levels, and how far they have come up.
lights: Lights = .{},
/// The erp controller's state as the driver last took it from this thread: both decks'
/// light blocks, and the mute's release as the machine's owner last had it taken.
erp: devices.lights.Erp = .{},
/// The twelve key lights on the SoC's lines, as they were last written.
lines: devices.lights.Lines = .{},
/// Standby was asked: published.
standby_asked: bool = false,
/// The mixer's frame as the driver last took it from this thread. What it says changed since
/// is written again at the tick.
mixer: @import("../links/Mixer.zig") = .{},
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
/// Where the page last given to the step is: null for the first, whose rows are the sources.
browsed: ?loader.browser.Source = null,
/// The generation of each socket's drive last taken by the lights.
drives_seen: [board.usb.sockets]u32 = @splat(0),
/// The pointing devices' motion summed since the last motion given the step: all of them
/// together, since they move one selection.
motion: pointer_input.Summed = .{},
/// A pointing device's reports read, and the motions of them given the step: published.
pointer_reports: u32 = 0,
pointer_motions: u32 = 0,
/// What the input devices gave: an input to the step, a device that came or went. A running
/// total that wraps, and as it was when `Said` was last published.
given: u32 = 0,
given_published: u32 = 0,

/// Make the thread's value, in place. Nothing runs until `start`.
/// `screen` is the draw thread's published state, read for the machine's screen step.
pub fn init(self: *Controls, shared: *Shared, decks: [board.decks]Deck, of_disk: Disk, screen: *core.rt.Published(Draw.Said)) void {
    self.* = .{ .shared = shared, .decks = decks, .disk = of_disk, .screen = screen };
    for (&self.links, board.links.table) |*link, of| link.* = .init(of.id, useOf(of.id));
}

pub fn start(self: *Controls) std.Thread.SpawnError!void {
    try self.thread.start(Controls, self, body);
}

/// Ask the thread to stop and wait for it: until the machine's owner says it is off, once
/// every deck has said its fade is done. The lights stay as they are.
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
    try self.inputs.start(inputs_tag);
    defer self.inputs.end();
    self.viewJogs(os.sys.monotonicNs());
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
        // the stop is the owner's: the decks told to fade, their channels off the links once they
        // are done; the links are let go once it says the machine is off
        if (thread.stopAsked()) {
            if (self.owner.state == .starting or self.owner.state == .running) self.runMachine(.{ .stop_asked = os.sys.monotonicNs() / std.time.ns_per_ms });
            if (self.owner.state == .off) {
                // the disk thread is stopped after this one, and may be writing to a drive yet
                self.lights.last = true;
                self.showLights();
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
        for (std.enums.values(board.Deck), &self.jogs) |deck, *jog_of| {
            const tag = jog_write_tag + @as(usize, @backingInt(deck));
            if (armed.poll[tag] or jog_of.budget == 0) continue;
            const node = self.links[@backingInt(board.links.jogOf(deck))].node orelse continue;
            _ = try io.poll_add(tag, node, linux.POLL.OUT);
            armed.poll[tag] = true;
        }
        try self.inputs.arm(&io);
        // what the input devices gave is said before the wait. A read whose reports were only
        // summed changed nothing that is said but the count of them, which the tick says
        if (self.given != self.given_published) self.publish();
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
        // the tick goes after what came with it, however late the thread ran: a key that came up
        // before the tick's time is up by then
        var ticked = false;
        for (cqes[0..n]) |cqe| {
            if (cqe.user_data == wake_tag) {
                armed.wake = false;
                _ = os.sys.taken(self.shared.wake);
            } else if (cqe.user_data == tick_tag) {
                armed.tick = false;
                ticked = true;
            } else if (cqe.user_data == motion_tag) {
                armed.motion = false;
                self.motionAt(os.sys.monotonicNs());
                self.publish();
            } else if (self.inputs.has(cqe.user_data)) {
                self.inputs.completed(cqe, self);
            } else if (cqe.user_data >= jog_write_tag and cqe.user_data < polls) {
                armed.poll[@intCast(cqe.user_data)] = false;
                self.writeJog(@fromBackingInt(@intCast(cqe.user_data - jog_write_tag)));
            } else {
                armed.poll[@intCast(cqe.user_data)] = false;
                self.read(@intCast(cqe.user_data));
            }
        }
        if (ticked) self.onTick();
    }
    // the owner's stop has run, and the loop ended on its word that the machine is off: the
    // decks faded and their channels off the links, the lights and the outputs as they were.
    // Only now, and never in place of any of it, is an open or a close still out waited for
    if (self.inputs.asidesOut()) try self.endAsides(&io, &armed.poll);
    try self.letGo(&io, &armed.poll);
    self.publish();
    log.info("stopped", .{});
}

/// An input device's open or close still out when the thread stops: the completions are
/// waited for, `config.control.let_go_within_ms` at the most, and a descriptor the open
/// gives is closed, so that none is left that nobody closes. One that has not come in that
/// time is said, once; it ends with the process, which is after the program's threads have
/// stopped (`app/lifecycle.zig`). A poll that answers meanwhile is armed no longer, and has
/// nothing to be taken back.
fn endAsides(self: *Controls, io: *linux.IoUring, armed: *[polls]bool) !void {
    const within_ns = config.control.let_go_within_ms * std.time.ns_per_ms;
    const limit: linux.kernel_timespec = .{ .sec = @intCast(within_ns / std.time.ns_per_s), .nsec = @intCast(within_ns % std.time.ns_per_s) };
    _ = try io.timeout(asides_limit_tag, &limit, 0, 0);
    var over = false;
    while (self.inputs.asidesOut() and !over) {
        var cqes: [ring_entries]linux.io_uring_cqe = undefined;
        for (cqes[0..try os.uring.wait(io, &cqes)]) |cqe| {
            if (cqe.user_data == asides_limit_tag) {
                over = true;
            } else if (self.inputs.has(cqe.user_data)) {
                self.inputs.completedAtStop(cqe);
            } else if (cqe.user_data < polls) {
                armed[@intCast(cqe.user_data)] = false;
            }
        }
    }
    self.inputs.asidesOver(config.control.let_go_within_ms);
}

/// The ring lets go of every link, its reading and its writing, and of what the input
/// devices wait on, before they are closed (`os.uring.takeBack`): the driver gives a link's
/// node to one opener, so a node closed with its poll still waiting cannot be opened again at
/// once, by a thread it is lent to or by whoever opens it after this thread has stopped. The
/// input devices' open and close are no polls, and are not among them.
fn letGo(self: *const Controls, io: *linux.IoUring, armed: *const [polls]bool) !void {
    var words: [polls + InputDevices.polls]u64 = undefined;
    var n = self.inputs.pollsOut(words[0..InputDevices.polls]).len;
    for (armed, 0..) |is, i| if (is) {
        words[n] = i;
        n += 1;
    };
    const left = try os.uring.takeBack(io, words[0..n], .{ let_go_tag, let_go_limit_tag }, config.control.let_go_within_ms * std.time.ns_per_ms);
    for (words[0..left]) |word| log.warn("the poll of {s} was not taken back within {d} ms: its node may not open again at once", .{ self.pollName(word), config.control.let_go_within_ms });
}

/// What a poll of the ring waits on: a link's node, a jog's for its display's frame, or what
/// an input device's waits on.
fn pollName(self: *const Controls, word: u64) []const u8 {
    if (self.inputs.has(word)) return self.inputs.pollName(word);
    if (word < jog_write_tag) return board.links.table[@intCast(word)].node;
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
                // whether a device answers is the driver's to say and the links' to count
                .state => |said| self.feed(.{ .link = .{ .id = of.id, .answers = said.now == .answering } }),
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

/// The touch screen's reports, each as a pixel of the panel or a lift, to the step, with the
/// kernel's time of it (`InputDevices`).
pub fn touched(self: *Controls, reports: []const touch_input.Report) void {
    self.given +%= 1;
    for (reports) |report| self.feed(.{ .touch = .{
        .at = switch (report.finger) {
            .held => |h| touch_input.calibrate(h.x, h.y),
            .lifted => null,
        },
        .t_ns = report.at_ns,
    } });
}

/// A keyboard's reports (`InputDevices`), each to the step with the kernel's time of it.
pub fn keyed(self: *Controls, reports: []const keyboard_input.Report) void {
    self.given +%= 1;
    for (reports) |report| self.feed(.{ .key = .{
        .pressed = .{ .key = report.key, .with = report.with, .down = report.down, .repeat = report.repeat },
        .t_ns = report.at_ns,
    } });
}

/// An input device is open (`InputDevices`): the step is told that a pointing device is there
/// when it is the first.
pub fn came(self: *Controls, device: InputDevices.Kind, others: u8) void {
    self.given +%= 1;
    if (device == .pointer and others == 0) self.point(.{ .device = true }, os.sys.monotonicNs());
}

/// An input device has gone (`InputDevices`): the step lets go what it held, which is no
/// click and no press. A pointing device's going is the step's after the motion still summed.
/// While another is open the step is told at once that a device is there: which of them held
/// a button the step does not keep.
pub fn went(self: *Controls, device: InputDevices.Kind, others: u8) void {
    self.given +%= 1;
    switch (device) {
        .touch => self.feed(.touch_gone),
        .pointer => {
            const now = os.sys.monotonicNs();
            self.sendMotion(now);
            self.point(.{ .device = false }, now);
            if (others != 0) self.point(.{ .device = true }, now);
        },
        // no key's press leaves anything held
        .keyboard => {},
    }
}

/// An input of a pointing device given the step, and counted.
fn point(self: *Controls, what: step.Pointer, t_ns: u64) void {
    self.given +%= 1;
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
    // what an input makes a deck's event of happened when the input did: a control's change at
    // the time it was read at, a touch, a pointing device's and a key at the kernel's, the
    // rest now
    const ns = switch (input) {
        .control => |change| change.t_ns,
        .touch => |t| t.t_ns,
        .pointer => |p| p.t_ns,
        .key => |k| k.t_ns,
        .decks, .preferences, .listing, .pairing, .browse_refused, .link, .warm_start, .play_asked, .touch_gone => os.sys.monotonicNs(),
    };
    // a control, a touch or a key acts on the selection as the motion read before it leaves it
    switch (input) {
        .control, .touch, .key => self.sendMotion(ns),
        else => {},
    }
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
/// reports, for the step; what is owed; and an input device's levels still owed.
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
            // the driver holds nothing of a program's for a node opened anew: sent again
            .mixer => self.mixer.forget(),
            .erp => self.erp.forget(),
        };
    }
    self.viewJogs(os.sys.monotonicNs());
    self.look();
    self.inputs.readOwed(self);
    // what the mixer's frame says changed since it was taken: written again, once the owner
    // has had the first one taken
    if (self.owner.mixer_settled) _ = self.writeMixer();
    // a stop leaves the lights where they have come to
    if (self.owner.lit and (self.owner.state == .starting or self.owner.state == .running)) self.lights.rise(!self.owner.warm);
    self.showLights();
    self.publish();
}

/// The lights that are not the jogs', the mixer's or the panel's, each carrier that has come up
/// written when what it is to show differs from what it last took: the erp controller's state,
/// and the twelve lines.
fn showLights(self: *Controls) void {
    const now_ms = os.sys.monotonicNs() / std.time.ns_per_ms;
    const browsing = step.browserShown(&self.state) != null;
    self.lights.surface = .{
        .quantize = self.state.kept.quantize,
        .browser = browsing,
        .menu = step.menuShown(&self.state) != null,
        .drive = if (browsing) if (self.browsed) |source| switch (source) {
            .drive => |socket| socket,
            .peer => null,
        } else null else null,
    };
    for (self.disk.drives, &self.drives_seen, std.enums.values(board.usb.Socket)) |*drive, *seen, socket| {
        var said: Drive = undefined;
        if (drive.news(seen, &said) == .read) self.lights.seenDrive(socket, said.use(), now_ms);
    }
    const erp = &self.links[@backingInt(board.links.Id.erp)];
    // a node not open is given nothing; once it opens, the state as it then stands. Before the
    // lights' turn that is what the driver holds, and it is given none, unless a drive's light is
    // to be lit in it
    if (erp.isOpen()) {
        const blocks = self.erpLights(now_ms);
        if (self.lights.risenOf(.erp) != 0 or !self.erp.holds(erp, &blocks)) _ = self.erp.show(erp, blocks);
    }
    self.lines.show(self.lights.linesAt(now_ms), board.lights.Line.count * @as(usize, self.lights.risenOf(.lines)) / deck_lights.rise_ticks);
}

/// Each deck's block of the erp controller's state as it is to stand at `now_ms`: on its way, while
/// the lights come up, from what the driver was found to hold. The light of a drive that is not to
/// be pulled waits for no turn: the disk thread mounts a drive well before the lights come up. Its
/// node is open.
fn erpLights(self: *Controls, now_ms: u64) devices.lights.Erp.Blocks {
    var blocks = self.lights.erpAt(now_ms);
    const found = self.erp.foundBlocks(&self.links[@backingInt(board.links.Id.erp)]);
    for (&blocks, found) |*to, *from| {
        const held = devices.lights.deck_block.usbStopLit(to);
        to.* = devices.lights.deck_block.between(from, to, self.lights.risenOf(.erp), deck_lights.rise_ticks);
        if (held) devices.lights.deck_block.setUsbStop(to, true);
    }
    return blocks;
}

/// A deck that lost events told so once it has room; whether each deck's lane is
/// loading, as the disk thread last published it; the decks as their reports say, fed to the
/// step; then what the machine sees, and what is owed the outputs.
pub fn look(self: *Controls) void {
    for (std.enums.values(board.Deck)) |deck| self.recover(deck);
    var page: loader.browser.View = undefined;
    if (self.disk.browser.news(&self.browser_seen, &page) == .read) {
        self.browsed = page.place;
        self.feed(.{ .listing = &page });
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
    const now_ms = os.sys.monotonicNs() / std.time.ns_per_ms;
    // one whose node has gone, until the driver of one added again says that it answers
    for (&self.links) |*link| {
        if (link.use.reads() and !link.isOpen()) self.feed(.{ .link = .{ .id = link.reader.link, .answers = false } });
    }
    self.seeDecks(now_ms);
    const erp = &self.links[@backingInt(board.links.Id.erp)];
    // what the driver holds of the state last given: carried, and the mute open
    const held = if (erp.isOpen()) erp.outputsState() else null;
    var drawn: Draw.Said = undefined;
    // its first word comes once a frame was shown, whole yet or not
    if (self.screen.read(&drawn) != null) {
        self.screen_shown = drawn.frames > 0;
    } else if (self.screen.generation() != 0) self.screen_shown = true;
    const mixer = &self.links[@backingInt(board.links.Id.mixer)];
    // a node opened anew has no frame of this program's yet, and takes one
    const mixer_gone = self.mixer.taken != null and mixer.goneOut();
    self.runMachine(.{ .seen = .{
        .now_ms = now_ms,
        .erp_open = erp.isOpen(),
        .erp_carried = if (held) |o| o.carried else false,
        .mute_open = if (held) |o| o.mute_open else false,
        .mixer_gone = mixer_gone,
        .mixer_here = mixer.isOpen(),
        .channels = self.mixer.channels(mixer_gone, now_ms),
        .decks = self.decks_seen,
        .screen_shown = self.screen_shown,
    } });
    // the settings a drive held, once each time the disk thread reads a drive's: after the owner,
    // whose first look says whether the mixer holds a program's before this one, which they settle
    var kept: loader.preferences.Preferences = undefined;
    if (self.disk.read.news(&self.read_seen, &kept) == .read) self.feed(.{ .preferences = kept });
}

/// Each deck's jog view made from its report at `now_ns` of the monotonic clock, its lights
/// given the deck as it is seen then, and each jog given this tick's frames. A report that
/// cannot be read whole this time leaves the view as it was.
pub fn viewJogs(self: *Controls, now_ns: u64) void {
    const now_ms = now_ns / std.time.ns_per_ms;
    const chosen = step.trackChosen(&self.state);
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
        const reported = deck.report.read(&report) != null;
        if (reported) jog_of.deck = report.view;
        // another load's grid is not this track's
        const known = jog_of.deck.of != null and std.meta.eql(jog_of.grid_of, jog_of.deck.of);
        const grid = if (known) &jog_of.grid else null;
        if (reported) jog_of.view = jog_view.of(report, grid, now_ns);
        // the lights take the deck as it is seen at this tick, its lane's loading, whether a
        // track is chosen in the browser, and the hot cues of the track it holds: another
        // load's points are none of this track's
        var hot: deck_lights.Hot = @splat(false);
        if (jog_of.deck.of != null and std.meta.eql(jog_of.hot_of, jog_of.deck.of)) {
            for (&hot, jog_of.hot) |*set, at| set.* = at != null;
        }
        self.lights.seen(which, &jog_of.deck, .{
            .hot = hot,
            .grid = grid,
            .loading = jog_of.loading,
            .chosen = chosen,
            .end_warning = self.state.end_warning,
        }, now_ms);
        jog_of.budget = if (self.lights.risenOf(.jogs) != 0) config.control.jog_frames_a_tick else 0;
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
        .warm => {
            const given = self.links[@backingInt(board.links.Id.mixer)].mixerGiven();
            self.feed(.{ .warm_start = if (given) |*frame| devices.links.mixer_frame.heldIn(frame) else null });
        },
        .outputs => self.outputs(),
        .fade => for (self.decks) |deck| deck.told.fade(),
        .start => for (self.decks) |deck| deck.told.start(),
        .power_off => self.askPowerOff(),
        .say => |line| switch (line.what) {
            .starting, .stopping => machine_log.info("{s}", .{machine.Line.words(line.what)}),
            .erp_waiting, .mixer_waiting, .streams_waiting, .screen_waiting, .release_refused, .decks_waiting, .channels_unanswered => machine_log.warn("{s} ({d} ms)", .{ machine.Line.words(line.what), line.ms }),
            else => machine_log.info("{s} ({d} ms)", .{ machine.Line.words(line.what), line.ms }),
        },
    };
}

/// The mixer told what stands now, never waiting: the step's settings, the lights' level for
/// its buttons, and the decks' channels where the owner wants them. True when the driver has it.
fn writeMixer(self: *Controls) bool {
    const link = &self.links[@backingInt(board.links.Id.mixer)];
    if (!link.isOpen()) return false;
    return self.mixer.show(link, .{
        .settings = self.state.mixer,
        .attenuator_left = self.state.attenuator_left,
        .decks_away = self.owner.away,
        .buttons = self.lights.mixerButtons(),
    }, os.sys.monotonicNs() / std.time.ns_per_ms);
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

/// The outputs asked open of the erp controller, and said, with how long the call took; the
/// owner told whether it was made. Asking again is the owner's. It is the state call, with the
/// lights as they stand.
fn outputs(self: *Controls) void {
    const began = os.sys.monotonicNs();
    const erp = &self.links[@backingInt(board.links.Id.erp)];
    // a call not made, for a node not open or a driver that refuses, leaves the release as
    // it stood: the lights shown later carry none the owner has not had taken
    if (!erp.isOpen() or !self.erp.ask(erp, self.erpLights(os.sys.monotonicNs() / std.time.ns_per_ms))) return self.runMachine(.outputs_refused);
    log.info("the running state taken: the mute's release asked ({d} ms)", .{(os.sys.monotonicNs() - began) / std.time.ns_per_ms});
    self.runMachine(.outputs_done);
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
    const now: core.units.MonoNs = .from(os.sys.monotonicNs());
    var said: Said = .{
        .overlays = undefined,
        .touch = self.inputs.open(.touch) != 0,
        .focused = step.focused(&self.state, now),
        .pointers = self.inputs.open(.pointer),
        .pointer_reports = self.pointer_reports,
        .pointer_motions = self.pointer_motions,
        .keyboards = self.inputs.open(.keyboard),
        .menu = step.menuShown(&self.state),
        .browser = step.browserShown(&self.state),
        .jog_display = self.state.jog_display,
        .end_warning = self.state.end_warning,
        .mixer = self.state.mixer,
        .attenuator_left = self.state.attenuator_left,
        .outputs = if (self.owner.outputsOpen()) .up else .down,
        .machine = self.owner.state,
        .panel_lit = self.lights.risenOf(.panel) != 0,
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
    for (&said.overlays, self.state.controls, std.enums.values(board.Deck)) |*o, d, deck| o.* = .{ .vinyl = d.vinyl, .overlay = step.panelTimes(&self.state, deck), .knob = d.knob(now) };
    self.shared.said.publish(&said);
    self.given_published = self.given;
}
