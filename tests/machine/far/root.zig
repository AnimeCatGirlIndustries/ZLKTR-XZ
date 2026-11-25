//! The machine tests that ask something of the far ends: of the microcontrollers at the
//! other end of the links, and of the touch panel. Only the emulator's machine has them,
//! and the test runner stands at each (tools/emu_test.zig, `Mark`). One line a file.
test {
    _ = @import("links_test.zig");
    _ = @import("touch_test.zig");
    _ = @import("chart_test.zig");
    _ = @import("controls_test.zig");
    _ = @import("jog_far.zig");
    _ = @import("jog_test.zig");
}
