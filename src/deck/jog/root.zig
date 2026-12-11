//! The jog wheel, read on the deck's own thread (spec/controls.md, "The jog's reply" and
//! "The jog tracker"). This file is the map: one line a file, and the deck's tracker, its
//! platter and the platter's thresholds, core's (`zlktr_core.jog`) at the deck's numbers.
//!
//!   reply     a jog's reply: the one table of what its bytes say, its sample and its keys
const core = @import("zlktr_core");
const config = @import("../config.zig");
pub const reply = @import("reply.zig");
pub const tracker = core.jog.tracker;

/// The deck's jog as its tracker reads it: the numbers of `config.deck.jog`.
const jog: tracker.Jog = .{
    .counts_a_turn = config.deck.jog.counts_a_turn,
    .turn_ps = @as(u64, config.deck.jog.turn_frames) * 1_000_000_000_000 / config.arena.rate,
    .period_tick_ps = config.deck.jog.period_tick_ps,
    .counts_a_period = config.deck.jog.counts_a_period,
    .still_ppm = config.deck.jog.still_ppm,
    .cadence_most_ms = config.deck.jog.cadence_most_ms,
    .look_back_ms = config.deck.jog.look_back_ms,
    .rest_after_ms = config.deck.jog.rest_after_ms,
    .recent = config.deck.jog.recent,
};

/// The platter's state machine for the deck's jog, its frames the arena's.
pub const Platter = core.jog.platter.Of(jog, config.arena.rate);

/// The deck's tracker.
pub const Tracker = Platter.Tracker;

/// The platter's thresholds for the deck's jog: the numbers of `config.deck.jog`.
pub const limits: core.jog.platter.Limits = .{
    .release_ms = config.deck.jog.release_ms,
    .hand_speed_ppm = config.deck.jog.hand_speed_ppm,
    .grab_drop_ppm = config.deck.jog.grab_drop_ppm,
    .grab_window_ms = config.deck.jog.grab_window_ms,
    .hold_band = config.deck.jog.hold_band,
    .correction_ms = config.deck.jog.correction_ms,
    .correction_floor_ppm = config.deck.jog.correction_floor_ppm,
    .correction_share_ppm = config.deck.jog.correction_share_ppm,
    .nudge_ppm_a_turn_a_second = config.deck.jog.nudge_ppm_a_turn_a_second,
    .nudge_most_ppm = config.deck.jog.nudge_most_ppm,
};

test {
    _ = reply;
}
