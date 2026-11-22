//! What wakes the loop: a child that ended, the power switch's key, and the clock. One
//! io_uring over a descriptor for each of the first two and a timer for the third; the loop
//! sleeps in it and nowhere else.
//!
//! Every kernel of ours has the ring and the signal descriptor. One without is not ours:
//! `open` says so and gives none, and the start ends at the diagnostic. There is no second
//! way of running the loop.
const std = @import("std");
const os = @import("os");
const start = @import("start.zig");

const linux = std.os.linux;
const log = std.log.scoped(.supervisor);

const Wakes = @This();

io: linux.IoUring,
/// SIGCHLD as a descriptor.
child_fd: i32,
child_armed: bool = false,
/// The power switch's input device, while it is there.
switch_fd: ?i32,
/// Its name, to find it again when it has gone (its driver unbound and bound again).
switch_name: []const u8,
switch_armed: bool = false,
/// Counts the timers queued: a completion of an earlier one is passed over.
timer: u32 = 0,

const Tag = enum(u8) { other, child, power_switch, timer };
/// A wait queues at most two polls and its timer; an earlier wait's timer, never more than
/// a kick period long, may still be outstanding.
const ring_entries = 8;
/// The input devices looked through for the power switch's.
const input_devices = 32;

/// Open what wakes the loop, before anything is started that can exit: from here SIGCHLD is
/// blocked and read from a descriptor. `switch_input` is the name of the input device the
/// power switch's key is reported on; without it the switch's level is still read at each
/// turn. Null when the kernel gives no signal descriptor or no ring.
pub fn open(switch_input: []const u8) ?Wakes {
    const child_fd = os.signals.open(&.{.CHLD}) catch |e| {
        log.warn("child exits cannot be waited for ({t}): this kernel is not one of ours", .{e});
        return null;
    };
    const io = linux.IoUring.init(ring_entries, 0) catch |e| {
        log.warn("io_uring cannot be set up ({t}): this kernel is not one of ours", .{e});
        return null;
    };
    const switch_fd = findInput(switch_input);
    if (switch_fd == null) {
        log.warn("no input device named '{s}': the power switch's level is read at each deadline", .{switch_input});
    } else log.info("the loop wakes on child exits and the power switch's key", .{});
    return .{ .io = io, .child_fd = child_fd, .switch_fd = switch_fd, .switch_name = switch_input };
}

/// Sleep until `deadline`, a time of the monotonic clock, or until a child ends or the
/// power switch's key moves.
pub fn wait(w: *Wakes, deadline: u64) void {
    const left = deadline -| os.sys.monotonicNs();
    if (!w.child_armed) w.child_armed = w.poll(w.child_fd, .child);
    // a switch device that went away is looked for again at each turn until it is back
    if (w.switch_fd == null) {
        w.switch_fd = findInput(w.switch_name);
        if (w.switch_fd != null) log.info("the power switch's input device is back", .{});
    }
    if (w.switch_fd) |fd| {
        if (!w.switch_armed) w.switch_armed = w.poll(fd, .power_switch);
    }
    w.timer +%= 1;
    const ts: linux.kernel_timespec = .{ .sec = @intCast(left / std.time.ns_per_s), .nsec = @intCast(left % std.time.ns_per_s) };
    const timer_data = @as(u64, w.timer) << 8 | @backingInt(Tag.timer);
    const sqe = w.io.get_sqe() catch return sleep(left);
    sqe.prep_timeout(&ts, 0, 0);
    sqe.user_data = timer_data;
    // The wait ends at the first completion that is news: a child, the power switch's key,
    // or this wait's own timer. An earlier wait's timer that fires now is passed over: it is
    // not removed when a wait ends early, since a removal's own completion would end the
    // next wait at once, and the loop would turn without sleeping.
    var cqes: [2 * ring_entries]linux.io_uring_cqe = undefined;
    while (true) {
        // without its ring the wait is the sleep alone
        const n = os.uring.wait(&w.io, &cqes) catch return sleep(left);
        var news = false;
        for (cqes[0..n]) |cqe| switch (@as(Tag, @fromBackingInt(@intCast(@as(u8, @truncate(cqe.user_data)))))) {
            .other => {},
            .child => {
                w.child_armed = false;
                news = true;
                // what it said is acted on by the loop's own look for ended children
                while (os.signals.next(w.child_fd) != null) {}
            },
            .power_switch => {
                w.switch_armed = false;
                news = true;
                // a device that has gone answers every poll at once with an error or a
                // hang-up: it is closed, or the loop would turn without sleeping
                const gone = linux.POLL.ERR | linux.POLL.HUP | linux.POLL.NVAL;
                const fd = w.switch_fd.?;
                if (cqe.res < 0 or cqe.res & gone != 0) {
                    log.warn("the power switch's input device has gone: its level is read at each turn until it is back", .{});
                    os.sys.close(fd);
                    w.switch_fd = null;
                } else drain(fd);
            },
            .timer => news = news or cqe.user_data == timer_data,
        };
        if (news) return;
    }
}

fn poll(w: *Wakes, fd: i32, tag: Tag) bool {
    const sqe = w.io.get_sqe() catch return false;
    sqe.prep_poll_add(fd, linux.POLL.IN);
    sqe.user_data = @backingInt(tag);
    return true;
}

/// Read a descriptor until it has nothing more: what its events said is acted on by the
/// loop's own read of the switch's level.
fn drain(fd: i32) void {
    var buf: [256]u8 = undefined;
    while (true) switch (os.sys.read(fd, &buf)) {
        .bytes => |got| if (got.len == 0) return,
        .err => return,
    };
}

fn sleep(ns: u64) void {
    const t: linux.timespec = .{ .sec = @intCast(ns / std.time.ns_per_s), .nsec = @intCast(ns % std.time.ns_per_s) };
    _ = linux.nanosleep(&t, null);
}

/// The input device with this name, opened for reading without blocking; null when there
/// is none.
fn findInput(name: []const u8) ?i32 {
    var path: [64]u8 = undefined;
    var buf: [96]u8 = undefined;
    for (0..input_devices) |i| {
        const sys = std.fmt.bufPrintSentinel(&path, "/sys/class/input/event{d}/device/name", .{i}, 0) catch unreachable;
        if (!std.mem.eql(u8, std.mem.trimEnd(u8, start.readText(sys, &buf), "\n"), name)) continue;
        const device = std.fmt.bufPrintSentinel(&path, "/dev/input/event{d}", .{i}, 0) catch unreachable;
        return os.sys.open(device, .{ .ACCMODE = .RDONLY, .NONBLOCK = true }, 0);
    }
    return null;
}
