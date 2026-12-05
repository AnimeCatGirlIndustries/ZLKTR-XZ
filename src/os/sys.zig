//! The system calls a device file is handled with, each once: open, close, ioctl, read,
//! write, what was written put on its device, a shared mapping, and the monotonic clock. A
//! result is read one way, `failed`.
const std = @import("std");

const linux = std.os.linux;

/// True when a system call's return value is an error. An error is one of the last 4095
/// values; "negative" is wrong on the 32-bit deck, where a valid mapping can sit above
/// 0x8000_0000.
pub fn failed(rc: usize) bool {
    return linux.errno(rc) != .SUCCESS;
}

/// Open a path, closed on exec. Null when it cannot be opened.
pub fn open(path: [*:0]const u8, flags: linux.O, mode: linux.mode_t) ?i32 {
    var with_cloexec = flags;
    with_cloexec.CLOEXEC = true;
    const rc = linux.openat(linux.AT.FDCWD, path, with_cloexec, mode);
    return if (failed(rc)) null else @intCast(rc);
}

/// Close a descriptor. Whether one is held is the caller's to say with its type (`?i32`),
/// never by a value set aside to mean "none".
pub fn close(fd: i32) void {
    _ = linux.close(fd);
}

/// An ioctl, as the kernel's error: SUCCESS when it worked.
pub fn ioctl(fd: i32, request: u32, arg: usize) linux.E {
    return linux.errno(linux.ioctl(fd, request, arg));
}

pub const Read = union(enum) { bytes: []u8, err: linux.E };

/// Read into `buf`: the bytes read, a part of `buf`, or the kernel's error.
pub fn read(fd: i32, buf: []u8) Read {
    const rc = linux.read(fd, buf.ptr, buf.len);
    return if (failed(rc)) .{ .err = linux.errno(rc) } else .{ .bytes = buf[0..rc] };
}

pub const ReadFile = union(enum) {
    /// All of the file, a part of the buffer.
    whole: []u8,
    /// The file holds more than the buffer: nothing of it is given, since a part taken for
    /// the whole is worse than none.
    too_long,
    /// It could not be opened or read: the kernel's error.
    err: linux.E,
};

/// Read the whole of the file at `path` into `buf`.
pub fn readFile(path: [*:0]const u8, buf: []u8) ReadFile {
    const opened = linux.openat(linux.AT.FDCWD, path, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
    if (failed(opened)) return .{ .err = linux.errno(opened) };
    const fd: i32 = @intCast(opened);
    defer close(fd);
    var got: usize = 0;
    while (true) {
        // one byte more than the buffer is asked for at its end, to tell a file that fits
        // from one that goes on
        var more: [1]u8 = undefined;
        const into: []u8 = if (got < buf.len) buf[got..] else &more;
        switch (read(fd, into)) {
            .err => |e| return .{ .err = e },
            .bytes => |bytes| {
                if (bytes.len == 0) return .{ .whole = buf[0..got] };
                if (got == buf.len) return .too_long;
                got += bytes.len;
            },
        }
    }
}

pub const Write = union(enum) { wrote: usize, err: linux.E };

/// Write `bytes` in one call: the count written, or the kernel's error.
/// Whether the file would take a write now, asked without waiting (`poll` for `POLLOUT`,
/// no time): on a link's node, that the frame written last has gone out on the wire.
pub fn writable(fd: i32) bool {
    var one = [_]linux.pollfd{.{ .fd = fd, .events = linux.POLL.OUT, .revents = 0 }};
    const rc = linux.poll(&one, 1, 0);
    return !failed(rc) and rc == 1 and one[0].revents & linux.POLL.OUT != 0;
}

pub fn write(fd: i32, bytes: []const u8) Write {
    const rc = linux.write(fd, bytes.ptr, bytes.len);
    return if (failed(rc)) .{ .err = linux.errno(rc) } else .{ .wrote = rc };
}

/// Everything written and not yet on its device is put there: it comes back when the
/// kernel has done so, for every file system that is mounted.
pub fn writeOut() void {
    linux.sync();
}

/// Map `size` bytes of a descriptor, shared, for reading and writing. Null when it cannot
/// be mapped.
pub fn mapShared(fd: i32, size: usize, offset: u64) ?[]u8 {
    const rc = linux.mmap(null, size, .{ .READ = true, .WRITE = true }, .{ .TYPE = .SHARED }, fd, @intCast(offset));
    return if (failed(rc)) null else @as([*]u8, @ptrFromInt(rc))[0..size];
}

/// Sleep for this long: for a thread whose work is to wait in the kernel, never one with
/// a ring to wait in.
pub fn sleepNs(ns: u64) void {
    var left: linux.timespec = .{ .sec = @intCast(ns / std.time.ns_per_s), .nsec = @intCast(ns % std.time.ns_per_s) };
    // a signal breaks the sleep off with what is left of it: slept on
    while (linux.errno(linux.nanosleep(&left, &left)) == .INTR) {}
}

/// A counter one thread adds to and another's ring wakes on: readable while it is not 0,
/// and a read takes its count and leaves 0. Never waits. Null when the kernel refuses.
pub fn eventfd() ?i32 {
    const rc = linux.eventfd(0, linux.EFD.CLOEXEC | linux.EFD.NONBLOCK);
    return if (failed(rc)) null else @intCast(rc);
}

/// Add one to a counter made by `eventfd`: whoever waits on it is woken.
pub fn signal(fd: i32) void {
    const one: u64 = 1;
    _ = linux.write(fd, std.mem.asBytes(&one), @sizeOf(u64));
}

/// Take a counter's count, leaving 0: how many times it was added to since it was last
/// taken; 0 when it was not.
pub fn taken(fd: i32) u64 {
    var count: u64 = 0;
    const rc = linux.read(fd, std.mem.asBytes(&count), @sizeOf(u64));
    return if (failed(rc)) 0 else count;
}

/// The pages of memory of the program's own given back to the kernel: from then they read
/// as zeros, and a page is had again when it is next written. `memory` starts and ends at
/// a page's edge. What the kernel says is not the caller's to act on: a range it refuses
/// is still the program's, which is no fault of it.
pub fn forgetPages(memory: []u8) void {
    _ = linux.madvise(memory.ptr, memory.len, linux.MADV.DONTNEED);
}

/// Memory of the program's own, `size` bytes of zeros, not yet any page of it: a page is
/// had when it is first written. Null when the kernel refuses. It is the program's to its
/// end, which gives it back: nothing here unmaps, since what is asked for is asked once.
pub fn mapAnonymous(size: usize) ?[]u8 {
    const rc = linux.mmap(null, size, .{ .READ = true, .WRITE = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true }, -1, 0);
    return if (failed(rc)) null else @as([*]u8, @ptrFromInt(rc))[0..size];
}

/// CLOCK_MONOTONIC in nanoseconds. It cannot fail on our kernel: on 32-bit ARM the standard
/// library makes the 32-bit-time call, and the kernel is built with `COMPAT_32BIT_TIME` for
/// it (xz-linux's kernel spec, What user space runs on). A kernel without it is not one this
/// program runs on, and is stopped here by name rather than read as time zero.
pub fn monotonicNs() u64 {
    var now: linux.timespec = undefined;
    if (failed(linux.clock_gettime(.MONOTONIC, &now))) @panic("CLOCK_MONOTONIC refused: a kernel without COMPAT_32BIT_TIME");
    return @as(u64, @intCast(now.sec)) * std.time.ns_per_s + @as(u64, @intCast(now.nsec));
}

const testing = std.testing;

test "an error is one of the last 4095 values, not any value with the top bit set" {
    try testing.expect(!failed(0));
    try testing.expect(!failed(42));
    // a mapping high in a 32-bit address space, and its 64-bit like
    try testing.expect(!failed(@as(usize, 1) << (@bitSizeOf(usize) - 1)));
    try testing.expect(failed(@bitCast(@as(isize, -2)))); // ENOENT
    try testing.expect(failed(@bitCast(@as(isize, -4095))));
    try testing.expect(!failed(@bitCast(@as(isize, -4096))));
}
