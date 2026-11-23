//! The deck program's life on a real kernel: `lifecycle.run` in a child of the test's, as
//! the program's `main` calls it. It beats to the supervisor's file, again each period, and
//! ends with the status of a requested stop when it is sent either of the signals that ask
//! for one.
const std = @import("std");
const os = @import("os");
const deck = @import("deck");

const linux = std.os.linux;
const testing = std.testing;

const limit_ns = 5 * std.time.ns_per_s;

/// The program's life in a child: its process number. The child ends with the status
/// `run` gives, as `main` does.
fn started() !u32 {
    const pid = linux.fork();
    if (os.sys.failed(pid)) return error.NoChild;
    if (pid == 0) linux.exit_group(@backingInt(deck.lifecycle.run()));
    return @intCast(pid);
}

fn beaten() bool {
    return !os.sys.failed(linux.faccessat(linux.AT.FDCWD, os.heartbeat.beat_path, linux.F_OK, 0));
}

/// Wait for a beat: the file is there. False when none has come in `ns`.
fn awaitBeat(ns: u64) bool {
    const until = os.sys.monotonicNs() + ns;
    while (os.sys.monotonicNs() < until) {
        if (beaten()) return true;
        const nap: linux.timespec = .{ .sec = 0, .nsec = 5 * std.time.ns_per_ms };
        _ = linux.nanosleep(&nap, null);
    }
    return beaten();
}

/// How the child ended, waited for up to the limit.
fn ended(pid: u32) !os.process.Ended {
    const until = os.sys.monotonicNs() + limit_ns;
    while (os.sys.monotonicNs() < until) {
        if (os.process.reap()) |child| {
            try testing.expectEqual(pid, child.pid);
            return child;
        }
        const nap: linux.timespec = .{ .sec = 0, .nsec = 5 * std.time.ns_per_ms };
        _ = linux.nanosleep(&nap, null);
    }
    _ = os.process.signal(pid, .KILL);
    return error.StillRunning;
}

test "the program beats at its start and again a period later, and told to stop by TERM ends with status 0" {
    _ = linux.unlink(os.heartbeat.beat_path);
    const pid = try started();
    errdefer _ = os.process.signal(pid, .KILL);
    // the first beat comes once the signals are read from their descriptor: from here a
    // stop is a stop and not the signal's own end of the program
    try testing.expect(awaitBeat(limit_ns));
    // the beat taken away, the next one puts it back: within a period and half as much again
    try testing.expect(!os.sys.failed(linux.unlink(os.heartbeat.beat_path)));
    try testing.expect(!awaitBeat(deck.config.heartbeat.period_ms / 4 * std.time.ns_per_ms));
    try testing.expect(awaitBeat(deck.config.heartbeat.period_ms * 5 / 4 * std.time.ns_per_ms));
    try testing.expectEqual(linux.E.SUCCESS, os.process.signal(pid, .TERM));
    try testing.expectEqual(os.process.Ended.How{ .exited = @backingInt(deck.lifecycle.Exit.stopped) }, (try ended(pid)).how);
}

test "told to stop by INT, as from a terminal, it ends with status 0 too" {
    _ = linux.unlink(os.heartbeat.beat_path);
    const pid = try started();
    errdefer _ = os.process.signal(pid, .KILL);
    try testing.expect(awaitBeat(limit_ns));
    try testing.expectEqual(linux.E.SUCCESS, os.process.signal(pid, .INT));
    try testing.expectEqual(os.process.Ended.How{ .exited = 0 }, (try ended(pid)).how);
}
