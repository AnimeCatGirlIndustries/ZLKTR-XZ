const std = @import("std");
const os = @import("os");
const sched = os.sched;

const linux = std.os.linux;
const testing = std.testing;

test "a thread pinned to a core is allowed that core alone" {
    var before: linux.cpu_set_t = undefined;
    try testing.expect(!os.sys.failed(linux.sched_getaffinity(0, @sizeOf(linux.cpu_set_t), &before)));
    defer linux.sched_setaffinity(0, &before) catch {};
    try sched.pinToCpu(0);
    var after: linux.cpu_set_t = undefined;
    try testing.expect(!os.sys.failed(linux.sched_getaffinity(0, @sizeOf(linux.cpu_set_t), &after)));
    try testing.expectEqual(@as(usize, 1), after[0]);
    for (after[1..]) |w| try testing.expectEqual(@as(usize, 0), w);
}

test "a page is locked" {
    var page: [4096]u8 align(4096) = undefined;
    try sched.lockRange(&page);
    _ = linux.munlock(&page, page.len);
}
