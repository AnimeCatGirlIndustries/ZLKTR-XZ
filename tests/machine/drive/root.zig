//! The machine tests of a drive: a USB stick in one of the unit's two sockets, which only
//! the emulator's machine has, plugged and pulled by the test runner as a test asks
//! (tools/emu_test.zig, `stick`; the stick is zbuild/stick.zig's). One line a file. The
//! file layer's own cases, a stick under the ring and the desktop's volume, are a binary of
//! their own (files_root.zig).
test {
    _ = @import("mounter_test.zig");
    _ = @import("disk_test.zig");
    _ = @import("load_test.zig");
    _ = @import("play_test.zig");
}
