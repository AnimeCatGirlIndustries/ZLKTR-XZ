const std = @import("std");
const sys = @import("os").sys;

const testing = std.testing;

test "a file that fits is given whole; one that does not is not given in part" {
    var buf: [64]u8 = undefined;
    // the kernel's name for this thread: at most 15 bytes and a line's end
    const name = sys.readFile("/proc/self/comm", &buf).whole;
    try testing.expect(name.len >= 2 and name.len <= 16 and name[name.len - 1] == '\n');
    // read again into room for exactly that much: still whole
    try testing.expectEqualStrings(name, sys.readFile("/proc/self/comm", buf[32..][0..name.len]).whole);
    // and into one byte less: too long, with nothing given
    try testing.expectEqual(sys.ReadFile.too_long, sys.readFile("/proc/self/comm", buf[32..][0 .. name.len - 1]));
    // an empty file is whole and empty
    try testing.expectEqual(@as(usize, 0), sys.readFile("/dev/null", &buf).whole.len);
}

test "a file that is not there is the kernel's error" {
    var buf: [8]u8 = undefined;
    try testing.expectEqual(sys.ReadFile{ .err = .NOENT }, sys.readFile("/nonexistent/zlktr-xz", &buf));
}

test "a file that is there is written in one call: the count taken, the kernel's refusal, or that it could not be opened" {
    try testing.expectEqual(sys.WriteFile{ .wrote = 2 }, sys.writeFile("/dev/null", "1\n"));
    // a device that takes nothing
    try testing.expectEqual(sys.WriteFile{ .err = .NOSPC }, sys.writeFile("/dev/full", "1\n"));
    // and a file that is not there is not made
    try testing.expectEqual(sys.WriteFile.not_opened, sys.writeFile("/nonexistent/zlktr-xz", "1\n"));
    try testing.expect(!sys.exists("/nonexistent/zlktr-xz"));
}
