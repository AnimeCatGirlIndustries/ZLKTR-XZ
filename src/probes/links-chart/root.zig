//! The charting probe: which bytes of which link's reply a control moves, said a line a
//! record, for a sitting at the unit and for any control the map lacks after it
//! (docs/components/deck/spec/links.md, "What only a sitting at the unit can chart"). It is
//! made of the deck program's own links (src/deck/links/), so what it opens and reads is
//! what the program opens and reads. This file is the map: one line a file.
//!
//!   chart   a record as a line: a reply's changed bytes, a device's state, a mark
//!   lights  a typed line that sets a light or a level, or walks through them
//!   probe   the run: the links opened, every record said, until told to stop
pub const chart = @import("chart.zig");
pub const lights = @import("lights.zig");
pub const probe = @import("probe.zig");

test {
    _ = chart;
    _ = lights;
    _ = probe;
}
