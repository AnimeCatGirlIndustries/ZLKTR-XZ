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

/// The one completion of a ring with one request out, waited for.
fn completion(io: *linux.IoUring) !linux.io_uring_cqe {
    var cqes: [1]linux.io_uring_cqe = undefined;
    while (true) if (try os.uring.wait(io, &cqes) == 1) return cqes[0];
}

test "an open asked aside is the ring's worker's: the thread of the kernel's own naming that the open's file is of; its descriptor is closed on exec" {
    var io = try linux.IoUring.init(8, 0);
    defer io.deinit();
    // the name of the thread that opens it: the kernel follows `thread-self` for the thread
    // that makes the open, and names a ring's worker `iou-wrk-` and the number of the thread
    // whose ring it works for (io_uring/io-wq.c, `io_wq_worker`)
    try os.uring.openAside(&io, 7, "/proc/thread-self/comm", .{ .ACCMODE = .RDONLY });
    const opened = try completion(&io);
    try testing.expectEqual(@as(u64, 7), opened.user_data);
    try testing.expectEqual(linux.E.SUCCESS, opened.err());
    const fd: i32 = opened.res;
    defer os.sys.close(fd);
    var name: [32]u8 = undefined;
    try testing.expectStringStartsWith(os.sys.read(fd, &name).bytes, "iou-wrk-");
    try testing.expect(linux.fcntl(fd, linux.F.GETFD, 0) & linux.FD_CLOEXEC != 0);
}

test "a close asked aside closes the descriptor, and of a number that is no descriptor completes with the kernel's error" {
    var io = try linux.IoUring.init(8, 0);
    defer io.deinit();
    const ends = try pipe();
    defer os.sys.close(ends[1]);
    try os.uring.closeAside(&io, 11, ends[0]);
    const closed = try completion(&io);
    try testing.expectEqual(@as(u64, 11), closed.user_data);
    try testing.expectEqual(linux.E.SUCCESS, closed.err());
    // the number is the process's no longer
    try testing.expect(os.sys.failed(linux.fcntl(ends[0], linux.F.GETFD, 0)));
    try os.uring.closeAside(&io, 12, ends[0]);
    const refused = try completion(&io);
    try testing.expectEqual(@as(u64, 12), refused.user_data);
    try testing.expectEqual(linux.E.BADF, refused.err());
}

test "an open asked aside of a path that is not there completes with the kernel's error, and leaves no descriptor" {
    var io = try linux.IoUring.init(8, 0);
    defer io.deinit();
    try os.uring.openAside(&io, 9, "/dev/input/event4000000000", os.input.open_flags);
    const refused = try completion(&io);
    try testing.expectEqual(@as(u64, 9), refused.user_data);
    try testing.expectEqual(linux.E.NOENT, refused.err());
}
