//! The thread frame on a real kernel: a thread put on a core, in a real-time class, waited
//! for, stopped. The tests run where SCHED_FIFO may be taken, as on the deck. A test's
//! thread runs on the machine's last core at the lowest real-time priority and sleeps
//! between turns, so it never holds a core from the test that waits for it.
const std = @import("std");
const Thread = @import("deck").Thread;

const linux = std.os.linux;
const testing = std.testing;

const priority = 1;
const stack_bytes = 64 * 1024;
const limit_ns = 5 * std.time.ns_per_s;

fn spec(fifo: i32, cpu: u8) Thread.Spec {
    return .{ .name = "frame-test", .cpu = cpu, .class = .{ .fifo = fifo }, .stack_bytes = stack_bytes };
}

fn lastCpu() u8 {
    return @intCast((std.Thread.getCpuCount() catch 1) - 1);
}

const Probe = struct {
    turns: u32 = 0,
    /// What the body does before its turns: says it is in place, ends at once, or neither.
    start: enum { in_place, fails, never_in_place } = .in_place,
    /// What the setup saw: whether it ran, and whether the body had yet.
    set_up: bool = false,
    turns_at_setup: u32 = 1,

    fn setup(self: *Probe) void {
        self.set_up = true;
        self.turns_at_setup = self.turns;
    }

    fn body(self: *Probe, thread: *Thread) Thread.Ended {
        switch (self.start) {
            .in_place => thread.inPlace(),
            .fails => return .failed,
            .never_in_place => {},
        }
        while (!thread.stopAsked()) {
            self.turns += 1;
            const ms: linux.timespec = .{ .sec = 0, .nsec = std.time.ns_per_ms };
            _ = linux.nanosleep(&ms, null);
        }
        return .requested;
    }
};

test "a thread is put on its core and in its class, is in place, stops when asked and says so" {
    var probe: Probe = .{};
    var thread: Thread = .init(spec(priority, lastCpu()));
    try testing.expectEqual(Thread.State.not_started, thread.current());
    try thread.start(Probe, &probe, Probe.setup, Probe.body);
    try testing.expectEqual(Thread.Placed.in_place, thread.awaitInPlace(limit_ns));
    thread.askToStop();
    thread.join();
    try testing.expectEqual(Thread.State{ .ended = .requested }, thread.current());
    // the setup ran on the new thread, before the body
    try testing.expect(probe.set_up);
    try testing.expectEqual(@as(u32, 0), probe.turns_at_setup);
}

test "a body that ends before it is in place is told to the starter as ended, not waited out" {
    var probe: Probe = .{ .start = .fails };
    var thread: Thread = .init(spec(priority, lastCpu()));
    try thread.start(Probe, &probe, null, Probe.body);
    try testing.expectEqual(Thread.Placed{ .ended = .body }, thread.awaitInPlace(limit_ns));
    thread.join();
    try testing.expectEqual(@as(u32, 0), probe.turns);
}

test "a thread that cannot be put in its class ends with that fault; its setup ran and its body did not" {
    // priority 0 is not a SCHED_FIFO priority: refused whoever asks
    var probe: Probe = .{};
    var thread: Thread = .init(spec(0, lastCpu()));
    try thread.start(Probe, &probe, Probe.setup, Probe.body);
    try testing.expectEqual(Thread.Placed{ .ended = .scheduler }, thread.awaitInPlace(limit_ns));
    thread.join();
    try testing.expect(probe.set_up);
    try testing.expectEqual(@as(u32, 0), probe.turns);
}

test "a thread that cannot be put on its core ends with that fault before its setup" {
    // no machine these run on has a core numbered 255
    var probe: Probe = .{};
    var thread: Thread = .init(spec(priority, 255));
    try thread.start(Probe, &probe, Probe.setup, Probe.body);
    try testing.expectEqual(Thread.Placed{ .ended = .affinity }, thread.awaitInPlace(limit_ns));
    thread.join();
    try testing.expect(!probe.set_up);
}

test "the wait gives up at its limit while the thread is still starting" {
    var probe: Probe = .{ .start = .never_in_place };
    var thread: Thread = .init(spec(priority, lastCpu()));
    try thread.start(Probe, &probe, null, Probe.body);
    try testing.expectEqual(Thread.Placed.late, thread.awaitInPlace(20 * std.time.ns_per_ms));
    try testing.expectEqual(Thread.State.starting, thread.current());
    thread.askToStop();
    thread.join();
    try testing.expectEqual(Thread.State{ .ended = .requested }, thread.current());
}

/// A body that says which class the kernel has its thread in, then waits to be stopped.
const Classed = struct {
    policy: ?usize = null,

    fn body(self: *Classed, thread: *Thread) Thread.Ended {
        self.policy = linux.syscall1(.sched_getscheduler, 0);
        thread.inPlace();
        while (!thread.stopAsked()) {
            const ms: linux.timespec = .{ .sec = 0, .nsec = std.time.ns_per_ms };
            _ = linux.nanosleep(&ms, null);
        }
        return .requested;
    }
};

test "a thread with no deadline is in the default class, whatever class started it" {
    // started from a thread in a real-time class: a thread starts in its maker's, and the
    // frame puts it in its own
    const Starter = struct {
        seen: ?usize = null,
        maker: ?usize = null,

        fn body(self: *@This(), thread: *Thread) Thread.Ended {
            self.maker = linux.syscall1(.sched_getscheduler, 0);
            var classed: Classed = .{};
            var inner: Thread = .init(.{ .name = "frame-default", .cpu = lastCpu(), .class = .default, .stack_bytes = stack_bytes });
            inner.start(Classed, &classed, null, Classed.body) catch return .failed;
            if (inner.awaitInPlace(limit_ns) != .in_place) return .failed;
            self.seen = classed.policy;
            inner.askToStop();
            inner.join();
            thread.inPlace();
            while (!thread.stopAsked()) {
                const ms: linux.timespec = .{ .sec = 0, .nsec = std.time.ns_per_ms };
                _ = linux.nanosleep(&ms, null);
            }
            return .requested;
        }
    };
    var starter: Starter = .{};
    var outer: Thread = .init(spec(priority, lastCpu()));
    try outer.start(Starter, &starter, null, Starter.body);
    try testing.expectEqual(Thread.Placed.in_place, outer.awaitInPlace(limit_ns));
    outer.askToStop();
    outer.join();
    // the maker was in the first-in-first-out class (1), the thread it made is in the default (0)
    try testing.expectEqual(@as(?usize, 1), starter.maker);
    try testing.expectEqual(@as(?usize, 0), starter.seen);
}

/// A body that writes deep into its stack and says how many pages it met for the first
/// time in doing so.
const Deep = struct {
    /// What of the stack the body writes: all but what the frame leaves untouched and
    /// what the body's own calls take.
    const written_bytes = deep_stack_bytes - 64 * 1024;
    faults: isize = -1,

    fn minorFaults() isize {
        var usage: linux.rusage = undefined;
        _ = linux.getrusage(linux.rusage.THREAD, &usage);
        return usage.minflt;
    }

    noinline fn write() void {
        var deep: [written_bytes]u8 = undefined;
        @memset(&deep, 1);
        std.mem.doNotOptimizeAway(&deep);
    }

    fn body(self: *Deep, thread: *Thread) Thread.Ended {
        thread.inPlace();
        const before = minorFaults();
        write();
        self.faults = minorFaults() - before;
        return .requested;
    }
};

const deep_stack_bytes = 256 * 1024;

test "a thread with a deadline has met every page of its stack before its body runs: a deep write there faults on none" {
    var deep: Deep = .{};
    var thread: Thread = .init(.{ .name = "frame-deep", .cpu = lastCpu(), .class = .{ .fifo = priority }, .stack_bytes = deep_stack_bytes });
    try thread.start(Deep, &deep, null, Deep.body);
    // the body is in place and then done at once: its end is what is waited for
    thread.join();
    try testing.expectEqual(Thread.State{ .ended = .requested }, thread.current());
    // 192 KiB written: 48 pages, each a fault were it met here for the first time
    try testing.expect(deep.faults >= 0 and deep.faults <= 2);
}
