//! Restart policy for a supervised process: exponential backoff, and escalation to a
//! diagnostic state when it keeps dying, instead of a boot loop on the deck's screen.
//! Times are nanoseconds of the monotonic clock.
const std = @import("std");
const units = @import("units.zig");

const ms = units.ms;
const s = units.s;

pub const Decision = union(enum) {
    /// Restart after this delay.
    restart: u64,
    /// Too many exits in the window: stop restarting and show the diagnostic screen.
    escalate,
};

pub const Policy = struct {
    // the three numbers are xzii's (supervisor/src/backoff.zig:17-20)
    /// The delay after a first exit; doubled at each exit after it. The longest is the one
    /// before the give-up: 4 s.
    pub const base: u64 = 500 * ms;
    /// How long an exit is remembered.
    pub const window: u64 = 60 * s;
    /// This many exits remembered at once is giving up. A process given up is never
    /// started again, so no exit is recorded after it.
    pub const max_in_window = 5;

    exits: [max_in_window]u64 = undefined,
    n: usize = 0,

    fn forget(p: *Policy, now: u64) void {
        var kept: usize = 0;
        for (p.exits[0..p.n]) |t| {
            if (now - t < window) {
                p.exits[kept] = t;
                kept += 1;
            }
        }
        p.n = kept;
    }

    /// Record an exit at `now` and decide.
    pub fn onExit(p: *Policy, now: u64) Decision {
        p.forget(now);
        p.exits[p.n] = now;
        p.n += 1;
        if (p.n == max_in_window) return .escalate;
        return .{ .restart = base << @intCast(p.n - 1) };
    }

    /// A long clean run forgets the history.
    pub fn onHealthy(p: *Policy, now: u64) void {
        p.forget(now);
    }
};

const testing = std.testing;

test "backs off, then escalates" {
    var p: Policy = .{};
    const t0: u64 = 1000 * s;
    try testing.expectEqual(Decision{ .restart = 500 * ms }, p.onExit(t0));
    try testing.expectEqual(Decision{ .restart = 1 * s }, p.onExit(t0 + 1 * s));
    try testing.expectEqual(Decision{ .restart = 2 * s }, p.onExit(t0 + 3 * s));
    try testing.expectEqual(Decision{ .restart = 4 * s }, p.onExit(t0 + 6 * s));
    try testing.expectEqual(Decision.escalate, p.onExit(t0 + 11 * s));
}

test "exits outside the window are forgotten" {
    var p: Policy = .{};
    const t0: u64 = 1000 * s;
    for (0..4) |i| _ = p.onExit(t0 + i * s);
    // a minute later a single exit is a first exit again
    try testing.expectEqual(Decision{ .restart = 500 * ms }, p.onExit(t0 + 120 * s));
}
