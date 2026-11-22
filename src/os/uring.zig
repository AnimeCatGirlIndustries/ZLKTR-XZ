//! A thread's io_uring: the standard library's `std.os.linux.IoUring`, used as it is. A
//! thread makes its ring with `IoUring.init`, queues its own requests on it, reads the count
//! of completions the kernel held back from `cq.overflow`, and waits here: its one wait.
const std = @import("std");

const linux = std.os.linux;

/// Hand the kernel what was queued, wait for a completion and copy out what has come. A wait
/// that a signal breaks off (the process stopped and continued, a handler run on this
/// thread) is waited again: the kernel reports it only when it took no request, so nothing
/// is handed over twice and nothing is lost. Returns how many completions are in `cqes`,
/// which may be none when a signal arrived after requests were taken: the caller goes round
/// its loop and waits again.
pub fn wait(io: *linux.IoUring, cqes: []linux.io_uring_cqe) !u32 {
    while (true) {
        _ = io.submit_and_wait(1) catch |e| switch (e) {
            error.SignalInterrupt => continue,
            else => return e,
        };
        return io.copy_cqes(cqes, 0);
    }
}
