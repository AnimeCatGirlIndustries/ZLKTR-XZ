//! A deck's device clock, as the deck's thread reports it. One file:
//!
//!   report      where a deck's device's clock is, once a block
pub const report = @import("report.zig");

test {
    _ = report;
}
