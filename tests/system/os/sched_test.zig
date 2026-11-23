const std = @import("std");
const os = @import("os");
const sched = os.sched;

const linux = std.os.linux;
const testing = std.testing;

fn affinity() linux.cpu_set_t {
    var set: linux.cpu_set_t = undefined;
    std.debug.assert(!os.sys.failed(linux.sched_getaffinity(0, @sizeOf(linux.cpu_set_t), &set)));
    return set;
}

test "a thread pinned to a core is allowed that core alone" {
    const before = affinity();
    defer _ = linux.syscall3(.sched_setaffinity, 0, @sizeOf(linux.cpu_set_t), @intFromPtr(&before));
    try sched.pinToCpu(0);
    const after = affinity();
    try testing.expectEqual(@as(usize, 1), after[0]);
    for (after[1..]) |w| try testing.expectEqual(@as(usize, 0), w);
}

test "a core the machine does not have is refused as an error, on a small stack" {
    // on a thread with a small stack, as a real-time thread has: a refusal must cost no more
    // than its error
    const Small = struct {
        fn run(refused: *bool) void {
            refused.* = if (sched.pinToCpu(255)) |_| false else |e| e == error.Affinity;
        }
    };
    var refused = false;
    const thread = try std.Thread.spawn(.{ .stack_size = 16 * 1024 }, Small.run, .{&refused});
    thread.join();
    try testing.expect(refused);
}

test "a thread's name is what the kernel says it is" {
    var before: [sched.max_name + 1]u8 = @splat(0);
    _ = linux.prctl(@backingInt(linux.PR.GET_NAME), @intFromPtr(&before), 0, 0, 0);
    defer sched.nameThread(std.mem.sliceTo(&before, 0));
    sched.nameThread("deck-test");
    var now: [sched.max_name + 1]u8 = @splat(0);
    _ = linux.prctl(@backingInt(linux.PR.GET_NAME), @intFromPtr(&now), 0, 0, 0);
    try testing.expectEqualStrings("deck-test", std.mem.sliceTo(&now, 0));
}

test "a page is locked" {
    var page: [4096]u8 align(4096) = undefined;
    try sched.lockRange(&page);
    _ = linux.munlock(&page, page.len);
}

test "a thread is put in the real-time class by its number, the caller's being 0" {
    const Policy = struct {
        fn of(tid: i32) u32 {
            return @intCast(linux.syscall1(.sched_getscheduler, @as(u32, @bitCast(tid))) & 0xff);
        }
    };
    const fifo = 1;
    const before = Policy.of(0);
    defer {
        const param = linux.sched_param{ .priority = 0 };
        _ = linux.sched_setscheduler(0, @bitCast(@as(u32, before)), &param);
    }
    try sched.setFifo(0, 1);
    try testing.expectEqual(@as(u32, fifo), Policy.of(0));
    // and by its own number, as another thread's would be given
    try sched.setFifo(@intCast(linux.gettid()), 2);
    try testing.expectEqual(@as(u32, fifo), Policy.of(linux.gettid()));
    // a priority that is not one of the class's is refused
    try testing.expectError(error.Scheduler, sched.setFifo(0, 0));
    // and back to the default class, by saying so
    try sched.setDefault(0);
    try testing.expectEqual(@as(u32, 0), Policy.of(0));
}
