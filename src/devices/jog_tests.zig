//! The devices' part of the jog's native tests (`zig build test-jog`): a jog's reply, what its
//! display is sent, and what carries a light. The module's other tests are not the jog's.
test {
    _ = @import("links/jog_reply.zig");
    _ = @import("links/jog_display.zig");
    _ = @import("lights/root.zig");
}
