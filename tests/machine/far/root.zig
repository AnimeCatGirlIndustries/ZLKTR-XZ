//! The machine tests that ask something of the far ends: of the microcontrollers at the other
//! end of the links, of the touch panel, and of a USB pointing device and keyboard. Only the
//! emulator's machine has them, and the test runner stands at each (tools/emu_test.zig,
//! `Mark`). One line a file. A deck's thread reading its own jog is far-jog-machine's
//! (`jog_root.zig`).
test {
    _ = @import("links_test.zig");
    _ = @import("touch_test.zig");
    _ = @import("pointer_test.zig");
    _ = @import("chart_test.zig");
    _ = @import("controls_test.zig");
}
