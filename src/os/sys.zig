//! The system calls a device file is handled with, each once: open, close, ioctl, read,
//! write, a shared mapping, and the monotonic clock. A result is read one way, `failed`.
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

pub const Write = union(enum) { wrote: usize, err: linux.E };

/// Write `bytes` in one call: the count written, or the kernel's error.
pub fn write(fd: i32, bytes: []const u8) Write {
    const rc = linux.write(fd, bytes.ptr, bytes.len);
    return if (failed(rc)) .{ .err = linux.errno(rc) } else .{ .wrote = rc };
}

/// Map `size` bytes of a descriptor, shared, for reading and writing. Null when it cannot
/// be mapped.
pub fn mapShared(fd: i32, size: usize, offset: u64) ?[]u8 {
    const rc = linux.mmap(null, size, .{ .READ = true, .WRITE = true }, .{ .TYPE = .SHARED }, fd, @intCast(offset));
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

test "a file is opened, written, read back, and a path that is not there is null" {
    try testing.expectEqual(@as(?i32, null), open("/nonexistent/zlktr-xz", .{ .ACCMODE = .RDONLY }, 0));

    const fd = open("/dev/null", .{ .ACCMODE = .RDWR }, 0).?;
    defer close(fd);
    try testing.expectEqual(Write{ .wrote = 3 }, write(fd, "abc"));
    var buf: [8]u8 = undefined;
    try testing.expectEqual(@as(usize, 0), read(fd, &buf).bytes.len);
    // an ioctl /dev/null does not answer
    try testing.expectEqual(linux.E.NOTTY, ioctl(fd, 0x5401, 0));
}

test "a shared mapping is the descriptor's bytes" {
    const fd = open("/dev/zero", .{ .ACCMODE = .RDWR }, 0).?;
    defer close(fd);
    const bytes = mapShared(fd, 4096, 0).?;
    defer _ = linux.munmap(bytes.ptr, bytes.len);
    try testing.expectEqual(@as(u8, 0), bytes[4095]);
}

test "the monotonic clock does not go back" {
    const a = monotonicNs();
    const b = monotonicNs();
    try testing.expect(b >= a);
}
