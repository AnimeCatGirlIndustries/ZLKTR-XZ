//! The deck program: one process that owns the display, the control surface's links and the
//! audio engine. This file is the map: one line a subsystem, nothing else. Subsystems move in
//! from xzii one reviewed piece at a time.
//!
//!   core        zlktr-core, the data and state every zlktr program shares
pub const core = @import("zlktr_core");

test {
    _ = core;
}

test "zlktr-core is the module this build found" {
    // a value core fixes, read through the import: the wiring is the build's, not a copy here
    const std = @import("std");
    try std.testing.expect(@hasDecl(core, "constants"));
    try std.testing.expect(@hasDecl(core, "rt"));
}
