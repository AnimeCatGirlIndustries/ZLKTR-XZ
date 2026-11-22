//! The machine tests of the links: each reads a microcontroller's node of the kernel's
//! link driver, which only the emulator's machine has. One line a file.
test {
    _ = @import("link_test.zig");
}
