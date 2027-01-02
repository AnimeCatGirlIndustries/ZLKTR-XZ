//! The system tests of the deck program: each calls the kernel. One line a file.
test {
    _ = @import("thread_test.zig");
    _ = @import("links_reader_test.zig");
    _ = @import("pointer_device_test.zig");
    _ = @import("arena_test.zig");
    _ = @import("card_test.zig");
    _ = @import("controls_test.zig");
    _ = @import("files_test.zig");
    _ = @import("net_test.zig");
    _ = @import("peer_test.zig");
}
