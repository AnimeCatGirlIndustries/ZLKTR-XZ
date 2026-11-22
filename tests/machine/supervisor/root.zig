//! The machine tests of the supervisor: its steps carried out on the emulator's machine.
//! One line a file.
test {
    _ = @import("start_test.zig");
    _ = @import("turn_test.zig");
}
