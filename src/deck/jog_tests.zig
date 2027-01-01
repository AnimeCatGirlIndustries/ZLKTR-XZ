//! The jog's native tests (`zig build test-jog`): every pure module between a jog's reply
//! and what its deck plays and shows, and the lights. No machine, link or audio device is opened.
test {
    _ = @import("jog/root.zig");
    _ = @import("links/jog_display.zig");
    _ = @import("control/jog_view.zig");
    _ = @import("lights/root.zig");
    _ = @import("engine/deck.zig");
}
