//! The machine tests of the deck's audio out and of the program's life, which starts the
//! decks' threads: the card is the emulator's machine's, and the test runner listens at
//! the far end of its two links (tools/emu_test.zig, `Sound`). One line a file.
test {
    _ = @import("output_test.zig");
    _ = @import("thread_test.zig");
    _ = @import("lifecycle_test.zig");
    _ = @import("info_test.zig");
    _ = @import("address_test.zig");
}
