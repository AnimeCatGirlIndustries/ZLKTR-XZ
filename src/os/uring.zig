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

/// How a path is opened under a directory and nowhere else: the kernel's `open_how`, which
/// the standard library does not have. `flags` and `mode` are an open's own; `resolve` is
/// what the path may not do on its way.
pub const How = extern struct {
    flags: u64,
    mode: u64,
    resolve: u64,
};

/// The kernel's RESOLVE_NO_XDEV, RESOLVE_NO_MAGICLINKS, RESOLVE_NO_SYMLINKS and
/// RESOLVE_BENEATH (include/uapi/linux/openat2.h): the path stays under the directory it
/// starts from, on that directory's own file system, and follows no link of any kind. One
/// that would not is refused: EXDEV for leaving, ELOOP for a link.
const resolve_beneath = 0x01 | 0x02 | 0x04 | 0x08;

/// An open under a directory, with these flags and, for a file it makes, this mode. On a
/// 32-bit machine the kernel takes a file past 2 GiB only when asked to (O_LARGEFILE), and
/// through a ring it is not added for the caller as the system call adds it: it is here.
pub fn beneath(flags: linux.O, mode: linux.mode_t) How {
    var with = flags;
    with.CLOEXEC = true;
    if (@hasField(linux.O, "LARGEFILE")) with.LARGEFILE = true;
    return .{ .flags = @as(u32, @bitCast(with)), .mode = mode, .resolve = resolve_beneath };
}

/// Queue an open of the absolute `path` with these flags (the ring's OPENAT), the descriptor
/// closed on exec. `path` is read by the kernel when the request is handed over, so it stays
/// as it is until then. Its completion is the new descriptor, or the kernel's error.
pub fn open(io: *linux.IoUring, user_data: u64, path: [*:0]const u8, flags: linux.O) !void {
    var with = flags;
    with.CLOEXEC = true;
    const sqe = try io.get_sqe();
    sqe.prep_openat(linux.AT.FDCWD, path, with, 0);
    sqe.user_data = user_data;
}

/// Queue an open of `path` under the directory `dir` as `how` says (the ring's OPENAT2).
/// `path` and `how` are read by the kernel when the request is handed over, so both stay
/// as they are until then. Its completion is the new descriptor, or the kernel's error.
pub fn openBeneath(io: *linux.IoUring, user_data: u64, dir: i32, path: [*:0]const u8, how: *const How) !void {
    const sqe = try io.get_sqe();
    sqe.prep_rw(.OPENAT2, dir, @intFromPtr(path), @sizeOf(How), @intFromPtr(how));
    sqe.user_data = user_data;
}
