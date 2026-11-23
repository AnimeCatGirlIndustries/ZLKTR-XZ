//! Displays: one directory a target, each what draws a list of draw commands on that
//! target's panel with its own graphics pipeline. There is one, the XDJ-XZ's.
pub const xdj_xz = @import("xdj_xz/root.zig");

test {
    _ = xdj_xz;
}
