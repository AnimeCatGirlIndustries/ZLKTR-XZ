//! The deck program's life, from its start to its end: it makes its memory ready, starts
//! its threads, says it has started, beats to the supervisor on a period while its decks
//! go on, and ends when it is told to stop. Its one wait is here: a ring over the
//! descriptor its signals arrive on and a timer for the next beat.
//!
//! The start, in order:
//!
//!   1  the signals as a descriptor, and this thread's ring
//!   2  the memory the process has locked in place (its code, its data, what its threads
//!      share), so that a thread with a deadline never meets a page of them for the first
//!      time; then the arena's memory mapped, which is not locked: its pages are had as the
//!      disk thread fills them, and a deck reads only what was filled
//!   3  the disk thread, told where each deck publishes its report
//!   3b the network thread, the deck's own 9P server, when the unit has a uid: one that
//!      cannot be had is said, and the deck plays on without it
//!   4  the two decks' threads, each waited for until its device is prepared
//!   5  the controls thread, which is handed each deck's ring and report and the disk
//!      thread's requests and lanes
//!   6  the draw thread, which is handed each deck's report and the disk thread's lanes:
//!      last, so that its first frame, on the panel before it is in place, is of decks
//!      that are in place
//!
//! The stop, in order: the controls thread, whose owner of the machine's state tells each
//! deck to fade, waits for each to say it is done, darkens the lights and ends; the decks'
//! threads, done by then, asked to end and waited for; the draw thread, whose frames go on
//! through the decks' fade; the network thread, its connections closed; the disk thread, its
//! drives let go. Where the controls thread never started, the decks are asked to end
//! themselves, and a deck that is heard fades as it does.
const std = @import("std");
const os = @import("os");
const board = @import("board");
const config = @import("config");
const arena = @import("../arena/root.zig");
const engine = @import("../engine/root.zig");
const Loader = @import("../disk/Loader.zig");
const Disk = @import("../threads/Disk.zig");
const Controls = @import("../threads/Controls.zig");
const deck_thread = @import("../threads/deck.zig");
const Draw = @import("../threads/Draw.zig");
const Net = @import("../threads/Net.zig");
const identity = @import("../net/identity.zig");
const build_version = @import("build_version");
const info = @import("info.zig");
const Thread = @import("Thread.zig");
const trace = @import("trace.zig");
const rt = @import("zlktr_core").rt;

const linux = std.os.linux;
const log = std.log.scoped(.deck);

/// The program's exit status: 0 for a requested stop, otherwise the class of what failed.
/// The supervisor reads it. The numbers are published: usage 2 and stop_incomplete 8 are
/// theirs too, and are not here because nothing in this program can end with them yet.
/// Each comes back with its number when its cause does; none is ever given another.
pub const Exit = enum(u8) {
    /// It was told to stop, and did.
    stopped = 0,
    /// The kernel refused what every kernel of ours gives: the signals as a descriptor, the
    /// program's memory locked or its arena mapped, the control surface's links; or the
    /// controls thread ended by itself.
    internal = 1,
    /// The display could not be had or its first frame shown, it showed nothing for a run
    /// of periods (`config.display.late_limit`), or its card could no longer be read: the
    /// draw thread ended by itself.
    display = 3,
    /// A deck's thread is not in place, or ended by itself: its device could not be had,
    /// or said what the thread cannot go on from.
    audio = 4,
    /// A ring the program waits in could not be set up, or its wait failed: this thread's,
    /// or another thread's at its start; or the disk thread ended by itself.
    event_ring = 7,
};

comptime {
    // published: what reads the program's exit status knows these numbers
    std.debug.assert(@backingInt(Exit.stopped) == 0);
    std.debug.assert(@backingInt(Exit.internal) == 1);
    std.debug.assert(@backingInt(Exit.display) == 3);
    std.debug.assert(@backingInt(Exit.audio) == 4);
    std.debug.assert(@backingInt(Exit.event_ring) == 7);
}

/// How long a thread may take to be in place: the disk thread; a deck's, its device found,
/// opened and prepared; the controls', its links opened. Not the draw thread: its start ends
/// in one of two states by itself, in place with its first frame on the panel or ended with
/// why, since its display's calls return and its first frame is given
/// `config.display.first_frame_ms`; it is waited on for that state, not for a time.
const in_place_ns = 5 * std.time.ns_per_s;
/// A choice: how often the signals are looked at while a thread is being placed, so that a
/// stop asked during the start ends it within this, not after every thread is in place.
const look_ns = 50 * std.time.ns_per_ms;

/// What a thread's placing came to, the signals looked at meanwhile.
const Placing = union(enum) {
    placed: Thread.Placed,
    /// A stop was asked while it was being placed: the start ends, and what is placed is
    /// stopped by the stops already deferred.
    stop: linux.SIG,
};

/// Wait for a started thread to be in place, up to `limit_ns` or, with none, until it is in
/// place or has ended, the signals' descriptor looked at every `look_ns`.
fn placing(thread: *Thread, told: i32, limit_ns: ?u64) Placing {
    const until: ?u64 = if (limit_ns) |limit| os.sys.monotonicNs() + limit else null;
    while (true) {
        const wait = if (until) |u| @min(u -| os.sys.monotonicNs(), look_ns) else look_ns;
        const placed = thread.awaitInPlace(wait);
        if (placed != .late) return .{ .placed = placed };
        if (os.signals.next(told)) |signal| return .{ .stop = signal };
        if (until) |u| if (os.sys.monotonicNs() >= u) return .{ .placed = .late };
    }
}

/// The program told to stop while it starts: said, and the stopped status. The threads
/// already started are stopped by their deferred stops as `run` returns.
fn stoppedStarting(signal: linux.SIG) Exit {
    log.info("told to stop ({t}) while starting: ending with status {d}", .{ signal, @backingInt(Exit.stopped) });
    return .stopped;
}

/// A deck's thread over the deck's arena.
const Deck = deck_thread.Of(arena.Deck);

/// What the program's threads share: placed once, here, and never moved.
var shared: Disk.Shared = undefined;
var disk: Disk = undefined;
/// The network thread and what it shares: placed here, as the disk thread's are.
var net_shared: Net.Shared = undefined;
var network: Net = undefined;
/// The arena: its tables here, its pages' memory mapped at the start.
var tracks: arena.Deck = undefined;
var decks_shared: [board.decks]deck_thread.Shared = @splat(.{});
var decks: [board.decks]Deck = undefined;
var controls_shared: Controls.Shared = undefined;
var controls: Controls = undefined;
var draw_shared: Draw.Shared = undefined;
/// What the settings menu's INFO says: the versions, read once at the start, and the status,
/// gathered at each beat; the draw thread reads both.
var versions: info.Versions = undefined;
var status_shared: rt.Published(info.Status) = .{};
var drawing: Draw = undefined;

/// The signals that tell the program to stop: the supervisor's (TERM), and a terminal's
/// (INT) when it is run by hand.
const stops = [_]linux.SIG{ .TERM, .INT };

/// What is queued at once: the poll of the signals' descriptor and the beat's timer.
const ring_entries = 4;

const Tag = enum(u64) { signal, timer };

/// Run until told to stop: how the program ends.
pub fn run() Exit {
    // blocked before anything else, so that a stop sent at any moment from here is read
    // from the descriptor and never ends the program by itself
    const told = os.signals.open(&stops) catch |e| {
        log.err("the signals cannot be read from a descriptor ({t})", .{e});
        return .internal;
    };
    defer os.sys.close(told);
    log.info("build {s}{s}, core {s}", .{ build_version.commit, if (build_version.changed) ", with changes" else "", build_version.core });
    versions = info.readVersions();
    log.info("kernel {s}, boot loader {s} build {s}", .{ versions.kernel.slice(), if (versions.loader) |*l| l.slice() else "not said", if (versions.loader_build) |*b| b.slice() else "not said" });
    var io = linux.IoUring.init(ring_entries, 0) catch |e| {
        log.err("io_uring cannot be set up ({t})", .{e});
        return .event_ring;
    };
    defer io.deinit();

    // what the process has, locked in place before any thread exists: its code, its data
    // and what its threads share, each page present from here on
    os.sched.lockPresentMemory() catch |e| {
        log.err("the program's memory cannot be locked ({t})", .{e});
        return .internal;
    };

    // the arena's memory: mapped after the lock, so not locked and not yet any page of it:
    // each page is had when the disk thread first fills it, and the machine has nowhere to
    // page it out to. And it is not unmapped: the program's end gives it back at once,
    // where taking the mapping away is paid for by the page (a second for it on the
    // emulator's machine)
    const pages = os.sys.mapAnonymous(arena.Deck.memory_bytes) orelse {
        log.err("the arena's {d} MiB cannot be mapped", .{arena.Deck.memory_bytes / (1024 * 1024)});
        return .internal;
    };
    tracks.init(pages);
    // the loads' regions, a window of each one's file: mapped the same way, a region's pages
    // had while a track loads and given back when it is whole
    const region = os.sys.mapAnonymous(Loader.region_bytes) orelse {
        log.err("the load regions' {d} MiB cannot be mapped", .{Loader.region_bytes / (1024 * 1024)});
        return .internal;
    };

    // made before the disk thread, which reads from it the settings it keeps on a drive
    controls_shared.init() catch |e| {
        log.err("the controls thread's wake cannot be made ({t})", .{e});
        return .event_ring;
    };
    defer controls_shared.deinit();
    draw_shared.init() catch |e| {
        log.err("the draw thread's wake cannot be made ({t})", .{e});
        return .event_ring;
    };
    defer draw_shared.deinit();
    // standby is the supervisor's power-off: asked of it where this program is its child
    if (os.process.parent() == os.power.supervisor_pid) controls_shared.supervisor = os.power.supervisor_pid;

    // the unit's uid, which the deck serves and connects under; and what the network thread
    // shares, made before the disk thread, which reads the devices it finds from its start
    const uid: ?identity.Uid = known: {
        var record_bytes: [256]u8 = undefined;
        const record = switch (os.sys.readFile(config.net.identity_record, &record_bytes)) {
            .whole => |whole| whole,
            .too_long, .err => {
                log.warn("the unit's identity cannot be read: the deck serves nothing", .{});
                break :known null;
            },
        };
        break :known switch (identity.of(record)) {
            .uid => |found| found,
            .missing => |why| missing: {
                log.warn("the unit has no uid ({s}): the deck serves nothing", .{why});
                break :missing null;
            },
        };
    };
    var net_ready = false;
    if (uid != null) {
        if (net_shared.init()) |_| {
            net_ready = true;
        } else |e| log.warn("the network thread's wake cannot be made ({t}): the deck serves nothing", .{e});
    }
    defer if (net_ready) net_shared.deinit();

    // the disk thread: the first of the program's threads, and the last to be stopped. It
    // reads each deck's playhead where the deck's thread publishes its report, and the
    // settings the controls thread holds
    shared.init() catch |e| {
        log.err("the disk thread's wake cannot be made ({t})", .{e});
        return .event_ring;
    };
    defer shared.deinit();
    for (&shared.report, &shared.points, &decks_shared) |*report, *points, *of_deck| {
        report.* = &of_deck.report;
        points.* = &of_deck.points;
    }
    // the devices the network thread finds, which the disk thread connects to
    if (net_ready) {
        shared.peers = &net_shared.peers;
        shared.ours = uid;
        net_shared.peer_wake = shared.wake;
    }
    shared.preferences = &controls_shared.preferences;
    disk.init(&shared, &tracks, region);
    disk.start() catch |e| {
        log.err("the disk thread cannot be started ({t})", .{e});
        return .event_ring;
    };
    defer disk.stop();
    switch (placing(&disk.thread, told, in_place_ns)) {
        .stop => |signal| return stoppedStarting(signal),
        .placed => |placed| switch (placed) {
            .in_place => {},
            .ended, .late => {
                log.err("the disk thread is not in place", .{});
                return .event_ring;
            },
        },
    }

    // the network thread, the deck's own 9P server, when the unit has a uid. A deck that
    // cannot serve still plays: nothing of it ends the program
    var serving = false;
    defer if (serving) network.stop();
    if (net_ready) serve: {
        network.init(&net_shared, uid.?, build_version.commit);
        network.start() catch |e| {
            log.warn("the network thread cannot be started ({t}): the deck serves nothing", .{e});
            break :serve;
        };
        serving = true;
        switch (placing(&network.thread, told, in_place_ns)) {
            .stop => |signal| return stoppedStarting(signal),
            .placed => |placed| if (placed != .in_place) log.warn("the network thread is not in place: the deck serves nothing", .{}),
        }
    }

    // the stop of the decks and the controls, on every way out from here: the controls
    // thread first, whose owner of the machine's state fades the decks together and waits for
    // them; then each deck's thread asked to end and waited for
    var decks_started: usize = 0;
    var controls_started = false;
    var draw_started = false;
    defer {
        // each step of the stop said, so that a stop that does not end says where it waits
        if (controls_started) {
            log.info("stopping: the machine's owner asked to stop", .{});
            controls.stop();
        }
        log.info("stopping: the decks asked to end", .{});
        for (decks[0..decks_started]) |*d| d.thread.askToStop();
        for (decks[0..decks_started], 0..) |*d, i| {
            d.thread.join();
            log.info("{s}'s thread has ended", .{deck_thread.name(@fromBackingInt(@intCast(i)))});
        }
        // after the decks' fade, which it has drawn
        if (draw_started) drawing.stop();
    }

    // the decks' threads: each on the audio core, each with its own device
    for (std.enums.values(board.Deck), &decks, &decks_shared) |which, *d, *of_deck| {
        d.init(which, of_deck, &tracks, &shared.lane[@backingInt(which)], &shared.marks[@backingInt(which)]);
        d.start() catch |e| {
            log.err("{s}'s thread cannot be started ({t})", .{ deck_thread.name(which), e });
            return .audio;
        };
        decks_started += 1;
    }
    for (std.enums.values(board.Deck), &decks) |which, *d| switch (placing(&d.thread, told, in_place_ns)) {
        .stop => |signal| return stoppedStarting(signal),
        .placed => |placed| switch (placed) {
            .in_place => {},
            .ended, .late => {
                log.err("{s}'s thread is not in place", .{deck_thread.name(which)});
                return .audio;
            },
        },
    };

    // the controls thread: what reads the control surface and sends each deck its commands
    var of_decks: [board.decks]Controls.Deck = undefined;
    for (&of_decks, &decks_shared) |*of, *of_deck| of.* = .{ .commands = &of_deck.commands, .told = &of_deck.told, .report = &of_deck.report, .points = &of_deck.points };
    controls.init(&controls_shared, of_decks, .{ .requests = &shared.requests, .wake = shared.wake, .lanes = &shared.lane, .read = &shared.read, .overviews = &shared.overview, .artworks = &shared.artwork, .marks = &shared.marks, .browser = &shared.browser }, &draw_shared.said);
    if (serving) controls.net = .{ .requests = &net_shared.requests, .wake = net_shared.wake, .pairing = &net_shared.pairing };
    controls.start() catch |e| {
        log.err("the controls thread cannot be started ({t})", .{e});
        return .internal;
    };
    controls_started = true;
    switch (placing(&controls.thread, told, in_place_ns)) {
        .stop => |signal| return stoppedStarting(signal),
        .placed => |placed| switch (placed) {
            .in_place => {},
            .ended, .late => {
                log.err("the controls thread is not in place", .{});
                return .internal;
            },
        },
    }

    // the draw thread: what makes the screen from what the decks and the disk thread say
    var draw_decks: [board.decks]Draw.FromDeck = undefined;
    for (&draw_decks, &decks_shared) |*of, *of_deck| of.* = .{ .report = &of_deck.report, .points = &of_deck.points };
    drawing.init(&draw_shared, draw_decks, .{ .lanes = &shared.lane, .marks = &shared.marks, .overviews = &shared.overview, .details = &shared.detail, .browser = &shared.browser, .peer = &shared.peer }, &controls_shared.said, .{ .versions = &versions, .status = &status_shared }, if (serving) &net_shared.pairing else null);
    drawing.start() catch |e| {
        log.err("the draw thread cannot be started ({t})", .{e});
        return .display;
    };
    draw_started = true;
    // waited on until it is in place or has ended: its own start bounds itself
    switch (placing(&drawing.thread, told, null)) {
        .stop => |signal| return stoppedStarting(signal),
        .placed => |placed| switch (placed) {
            .in_place => {},
            .ended => {
                log.err("the draw thread is not in place: {s}", .{drawing.cause()});
                return .display;
            },
            // no limit was given
            .late => unreachable,
        },
    }

    log.info("started: a beat every {d} ms", .{config.heartbeat.period_ms});
    const period: linux.kernel_timespec = .{ .sec = config.heartbeat.period_ms / 1000, .nsec = (config.heartbeat.period_ms % 1000) * std.time.ns_per_ms };
    // whether the poll of the signals, and the timer of the next beat, are queued
    var polling = false;
    var timing = false;
    // what each deck had said at the last beat: its report's generation; and its counts as
    // they were last said in the log
    var reports: [board.decks]u32 = @splat(0);
    var counts: [board.decks]engine.report.Counts = @splat(.{});
    var first = true;
    // how many times the network thread was started again after it ended by itself
    var net_restarts: u32 = 0;
    // what the draw thread had said when it was last said in the log
    var drawn: Draw.Said = .{};
    // what the controls thread had counted when it was last said in the log
    var controls_said: Controls.Said = .{};
    // each controller link's count of replies at the last beat, for INFO's replies a second
    var gathered: Gathered = .{};
    while (true) {
        if (!polling) {
            const poll = io.get_sqe() catch return .event_ring;
            poll.prep_poll_add(told, linux.POLL.IN);
            poll.user_data = @backingInt(Tag.signal);
            polling = true;
        }
        if (!timing) {
            // the beat, at the start and then each time its timer has run out, while the
            // decks go on: a deck that has said nothing new since the last beat has hung,
            // and the supervisor is to see the beat stop
            // a thread of the program's that has ended by itself ends the program, with the
            // status its start would have had, so that the supervisor starts it again whole
            // rather than it playing on without a part of itself
            if (disk.thread.current() != .in_place) {
                log.err("the disk thread has ended by itself", .{});
                return .event_ring;
            }
            if (controls.thread.current() != .in_place) {
                log.err("the controls thread has ended by itself", .{});
                return .internal;
            }
            // the network thread ended by itself: joined and started again at once, its
            // session keys kept; a PAIR asked meanwhile waits on its ring for the thread that
            // comes back. A deck that cannot serve still plays: this ends nothing
            if (serving) switch (network.thread.current()) {
                .ended => |fault| {
                    network.thread.join();
                    net_restarts +%= 1;
                    // said the first times and then now and again, not at every beat
                    if (net_restarts <= 3 or net_restarts % 60 == 0) log.err("the network thread has ended by itself ({t}): started again ({d} times)", .{ fault, net_restarts });
                    network.again();
                    network.start() catch |e| {
                        log.warn("the network thread cannot be started again ({t}): the deck serves nothing", .{e});
                        serving = false;
                    };
                },
                else => {},
            };
            var going = true;
            for (std.enums.values(board.Deck), &decks, &decks_shared, &reports, &counts) |which, *d, *of_deck, *said, *counted| {
                if (d.thread.current() != .in_place) {
                    log.err("{s}'s thread has ended by itself", .{deck_thread.name(which)});
                    return .audio;
                }
                const now = of_deck.report.generation();
                if (now == said.*) going = false;
                said.* = now;
                sayCounts(which, of_deck, counted);
                sayEpisodes(which, of_deck);
            }
            // the display gone is the program's end, as a deck gone is
            if (drawing.thread.current() != .in_place) {
                log.err("the draw thread has ended by itself: {s}", .{drawing.cause()});
                return .display;
            }
            sayDrawn(&drawn);
            sayControls(&controls_said);
            gather(&gathered);
            // the decks' traces kept, and written when asked
            trace.gather(&decks_shared);
            trace.dumpIfAsked();
            if (going or first) os.heartbeat.touch() else log.warn("a deck has said nothing for a beat: no beat", .{});
            first = false;
            const timer = io.get_sqe() catch return .event_ring;
            timer.prep_timeout(&period, 0, 0);
            timer.user_data = @backingInt(Tag.timer);
            timing = true;
        }
        var cqes: [ring_entries]linux.io_uring_cqe = undefined;
        const n = os.uring.wait(&io, &cqes) catch |e| {
            log.err("the wait failed ({t})", .{e});
            return .event_ring;
        };
        for (cqes[0..n]) |cqe| switch (@as(Tag, @fromBackingInt(cqe.user_data))) {
            .signal => {
                polling = false;
                if (os.signals.next(told)) |signal| {
                    log.info("told to stop ({t}): ending with status {d}", .{ signal, @backingInt(Exit.stopped) });
                    return .stopped;
                }
            },
            .timer => timing = false,
        };
    }
}

/// What INFO's status is made from across beats: the last status, each part kept until its
/// source is read whole again, and each count of replies with when it was read.
const Gathered = struct {
    status: info.Status = .{},
    replies: [board.links.count]u32 = @splat(0),
    replies_ns: u64 = 0,
    written: [board.links.count]u32 = @splat(0),
    drawn: [board.decks]u32 = @splat(0),
    jog_replies: [board.decks]u32 = @splat(0),
    jog_ns: [board.decks]u64 = @splat(0),
};

/// INFO's status as of this beat, published for the draw thread: what the controls thread,
/// the decks, the draw thread and the disk thread last said, the SoC's temperature and the
/// network's interface. A source read while it was being written keeps what it said last,
/// and its rate is worked over the time since it was last read.
fn gather(g: *Gathered) void {
    const status = &g.status;
    const now_ns = os.sys.monotonicNs();
    var said: Controls.Said = undefined;
    if (controls_shared.said.read(&said) != null) {
        // a rate from the first read is none: there is nothing to measure it from
        const elapsed = if (g.replies_ns == 0) 0 else now_ns - g.replies_ns;
        for (&status.replies, said.replies, &g.replies) |*per, now, *last| {
            per.* = info.perSecond(now, last.*, elapsed);
            last.* = now;
        }
        // each jog's display frames, which the controls thread writes
        for (std.enums.values(board.Deck), &g.drawn) |deck, *drawn| {
            const link = @backingInt(board.links.Id.jog_l) + @backingInt(deck);
            drawn.* = info.perSecond(said.written[link], g.written[link], elapsed);
        }
        g.written = said.written;
        g.replies_ns = now_ns;
        status.touch = said.touch;
        status.outputs_open = said.outputs == .up;
    }
    for (&status.sound, &status.jogs, &decks_shared, &g.jog_replies, &g.jog_ns) |*sound, *jog, *of_deck, *last, *last_ns| {
        var report: engine.Report = undefined;
        if (of_deck.report.read(&report) != null) sound.phase = report.phase;
        // each deck reads its own jog: its counts, not the
        // controls thread's replies, say whether its link answers
        var c: engine.report.Counts = undefined;
        if (of_deck.counts.read(&c) != null) {
            sound.underruns = c.underruns;
            const elapsed = if (last_ns.* == 0) 0 else now_ns - last_ns.*;
            jog.* = .{ .replies = info.perSecond(c.jog_replies, last.*, elapsed), .opens = c.jog_opens, .gaps = c.jog_gaps };
            last.* = c.jog_replies;
            last_ns.* = now_ns;
        }
    }
    for (&status.jogs, g.drawn) |*jog, drawn| jog.drawn = drawn;
    var drawn: Draw.Said = undefined;
    if (draw_shared.said.read(&drawn) != null) {
        status.refresh_us = drawn.refresh_us;
        status.repeated = drawn.repeated;
    }
    for (&status.drives, &shared.drive) |*drive, *published| {
        var its: Disk.Drive = undefined;
        if (published.read(&its) != null) drive.* = its.state;
    }
    status.temperature_mc = info.readTemperature();
    status.network = info.readNetwork();
    status_shared.publish(status);
}

/// Say what the controls thread has dropped and what went wrong at the links it reads, when
/// any of it has moved since it was last said (`Controls.Said.movedSince`): the events past
/// those kept for a full ring, the requests a ring had no room for, and each link's replies
/// lost, reads that were no record and records of a kind not known; with the replies so far
/// with a change no row of the map reads, which moves with any unbound key and so is not
/// itself a reason to speak.
fn sayControls(last: *Controls.Said) void {
    var now: Controls.Said = undefined;
    if (controls_shared.said.read(&now) == null) return;
    if (!now.movedSince(last)) return;
    last.* = now;
    log.info("controls: events dropped {d}, requests dropped {d}, replies with an uncharted change {d}", .{ now.events_dropped, now.requests_dropped, now.uncharted });
    for (now.trouble, Controls.Said.read_links) |trouble, id| {
        log.info("controls: {s}: replies lost {d}, reads that were no record {d}, records of a kind not known {d}", .{ board.links.of(id).label, trouble.lost, trouble.malformed, trouble.unknown });
    }
}

/// Say what the draw thread has counted and timed, when a count of trouble or a longest time
/// has moved since it was last said, or its reads missed are many (`Draw.Said.toSay`): quiet
/// once the frames go as they should. The longest times are what the unit's readings of the
/// frame are taken from.
fn sayDrawn(last: *Draw.Said) void {
    var now: Draw.Said = undefined;
    if (draw_shared.said.read(&now) == null) return;
    if (!now.toSay(last.*)) return;
    last.* = now;
    log.info("draw: frames {d}, refreshes repeated {d}, periods late {d}, reads missed {d}, commands dropped {d}; the longest: shown to the next begun {d} us, painting {d} us, submit {d} us, commit {d} us, commit to shown {d} us, waveform rows written in a frame {d}", .{
        now.frames,         now.repeated,       now.late,            now.missed,          now.dropped,
        now.times.begun_us, now.times.paint_us, now.times.submit_us, now.times.commit_us, now.times.shown_us,
        now.times.rows,
    });
}

/// Say what a deck has counted, when a cut, a count of trouble or its longest turn has
/// moved since it was last said: the cuts it made in what is heard, by kind (cuts stay
/// exact, counted and logged where they happen), what went wrong at its device and in its turns, with its turns' mean. Said at the beat, so a cut is placed in
/// the log to the second it was made in. A deck at work counts every turn, so the counts move
/// every turn; the log is quiet while nothing is cut and nothing goes wrong. The deck's thread
/// says nothing itself.
fn sayCounts(which: board.Deck, of_deck: *deck_thread.Shared, said: *engine.report.Counts) void {
    var c: engine.report.Counts = undefined;
    _ = of_deck.counts.read(&c) orelse return;
    const cut = c.starts != said.starts or c.stops != said.stops or c.replaced != said.replaced or c.jumps != said.jumps or c.ended != said.ended or c.moved != said.moved or
        c.cues != said.cues or c.reloops != said.reloops or c.hot_cues != said.hot_cues or c.slips != said.slips or c.refused != said.refused or c.seams != said.seams;
    const trouble = c.underruns != said.underruns or c.suspensions != said.suspensions or c.no_room != said.no_room or
        c.over_budget != said.over_budget or c.turn_us_most != said.turn_us_most or c.clipped != said.clipped or c.starved != said.starved or c.missing != said.missing or c.at_greatest != said.at_greatest or c.jog_lost != said.jog_lost or c.trace_dropped != said.trace_dropped;
    const platter = c.holds_by_motion != said.holds_by_motion or c.holds_unconfirmed != said.holds_unconfirmed or
        c.letgos_taken_back != said.letgos_taken_back or c.given_up != said.given_up or c.episodes_dropped != said.episodes_dropped;
    if (!cut and !trouble and !platter) return;
    said.* = c;
    const mean = if (c.turns == 0) 0 else c.turn_us_total / c.turns;
    log.info("{s}: cuts: starts {d}, stops {d}, tracks replaced {d}, jumps {d}, cues {d}, reloops {d}, hot cues {d}, slips {d}, cue and loop keys refused {d}, blocks across a loop's seam {d}, ends {d}, moved onto a frame {d}; underruns {d}, suspensions {d}, blocks with no room {d}, turns over budget {d} (the mean {d} us, the longest {d} us), clipped {d}, blocks starved {d} (frames missing {d}), blocks at the greatest step {d}; jog: link lost {d}, holds by motion {d}, unconfirmed {d}, let-gos taken back {d}, frames given up {d}, past the newest reply {d}, episodes not said {d}, trace lines lost {d}", .{ deck_thread.name(which), c.starts, c.stops, c.replaced, c.jumps, c.cues, c.reloops, c.hot_cues, c.slips, c.refused, c.seams, c.ended, c.moved, c.underruns, c.suspensions, c.no_room, c.over_budget, mean, c.turn_us_most, c.clipped, c.starved, c.missing, c.at_greatest, c.jog_lost, c.holds_by_motion, c.holds_unconfirmed, c.letgos_taken_back, c.given_up, c.jog_past_newest, c.episodes_dropped, c.trace_dropped });
}

/// Say each of a deck's platter episodes that ended since the last beat: a hold or a spin,
/// how long, and which limit it met, a diagnostic. Speeds and
/// steps are the record's own speed's thousandths. Said by the main thread; the deck's
/// thread says nothing itself.
fn sayEpisodes(which: board.Deck, of_deck: *deck_thread.Shared) void {
    var e: engine.report.Episode = undefined;
    var n: u32 = 0;
    while (n < deck_thread.Episodes.capacity and of_deck.episodes.pop(&e)) : (n += 1) {
        log.info("{s}: platter {t} {d} ms{s} to {t}: platter's peak speed {d}, heard's peak step {d} (thousandths); blocks at the greatest step {d}, frames given up {d}, blocks past the newest reply {d}, blocks the still threshold silenced {d}; the platter at {d} when it left", .{
            deck_thread.name(which),
            e.left,
            e.ms,
            if (e.left == .held) (if (e.by == .motion) ", begun by motion" else ", begun by the switch") else "",
            e.to,
            e.peak_speed,
            e.peak_step,
            e.at_greatest,
            e.given_up,
            e.past_newest,
            e.stilled,
            e.left_at,
        });
    }
}
