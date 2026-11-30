//! Pairing on the deck: zlktr-core's table of the code shown and the session keys kept
//! (`ninep.pairs`), at the deck's capacity, and what the screen draws of it
//! (docs/components/deck/notes/peer-plan.md, What the screen shows).
//!
//! The key an accepted pairing gives is kept by the client's uid, in memory only (Colin,
//! 2026-11-23), for the client to come back with and for the deck to connect out with.
const std = @import("std");
const core = @import("zlktr_core");
const config = @import("../config.zig");

const pairs = core.ninep.pairs;

pub const Uid = core.ids.Uid;
pub const Key = core.ninep.pairing.Key;

/// The code shown and the keys kept: core's, with `net.keys` keys.
pub const Pairs = pairs.Pairs(config.net.keys);

/// The longest name of a peer kept: discovery's.
const name_most = core.discovery.name_most;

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
    pub const Ended = pairs.Ended;

    /// What core's table says is to be drawn, with no name yet.
    pub fn of(view: pairs.View) Pairing {
        return .{ .code = view.code, .until_ns = view.until.value(), .tries = view.tries, .ended = view.ended, .ended_ns = view.ended_at.value(), .paired = view.paired };
    }
};

const testing = std.testing;

test "the screen's pairing is core's view, its times as the frame's clock has them, with no name" {
    var p: Pairs = .{};
    p.pair(123_456, .from(10 * std.time.ns_per_s));
    const shown: Pairing = .of(p.take().?);
    try testing.expectEqual([6]u8{ 1, 2, 3, 4, 5, 6 }, shown.code.?);
    try testing.expectEqual(10 * std.time.ns_per_s + core.constants.ninep.pairing.code_life_ns, shown.until_ns);
    try testing.expectEqual(core.constants.ninep.pairing.code_tries, shown.tries);
    try testing.expectEqualStrings("", shown.pairedName());
    const key: Key = @splat(7);
    try testing.expect(p.judged(.{ .client = .from(0xA), .against = p.shown.?, .now = .from(15 * std.time.ns_per_s), .session = &key }));
    const gone: Pairing = .of(p.take().?);
    try testing.expectEqual(Pairing.Ended.paired, gone.ended.?);
    try testing.expectEqual(15 * std.time.ns_per_s, gone.ended_ns);
    try testing.expectEqual(Uid.from(0xA), gone.paired.?);
}
