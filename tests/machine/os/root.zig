//! The machine tests of src/os/: each needs the whole machine, as the first program's child
//! with every right, and runs on the emulator alone. One line a file.
test {
    _ = @import("mount_test.zig");
    _ = @import("net_test.zig");
}
