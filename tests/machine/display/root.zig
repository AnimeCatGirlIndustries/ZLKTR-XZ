//! The machine tests of the display: each asks the kernel's mode-setting and graphics
//! devices, which only the unit and the emulator's machine have. One line a file.
test {
    _ = @import("card_test.zig");
    _ = @import("frame_test.zig");
    _ = @import("display_test.zig");
    _ = @import("picture_test.zig");
    _ = @import("thread_test.zig");
    _ = @import("touch_picture_test.zig");
}
