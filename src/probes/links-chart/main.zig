//! The charting probe's entry: its lines go to its output, its marks come from its input.
//! Run from a shell on the unit with the deck program not running:
//!
//!     links-chart            and type what is about to be done, a line each; end the
//!                            input (Ctrl-D) to stop and have the counts said
const probe = @import("links_chart").probe;

pub fn main() void {
    probe.run(0, 1);
}
