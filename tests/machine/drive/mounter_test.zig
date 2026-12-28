//! The disk thread's helper on the emulator's machine: a stick mounted and unmounted by its
//! thread, asked through its rings and answered through the counter the asker waits on.
const std = @import("std");
const os = @import("os");
const board = @import("board");
const deck = @import("deck");
const far = @import("far");
const bench = @import("bench.zig");

const linux = std.os.linux;
const testing = std.testing;
const Mounter = deck.disk.Mounter;
const Socket = board.usb.Socket;

/// How long an answer may take: an unmount refused to the end of its tries is the longest.
const answer_within_ms = 5000;

/// The helper's next answer, waited for on its counter as a ring would wait on it.
fn awaitAnswer(mounter: *Mounter) !Mounter.Answer {
    var ready = [_]linux.pollfd{.{ .fd = mounter.answered, .events = linux.POLL.IN, .revents = 0 }};
    const until = os.sys.monotonicNs() + answer_within_ms * std.time.ns_per_ms;
    while (os.sys.monotonicNs() < until) {
        if (mounter.answer()) |answer| return answer;
        _ = linux.poll(&ready, 1, 50);
        _ = os.sys.taken(mounter.answered);
    }
    return error.TestUnexpectedResult;
}

/// Whether the kernel lists something mounted at `dir`.
fn mountedAt(dir: []const u8) bool {
    var text: [8192]u8 = undefined;
    var lines = std.mem.splitScalar(u8, os.sys.readFile("/proc/mounts", &text).whole, '\n');
    while (lines.next()) |line| {
        var words = std.mem.splitScalar(u8, line, ' ');
        _ = words.next();
        if (std.mem.eql(u8, words.next() orelse continue, dir)) return true;
    }
    return false;
}

test "the helper mounts a stick for its socket and hands over its root; an unmount with a file held is refused to the end of its tries, and made once it is closed; a gone stick's still held is detached" {
    const socket: Socket = .usb_1;
    const events = try os.uevent.open(null);
    defer os.sys.close(events);
    var mounter: Mounter = undefined;
    try mounter.init();
    try mounter.start();
    defer mounter.stop();
    try testing.expectEqual(deck.Thread.Placed.in_place, mounter.thread.awaitInPlace(2 * std.time.ns_per_s));

    const name = try bench.plugged(events, socket);
    try testing.expect(mounter.ask(.{ .mount = .{ .socket = socket, .name = name } }));
    const mounted = (try awaitAnswer(&mounter)).mounted;
    try testing.expectEqual(socket, mounted.socket);
    const root = mounted.root.?;
    try testing.expect(mountedAt("/run/stick/1"));

    // the root handed over is the drive's: a file made under it is on the stick
    const made = linux.openat(root, "by-the-helper", .{ .ACCMODE = .WRONLY, .CREAT = true }, 0o644);
    try testing.expect(!os.sys.failed(made));
    const held: i32 = @intCast(made);

    // asked to unmount while a file is held open: refused to the end of its tries, said so,
    // and the drive is still mounted
    try testing.expect(mounter.ask(.{ .unmount = .{ .socket = socket, .gone = false } }));
    const asked = os.sys.monotonicNs();
    const refused = (try awaitAnswer(&mounter)).unmounted;
    const took_ms = (os.sys.monotonicNs() - asked) / std.time.ns_per_ms;
    try testing.expect(!refused.made);
    try testing.expect(took_ms >= deck.config.disk.unmount_within_ms);
    try testing.expect(mountedAt("/run/stick/1"));

    // with the file and the root closed it is unmounted
    os.sys.close(held);
    os.sys.close(root);
    try testing.expect(mounter.ask(.{ .unmount = .{ .socket = socket, .gone = false } }));
    const unmounted = (try awaitAnswer(&mounter)).unmounted;
    try testing.expectEqual(socket, unmounted.socket);
    try testing.expect(unmounted.made);
    try testing.expect(!mountedAt("/run/stick/1"));
    // asked again with nothing mounted there: the same end, said as made
    try testing.expect(mounter.ask(.{ .unmount = .{ .socket = socket, .gone = false } }));
    try testing.expect((try awaitAnswer(&mounter)).unmounted.made);

    // mounted again, a file held open, and its stick said to be gone: busy to the end of the
    // tries, then detached. Its mount point is free at once, the file held still works, and
    // the kernel lets the drive go when it is closed
    try testing.expect(mounter.ask(.{ .mount = .{ .socket = socket, .name = name } }));
    const again = (try awaitAnswer(&mounter)).mounted;
    const again_root = again.root.?;
    const still = linux.openat(again_root, "by-the-helper", .{ .ACCMODE = .WRONLY }, 0);
    try testing.expect(!os.sys.failed(still));
    const still_held: i32 = @intCast(still);
    try testing.expect(mounter.ask(.{ .unmount = .{ .socket = socket, .gone = true } }));
    const detached = (try awaitAnswer(&mounter)).unmounted;
    try testing.expect(detached.made);
    try testing.expect(!mountedAt("/run/stick/1"));
    try testing.expect(!os.sys.failed(linux.write(still_held, "held", 4)));
    os.sys.close(still_held);
    os.sys.close(again_root);

    try bench.pulled(events, socket, &name);
    far.stickClean(socket);
}

test "what a program before left mounted under the sticks' directory is swept; a block device that will not mount is answered with no root" {
    const socket: Socket = .usb_2;
    const events = try os.uevent.open(null);
    defer os.sys.close(events);
    const name = try bench.plugged(events, socket);

    // a program that ended without its stop: the stick still mounted where it had it
    os.mount.makeDirs("/run/stick/2");
    var device_buf: [48]u8 = undefined;
    const device = try std.fmt.bufPrintSentinel(&device_buf, "/dev/{s}", .{name.slice()}, 0);
    try testing.expectEqual(linux.E.SUCCESS, os.mount.mount(device, "/run/stick/2", deck.disk.drive.file_system, .{}, null));

    var mounter: Mounter = undefined;
    try mounter.init();
    try mounter.start();
    defer mounter.stop();
    try testing.expect(mounter.ask(.sweep));
    const swept = (try awaitAnswer(&mounter)).swept;
    try testing.expectEqual(@as(u8, 1), swept.unmounted);
    try testing.expectEqual(@as(u8, 0), swept.refused);
    try testing.expect(!mountedAt("/run/stick/2"));
    // with nothing left there, a sweep finds nothing
    try testing.expect(mounter.ask(.sweep));
    try testing.expectEqual(@as(u8, 0), (try awaitAnswer(&mounter)).swept.unmounted);

    // the disk itself holds a partition table, not a file system: the kernel will not
    // mount it, and the answer has no root
    const disk = bench.Name.of(name.slice()[0 .. name.slice().len - 1]).?;
    try testing.expect(mounter.ask(.{ .mount = .{ .socket = socket, .name = disk } }));
    const not_mounted = (try awaitAnswer(&mounter)).mounted;
    try testing.expectEqual(@as(?i32, null), not_mounted.root);
    try testing.expect(!mountedAt("/run/stick/2"));

    try bench.pulled(events, socket, &name);
}
