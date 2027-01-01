const std = @import("std");
const os = @import("os");

const linux = std.os.linux;
const testing = std.testing;

const own: [2]u64 = .{ 100, 101 };

fn pipe() ![2]i32 {
    var ends: [2]i32 = undefined;
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.pipe2(&ends, .{ .CLOEXEC = true })));
    return ends;
}

test "polls taken back: one that waits and one that has answered are both done with" {
    var io = try linux.IoUring.init(8, 0);
    defer io.deinit();
    // a pipe with nothing in it never answers by itself; one with a byte answers at once
    const quiet = try pipe();
    defer for (quiet) |fd| os.sys.close(fd);
    const ready = try pipe();
    defer for (ready) |fd| os.sys.close(fd);
    try testing.expectEqual(@as(usize, 1), linux.write(ready[1], "x", 1));
    _ = try io.poll_add(1, quiet[0], linux.POLL.IN);
    _ = try io.poll_add(2, ready[0], linux.POLL.IN);

    var words = [_]u64{ 1, 2 };
    try testing.expectEqual(@as(usize, 0), try os.uring.takeBack(&io, &words, own, 10 * std.time.ns_per_s));
    try testing.expectEqual(@as(usize, 0), try os.uring.takeBack(&io, words[0..0], own, 0));
}

test "a word that never answers holds the stop up until the limit, and is named" {
    var io = try linux.IoUring.init(8, 0);
    defer io.deinit();
    const quiet = try pipe();
    defer for (quiet) |fd| os.sys.close(fd);
    _ = try io.poll_add(1, quiet[0], linux.POLL.IN);

    // 3 was never queued, so it has no completion to give
    var words = [_]u64{ 3, 1 };
    try testing.expectEqual(@as(usize, 1), try os.uring.takeBack(&io, &words, own, 50 * std.time.ns_per_ms));
    try testing.expectEqual(@as(u64, 3), words[0]);
}
