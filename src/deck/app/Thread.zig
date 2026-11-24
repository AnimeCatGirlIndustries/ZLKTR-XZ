//! The frame every thread of the program is started in: its name, its stack, its core, its
//! class, its report that it is in place, its request to stop and its join. A thread with a
//! deadline is in a real-time class; one with none (the disk thread, its helper) is in the
//! scheduler's default class, and says so, since a thread starts in its maker's. A
//! thread's owner writes the body and nothing of the frame; the frame runs nothing once the
//! body has it.
//!
//! A thread is in one state at a time, and the state is one atomic word, so whoever reads it
//! sees a thread that has ended together with why:
//!
//!   not_started  until `start`
//!   starting     spawned: the frame names it, puts it on its core, runs its setup there if
//!                it has one (still in the scheduler's default class), puts it in its class,
//!                then gives it to the body, which opens what is its own
//!   in_place     the body said so (`inPlace`): it is on its core, in its class, and what it
//!                needs is open
//!   ended        the body returned, or the frame could not place the thread; with why
//!
//! The starter's wait for a thread to be in place sleeps on that word (`os.futex`) with a
//! limit: a thread at a real-time priority is never waited for by spinning.
const std = @import("std");
const os = @import("os");

const Thread = @This();

pub const Spec = struct {
    /// The thread's name in the kernel, at most `os.sched.max_name` bytes.
    name: []const u8,
    /// The core it runs on.
    cpu: u8,
    class: Class,
    stack_bytes: usize,
};

pub const Class = union(enum) {
    /// SCHED_FIFO at this priority: a thread with a deadline.
    fifo: i32,
    /// The scheduler's default class: a thread with no deadline, which runs when those
    /// with one on its core wait.
    default,
};

/// Why a thread ended.
pub const Fault = enum(u8) {
    /// It was asked to stop and did.
    requested,
    /// The frame could not put it on its core.
    affinity,
    /// The frame could not put it in its class.
    scheduler,
    /// The body ended by itself; its owner's state says why.
    body,
};

pub const State = union(enum) {
    not_started,
    starting,
    in_place,
    ended: Fault,

    /// The word the state is kept in: the cases in order, `ended` one word a fault.
    fn word(self: State) u32 {
        return switch (self) {
            .not_started => 0,
            .starting => 1,
            .in_place => 2,
            .ended => |fault| 3 + @as(u32, @backingInt(fault)),
        };
    }

    fn of(w: u32) State {
        return switch (w) {
            0 => .not_started,
            1 => .starting,
            2 => .in_place,
            else => .{ .ended = @fromBackingInt(@intCast(w - 3)) },
        };
    }
};

/// What a body returns.
pub const Ended = enum { requested, failed };

/// What the starter's wait found.
pub const Placed = union(enum) {
    in_place,
    ended: Fault,
    /// The limit passed with the thread still starting.
    late,
};

spec: Spec,
state: std.atomic.Value(u32) = .init(State.word(.not_started)),
stop_asked: std.atomic.Value(bool) = .init(false),
/// Set by `start`; valid while the state is not `not_started`.
handle: std.Thread = undefined,

pub fn init(spec: Spec) Thread {
    std.debug.assert(spec.name.len != 0 and spec.name.len <= os.sched.max_name);
    return .{ .spec = spec };
}

/// Spawn the thread. `setup`, where there is one, is given `context` on the new thread once
/// it is on its core and before it is put in its class: what it starts there takes that core
/// and the default class. `body` is given `context` and this frame once the thread is named,
/// on its core and in its class; it calls `inPlace` when what it needs is open, runs until
/// its work is over or it is asked to stop, and returns which.
pub fn start(
    self: *Thread,
    comptime Context: type,
    context: *Context,
    comptime setup: ?fn (*Context) void,
    comptime body: fn (*Context, *Thread) Ended,
) std.Thread.SpawnError!void {
    std.debug.assert(self.current() == .not_started);
    self.set(.starting);
    const Entry = struct {
        fn run(thread: *Thread, ctx: *Context) void {
            os.sched.nameThread(thread.spec.name);
            os.sched.pinToCpu(thread.spec.cpu) catch return thread.end(.affinity);
            if (setup) |f| f(ctx);
            // a thread with a deadline never meets a page of its stack for the first time
            // in a turn: all of it is touched now, before the thread is given its class
            if (thread.spec.class == .fifo and thread.spec.stack_bytes > stack_kept) touchStack(thread.spec.stack_bytes - stack_kept);
            switch (thread.spec.class) {
                .fifo => |priority| os.sched.setFifo(0, priority) catch return thread.end(.scheduler),
                .default => os.sched.setDefault(0) catch return thread.end(.scheduler),
            }
            thread.end(switch (body(ctx, thread)) {
                .requested => .requested,
                .failed => .body,
            });
        }
    };
    self.handle = std.Thread.spawn(.{ .stack_size = self.spec.stack_bytes }, Entry.run, .{ self, context }) catch |e| {
        self.set(.not_started);
        return e;
    };
}

/// What of a thread's stack is left untouched at its start: what is already in use above
/// the frame.
const stack_kept = 32 * 1024;

/// Write to `bytes` of the calling thread's stack below here, a byte a page: each page of
/// it is then present, and stays so: the kernel is built without swap. The pages are
/// written where they are, below this call, not by calls made one inside another: how
/// much of the stack a call takes is the compiler's, and a count of calls took more than
/// it counted in the program's own build and ran off the stack's end.
fn touchStack(bytes: usize) void {
    var here: u8 = 0;
    std.mem.doNotOptimizeAway(&here);
    const top = @intFromPtr(&here);
    var below: usize = page_bytes;
    while (below <= bytes) : (below += page_bytes) {
        const byte: *volatile u8 = @ptrFromInt(top - below);
        byte.* = 0;
    }
}

/// The size of a page of memory on every machine these programs run on.
const page_bytes = 4096;

/// The body's report that it is in place. Once.
pub fn inPlace(self: *Thread) void {
    std.debug.assert(self.current() == .starting);
    self.set(.in_place);
    os.futex.wake(&self.state);
}

/// Ask the thread to stop. A body that is told through its own queue need not look; one with
/// no queue reads `stopAsked` once a turn.
pub fn askToStop(self: *Thread) void {
    self.stop_asked.store(true, .release);
}

pub fn stopAsked(self: *const Thread) bool {
    return self.stop_asked.load(.acquire);
}

pub fn current(self: *const Thread) State {
    return .of(self.state.load(.acquire));
}

/// Sleep until the thread is in place or has ended, at most `limit_ns`.
pub fn awaitInPlace(self: *Thread, limit_ns: u64) Placed {
    const started = os.sys.monotonicNs();
    while (true) {
        switch (self.current()) {
            .in_place => return .in_place,
            .ended => |fault| return .{ .ended = fault },
            .not_started, .starting => {},
        }
        const waited = os.sys.monotonicNs() - started;
        if (waited >= limit_ns) return .late;
        os.futex.wait(&self.state, State.word(.starting), limit_ns - waited);
    }
}

/// Wait for a started thread to end and let its stack go. Once. The thread's own waits are
/// bounded by its owner, so this is not.
pub fn join(self: *Thread) void {
    std.debug.assert(self.current() != .not_started);
    self.handle.join();
}

fn end(self: *Thread, fault: Fault) void {
    self.set(.{ .ended = fault });
    os.futex.wake(&self.state);
}

fn set(self: *Thread, state: State) void {
    self.state.store(state.word(), .release);
}

const testing = std.testing;

test "every state is its own word and reads back as itself" {
    const all = [_]State{ .not_started, .starting, .in_place, .{ .ended = .requested }, .{ .ended = .affinity }, .{ .ended = .scheduler }, .{ .ended = .body } };
    for (all, 0..) |s, i| {
        try testing.expectEqual(s, State.of(s.word()));
        for (all[i + 1 ..]) |other| try testing.expect(s.word() != other.word());
    }
}
