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

/// The polls queued with these words taken back, and their completions waited for: each
/// answers once, taken back or with what came meanwhile, which is when the ring holds its
/// descriptor no longer. Until then a descriptor closed here stays open in the kernel, and a
/// device that gives itself to one opener cannot be opened again. The wait is `within_ns` at
/// most, so that a poll that never answers holds up no stop: how many did not answer is
/// returned, and `words` begins with theirs. `own` are two words no other request of the ring
/// has. Other completions that come meanwhile are dropped.
pub fn takeBack(io: *linux.IoUring, words: []u64, own: [2]u64, within_ns: u64) !usize {
    var left = words.len;
    if (left == 0) return 0;
    for (words) |word| _ = try io.poll_remove(own[0], word);
    const limit: linux.kernel_timespec = .{ .sec = @intCast(within_ns / std.time.ns_per_s), .nsec = @intCast(within_ns % std.time.ns_per_s) };
    _ = try io.timeout(own[1], &limit, 0, 0);
    while (left != 0) {
        var cqes: [8]linux.io_uring_cqe = undefined;
        var over = false;
        for (cqes[0..try wait(io, &cqes)]) |cqe| {
            if (cqe.user_data == own[1]) over = true;
            const i = std.mem.indexOfScalar(u64, words[0..left], cqe.user_data) orelse continue;
            left -= 1;
            words[i] = words[left];
        }
        if (over) break;
    }
    return left;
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
    _ = try openRequest(io, user_data, path, flags);
}

/// The same open, carried out on the ring's worker and never in the thread that hands it
/// over: for a file whose open can sleep. The kernel first tries a ring's open in the
/// submitting thread, where it only adds LOOKUP_CACHED and O_NONBLOCK and then calls the
/// file's own open (io_uring/openclose.c, `io_openat2`, under IO_URING_F_NONBLOCK): an open
/// that sleeps whatever its flags, as a USB input device's does for 50 ms
/// (drivers/hid/usbhid/hid-core.c, `usbhid_open`), sleeps there, in the thread. A request
/// that carries IOSQE_ASYNC is never tried there: it is queued for a worker at once
/// (io_uring/io_uring.c, `io_submit_sqe` to `io_queue_sqe_fallback` to `io_queue_iowq`, by
/// REQ_F_FORCE_ASYNC), which makes the open with the flags as given. The completion is the
/// same: the new descriptor, or the kernel's error.
pub fn openAside(io: *linux.IoUring, user_data: u64, path: [*:0]const u8, flags: linux.O) !void {
    const sqe = try openRequest(io, user_data, path, flags);
    sqe.flags |= linux.IOSQE_ASYNC;
}

/// Queue the close of `fd`, carried out on the ring's worker and never in the thread that
/// hands it over: for a descriptor whose close can wait. What a file does when its last
/// holder lets it go runs in the thread that let go, before that thread is back in the
/// program (fs/file_table.c, `fput`, as the thread's task work), and an input event node
/// then waits for every reader of its device's list of openers to be done
/// (drivers/input/evdev.c, `evdev_release` to `evdev_detach_client`, `synchronize_rcu`).
/// A request that carries IOSQE_ASYNC is made by a worker (`openAside`), and the wait is
/// the worker's.
///
/// That holds while the close is the file's last holder. A poll of the descriptor that the
/// ring has not answered holds the file too, and its answer would then be the last to let
/// go, in the thread that takes it: the close is asked once the poll has answered. The
/// completion is 0, or the kernel's error.
pub fn closeAside(io: *linux.IoUring, user_data: u64, fd: i32) !void {
    const sqe = try io.get_sqe();
    sqe.prep_close(fd);
    sqe.user_data = user_data;
    sqe.flags |= linux.IOSQE_ASYNC;
}

/// An open of `path` queued (`open`), and its request, for what a caller adds to it.
fn openRequest(io: *linux.IoUring, user_data: u64, path: [*:0]const u8, flags: linux.O) !*linux.io_uring_sqe {
    var with = flags;
    with.CLOEXEC = true;
    const sqe = try io.get_sqe();
    sqe.prep_openat(linux.AT.FDCWD, path, with, 0);
    sqe.user_data = user_data;
    return sqe;
}

/// Queue an open of `path` under the directory `dir` as `how` says (the ring's OPENAT2).
/// `path` and `how` are read by the kernel when the request is handed over, so both stay
/// as they are until then. Its completion is the new descriptor, or the kernel's error.
pub fn openBeneath(io: *linux.IoUring, user_data: u64, dir: i32, path: [*:0]const u8, how: *const How) !void {
    const sqe = try io.get_sqe();
    sqe.prep_rw(.OPENAT2, dir, @intFromPtr(path), @sizeOf(How), @intFromPtr(how));
    sqe.user_data = user_data;
}
