//! The jog wheel, read on the deck's own thread (spec/controls.md, "The jog's reply" and
//! "The jog tracker"). This file is the map: one line a file, and the deck's tracker.
//!
//!   reply     a jog's reply: the one table of what its bytes say, its sample and its keys
//!   tracker   the platter's model from every sample: where it is and how fast it turns, at any time
const config = @import("../config.zig");
pub const reply = @import("reply.zig");
pub const tracker = @import("tracker.zig");

/// The deck's jog as its tracker reads it: the numbers of `config.deck.jog`.
pub const Tracker = tracker.Tracker(.{
    .counts_a_turn = config.deck.jog.counts_a_turn,
    .turn_ps = @as(u64, config.deck.jog.turn_frames) * 1_000_000_000_000 / config.arena.rate,
    .period_tick_ps = config.deck.jog.period_tick_ps,
    .counts_a_period = config.deck.jog.counts_a_period,
    .still_ppm = config.deck.jog.still_ppm,
    .cadence_most_ms = config.deck.jog.cadence_most_ms,
    .look_back_ms = config.deck.jog.look_back_ms,
    .rest_after_ms = config.deck.jog.rest_after_ms,
    .recent = config.deck.jog.recent,
});

test {
    _ = reply;
    _ = tracker;
}
