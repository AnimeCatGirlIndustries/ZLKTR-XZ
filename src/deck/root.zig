//! The deck program: one process that owns the display, the control surface's links and the
//! audio engine. This file is the map: one line a subsystem, nothing else. Subsystems move in
//! from xzii one reviewed piece at a time.
//!
//!   core        zlktr-core, the data and state every zlktr program shares
//!   config      the deck program's own numbers
//!   Thread      the frame every real-time thread is started in
//!   timing      musical time: the clocks there are, and what follows them
//!   links       the links to the control surface's microcontrollers, and what comes in over them
pub const core = @import("zlktr_core");
pub const config = @import("config.zig");
pub const Thread = @import("app/Thread.zig");
pub const timing = @import("timing/root.zig");
pub const links = @import("links/root.zig");

test {
    _ = core;
    _ = Thread;
    _ = timing;
    _ = links;
}

test "zlktr-core is the module this build found" {
    // a value core fixes, read through the import: the wiring is the build's, not a copy here
    const std = @import("std");
    try std.testing.expect(@hasDecl(core, "constants"));
    try std.testing.expect(@hasDecl(core, "rt"));
}
