//! Pairing on the deck: zlktr-core's table of the code shown and the session keys kept
//! (`ninep.pairs`), at the deck's capacity; what the screen draws of it is the screen's
//! `Pairing` (docs/components/deck/spec/net.md, "Pairing"; screen.md, "The pairing box").
//!
//! The key an accepted pairing gives is kept by the client's uid, in memory only (the
//! owner's), for the client to come back with and for the deck to connect out with.
const std = @import("std");
const core = @import("zlktr_core");
const config = @import("config");

const pairs = core.ninep.pairs;

pub const Uid = core.ids.Uid;
pub const Key = core.ninep.pairing.Key;

/// The code shown and the keys kept: core's, with `net.keys` keys.
pub const Pairs = pairs.Pairs(config.net.keys);

/// What the screen draws, published when it changes: the screen's own, made from core's
/// view (core's `src/scene/pairing.zig`).
pub const Pairing = @import("../screen.zig").scene.pairing.Pairing;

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
