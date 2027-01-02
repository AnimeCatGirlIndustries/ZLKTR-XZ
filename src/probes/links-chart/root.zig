//! The charting probe: which bytes of which link's reply a control moves, said a line a
//! record, and the lights set as the firmware analysis states them, for a look at the unit
//! (docs/components/deck/spec/links.md, "What a look at the unit confirms"). It is
//! made of the links as the deck program has them (src/devices/links/), so what it opens and reads is
//! what the program opens and reads. This file is the map: one line a file.
//!
//!   chart   a record as a line: a reply's changed bytes, a device's state, a mark
//!   lights  a typed line that sets a light, or a step of the confirmation
//!   probe   the run: the links opened, every record said, until told to stop
pub const chart = @import("chart.zig");
pub const lights = @import("lights.zig");
pub const probe = @import("probe.zig");

test {
    _ = chart;
    _ = lights;
    _ = probe;
}
