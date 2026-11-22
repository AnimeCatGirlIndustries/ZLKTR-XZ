//! Restart policy for a supervised process: exponential backoff, and escalation to a
//! diagnostic state when it keeps dying, instead of a boot loop on the deck's screen.
//! Times are nanoseconds of the monotonic clock.
const std = @import("std");

pub const ms: u64 = 1_000_000;
pub const s: u64 = 1_000_000_000;

pub const Decision = union(enum) {
    /// Restart after this delay.
    restart: u64,
    /// Too many exits in the window: stop restarting and show the diagnostic screen.
    escalate,
};

pub const Policy = struct {
    // the four numbers are xzii's (supervisor/src/backoff.zig:17-20)
    /// The delay after a first exit; doubled at each exit after it.
    base: u64 = 500 * ms,
    /// The longest delay.
    cap: u64 = 8 * s,
    /// How long an exit is remembered.
    window: u64 = 60 * s,
    /// This many exits remembered at once is giving up.
    max_in_window: usize = 5,
    exits: [8]u64 = undefined,
    n: usize = 0,

    fn forget(p: *Policy, now: u64) void {
        var kept: usize = 0;
        for (p.exits[0..p.n]) |t| {
            if (now - t < p.window) {
                p.exits[kept] = t;
                kept += 1;
            }
        }
        p.n = kept;
    }

    /// Record an exit at `now` and decide.
    pub fn onExit(p: *Policy, now: u64) Decision {
        p.forget(now);
        if (p.n == p.exits.len) {
            std.mem.copyForwards(u64, p.exits[0 .. p.n - 1], p.exits[1..p.n]);
            p.n -= 1;
        }
        p.exits[p.n] = now;
        p.n += 1;
        if (p.n >= p.max_in_window) return .escalate;
        const shift: u6 = @intCast(@min(p.n - 1, 10));
        return .{ .restart = @min(p.base << shift, p.cap) };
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
