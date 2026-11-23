//! The machine tests of the deck's audio out: the card is the emulator's machine's, and the
//! test runner listens at the far end of its two links (tools/emu_test.zig, `Sound`). One
//! line a file.
test {
    _ = @import("output_test.zig");
    _ = @import("thread_test.zig");
}
