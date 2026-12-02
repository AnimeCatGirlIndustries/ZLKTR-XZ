//! The system tests of src/os/: each calls the kernel. One line a file.
test {
    _ = @import("sys_test.zig");
    _ = @import("uring_test.zig");
    _ = @import("signals_test.zig");
    _ = @import("uevent_test.zig");
    _ = @import("sched_test.zig");
    _ = @import("futex_test.zig");
    _ = @import("process_test.zig");
    _ = @import("read_file_test.zig");
    _ = @import("mtd_test.zig");
}
