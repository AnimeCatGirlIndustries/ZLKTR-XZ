const std = @import("std");
const sys = @import("os").sys;

const linux = std.os.linux;
const testing = std.testing;

test "a file is opened, written, read back, and a path that is not there is null" {
    try testing.expectEqual(@as(?i32, null), sys.open("/nonexistent/zlktr-xz", .{ .ACCMODE = .RDONLY }, 0));

    const fd = sys.open("/dev/null", .{ .ACCMODE = .RDWR }, 0).?;
    defer sys.close(fd);
    try testing.expectEqual(sys.Write{ .wrote = 3 }, sys.write(fd, "abc"));
    var buf: [8]u8 = undefined;
    try testing.expectEqual(@as(usize, 0), sys.read(fd, &buf).bytes.len);
    // an ioctl /dev/null does not answer
    try testing.expectEqual(linux.E.NOTTY, sys.ioctl(fd, 0x5401, 0));
}

test "a shared mapping is the descriptor's bytes" {
    const fd = sys.open("/dev/zero", .{ .ACCMODE = .RDWR }, 0).?;
    defer sys.close(fd);
    const bytes = sys.mapShared(fd, 4096, 0).?;
    defer _ = linux.munmap(bytes.ptr, bytes.len);
    try testing.expectEqual(@as(u8, 0), bytes[4095]);
}

test "memory of the program's own is zeros until it is written, and holds what is written; a size no address space holds is refused" {
    // more than the test's machine would give if every page of it were had at once
    const size = 512 * 1024 * 1024;
    const memory = sys.mapAnonymous(size).?;
    try testing.expectEqual(@as(usize, size), memory.len);
    try testing.expectEqual(@as(u8, 0), memory[0]);
    try testing.expectEqual(@as(u8, 0), memory[size - 1]);
    memory[size - 1] = 0xA5;
    try testing.expectEqual(@as(u8, 0xA5), memory[size - 1]);
    try testing.expectEqual(@as(u8, 0), memory[size - 4097]);
    try testing.expectEqual(@as(?[]u8, null), sys.mapAnonymous(std.math.maxInt(usize) & ~@as(usize, 4095)));
}

test "pages given back to the kernel read as zeros, and are had again when written" {
    const size = 1024 * 1024;
    const memory = sys.mapAnonymous(size).?;
    @memset(memory, 0x5A);
    sys.forgetPages(memory[0 .. size / 2]);
    // the half given back is zeros; the half kept is as it was written
    try testing.expectEqual(@as(u8, 0), memory[0]);
    try testing.expectEqual(@as(u8, 0), memory[size / 2 - 1]);
    try testing.expectEqual(@as(u8, 0x5A), memory[size / 2]);
    try testing.expectEqual(@as(u8, 0x5A), memory[size - 1]);
    memory[1] = 7;
    try testing.expectEqual(@as(u8, 7), memory[1]);
}

test "the monotonic clock does not go back" {
    const a = sys.monotonicNs();
    const b = sys.monotonicNs();
    try testing.expect(b >= a);
}

test "a sleep lasts at least as long as it was asked to" {
    const before = sys.monotonicNs();
    sys.sleepNs(20 * std.time.ns_per_ms);
    try testing.expect(sys.monotonicNs() - before >= 20 * std.time.ns_per_ms);
}

test "a counter another thread's ring wakes on: readable while it is not 0, and taken whole" {
    const fd = sys.eventfd().?;
    defer sys.close(fd);
    var ready = [_]linux.pollfd{.{ .fd = fd, .events = linux.POLL.IN, .revents = 0 }};
    // nothing added: not readable, and nothing to take, without waiting
    try testing.expectEqual(@as(usize, 0), linux.poll(&ready, 1, 0));
    try testing.expectEqual(@as(u64, 0), sys.taken(fd));
    sys.signal(fd);
    sys.signal(fd);
    sys.signal(fd);
    try testing.expectEqual(@as(usize, 1), linux.poll(&ready, 1, 0));
    // every add since it was last taken, in one
    try testing.expectEqual(@as(u64, 3), sys.taken(fd));
    try testing.expectEqual(@as(usize, 0), linux.poll(&ready, 1, 0));
}
