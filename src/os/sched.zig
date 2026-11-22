//! A thread's core and scheduling class, and memory locked in place. Which core and which
//! priority are the caller's: nothing here knows the board.
const std = @import("std");
const sys = @import("sys.zig");

const linux = std.os.linux;

pub const Error = error{ Affinity, Scheduler, Mlock };

/// Pin the calling thread to one core.
pub fn pinToCpu(cpu: u8) Error!void {
    var set: linux.cpu_set_t = std.mem.zeroes(linux.cpu_set_t);
    const word = cpu / @bitSizeOf(usize);
    const bit: std.math.Log2Int(usize) = @intCast(cpu % @bitSizeOf(usize));
    set[word] |= @as(usize, 1) << bit;
    linux.sched_setaffinity(0, &set) catch return error.Affinity;
}

/// SCHED_FIFO at `priority` for the calling thread.
pub fn setFifo(priority: i32) Error!void {
    const param = linux.sched_param{ .priority = priority };
    if (sys.failed(linux.sched_setscheduler(0, .{ .mode = .FIFO }, &param))) return error.Scheduler;
}

/// Lock a stretch of memory: every page of it is made present and stays in RAM. The call
/// returns when all of it is there, so its time grows with the length.
pub fn lockRange(memory: []u8) Error!void {
    if (sys.failed(linux.mlock(memory.ptr, memory.len))) return error.Mlock;
}

/// Lock every current and future page of the process. Needs RLIMIT_MEMLOCK unlimited.
pub fn lockAllMemory() Error!void {
    if (sys.failed(linux.mlockall(.{ .CURRENT = true, .FUTURE = true }))) return error.Mlock;
}

const testing = std.testing;

test "a thread pinned to a core is allowed that core alone" {
    var before: linux.cpu_set_t = undefined;
    try testing.expect(!sys.failed(linux.sched_getaffinity(0, @sizeOf(linux.cpu_set_t), &before)));
    defer linux.sched_setaffinity(0, &before) catch {};
    try pinToCpu(0);
    var after: linux.cpu_set_t = undefined;
    try testing.expect(!sys.failed(linux.sched_getaffinity(0, @sizeOf(linux.cpu_set_t), &after)));
    try testing.expectEqual(@as(usize, 1), after[0]);
    for (after[1..]) |w| try testing.expectEqual(@as(usize, 0), w);
}

test "a page is locked" {
    var page: [4096]u8 align(4096) = undefined;
    try lockRange(&page);
    _ = linux.munlock(&page, page.len);
}
