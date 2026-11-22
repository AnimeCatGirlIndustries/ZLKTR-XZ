const std = @import("std");
const uring = @import("os").uring;

const linux = std.os.linux;
const testing = std.testing;

test "a request queued is handed over by the wait and comes back with its tag" {
    var io = try linux.IoUring.init(4, 0);
    defer io.deinit();
    _ = try io.nop(0xD15C);
    var cqes: [4]linux.io_uring_cqe = undefined;
    try testing.expectEqual(@as(u32, 1), try uring.wait(&io, &cqes));
    try testing.expectEqual(@as(u64, 0xD15C), cqes[0].user_data);
    try testing.expectEqual(linux.E.SUCCESS, cqes[0].err());
    try testing.expectEqual(@as(u32, 0), io.cq.overflow.*);
}
