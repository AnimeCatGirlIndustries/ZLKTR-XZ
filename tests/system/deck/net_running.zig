//! The deck's network thread started as the program starts it, and asked for a code as the
//! controls thread asks, for net_test.zig's cases; and what those share with the program a
//! desktop is run against (net_deck.zig).
const std = @import("std");
const os = @import("os");
const deck = @import("deck");

const Net = deck.threads.Net;
const Uid = deck.core.ids.Uid;
pub const Pairing = deck.net.pairing.Pairing;

pub const deck_uid: Uid = .from(0x0123_4567_89AB_CDEF);
/// The build the `device` record names.
pub const program = "test-build";

/// Placed once and used again by each start: the thread's value is large.
pub const Running = struct {
    shared: Net.Shared = undefined,
    thread: Net = undefined,

    /// The thread in place, serving; `network`, when given, is the interface discovery uses.
    pub fn start(self: *Running, network: ?os.net.Which) !void {
        try self.shared.init();
        errdefer self.shared.deinit();
        self.thread.init(&self.shared, deck_uid, program);
        if (network) |which| self.thread.network = which;
        try self.thread.start();
        errdefer self.thread.stop();
        if (self.thread.thread.awaitInPlace(5 * std.time.ns_per_s) != .in_place) return error.NotInPlace;
    }

    pub fn stop(self: *Running) void {
        self.thread.stop();
        self.shared.deinit();
    }

    pub fn ask(self: *Running, request: deck.net.Request) !void {
        if (!self.shared.requests.push(&request)) return error.RequestsFull;
        os.sys.signal(self.shared.wake);
    }

    /// The key a pairing gave, once its end has been read as published. No pairing may be under
    /// way: the thread writes the table then.
    pub fn keyFor(self: *const Running, uid: Uid) ?deck.core.ninep.pairing.Key {
        return self.thread.host.pairs.keyFor(uid);
    }

    /// What the screen would draw, once the thread has published something matching `want`.
    pub fn awaitPairing(self: *Running, want: *const fn (Pairing) bool) !Pairing {
        const until = os.sys.monotonicNs() + 5 * std.time.ns_per_s;
        var view: Pairing = undefined;
        while (os.sys.monotonicNs() < until) {
            if (self.shared.pairing.read(&view) != null and want(view)) return view;
            os.sys.sleepNs(2 * std.time.ns_per_ms);
        }
        return error.NeverPublished;
    }
};

/// The code shown, as a person types it.
pub fn typed(code: [6]u8) [6]u8 {
    var digits: [6]u8 = undefined;
    for (&digits, code) |*t, d| t.* = '0' + d;
    return digits;
}
