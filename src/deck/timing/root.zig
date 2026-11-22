//! Musical time on the deck: the clocks there are, and what follows them. This file is the
//! map: one line a file. Every file here is pure: what it is told goes in as values and what
//! it decides comes out as values; the timing thread that runs them is the runtime's.
//!
//!   shape       the sizes timing is made for, declared once
//!   relation    the audio clock against the host clock, fitted from the decks' period edges
//!   timeline    a clock as a level: a tempo, and a beat at a time
//!   midi        MIDI clock out: the time of each tick of a clock
//!   report      what a deck tells the timing thread of its device's clock
//!   link_policy the Link session as a clock, and when it is set from one of ours
//!   midi_out    a MIDI port's clock out: what bytes are due and when
//!   coordinator every clock kept at once, and what each follower is given: one step a turn
pub const Shape = @import("shape.zig").Shape;
pub const relation = @import("relation.zig");
pub const timeline = @import("timeline.zig");
pub const midi = @import("midi.zig");
pub const report = @import("report.zig");
pub const link_policy = @import("link_policy.zig");
pub const midi_out = @import("midi_out.zig");
pub const coordinator = @import("coordinator.zig");

test {
    _ = relation;
    _ = timeline;
    _ = midi;
    _ = report;
    _ = link_policy;
    _ = midi_out;
    _ = coordinator;
}
