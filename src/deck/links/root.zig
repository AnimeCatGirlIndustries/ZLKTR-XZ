//! The links to the control surface's microcontrollers, and what comes in over them. This
//! file is the map: one line a file. What a link is (its node, its lengths, its check) is
//! the board's (`board.links`); what was left in xzii is in NOT-MOVED.md.
//!
//!   record      one read of a link's node: a reply, or the device's state
pub const record = @import("record.zig");

test {
    _ = record;
}
