//! A thread's name, core and scheduling class, and memory locked in place. Which core and
//! which priority are the caller's: nothing here knows the board.
const std = @import("std");
const sys = @import("sys.zig");

const linux = std.os.linux;

pub const Error = error{ Affinity, Scheduler, Mlock };

/// The kernel keeps 16 bytes for a thread's name (`comm`), the last a zero.
pub const max_name = 15;

/// Name the calling thread, as `ps` and `/proc` show it. At most `max_name` bytes.
pub fn nameThread(name: []const u8) void {
    std.debug.assert(name.len <= max_name);
    var z: [max_name + 1]u8 = @splat(0);
    @memcpy(z[0..name.len], name);
    _ = linux.prctl(@backingInt(linux.PR.SET_NAME), @intFromPtr(&z), 0, 0, 0);
}

/// Pin the calling thread to one core.
pub fn pinToCpu(cpu: u8) Error!void {
    var set: linux.cpu_set_t = std.mem.zeroes(linux.cpu_set_t);
    const word = cpu / @bitSizeOf(usize);
    const bit: std.math.Log2Int(usize) = @intCast(cpu % @bitSizeOf(usize));
    set[word] |= @as(usize, 1) << bit;
    // the call itself, its result read as every other is: the standard library's wrapper
    // takes a refusal for a fault of its own and, in a debug build, prints a trace of the
    // stack, which a thread's small stack does not hold
    if (sys.failed(linux.syscall3(.sched_setaffinity, 0, @sizeOf(linux.cpu_set_t), @intFromPtr(&set)))) return error.Affinity;
}

/// SCHED_FIFO at `priority` for the thread whose number is `tid`; 0 is the calling thread.
pub fn setFifo(tid: u32, priority: i32) Error!void {
    const param = linux.sched_param{ .priority = priority };
    if (sys.failed(linux.sched_setscheduler(@intCast(tid), .{ .mode = .FIFO }, &param))) return error.Scheduler;
}

/// The scheduler's default class for the thread whose number is `tid`; 0 is the calling
/// thread. A thread starts in its maker's class: one that is to have no deadline says so.
pub fn setDefault(tid: u32) Error!void {
    const param = linux.sched_param{ .priority = 0 };
    if (sys.failed(linux.sched_setscheduler(@intCast(tid), .{ .mode = .NORMAL }, &param))) return error.Scheduler;
}

/// Lock a stretch of memory: every page of it is made present and stays in RAM. The call
/// returns when all of it is there, so its time grows with the length.
pub fn lockRange(memory: []u8) Error!void {
    if (sys.failed(linux.mlock(memory.ptr, memory.len))) return error.Mlock;
}

/// Lock every page the process has now: its code, its data and the stacks there are, each
/// made present and kept in RAM. What it maps afterwards is not locked. For a program that
/// then maps memory too large to be made present at once. Needs RLIMIT_MEMLOCK unlimited.
pub fn lockPresentMemory() Error!void {
    if (sys.failed(linux.mlockall(.{ .CURRENT = true }))) return error.Mlock;
}

/// Lock every current and future page of the process. Needs RLIMIT_MEMLOCK unlimited.
pub fn lockAllMemory() Error!void {
    if (sys.failed(linux.mlockall(.{ .CURRENT = true, .FUTURE = true }))) return error.Mlock;
}
