//! Pairing on the deck: the code a person asked to be shown, the session keys kept, and
//! what the screen draws of it (docs/components/deck/notes/peer-plan.md, What the screen
//! shows). Pure: the network thread asks and tells it, at the times it gives.
//!
//! zlktr-core's pairing judges a response against the code (`pairing.Shown`), spends a try
//! for a wrong one, and spends the code when it is accepted, its minute is out or its tries
//! are; the key an accepted pairing gives is kept here, by the client's uid, in memory only
//! (Colin, 2026-11-23), for the client to come back with and for the deck to connect out
//! with.
const std = @import("std");
const core = @import("zlktr_core");
const config = @import("../config.zig");

const ninep = core.ninep;
const Shown = ninep.pairing.Shown;
const MonoNs = core.units.MonoNs;

pub const Uid = core.ids.Uid;
pub const Key = ninep.pairing.Key;

/// The longest name of a peer kept: discovery's.
const name_most = @import("discovery.zig").name_most;

/// What the screen draws, published when it changes (agreed with the screen's session,
/// 2026-11-24).
pub const Pairing = struct {
    /// The code's six digits, as values 0 to 9, while it is shown.
    code: ?[6]u8 = null,
    /// When the code stops standing, on the monotonic clock a frame's time is on.
    until_ns: u64 = 0,
    /// Wrong responses still allowed.
    tries: u8 = 0,
    /// Why the last code went away, and when.
    ended: ?Ended = null,
    ended_ns: u64 = 0,
    /// The last peer that paired.
    paired: ?Uid = null,
    /// Its name, as its announcement gives it, once the deck has heard one: the network
    /// thread fills it where it publishes this. The screen folds it to its face.
    paired_name: [name_most]u8 = undefined,
    paired_name_len: u8 = 0,

    pub fn pairedName(self: *const Pairing) []const u8 {
        return self.paired_name[0..self.paired_name_len];
    }

    /// Paired by it; its minute out; its tries spent; ended by a person at the deck
    /// (CANCEL: Colin, 2026-11-24).
    pub const Ended = enum { paired, expired, refused, cancelled };
};

const Kept = struct { client: Uid, key: Key };

pub const Pairs = struct {
    shown: ?Shown = null,
    keys: [config.net.keys]?Kept = @splat(null),
    /// The entry the next key replaces when every one is held: the oldest.
    oldest: usize = 0,
    view: Pairing = .{},
    changed: bool = false,

    /// A person asked to pair: a new code from `random`, shown from `now_ns`.
    pub fn pair(self: *Pairs, random: u64, now_ns: u64) void {
        const shown = Shown.issue(random, .from(now_ns));
        self.shown = shown;
        var digits: [6]u8 = undefined;
        for (&digits, shown.code) |*d, c| d.* = c - '0';
        self.view.code = digits;
        self.view.until_ns = shown.expires.value();
        self.view.tries = shown.tries_left;
        self.view.ended = null;
        self.changed = true;
    }

    /// What has happened to the code shown by `now_ns`: its tries spent, its minute out, a
    /// try spent.
    pub fn settle(self: *Pairs, now_ns: u64) void {
        const shown = self.shown orelse return;
        if (shown.tries_left == 0) return self.end(.refused, now_ns);
        if (now_ns >= shown.expires.value()) return self.end(.expired, now_ns);
        if (shown.tries_left != self.view.tries) {
            self.view.tries = shown.tries_left;
            self.changed = true;
        }
    }

    /// An accepted pairing's key, for `client`: kept, and the code it was accepted by gone.
    pub fn keep(self: *Pairs, client: Uid, key: *const Key, now_ns: u64) void {
        const at = for (self.keys, 0..) |k, i| {
            if (k != null and k.?.client == client) break i;
        } else for (self.keys, 0..) |k, i| {
            if (k == null) break i;
        } else taken: {
            const i = self.oldest;
            self.oldest = (self.oldest + 1) % self.keys.len;
            break :taken i;
        };
        self.keys[at] = .{ .client = client, .key = key.* };
        self.view.paired = client;
        self.end(.paired, now_ns);
    }

    /// The key kept for `client`, if one is.
    pub fn keyFor(self: *const Pairs, client: Uid) ?Key {
        for (self.keys) |k| if (k) |held| if (held.client == client) return held.key;
        return null;
    }

    /// What core's server machine asks for one client's pairing.
    pub fn forServer(self: *Pairs, server: Uid, client: Uid, now_ns: u64, random: [48]u8) ninep.server.Pairing {
        return .{ .server = server, .shown = if (self.shown) |*s| s else null, .session = self.keyFor(client), .now = .from(now_ns), .random = random };
    }

    /// What the screen is to draw, once a change since it was last taken.
    pub fn take(self: *Pairs) ?Pairing {
        if (!self.changed) return null;
        self.changed = false;
        return self.view;
    }

    /// A person at the deck ended the code shown, if one is: a client that answers it now is
    /// refused, as with no code shown.
    pub fn cancel(self: *Pairs, now_ns: u64) void {
        if (self.shown != null) self.end(.cancelled, now_ns);
    }

    /// Whether a code is shown: its minute is to be watched.
    pub fn showing(self: *const Pairs) bool {
        return self.shown != null;
    }

    fn end(self: *Pairs, why: Pairing.Ended, now_ns: u64) void {
        self.shown = null;
        self.view.code = null;
        self.view.until_ns = 0;
        self.view.tries = 0;
        self.view.ended = why;
        self.view.ended_ns = now_ns;
        self.changed = true;
    }
};

const testing = std.testing;
const sec = std.time.ns_per_s;

test "a code asked for is shown as its digits for its minute with its tries; its minute out, it is gone, said expired" {
    var p: Pairs = .{};
    try testing.expectEqual(@as(?Pairing, null), p.take());
    p.pair(123_456, 10 * sec);
    const shown = p.take().?;
    try testing.expectEqual([6]u8{ 1, 2, 3, 4, 5, 6 }, shown.code.?);
    try testing.expectEqual(10 * sec + core.constants.ninep.pairing.code_life_ns, shown.until_ns);
    try testing.expectEqual(core.constants.ninep.pairing.code_tries, shown.tries);
    p.settle(69 * sec);
    try testing.expectEqual(@as(?Pairing, null), p.take());
    p.settle(70 * sec);
    const gone = p.take().?;
    try testing.expectEqual(@as(?[6]u8, null), gone.code);
    try testing.expectEqual(Pairing.Ended.expired, gone.ended.?);
    try testing.expectEqual(70 * sec, gone.ended_ns);
    try testing.expect(!p.showing());
}

test "a try spent is said; the last spent ends the code, said refused" {
    var p: Pairs = .{};
    p.pair(1, 0);
    _ = p.take();
    p.shown.?.tries_left -= 1;
    p.settle(1 * sec);
    try testing.expectEqual(core.constants.ninep.pairing.code_tries - 1, p.take().?.tries);
    p.shown.?.tries_left = 0;
    p.settle(2 * sec);
    try testing.expectEqual(Pairing.Ended.refused, p.take().?.ended.?);
}

test "an accepted pairing's key is kept by the client's uid and the code is gone, said paired; a full table gives up its oldest" {
    var p: Pairs = .{};
    p.pair(1, 0);
    const key: Key = @splat(7);
    p.keep(.from(0xA), &key, 5 * sec);
    const view = p.take().?;
    try testing.expectEqual(Pairing.Ended.paired, view.ended.?);
    try testing.expectEqual(Uid.from(0xA), view.paired.?);
    try testing.expectEqual(key, p.keyFor(.from(0xA)).?);
    try testing.expectEqual(@as(?Key, null), p.keyFor(.from(0xB)));
    // the same client again replaces its own; a table full gives up the oldest
    const again: Key = @splat(8);
    p.keep(.from(0xA), &again, 6 * sec);
    try testing.expectEqual(again, p.keyFor(.from(0xA)).?);
    for (1..config.net.keys + 1) |i| {
        const k: Key = @splat(@intCast(i));
        p.keep(.from(0xA + i), &k, 7 * sec);
    }
    try testing.expectEqual(@as(?Key, null), p.keyFor(.from(0xA)));
    try testing.expect(p.keyFor(.from(0xA + config.net.keys)) != null);
}

test "a code ended at the deck is gone at once, said cancelled; with none shown, nothing changes" {
    var p: Pairs = .{};
    p.cancel(1 * sec);
    try testing.expectEqual(@as(?Pairing, null), p.take());
    p.pair(1, 0);
    _ = p.take();
    p.cancel(3 * sec);
    const gone = p.take().?;
    try testing.expectEqual(Pairing.Ended.cancelled, gone.ended.?);
    try testing.expectEqual(3 * sec, gone.ended_ns);
    try testing.expectEqual(@as(?[6]u8, null), gone.code);
    try testing.expect(!p.showing());
}
