//! The jog's native tests (`zig build test-jog`): every pure module of the deck's between a
//! jog's reply and what its deck plays and shows, and the lights. The reply, the
//! display's records and the lights' carriers run beside these (src/devices/jog_tests.zig).
//! No machine, link or audio device is opened.
test {
    _ = @import("jog/root.zig");
    _ = @import("control/jog_view.zig");
    _ = @import("lights/root.zig");
    _ = @import("engine/deck.zig");
}
