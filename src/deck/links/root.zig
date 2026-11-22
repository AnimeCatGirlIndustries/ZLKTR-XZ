//! The links to the control surface's microcontrollers, and what comes in over them. This
//! file is the map: one line a file. What a link is (its node, its lengths, its check) is
//! the board's (`board.links`); what was left in xzii is in NOT-MOVED.md.
//!
//!   record      one read of a link's node: a reply, or the device's state
//!   control_map which bytes of which reply are which control, and the decoder that reads them
//!   touch       the touch controller's events as reports, and a report as a pixel of the panel
pub const record = @import("record.zig");
pub const control_map = @import("control_map.zig");
pub const touch = @import("touch.zig");

test {
    _ = record;
    _ = control_map;
    _ = touch;
}
