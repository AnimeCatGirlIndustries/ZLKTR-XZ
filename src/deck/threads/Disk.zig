//! The disk thread (`deck-disk`): the one thread that touches a drive. It waits in its own
//! ring and nowhere else. On that ring: the kernel's device events, which it reads itself;
//! every op in flight on a file; the helper's answers; and its own wake.
//!
//! A drive's life: a stick plugged into a socket is asked what it holds, mounted by the
//! helper, and said to be present; pulled, it is let go. What decides is `disk/volume.zig`,
//! one `Drive` a socket; this file feeds each what happened and carries out what it says.
//! And a track's: a load asked on its request ring is `disk/Loader.zig`'s, which this file
//! hands each request, each op's result and the helper's answers, and turns once a turn
//! (docs/components/deck/spec/files.md, "The disk thread").
//!
//! It makes no call that waits on a drive: a first sector is read through `files`, and a
//! mount and an unmount are the helper's (`disk/Mounter.zig`). At its start it has the
//! kernel say again that each block device was added, so a stick that was in before the
//! program is met exactly as one plugged later.
const std = @import("std");
const os = @import("os");
const board = @import("board");
const core = @import("zlktr_core");
const rt = core.rt;
const config = @import("config");
const Thread = os.Thread;
const arena = @import("../arena/root.zig");
const engine = @import("../engine/root.zig");
const waveform = @import("../waveform/overview.zig");
const detail = @import("../waveform/detail.zig");
const drive = @import("../disk/drive.zig");
const volume = @import("../disk/volume.zig");
const lane = @import("../disk/lane.zig");
const asking = @import("../disk/request.zig");
const disk_io = @import("../disk/io.zig");
const Loader = @import("../disk/Loader.zig");
const Mounter = @import("../disk/Mounter.zig");
const preferences = @import("../disk/preferences.zig");
const Found = @import("../net/found.zig").Found;
const navigator = @import("../disk/browser.zig");

const linux = std.os.linux;
const log = std.log.scoped(.disk);
const MonoNs = core.units.MonoNs;
const Reach = core.ninep.reach.Reach;
const Socket = board.usb.Socket;
const sockets = board.usb.sockets;
const Op = core.files.op.Op;
const Done = core.files.op.Done;
const File = core.files.op.File;

const Disk = @This();

/// The thread's name, as the kernel shows it.
pub const name = "deck-disk";

/// A socket's drive, as the thread last knew it.
pub const Drive = struct {
    state: volume.State = .absent,
    /// Of a drive that is present; `yes` of any other.
    saving: preferences.Saving = .yes,
    /// It is present, its eject was asked, and what is owed to it is being written.
    ejecting: bool = false,

    /// Whether it may be pulled: what the light beside its socket says. One whose eject was
    /// asked is being let go from then, its last writes among it.
    pub fn use(self: *const Drive) core.browser.Use {
        return if (self.ejecting) .letting_go else std.meta.activeTag(self.state).use();
    }
};

test "a socket's drive may be pulled by its state, and one present whose eject was asked is being let go" {
    const of = volume.Name.of("sda1").?;
    const Use = core.browser.Use;
    for ([_]struct { volume.State, Use }{
        .{ .absent, .free },
        .{ .{ .checking = of }, .in_use },
        .{ .{ .refused = .{ .name = of, .why = .not_exfat } }, .free },
        .{ .{ .mounting = .{ .name = of } }, .in_use },
        .{ .{ .present = of }, .in_use },
        .{ .{ .leaving = .{ .name = of, .why = .ejected } }, .letting_go },
        .{ .{ .ejected = of }, .free },
        .{ .{ .stuck = of }, .in_use },
    }) |case| {
        const drive_said: Drive = .{ .state = case[0] };
        try std.testing.expectEqual(case[1], drive_said.use());
    }
    const asked: Drive = .{ .state = .{ .present = of }, .ejecting = true };
    try std.testing.expectEqual(Use.letting_go, asked.use());
}

/// What every other thread reaches of the disk thread. Placed once, by the program's start.
pub const Shared = struct {
    /// Each socket's drive, as the thread last knew it: read by any thread, one attempt.
    drive: [sockets]rt.Published(Drive) = @splat(.{}),
    /// What each lane says of the track it holds, and that track's overview.
    lane: [Loader.lanes]rt.Published(lane.Said) = @splat(.{}),
    overview: [Loader.lanes]rt.Published(waveform.Overview) = @splat(.{}),
    /// Each lane's detail rows around its deck's playhead.
    detail: [Loader.lanes]rt.Published(detail.Detail) = @splat(.{}),
    /// Each lane's picture, found in its file (spec/jog-display.md, "The artwork (`33`)").
    artwork: [Loader.lanes]rt.Published(lane.Artwork) = @splat(.{}),
    /// Each lane's marks, read from its file's tags (spec/files.md, "A track's marks at a load").
    marks: [Loader.lanes]rt.Published(lane.Marks) = @splat(.{}),
    /// What the thread is asked: the controls thread pushes, then adds to `wake`.
    requests: asking.Ring = .{},
    /// Each deck's report, where its thread publishes one: the thread reads the playhead
    /// from it on its tick. Set by the program before the thread starts.
    report: [board.decks]?*rt.Published(engine.Report) = @splat(null),
    /// Each deck's points, where its thread publishes them: the hot cues and stored loops a
    /// streamed lane keeps the pages round. Set by the program before the thread starts.
    points: [board.decks]?*rt.Published(engine.report.Points) = @splat(null),
    /// The settings the controls thread holds, where it publishes them: once at its start
    /// and at each change a hand makes, adding to `wake` after. The thread keeps them on a
    /// drive (`disk/preferences.zig`). Set by the program before the thread starts.
    preferences: ?*rt.Published(preferences.Preferences) = null,
    /// The settings read from a drive's `deck.conf`, published each time one is read: at the
    /// start and when a drive with the file comes. The controls thread reads it on its tick,
    /// and its step applies it only if no hand has changed anything since the start.
    read: rt.Published(preferences.Preferences) = .{},
    /// The devices the network thread found, each with the key kept for it, and this
    /// deck's uid: the disk thread connects to the first desktop it holds a key for. Set by
    /// the program before the thread starts, when the deck serves.
    peers: ?*rt.PublishedList(Found, config.net.peers) = null,
    ours: ?core.ids.Uid = null,
    /// The peer the thread reads from, as it last knew it: read by any thread.
    peer: rt.Published(Outgoing) = .{},
    /// The navigator's page, published only when it changes.
    browser: rt.Published(navigator.View) = .{},
    /// How many times the kernel said it dropped device events, each followed by a look
    /// at every socket afresh: read by any thread.
    events_lost: std.atomic.Value(u32) = .init(0),
    /// How many removals and additions a drive was told from a look afresh, having not
    /// heard them: read by any thread.
    events_made_up: std.atomic.Value(u32) = .init(0),
    /// The room asked of the kernel for device events that wait; null for the kernel's
    /// default, which the program uses. A case that wants events dropped asks for little.
    /// Set before the thread starts.
    events_room: ?u31 = null,
    /// The counter the thread's ring wakes on: added to by whoever wants its attention.
    wake: i32,

    pub fn init(self: *Shared) error{NoCounter}!void {
        self.* = .{ .wake = os.sys.eventfd() orelse return error.NoCounter };
    }

    pub fn deinit(self: *Shared) void {
        os.sys.close(self.wake);
    }
};

/// The peer read from, as other threads hear of it.
const Outgoing = @import("../net/outgoing.zig").Outgoing;

const Who = disk_io.Who;
const Files = disk_io.Files;
const volumeOf = disk_io.volumeOf;
const nodes = disk_io.nodes;
const nodes_dir = "/dev";

/// The ring's own requests: every other word on it is a file's op (`files.files.mark`).
const Tag = enum(u64) { events = 1, wake = 2, helper = 3, tick = 4, now = 5, connect = 6, retry = 7, give_up = 8 };

/// What is queued at once: the ops in flight and their givings up, and the tags above.
const ring_entries = config.disk.ring_entries;

comptime {
    std.debug.assert(std.math.isPowerOfTwo(ring_entries));
    std.debug.assert(ring_entries >= 2 * config.files.in_flight + std.enums.values(Tag).len + 2);
}

/// The read of one block device's first sector, an op at a time.
const Check = struct {
    step: enum { idle, open, read, close } = .idle,
    /// The op of the step is in flight.
    flying: bool = false,
    device: volume.Name = .{},
    /// The device's name as a path under the nodes' directory.
    path: [volume.Name.max:0]u8 = undefined,
    file: File = undefined,
    /// What the sector held, once read: null when it could not be.
    holds: ?drive.Holds = null,
    sector: [drive.sector_bytes]u8 = undefined,
    /// A device to be asked after this one: the drive in hand changed while its sector
    /// was being read.
    next: ?volume.Name = null,
};

shared: *Shared,
/// The arena, placed by the program: this thread is its one writer.
tracks: *arena.Deck,
/// The loads' regions, mapped by the program: a window of each one's file.
region: []u8,
loader: Loader = undefined,
thread: Thread = .init(.{ .name = name, .cpu = board.cores.program, .class = .default, .stack_bytes = config.disk.stack_bytes }),
mounter: Mounter = undefined,
drives: [sockets]volume.Drive = @splat(.{}),
checks: [sockets]Check = @splat(.{}),
/// A mounted drive's root directory, from the helper's answer until it is closed.
roots: [sockets]?i32 = @splat(null),
/// A drive is leaving and its files are being closed: `quiet` is owed when they are.
closing: [sockets]bool = @splat(false),
/// What is to be asked of the helper when it has room.
owed: [sockets]?Mounter.Request = @splat(null),
/// Asked of the helper and not yet answered, a socket each.
asked: [sockets]bool = @splat(false),
/// A device with a name the kernel does not give was met, and the log said so: once.
nameless_said: bool = false,
/// Device events were lost and the sockets are still to be looked at afresh: owed at the
/// loss, and until a look lists the devices there whole.
look: volume.Look = .{},
/// What each drive was last said to be, so that a state is logged when it is come to.
said: [sockets]std.meta.Tag(volume.State) = @splat(.absent),
/// What each drive was last published to be of its settings' saves.
saving_said: [sockets]preferences.Saving = @splat(.yes),
/// The settings kept on a drive.
keeper: preferences.Keeper = .{},
/// The generation of the controls' settings last given the keeper.
preferences_seen: u32 = 0,
/// An eject asked of a socket's drive, carried out once nothing owed it is in hand.
ejecting: [sockets]bool = @splat(false),
/// The peer: where its connection is (core's ninep.md, Reaching a peer), its session and
/// socket, what other threads were last told of it, the key it resumes with (borrowed by the
/// opening) and the address connected to (read by the ring's connect).
peer: Reach = .{},
link: Files.Link = .{},
peer_fd: ?i32 = null,
peer_is: Outgoing = .{},
peer_key: [64]u8 = undefined,
peer_address: linux.sockaddr.in = undefined,
/// With no connection held, when the next may begin: as `reach` last found it.
peer_again: ?MonoNs = null,
/// A list the helper had no room for: handed over at a later turn.
lists_owed: bool = false,
browser: navigator.Browser = undefined,
/// Plays of other devices' files, until the device that holds each has answered.
plays: core.plays.Reports(.{ .most = config.net.plays, .retry_ms = config.net.reconnect_ms }) = .{},
/// How many plays had given way in a full list when the log last said so.
plays_dropped: u32 = 0,
/// The navigator's page as last published: published again when either moves, or a row
/// of the first page is written anew under them. None before the first.
browser_said: ?struct { generation: u32, state: core.browser.State } = null,

/// Make the thread's value, in place: `tracks` is the arena, placed by the program and
/// this thread's alone to write; `region` the loads' regions (`Loader.region_bytes`),
/// mapped by the program. Nothing runs until `start`.
pub fn init(self: *Disk, shared: *Shared, tracks: *arena.Deck, region: []u8) void {
    self.* = .{ .shared = shared, .tracks = tracks, .region = region };
    self.browser.init();
}

pub fn start(self: *Disk) std.Thread.SpawnError!void {
    try self.thread.start(Disk, self, body);
}

/// Ask the thread to stop and wait for it: its drives are let go first, each within the
/// stop's limit.
pub fn stop(self: *Disk) void {
    self.thread.askToStop();
    os.sys.signal(self.shared.wake);
    self.thread.join();
}

fn body(self: *Disk, thread: *Thread) Thread.Ended {
    self.run(thread) catch |e| {
        log.err("the thread cannot go on ({t}): no drive is read from now", .{e});
        return .failed;
    };
    return .requested;
}

fn run(self: *Disk, thread: *Thread) !void {
    var io = try linux.IoUring.init(ring_entries, 0);
    defer io.deinit();
    var all: Files = .init(&io);

    // the events' socket first, so that nothing that happens from here is missed
    const events = try os.uevent.open(self.shared.events_room);
    defer os.sys.close(events);
    const nodes_fd = os.sys.open(nodes_dir, .{ .ACCMODE = .RDONLY, .DIRECTORY = true }, 0) orelse return error.NoDeviceNodes;
    defer os.sys.close(nodes_fd);
    all.attach(nodes, nodes_fd, sockets);

    try self.mounter.init();
    try self.mounter.start();
    defer self.mounter.stop();
    // what a program before this one left mounted is taken away before anything is mounted
    _ = self.mounter.ask(.sweep);
    self.loader.init(self.tracks, &all, &self.drives, &self.shared.lane, &self.shared.overview, &self.shared.detail, &self.shared.artwork, &self.shared.marks, self.region);

    for (std.enums.values(Socket)) |socket| self.say(socket);
    // every block device there is, said again: a stick already in is met as one plugged now
    if (os.uevent.replay("/sys/class/block") == null) log.warn("the block devices already there could not be asked for again", .{});
    thread.inPlace();
    log.info("started", .{});

    var armed: struct { events: bool = false, wake: bool = false, helper: bool = false, tick: bool = false, now: bool = false, retry: bool = false } = .{};
    const tick: linux.kernel_timespec = .{ .sec = 0, .nsec = config.disk.tick_ms * std.time.ns_per_ms };
    var retry_wait: linux.kernel_timespec = undefined;
    const at_once: linux.kernel_timespec = .{ .sec = 0, .nsec = 0 };
    var stop_by: ?u64 = null;
    var write_by: u64 = 0;
    var let_go = false;
    while (true) {
        // the stop: the settings that are owed written first, then each drive let go, once
        if (thread.stopAsked() and stop_by == null) {
            const now = os.sys.monotonicNs();
            stop_by = now + config.disk.stop_within_ms * std.time.ns_per_ms;
            write_by = now + config.preferences.at_stop_within_ms * std.time.ns_per_ms;
            self.keeper.stop();
        }
        try self.turn(&all);
        if (stop_by) |by| {
            if (!let_go and (self.keeper.job == null or os.sys.monotonicNs() >= write_by)) {
                if (self.keeper.job != null) log.err("the settings were not written within {d} ms of the stop: the drives are let go without them", .{config.preferences.at_stop_within_ms});
                for (std.enums.values(Socket)) |socket| try self.apply(&all, socket, self.drives[@backingInt(socket)].on(.stop));
                let_go = true;
            }
            if (let_go and self.settled()) break;
            if (os.sys.monotonicNs() >= by) {
                log.err("its drives were not let go within {d} ms: stopping without them", .{config.disk.stop_within_ms});
                break;
            }
        }

        if (!armed.events) {
            _ = try io.poll_add(@backingInt(Tag.events), events, linux.POLL.IN);
            armed.events = true;
        }
        if (!armed.wake) {
            _ = try io.poll_add(@backingInt(Tag.wake), self.shared.wake, linux.POLL.IN);
            armed.wake = true;
        }
        if (!armed.helper) {
            _ = try io.poll_add(@backingInt(Tag.helper), self.mounter.answered, linux.POLL.IN);
            armed.helper = true;
        }
        // with something owed that no completion will bring, an op in flight whose deadline
        // nothing else marks, or a track in hand whose deck's playhead moves without a
        // word, looked at again shortly
        if (!armed.tick and (stop_by != null or self.owes() or all.soonest() != null or self.loader.holding() or self.keeper.waiting())) {
            _ = try io.timeout(@backingInt(Tag.tick), &tick, 0, 0);
            armed.tick = true;
        }
        // A failed connection can leave Disk entirely idle. Its separate timeout
        // waits until retry, while new work/stop can still arm the ordinary tick.
        if (!armed.retry and stop_by == null and self.peer_again != null) {
            const wait = self.peer_again.?.value() -| os.sys.monotonicNs();
            retry_wait = .{ .sec = @intCast(wait / std.time.ns_per_s), .nsec = @intCast(wait % std.time.ns_per_s) };
            _ = try io.timeout(@backingInt(Tag.retry), &retry_wait, 0, 0);
            armed.retry = true;
        }
        // with a page that could be made now, the wait is no wait: the ring is looked at
        // and the next turn makes it
        if (!armed.now and self.loader.busy()) {
            _ = try io.timeout(@backingInt(Tag.now), &at_once, 0, 0);
            armed.now = true;
        }

        var cqes: [ring_entries]linux.io_uring_cqe = undefined;
        const n = try os.uring.wait(&io, &cqes);
        for (cqes[0..n]) |cqe| {
            if (try all.completed(cqe)) {
                try self.taken(&all);
                continue;
            }
            switch (@as(Tag, @fromBackingInt(cqe.user_data))) {
                .events => {
                    armed.events = false;
                    try self.heard(&all, events);
                },
                .wake => {
                    armed.wake = false;
                    _ = os.sys.taken(self.shared.wake);
                    var asked: asking.Request = undefined;
                    while (self.shared.requests.pop(&asked)) self.dispatchRequest(asked);
                },
                .helper => {
                    armed.helper = false;
                    _ = os.sys.taken(self.mounter.answered);
                    while (self.mounter.answer()) |answer| try self.answered(&all, answer);
                },
                .tick => armed.tick = false,
                .retry => armed.retry = false,
                .now => armed.now = false,
                .connect => try self.connected(&all, cqe.res),
                // the giving up of a connect: the connect's own completion says what came of it
                .give_up => {},
            }
        }
        if (self.look.owed) try self.lookAfresh(&all);
        try self.taken(&all);
    }
    log.info("stopped", .{});
}

/// Every result and a peer's news that waits: after a completion of the files', and at a
/// turn's end for a drive's list, which the helper answered, and an op given up.
fn taken(self: *Disk, all: *Files) !void {
    while (all.take()) |t| switch (t) {
        .done => |d| try self.done(all, d.who, d.done),
        .told => |news| self.told(news),
    };
}

/// What every turn does whatever woke it: every op past its deadline given up, each check
/// moved on, each leaving drive looked at, the helper asked what it is owed, each lane's
/// load moved on.
fn turn(self: *Disk, all: *Files) !void {
    // a given-up op's result still comes, as `late` unless the kernel had finished it, and
    // goes to whoever asked as any result does
    try all.overdue(os.sys.monotonicNs());
    self.loader.playheads(&self.shared.report, &self.shared.points);
    // a drive takes one op at a time, and a load asks its next read as the last ends: a save
    // that the stop or an eject waits for asks first, or a steady load keeps it out. So does
    // the navigator, which a hand waits for, unless a deck that plays is about to run out
    const pressed = self.keeper.pressed();
    if (pressed) try self.keep(all);
    if (!self.loader.pressed()) try self.browse(all);
    try self.loader.turn();
    for (std.enums.values(Socket)) |socket| {
        const s = @backingInt(socket);
        try self.advance(all, socket);
        // a drive that is leaving is unmounted once nothing of it is in hand
        if (self.closing[s] and all.quiet(volumeOf(socket))) {
            self.closing[s] = false;
            self.closeRoot(socket);
            try self.apply(all, socket, self.drives[s].on(.quiet));
        }
        if (self.owed[s]) |request| {
            if (self.mounter.ask(request)) {
                self.owed[s] = null;
                self.asked[s] = true;
            }
        }
    }
    if (!pressed) try self.keep(all);
    try self.eject(all);
    try self.reach(all);
    try self.browse(all);
    try self.report(all);
    // a drive's directory is listed by the helper: each list not yet handed to it is
    while (all.listOwed()) |owed| {
        if (self.mounter.ask(.{ .list = .{ .id = owed.id, .fd = owed.fd, .into = owed.into.ptr, .len = @intCast(owed.into.len) } })) continue;
        all.listUnasked(owed.id);
        self.lists_owed = true;
        break;
    } else self.lists_owed = false;
    try all.pump();
    // what this turn ended without the ring: an op given up before it was begun
    try self.taken(all);
    // a save made or failed moves no drive's state
    for (std.enums.values(Socket)) |socket| if (self.saving(socket) != self.saving_said[@backingInt(socket)]) self.say(socket);
}

fn dispatchRequest(self: *Disk, asked: asking.Request) void {
    switch (asked) {
        .browse => |action| self.browser.ask(action),
        .load => |r| if (self.browser.chosen(r.choice)) |chosen| {
            self.loader.loadFile(r.deck, &chosen);
        } else {
            // a row of a page the browser no longer shows: refused with why, the track held
            // staying
            self.loader.refuseAsked(r.deck, .unknown_item);
        },
        .eject => |r| if (self.drives[@backingInt(r.socket)].state == .present) {
            self.ejecting[@backingInt(r.socket)] = true;
            self.say(r.socket);
            // what is owed is written now, not after its wait
            self.keeper.hurry(r.socket);
        },
        .played => |r| self.counted(r.deck, r.loaded),
    }
}

/// A deck's load was heard for as long as counts as a play. A file of another device's is
/// kept to report to that device; a stick's makes nothing.
fn counted(self: *Disk, deck: board.Deck, loaded: arena.Loaded) void {
    const of = self.loader.played(deck, loaded) orelse return;
    var bits: [8]u8 = undefined;
    os.sys.fillRandom(&bits);
    if (!self.plays.add(.{ .holder = of.holder, .library = of.audio.library, .uid = std.mem.readInt(u64, &bits, .little), .version = of.version, .path = of.audio.path })) {
        log.warn("a play of {s} cannot be said in a line: not reported", .{of.audio.path});
        return;
    }
    log.info("a play of {s} is kept to report to the device that holds it", .{of.audio.path});
    if (self.plays.dropped != self.plays_dropped) {
        self.plays_dropped = self.plays.dropped;
        log.warn("{d} plays have given way unreported: more than {d} wait for a device not reached", .{ self.plays.dropped, config.net.plays });
    }
}

/// The plays' turn: the next op of a play's report asked of the peer's files, after the
/// loader's and the navigator's of this turn.
fn report(self: *Disk, all: *Files) !void {
    const now = os.sys.monotonicNs();
    if (self.plays.next(disk_io.peer, now)) |op| switch (try all.submit(op, .play, now + config.load.read_within_ms * std.time.ns_per_ms)) {
        .flying => self.plays.asked(),
        // no room now: asked again next turn
        .full => {},
        .refused => |fault| self.reported(self.plays.done(.{ .failed = fault }, now)),
    };
}

/// What became of a play's report, for the log.
fn reported(self: *Disk, outcome: core.plays.Outcome) void {
    _ = self;
    switch (outcome) {
        .none => {},
        .counted => log.info("a play is counted by the device that holds its file", .{}),
        .forgotten => |why| log.warn("a play is not kept by the device that holds its file ({t}): not asked again", .{why}),
        .again => |why| log.info("a play could not be reported ({t}): asked again", .{why}),
    }
}

fn browse(self: *Disk, all: *Files) !void {
    var now: navigator.Sources = .{ .peer = self.peer.state == .present };
    for (&now.drives, &self.drives) |*standing, *of| standing.* = of.state;
    if (self.thread.stopAsked()) now = now.stopping();
    const restated = self.browser.sources(now);
    if (self.browser.next()) |op| switch (try all.submit(op, .browser, os.sys.monotonicNs() + config.load.read_within_ms * std.time.ns_per_ms)) {
        .flying => self.browser.asked(),
        .full => {},
        .refused => |fault| self.browser.done(.{ .failed = fault }),
    };
    const view = &self.browser.view;
    const moved = restated or if (self.browser_said) |said| said.generation != view.generation or !std.meta.eql(said.state, view.state) else true;
    if (moved) {
        self.shared.browser.publish(view);
        self.browser_said = .{ .generation = view.generation, .state = view.state };
    }
}

/// Each eject asked: the drive let go once the settings' read or write it holds, or one
/// owed it, is done. A load reading it is let go as at a pull: a track whole in the arena
/// plays on, one still being made is gone once it was ready, and its load refused before.
fn eject(self: *Disk, all: *Files) !void {
    var present: [sockets]bool = undefined;
    for (std.enums.values(Socket)) |socket| present[@backingInt(socket)] = self.drives[@backingInt(socket)].state == .present;
    for (std.enums.values(Socket)) |socket| {
        const s = @backingInt(socket);
        if (!self.ejecting[s]) continue;
        if (!present[s]) {
            self.ejecting[s] = false;
            continue;
        }
        if (self.keeper.holds(socket, present)) continue;
        self.ejecting[s] = false;
        log.info("USB {d}: ejected as asked", .{socket.label()});
        try self.apply(all, socket, self.drives[s].on(.eject));
    }
}

/// The settings kept on a drive: what the controls thread published, read when it moved,
/// and the op of a write asked when one is owed.
fn keep(self: *Disk, all: *Files) !void {
    const now = os.sys.monotonicNs();
    if (self.shared.preferences) |held| {
        var value: preferences.Preferences = undefined;
        if (held.news(&self.preferences_seen, &value) == .read) self.keeper.heard(&value, now);
    }
    var present: [sockets]bool = undefined;
    var reading: [sockets]bool = undefined;
    for (std.enums.values(Socket)) |socket| {
        const s = @backingInt(socket);
        present[s] = self.drives[s].state == .present;
        reading[s] = self.loader.reading(socket);
    }
    const op = self.keeper.next(now, present, reading) orelse return;
    switch (try all.submit(op, .preferences, now + config.preferences.op_within_ms * std.time.ns_per_ms)) {
        .flying => self.keeper.asked(),
        // no room now: asked again next turn
        .full => {},
        .refused => |fault| self.kept(self.keeper.done(.{ .failed = fault })),
    }
}

// ---- the peer

/// The peer, each turn: what is held given up at its deadline, or at once when the thread
/// stops; one that is over, its socket closed once nothing of it is in flight; and with none
/// and a desktop found that the deck holds a key for, its socket connected on the ring.
fn reach(self: *Disk, all: *Files) !void {
    const now: MonoNs = .from(os.sys.monotonicNs());
    const stopping = self.thread.stopAsked();
    const asked = if (stopping) self.peer.stop() else self.peer.due(now);
    if (asked != .nothing) {
        if (stopping) log.info("the desktop {s} is let go: the thread stops", .{self.peer_is.name.slice()}) else log.warn("the desktop {s} did not open a session within {d} ms: given up", .{ self.peer_is.name.slice(), config.net.open_within_ms });
    }
    // the connect's completion, or the session's end, then says that it is over
    switch (asked) {
        .nothing => {},
        .cancel_connect => _ = try all.io.cancel(@backingInt(Tag.give_up), @backingInt(Tag.connect), 0),
        .end_session => _ = try all.detach(disk_io.peer),
    }
    if (self.peer.state == .leaving and all.quiet(disk_io.peer)) {
        os.sys.close(self.peer_fd.?);
        self.peer_fd = null;
        _ = self.peer.closed(now);
    }
    if (self.peer.ready(now)) try self.connect(all, now);
    // of the same `now` as `ready`: of a later one, a wait that ended between them is lost
    self.peer_again = if (self.peer.state == .idle) self.peer.wake(now) else null;
    self.sayPeer();
}

/// The first desktop found that the deck holds a key for, connected to; none, nothing.
fn connect(self: *Disk, all: *Files, now: MonoNs) !void {
    const list = self.shared.peers orelse return;
    if (self.shared.ours == null) return;
    var found: [config.net.peers]Found = undefined;
    const got = list.read(&found) orelse return;
    const chosen = for (found[0..got.len]) |f| {
        if (f.peer.kind == .desktop and f.key != null) break f;
    } else return;
    const desktop = chosen.peer;
    self.peer.begin(now, .{
        .open_ns = config.net.open_within_ms * std.time.ns_per_ms,
        .again_ns = config.net.reconnect_ms * std.time.ns_per_ms,
    });
    const fd = switch (os.net.stream()) {
        .fd => |fd| fd,
        .failed => |f| {
            log.warn("a socket to reach the desktop {s} cannot be made ({t}: {t})", .{ desktop.name.slice(), f.at, f.err });
            _ = self.peer.connected(false);
            _ = self.peer.closed(now);
            return;
        },
    };
    self.peer_fd = fd;
    self.peer_key = chosen.key.?;
    self.peer_address = os.net.endpoint(desktop.address, desktop.port);
    _ = try all.io.connect(@backingInt(Tag.connect), fd, @ptrCast(&self.peer_address), @sizeOf(linux.sockaddr.in));
    self.peer_is = .{ .uid = desktop.uid, .name = desktop.name, .address = desktop.address, .port = desktop.port };
    log.info("connecting to the desktop {s}", .{desktop.name.slice()});
}

/// The peer's socket connected, or not: its session opens, resuming with the key. A socket
/// not used is closed at the next turn.
fn connected(self: *Disk, all: *Files, res: i32) !void {
    const given_up = self.peer.state == .cancelling;
    switch (self.peer.connected(res >= 0)) {
        .open => {
            var random: [32]u8 = undefined;
            os.sys.fillRandom(&random);
            all.attachPeer(disk_io.peer, &self.link, self.peer_fd.?, self.shared.ours.?, self.peer_is.uid, .{ .session = &self.peer_key }, random, config.net.msize);
        },
        .close => if (!given_up) log.warn("the desktop {s} could not be reached ({t})", .{ self.peer_is.name.slice(), @as(linux.E, @fromBackingInt(@intCast(-res))) }),
    }
}

/// What a peer's session said.
fn told(self: *Disk, news: Files.Told) void {
    switch (news) {
        .opened => switch (self.peer.opened()) {
            .present => {
                self.loader.peerIs(self.peer_is.uid);
                log.info("the desktop {s} is reached: its files may be read", .{self.peer_is.name.slice()});
            },
            .nothing => {},
        },
        .ended => |why| {
            switch (self.peer.state) {
                .opening => log.warn("the desktop {s} opened no session ({any})", .{ self.peer_is.name.slice(), why }),
                .present => log.info("the desktop {s} is no longer reached ({any})", .{ self.peer_is.name.slice(), why }),
                else => {}, // given up here, and said then
            }
            self.peer.ended();
            self.loader.peerIs(null);
        },
    }
    self.sayPeer();
}

/// What the other threads and the plays are told of the peer, when it moves.
fn sayPeer(self: *Disk) void {
    const state: Outgoing.State = switch (self.peer.state) {
        .idle, .leaving => .none,
        .connecting, .cancelling, .opening => .reaching,
        .present => .present,
        // told to end: one that was present is so no more, one being reached is still that
        .ending => if (self.peer_is.state == .reaching) .reaching else .none,
    };
    if (state == self.peer_is.state) return;
    self.peer_is.state = state;
    self.plays.reached(if (state == .present) self.peer_is.uid else null);
    self.shared.peer.publish(&self.peer_is);
}

/// What came of a read or a write of the settings: a file read published for the controls
/// thread, and each said.
fn kept(self: *Disk, ended: ?preferences.Ended) void {
    switch (ended orelse return) {
        .read => |r| {
            self.shared.read.publish(&r.preferences);
            log.info("USB {d}: the settings read from {s} ({d} lines)", .{ r.socket.label(), core.config_file.name, r.lines });
            for (r.wrong.named()) |w| log.warn("USB {d}: {s}: line {d} {s}: passed over", .{ r.socket.label(), core.config_file.name, w.line, w.why.words() });
            const more = r.wrong.count - r.wrong.named().len;
            if (more > 0) log.warn("USB {d}: {s}: {d} more wrong lines passed over", .{ r.socket.label(), core.config_file.name, more });
        },
        .absent => |socket| log.info("USB {d}: no {s}", .{ socket.label(), core.config_file.name }),
        .too_long => |socket| log.warn("USB {d}: {s} is longer than {d} bytes: not applied{s}", .{ socket.label(), core.config_file.name, core.config_file.max_bytes, self.overwritten(socket) }),
        .unreadable => |u| log.warn("USB {d}: {s} could not be read ({t}): not applied{s}", .{ u.socket.label(), core.config_file.name, u.why, self.overwritten(u.socket) }),
        .kept => |k| log.info("USB {d}: the settings are kept in {s} ({d} bytes)", .{ k.socket.label(), core.config_file.name, k.bytes }),
        .failed => |f| log.warn("USB {d}: the settings could not be kept ({t}); tried again {s}", .{ f.socket.label(), f.why, switch (f.until) {
            .change => "at the next change",
            .mounted => "once the drive is plugged in again",
        } }),
    }
}

/// What becomes of a drive's settings that were not applied, as its log line says it.
fn overwritten(self: *const Disk, socket: Socket) []const u8 {
    return if (self.keeper.read_only[@backingInt(socket)]) "" else ", and written over if the next change goes to that drive";
}

/// Whether anything is owed that no completion will bring.
fn owes(self: *const Disk) bool {
    if (self.browser.waiting() or self.lists_owed or self.plays.waiting() or self.look.owed) return true;
    // a peer being reached has a deadline no completion marks, and one let go a socket to close
    if (self.peer.state != .idle and self.peer.state != .present) return true;
    for (std.enums.values(Socket)) |socket| {
        const s = @backingInt(socket);
        if (self.owed[s] != null or self.closing[s] or self.ejecting[s]) return true;
        if (self.checks[s].step != .idle and !self.checks[s].flying) return true;
    }
    return false;
}

/// Whether every drive has come to rest: nothing is mounted that is to be let go, and
/// nothing is asked or in flight for one.
fn settled(self: *const Disk) bool {
    if (self.peer.state != .idle) return false;
    for (std.enums.values(Socket)) |socket| {
        const s = @backingInt(socket);
        if (self.owed[s] != null or self.asked[s] or self.closing[s]) return false;
        switch (self.drives[s].state) {
            .absent, .refused, .ejected, .stuck, .checking => {},
            .mounting, .present, .leaving => return false,
        }
    }
    return true;
}

/// The kernel's device events, every one that waits: a block device added to, changed in,
/// or removed from a socket. If the kernel dropped one, each socket is then looked at.
fn heard(self: *Disk, all: *Files, fd: i32) !void {
    var buf: [os.uevent.max_message]u8 = undefined;
    var lost = false;
    while (true) {
        const event = switch (os.uevent.next(fd, &buf)) {
            .event => |event| event,
            .none => break,
            .lost => {
                lost = true;
                continue;
            },
        };
        if (!std.mem.eql(u8, event.subsystem, "block")) continue;
        const socket = board.usb.socketOf(event.devpath) orelse continue;
        const device = volume.Name.of(event.devname) orelse {
            if (event.action == .add or event.action == .change) self.nameless(socket);
            continue;
        };
        const happened: volume.Event = switch (event.action) {
            // a card put into a reader that was already in is a device to ask, as one added
            .add, .change => .{ .added = device.at(plugOf(socket)) },
            .remove => .{ .removed = device },
            .other => continue,
        };
        try self.apply(all, socket, self.drives[@backingInt(socket)].on(happened));
    }
    if (lost) {
        const times = self.shared.events_lost.fetchAdd(1, .monotonic) + 1;
        log.warn("device events were lost ({d} times): each socket is looked at afresh", .{times});
        self.look.owed = true;
    }
}

/// Which plugging the socket holds: the number the kernel gave the USB device in it
/// (`volume.Name.plug`); 0 when nothing is in it or it cannot be read.
fn plugOf(socket: Socket) u32 {
    var text: [16]u8 = undefined;
    const read = switch (socket) {
        inline else => |s| os.sys.readFile("/sys/bus/usb/devices/" ++ comptime s.device() ++ "/devnum", &text),
    };
    return switch (read) {
        .whole => |digits| std.fmt.parseInt(u32, std.mem.trim(u8, digits, " \n"), 10) catch 0,
        .too_long, .err => 0,
    };
}

/// Device events were lost: tell each socket's drive what it missed, from the block
/// devices that are there now (`volume.Drive.afresh`). Each device a drive knows of is
/// asked for by its name, so no length of list can leave one out and have it taken for
/// pulled; the others are taken from the kernel's list as far as a look holds. Events
/// that came after the list was read are heard as usual at the next turn; an add or a
/// removal told twice changes nothing. A list the kernel would not give, or cut short, is
/// read again at the next turn.
fn lookAfresh(self: *Disk, all: *Files) !void {
    var present = os.uevent.Present.open("/sys/class/block") orelse {
        return self.looked(.unlisted);
    };
    defer present.close();
    var there: [sockets][volume.Drive.there_most]volume.Name = undefined;
    var count: [sockets]usize = @splat(0);
    // each socket's plugging read once, so that one look is of one plugging
    var plugs: [sockets]u32 = undefined;
    for (std.enums.values(Socket)) |socket| plugs[@backingInt(socket)] = plugOf(socket);
    for (std.enums.values(Socket)) |socket| {
        const s = @backingInt(socket);
        var names: [volume.Drive.known_most]volume.Name = undefined;
        for (self.drives[s].known(&names)) |had| {
            var text: [volume.Name.max:0]u8 = @splat(0);
            @memcpy(text[0..had.text.len], had.slice());
            const now = switch (present.find(text[0..had.text.len :0])) {
                // in another socket now, the name is another stick's
                .there => |device| if (board.usb.socketOf(device.devpath) == socket) had.at(plugs[s]) else continue,
                .gone => continue,
                // nothing says it went: it stands as it was
                .unread => had,
            };
            there[s][count[s]] = now;
            count[s] += 1;
        }
    }
    var left_out: u32 = 0;
    while (present.next()) |device| {
        const socket = board.usb.socketOf(device.devpath) orelse continue;
        const s = @backingInt(socket);
        const block = (volume.Name.of(device.name) orelse {
            self.nameless(socket);
            continue;
        }).at(plugs[s]);
        // one the drive knows of was asked for by name
        var names: [volume.Drive.known_most]volume.Name = undefined;
        for (self.drives[s].known(&names)) |had| {
            if (had.eql(block)) break;
        } else {
            if (count[s] == there[s].len) {
                left_out += 1;
                continue;
            }
            there[s][count[s]] = block;
            count[s] += 1;
        }
    }
    self.looked(if (present.cutShort()) .cut_short else .{ .whole = left_out });
    for (std.enums.values(Socket)) |socket| {
        const s = @backingInt(socket);
        var events: volume.Drive.Afresh = undefined;
        // the list is made before any of it is fed: feeding changes what the drive knows
        const missed = self.drives[s].afresh(there[s][0..count[s]], &events);
        if (missed.len != 0) _ = self.shared.events_made_up.fetchAdd(@intCast(missed.len), .monotonic);
        for (missed) |event| {
            switch (event) {
                .added => |block| log.info("USB {d}: {s} was added unheard", .{ socket.label(), block.slice() }),
                .removed => |block| log.info("USB {d}: {s} was removed unheard", .{ socket.label(), block.slice() }),
                else => unreachable,
            }
            try self.apply(all, socket, self.drives[s].on(event));
        }
    }
}

fn looked(self: *Disk, went: volume.Look.Went) void {
    switch (self.look.did(went)) {
        .nothing => {},
        .unlisted => log.err("the block devices there could not be listed: looked at again until they can", .{}),
        .cut_short => log.err("the block devices there were not all listed: looked at again until they are", .{}),
        .left_out => |count| log.warn("{d} block devices beside those a look afresh holds were not looked at", .{count}),
    }
}

/// A block device whose name is empty or longer than the kernel gives any.
fn nameless(self: *Disk, socket: Socket) void {
    if (self.nameless_said) return;
    self.nameless_said = true;
    log.warn("USB {d}: a block device with a name the kernel does not give is passed over", .{socket.label()});
}

/// Carry out what a socket's drive says, and say what the drive now is.
fn apply(self: *Disk, all: *Files, socket: Socket, effects: volume.Effects) !void {
    const s = @backingInt(socket);
    for (effects.slice()) |effect| switch (effect) {
        .check => |device| {
            const check = &self.checks[s];
            if (check.step == .idle) self.begin(socket, device) else check.next = device;
        },
        .mount => |device| self.owed[s] = .{ .mount = .{ .socket = socket, .name = device } },
        .attach => all.attach(volumeOf(socket), self.roots[s].?, config.files.drive_in_flight),
        .detach => {
            // what was loaded from it is gone, and its files are let go of
            self.loader.left(.{ .drive = socket });
            _ = try all.detach(volumeOf(socket));
            self.closing[s] = true;
        },
        .unmount => |asked| {
            // a drive that was mounted and never attached still has its root open
            self.closeRoot(socket);
            self.owed[s] = .{ .unmount = .{ .socket = socket, .gone = asked.gone } };
        },
        .overlook => |device| log.warn("USB {d}: {s} is not looked at, and others may not be either: {d} wait already", .{ socket.label(), device.slice(), volume.Drive.waiting_most }),
    };
    const state = &self.drives[s].state;
    self.say(socket);
    if (self.said[s] == std.meta.activeTag(state.*)) return;
    self.said[s] = std.meta.activeTag(state.*);
    switch (state.*) {
        .present => |device| log.info("USB {d}: {s} is present", .{ socket.label(), device.slice() }),
        .refused => |refused| log.info("USB {d}: {s} is not a drive ({t})", .{ socket.label(), refused.name.slice(), refused.why }),
        .stuck => |device| log.err("USB {d}: {s} would not unmount", .{ socket.label(), device.slice() }),
        .ejected => |device| log.info("USB {d}: {s} is let go and may be pulled", .{ socket.label(), device.slice() }),
        .absent, .checking, .mounting, .leaving => {},
    }
}

/// Publish a socket's drive: its state, whether its settings are saved to it, and whether its
/// eject waits for that.
fn say(self: *Disk, socket: Socket) void {
    const s = @backingInt(socket);
    self.saving_said[s] = self.saving(socket);
    self.shared.drive[s].publish(&.{ .state = self.drives[s].state, .saving = self.saving_said[s], .ejecting = self.ejecting[s] and self.drives[s].state == .present });
}

fn saving(self: *const Disk, socket: Socket) preferences.Saving {
    return if (self.drives[@backingInt(socket)].state == .present) self.keeper.saving(socket) else .yes;
}

fn closeRoot(self: *Disk, socket: Socket) void {
    const s = @backingInt(socket);
    if (self.roots[s]) |root| os.sys.close(root);
    self.roots[s] = null;
}

/// The helper's answer.
fn answered(self: *Disk, all: *Files, answer: Mounter.Answer) !void {
    switch (answer) {
        .swept => |refused| if (refused != 0) log.err("{d} left mounted by a program before would not unmount", .{refused}),
        .mounted => |mounted| {
            const s = @backingInt(mounted.socket);
            self.asked[s] = false;
            try self.apply(all, mounted.socket, self.drives[s].on(switch (mounted.of) {
                .made => |made| made: {
                    self.roots[s] = made.root;
                    self.keeper.read_only[s] = made.read_only;
                    break :made .{ .mounted = true };
                },
                .not => .{ .mounted = false },
                .left => .left_mounted,
            }));
        },
        .unmounted => |unmounted| {
            const s = @backingInt(unmounted.socket);
            self.asked[s] = false;
            try self.apply(all, unmounted.socket, self.drives[s].on(.{ .unmounted = unmounted.made }));
        },
        .listed => |listed| all.listed(listed.id, if (listed.result < 0) .{ .failed = @fromBackingInt(@as(u16, @intCast(-listed.result))) } else .{ .listed = @intCast(listed.result) }),
    }
}

// ---- a first sector's read

fn begin(self: *Disk, socket: Socket, device: volume.Name) void {
    const check = &self.checks[@backingInt(socket)];
    check.* = .{ .step = .open, .device = device };
    @memcpy(check.path[0..device.text.len], device.slice());
    check.path[device.text.len] = 0;
}

/// Hand over the op of a check's step, when it is not in flight.
fn advance(self: *Disk, all: *Files, socket: Socket) !void {
    const check = &self.checks[@backingInt(socket)];
    if (check.step == .idle or check.flying) return;
    const asked: Op = switch (check.step) {
        .idle => unreachable,
        .open => .{ .open = .{ .volume = nodes, .path = check.path[0..check.device.text.len :0], .access = .device } },
        .read => .{ .read = .{ .file = check.file, .offset = 0, .into = &check.sector } },
        .close => .{ .close = check.file },
    };
    switch (try all.submit(asked, .{ .check = socket }, os.sys.monotonicNs() + check_within_ns)) {
        .flying => check.flying = true,
        // no room now: asked again next turn
        .full => {},
        .refused => |fault| try self.done(all, .{ .check = socket }, .{ .failed = fault }),
    }
}

/// How long a first sector's read may take before it is given up.
const check_within_ns = 10 * std.time.ns_per_s;

/// The result of an op.
fn done(self: *Disk, all: *Files, who: Who, result: Done) !void {
    switch (who) {
        .closed => {},
        .preferences => self.kept(self.keeper.done(result)),
        .browser => self.browser.done(result),
        .play => self.reported(self.plays.done(result, os.sys.monotonicNs())),
        .load => |of| self.loader.done(of.at, of.what, result),
        .check => |socket| {
            const s = @backingInt(socket);
            const check = &self.checks[s];
            check.flying = false;
            switch (check.step) {
                .idle => return,
                .open => switch (result) {
                    .opened => |opened| {
                        check.file = opened.file;
                        check.step = .read;
                    },
                    else => {
                        self.unread(socket, result);
                        try self.finish(all, socket);
                    },
                },
                .read => {
                    check.holds = if (result == .read and result.read == check.sector.len) drive.holds(&check.sector) else null;
                    if (check.holds == null) self.unread(socket, result);
                    check.step = .close;
                },
                .close => try self.finish(all, socket),
            }
        },
    }
}

/// A first sector was not had: why, for the log. Nothing is said for a device that the socket
/// is known to hold no more. A pull not heard of yet can still come out here, as an op that
/// failed or as a read of nothing: the line says what the read gave and not what is wrong.
fn unread(self: *const Disk, socket: Socket, result: Done) void {
    const check = &self.checks[@backingInt(socket)];
    switch (self.drives[@backingInt(socket)].state) {
        .checking => |held| if (!held.same(check.device)) return,
        else => return,
    }
    const device = check.device.slice();
    switch (result) {
        .failed => |fault| log.warn("USB {d}: {s}: its first sector was not read ({t})", .{ socket.label(), device, fault }),
        .read => |n| log.warn("USB {d}: {s}: its first sector was not read: {d} of {d} bytes came", .{ socket.label(), device, n, check.sector.len }),
        .opened, .listed, .wrote, .ok => {},
    }
}

/// A check is over: its drive is told, and a device that was waiting behind it is asked.
fn finish(self: *Disk, all: *Files, socket: Socket) !void {
    const s = @backingInt(socket);
    const check = &self.checks[s];
    const answer: volume.Event = .{ .checked = .{ .name = check.device, .holds = check.holds } };
    const next = check.next;
    check.* = .{};
    if (next) |device| self.begin(socket, device);
    try self.apply(all, socket, self.drives[s].on(answer));
}
