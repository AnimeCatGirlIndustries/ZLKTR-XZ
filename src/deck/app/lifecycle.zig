//! The deck program's life, from its start to its end: it says it has started, beats to the
//! supervisor on a period, and ends when it is told to stop. Its one wait is here: a ring
//! over the descriptor its signals arrive on and a timer for the next beat.
//!
//! Its one thread beside this one is the disk thread, started before the first beat and
//! stopped, its drives let go, before the program ends. There is no audio and no display
//! yet: what joins them moves in with them, and each takes its place between the start and
//! the stop here.
const std = @import("std");
const os = @import("os");
const config = @import("../config.zig");
const Disk = @import("../threads/Disk.zig");
const arena = @import("../arena/root.zig");

const linux = std.os.linux;
const log = std.log.scoped(.deck);

/// The program's exit status: 0 for a requested stop, otherwise the class of what failed.
/// The supervisor reads it. The numbers are published and are xzii's
/// (deck/runtime/Runtime.zig:58-68), where the whole list is: usage 2, display 3, audio 4
/// and stop_incomplete 8 are not here because nothing in this program can end with them
/// yet. Each comes back with its number when its cause does; none is ever given another.
pub const Exit = enum(u8) {
    /// It was told to stop, and did.
    stopped = 0,
    /// The kernel refused what every kernel of ours gives: the signals as a descriptor.
    internal = 1,
    /// A ring the program waits in could not be set up, or its wait failed: this thread's,
    /// or the disk thread's at its start, as in xzii.
    event_ring = 7,
};

/// How long the disk thread may take to be in place.
const disk_in_place_ns = 5 * std.time.ns_per_s;

/// What the program's threads share: placed once, here, and never moved.
var shared: Disk.Shared = undefined;
var disk: Disk = undefined;
/// The arena: its tables here, its pages' memory mapped at the start.
var tracks: arena.Deck = undefined;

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
    var io = linux.IoUring.init(ring_entries, 0) catch |e| {
        log.err("io_uring cannot be set up ({t})", .{e});
        return .event_ring;
    };
    defer io.deinit();

    // the arena's memory: mapped, each page had when the disk thread first fills it. It is
    // not locked: the machine has nowhere to page it out to. And it is not unmapped: the
    // program's end gives it back at once, where taking the mapping away is paid for by
    // the page (a second for it on the emulator's machine, 2026-11-23)
    const pages = os.sys.mapAnonymous(arena.Deck.memory_bytes) orelse {
        log.err("the arena's {d} MiB cannot be mapped", .{arena.Deck.memory_bytes / (1024 * 1024)});
        return .internal;
    };
    tracks.init(pages);

    // the disk thread: the first of the program's threads, and the last to be stopped
    shared.init() catch |e| {
        log.err("the disk thread's wake cannot be made ({t})", .{e});
        return .event_ring;
    };
    defer shared.deinit();
    disk.init(&shared, &tracks);
    disk.start() catch |e| {
        log.err("the disk thread cannot be started ({t})", .{e});
        return .event_ring;
    };
    defer disk.stop();
    switch (disk.thread.awaitInPlace(disk_in_place_ns)) {
        .in_place => {},
        .ended, .late => {
            log.err("the disk thread is not in place", .{});
            return .event_ring;
        },
    }

    log.info("started: a beat every {d} ms", .{config.heartbeat.period_ms});
    const period: linux.kernel_timespec = .{ .sec = config.heartbeat.period_ms / 1000, .nsec = (config.heartbeat.period_ms % 1000) * std.time.ns_per_ms };
    // whether the poll of the signals, and the timer of the next beat, are queued
    var polling = false;
    var timing = false;
    while (true) {
        if (!polling) {
            const poll = io.get_sqe() catch return .event_ring;
            poll.prep_poll_add(told, linux.POLL.IN);
            poll.user_data = @backingInt(Tag.signal);
            polling = true;
        }
        if (!timing) {
            // the beat, at the start and then each time its timer has run out
            os.heartbeat.touch();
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

test "the published statuses keep their numbers" {
    try std.testing.expectEqual(@as(u8, 0), @backingInt(Exit.stopped));
    try std.testing.expectEqual(@as(u8, 1), @backingInt(Exit.internal));
    try std.testing.expectEqual(@as(u8, 7), @backingInt(Exit.event_ring));
}
