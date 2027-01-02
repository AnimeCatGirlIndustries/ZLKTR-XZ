//! The gate on the hardware watchdog: whether the running program's beat is fresh. A program
//! whose beat has stalled has hung: the loop ends it and keeps kicking, and stops the kicks only
//! if it does not end and no tool is changing the unit (loop.zig, `gate`), so the SoC watchdog
//! resets a machine whose hung program cannot be ended. A program that is not running (waiting to be restarted, or failed for good) is no hang:
//! the supervisor is healthy and kicks, and the deck stays up with its diagnostic.
//!
//! The program's beat is the time of its heartbeat file (`os.heartbeat`); the device that is
//! kicked is the kernel's. Neither is touched here: this is the decision alone.
const std = @import("std");
const units = @import("units.zig");

pub const Watchdog = struct {
    timeout: u64,
    last_beat: ?u64 = null,

    pub fn beat(w: *Watchdog, at: u64) void {
        w.last_beat = at;
    }

    /// `running_since` is when the program's present run was started, null when it is not
    /// running. A run has one timeout's grace from its start, and a beat from before the
    /// start is an earlier run's and counts for nothing.
    pub fn shouldKick(w: *const Watchdog, running_since: ?u64, now: u64) bool {
        const since = running_since orelse return true;
        const last = if (w.last_beat) |t| @max(t, since) else since;
        return now -| last < w.timeout;
    }
};

const s = units.s;

test "kicks while the running program beats and stops when it stalls" {
    var w: Watchdog = .{ .timeout = 10 * s };
    const t0: u64 = 500 * s;
    try std.testing.expect(w.shouldKick(t0, t0)); // grace before the first beat
    try std.testing.expect(!w.shouldKick(t0, t0 + 11 * s)); // grace over, no beat
    w.beat(t0 + 12 * s);
    try std.testing.expect(w.shouldKick(t0, t0 + 20 * s));
    try std.testing.expect(!w.shouldKick(t0, t0 + 23 * s));
}

test "a program that is not running is no hang: the kicks go on" {
    var w: Watchdog = .{ .timeout = 10 * s };
    w.beat(100 * s);
    // waiting to be restarted, or failed for good, long after its last beat
    try std.testing.expect(w.shouldKick(null, 200 * s));
    try std.testing.expect(w.shouldKick(null, 100_000 * s));
}

test "every start of the program has its own grace, and an earlier run's beat does not count" {
    var w: Watchdog = .{ .timeout = 10 * s };
    w.beat(100 * s); // the first run's last beat
    const restarted: u64 = 130 * s;
    try std.testing.expect(w.shouldKick(restarted, restarted + 9 * s)); // starting again
    try std.testing.expect(!w.shouldKick(restarted, restarted + 10 * s)); // and never beat
    w.beat(restarted + 4 * s);
    try std.testing.expect(w.shouldKick(restarted, restarted + 13 * s));
    try std.testing.expect(!w.shouldKick(restarted, restarted + 14 * s));
}
