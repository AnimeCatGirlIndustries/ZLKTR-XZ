//! The platter's state machine (spec/controls.md, "The platter's state machine"): what the
//! platter is doing, which gates every input of a deck. Pure; called by the deck's `next`
//! and `render`. REBUILD: this file holds the states' tag, the seam the report and the
//! controls read; the machine comes with the deck's rewrite.

/// What the platter is doing (spec/controls.md, "The states").
pub const Tag = enum(u8) {
    /// Not acted on: the motor is heard.
    free,
    /// Turned untouched from rest, slowly and one way, while the motor runs: the rim (D39).
    nudge,
    /// The record under the hand (D39).
    held,
    /// Let go of: the record carried on (D115), returning to the motor.
    spin,
    /// Turned with SHIFT held (D38, D120).
    scrub,
};
