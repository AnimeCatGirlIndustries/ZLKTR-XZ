//! A pointer's device with no pointer there: a descriptor that is no input node given it
//! to take, and its read on a real descriptor: the events of a read as reports, nothing
//! waiting, a descriptor that has ended, and when the levels are asked for after a loss. The far end is a socket, which gives what was
//! written it as the node gives its events, as many as a read has room for, and refuses the
//! clock's call and the levels'. A node that is there is the emulator's pointer, on the
//! machine (tests/machine/far/pointer_test.zig).
const std = @import("std");
const os = @import("os");
const deck = @import("deck");

const linux = std.os.linux;
const testing = std.testing;
const input = os.input;
const pointer = deck.links.pointer;
const PointerDevice = deck.links.PointerDevice;

test "a descriptor that will not take the clock is not taken, and is left open for its owner to close" {
    var device: PointerDevice = .{};
    // a socket is no input node: it refuses the clock's call
    const fds = try pair();
    defer for (fds) |fd| os.sys.close(fd);
    try testing.expect(!device.adopt(fds[0]));
    try testing.expectEqual(@as(?i32, null), device.fd);
    try testing.expect(isOpen(fds[0]));
    // closing what is not open is nothing
    device.close();
    try testing.expect(isOpen(fds[0]));
}

/// A pair of descriptors: what is written to the second is read from the first, as many
/// bytes as the read has room for, and the first never waits.
fn pair() ![2]i32 {
    var fds: [2]i32 = undefined;
    const rc = linux.socketpair(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.NONBLOCK, 0, &fds);
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(rc));
    return fds;
}

/// An event at `us` microseconds of the node's clock.
fn at(us: usize, t: u16, c: u16, v: i32) input.Event {
    return .{ .sec = us / std.time.us_per_s, .usec = us % std.time.us_per_s, .type = t, .code = c, .value = v };
}

/// The events written whole, as the kernel queues them for a reader.
fn send(fd: i32, events: []const input.Event) !void {
    const bytes = std.mem.sliceAsBytes(events);
    try testing.expectEqual(bytes.len, linux.write(fd, bytes.ptr, bytes.len));
}

fn reportsOf(read: PointerDevice.Read) ![]const pointer.Report {
    return switch (read) {
        .reports => |reports| reports,
        .nothing, .gone => error.TestUnexpectedResult,
    };
}

/// What a read that says the device gone released; its descriptor, the device's no
/// longer, is `fd` and is closed here.
fn goneWith(device: *const PointerDevice, fd: i32, read: PointerDevice.Read) ![]const pointer.Report {
    const gone = switch (read) {
        .gone => |gone| gone,
        .reports, .nothing => return error.TestUnexpectedResult,
    };
    try testing.expectEqual(fd, gone.fd);
    try testing.expectEqual(@as(?i32, null), device.fd);
    try testing.expect(isOpen(fd));
    os.sys.close(fd);
    return gone.released;
}

/// Whether a descriptor's number is one the process has open.
fn isOpen(fd: i32) bool {
    return !os.sys.failed(linux.fcntl(fd, linux.F.GETFD, 0));
}

test "the events of a read are its reports, in order; a report ends in the read its SYN_REPORT is in; then nothing waits" {
    const fds = try pair();
    defer for (fds) |fd| os.sys.close(fd);
    var device: PointerDevice = .{ .fd = fds[0] };
    var out: [PointerDevice.reports_a_read]pointer.Report = undefined;
    try testing.expectEqual(PointerDevice.Read.nothing, device.read(&out));

    try send(fds[1], &.{
        at(1_000_250, input.EV_REL, input.REL_X, 3),
        at(1_000_250, input.EV_REL, input.REL_Y, -2),
        at(1_000_250, input.EV_SYN, input.SYN_REPORT, 0),
        at(1_008_250, input.EV_KEY, input.BTN_LEFT, 1),
        at(1_008_250, input.EV_SYN, input.SYN_REPORT, 0),
        at(1_016_250, input.EV_REL, input.REL_WHEEL, -1),
        at(1_016_250, input.EV_REL, input.REL_WHEEL_HI_RES, -120),
        at(1_016_250, input.EV_SYN, input.SYN_REPORT, 0),
        // a report the read does not hold the end of
        at(1_024_250, input.EV_REL, input.REL_X, 5),
    });
    try testing.expectEqualSlices(pointer.Report, &.{
        .{ .at_ns = 1_000_250_000, .dx = 3, .dy = -2 },
        .{ .at_ns = 1_008_250_000, .changed = .{ .primary = true }, .held = .{ .primary = true } },
        .{ .at_ns = 1_016_250_000, .held = .{ .primary = true }, .wheel = 1 },
    }, try reportsOf(device.read(&out)));
    try testing.expectEqual(PointerDevice.Read.nothing, device.read(&out));

    // the rest of it in reads of its own: a read that ends no report gives none
    try send(fds[1], &.{at(1_024_250, input.EV_REL, input.REL_X, 2)});
    try testing.expectEqual(@as(usize, 0), (try reportsOf(device.read(&out))).len);
    try send(fds[1], &.{at(1_024_250, input.EV_SYN, input.SYN_REPORT, 0)});
    try testing.expectEqualSlices(pointer.Report, &.{
        .{ .at_ns = 1_024_250_000, .dx = 7, .held = .{ .primary = true } },
    }, try reportsOf(device.read(&out)));
    try testing.expectEqual(PointerDevice.Read.nothing, device.read(&out));
    try testing.expectEqual(@as(?i32, fds[0]), device.fd);
}

test "a read gives no more reports than it has room for, and the next gives the rest" {
    const fds = try pair();
    defer for (fds) |fd| os.sys.close(fd);
    var device: PointerDevice = .{ .fd = fds[0] };
    var out: [PointerDevice.reports_a_read]pointer.Report = undefined;
    // the shortest reports there are, more than two reads give: a count across, and its end.
    // A read's events make one report fewer than it has room for, which is the levels' place
    const a_read = PointerDevice.reports_a_read - 1;
    const reports = 2 * a_read + 3;
    var events: [2 * reports]input.Event = undefined;
    for (0..reports) |i| {
        events[2 * i] = at(i, input.EV_REL, input.REL_X, @intCast(i + 1));
        events[2 * i + 1] = at(i, input.EV_SYN, input.SYN_REPORT, 0);
    }
    try send(fds[1], &events);
    var read: usize = 0;
    for ([_]usize{ a_read, a_read, 3 }) |want| {
        const got = try reportsOf(device.read(&out));
        try testing.expectEqual(want, got.len);
        for (got) |report| {
            try testing.expectEqual(pointer.Report{ .at_ns = read * std.time.ns_per_us, .dx = @intCast(read + 1) }, report);
            read += 1;
        }
    }
    try testing.expectEqual(PointerDevice.Read.nothing, device.read(&out));
}

test "a descriptor whose far end has closed is the device gone: what was written is read first, then what was held is released and the descriptor given up" {
    const fds = try pair();
    var device: PointerDevice = .{ .fd = fds[0] };
    var out: [PointerDevice.reports_a_read]pointer.Report = undefined;
    try send(fds[1], &.{
        at(5, input.EV_KEY, input.BTN_MIDDLE, 1),
        at(5, input.EV_KEY, input.BTN_RIGHT, 1),
        at(5, input.EV_SYN, input.SYN_REPORT, 0),
        // a report half written when the device went
        at(6, input.EV_REL, input.REL_Y, 40),
    });
    os.sys.close(fds[1]);
    try testing.expectEqualSlices(pointer.Report, &.{
        .{ .at_ns = 5_000, .changed = .{ .secondary = true, .middle = true }, .held = .{ .secondary = true, .middle = true } },
    }, try reportsOf(device.read(&out)));

    const before = os.sys.monotonicNs();
    const released = try goneWith(&device, fds[0], device.read(&out));
    const after = os.sys.monotonicNs();
    // one report: both buttons up, none of the motion whose report never ended, at the
    // program's time
    try testing.expectEqual(@as(usize, 1), released.len);
    try testing.expect(released[0].at_ns >= before and released[0].at_ns <= after);
    try testing.expectEqual(pointer.Report{ .at_ns = released[0].at_ns, .changed = .{ .secondary = true, .middle = true }, .held = .{} }, released[0]);
}

test "a far end closed with nothing held is gone with nothing to release" {
    const fds = try pair();
    var device: PointerDevice = .{ .fd = fds[0] };
    var out: [PointerDevice.reports_a_read]pointer.Report = undefined;
    try send(fds[1], &.{
        at(5, input.EV_KEY, input.BTN_LEFT, 1),
        at(5, input.EV_SYN, input.SYN_REPORT, 0),
        at(9, input.EV_KEY, input.BTN_LEFT, 0),
        at(9, input.EV_SYN, input.SYN_REPORT, 0),
    });
    os.sys.close(fds[1]);
    try testing.expectEqual(@as(usize, 2), (try reportsOf(device.read(&out))).len);
    try testing.expectEqual(@as(usize, 0), (try goneWith(&device, fds[0], device.read(&out))).len);
}

test "after a loss, a descriptor that does not say its levels is the device gone: the read's reports, then the release" {
    const fds = try pair();
    defer os.sys.close(fds[1]);
    var device: PointerDevice = .{ .fd = fds[0] };
    var out: [PointerDevice.reports_a_read]pointer.Report = undefined;
    // a socket is no input node: it refuses the levels' call
    try testing.expectEqual(@as(?input.Keys, null), input.keyLevels(fds[0]));
    try send(fds[1], &.{
        at(20, input.EV_KEY, input.BTN_LEFT, 1),
        at(20, input.EV_REL, input.REL_X, 4),
        at(20, input.EV_SYN, input.SYN_REPORT, 0),
        at(30, input.EV_REL, input.REL_X, 100),
        at(31, input.EV_SYN, input.SYN_DROPPED, 0),
        at(32, input.EV_REL, input.REL_X, 9),
        at(32, input.EV_SYN, input.SYN_REPORT, 0),
        // after the loss's end: a report of the read, taken before the levels are asked for
        at(40, input.EV_REL, input.REL_X, 1),
        at(40, input.EV_SYN, input.SYN_REPORT, 0),
    });
    // the read took fewer events than it has room for, so none is queued: the levels are
    // asked for with it
    const before = os.sys.monotonicNs();
    const reports = try goneWith(&device, fds[0], device.read(&out));
    const after = os.sys.monotonicNs();
    try testing.expectEqual(@as(usize, 3), reports.len);
    try testing.expectEqual(pointer.Report{ .at_ns = 20_000, .dx = 4, .changed = .{ .primary = true }, .held = .{ .primary = true } }, reports[0]);
    try testing.expectEqual(pointer.Report{ .at_ns = 40_000, .dx = 1, .held = .{ .primary = true } }, reports[1]);
    try testing.expect(reports[2].at_ns >= before and reports[2].at_ns <= after);
    try testing.expectEqual(pointer.Report{ .at_ns = reports[2].at_ns, .changed = .{ .primary = true }, .held = .{} }, reports[2]);
}

/// A loss and then the shortest reports there are, as many events as one read takes: the
/// loss, its end, and 31 motions of 1.
fn lossFillingARead() [64]input.Event {
    var events: [64]input.Event = undefined;
    events[0] = at(0, input.EV_SYN, input.SYN_DROPPED, 0);
    events[1] = at(0, input.EV_SYN, input.SYN_REPORT, 0);
    for (1..32) |i| {
        events[2 * i] = at(i, input.EV_REL, input.REL_X, 1);
        events[2 * i + 1] = at(i, input.EV_SYN, input.SYN_REPORT, 0);
    }
    return events;
}

test "after a loss in a read that took all it has room for, the levels wait for what is still queued: a press and its release queued behind it are both told" {
    const fds = try pair();
    defer os.sys.close(fds[1]);
    var device: PointerDevice = .{ .fd = fds[0] };
    var out: [PointerDevice.reports_a_read]pointer.Report = undefined;
    try send(fds[1], &lossFillingARead());
    try send(fds[1], &.{
        at(50, input.EV_KEY, input.BTN_LEFT, 1),
        at(50, input.EV_SYN, input.SYN_REPORT, 0),
        at(51, input.EV_KEY, input.BTN_LEFT, 0),
        at(51, input.EV_SYN, input.SYN_REPORT, 0),
    });
    // the first read is full: its reports, and the levels not asked for, or the socket,
    // which does not say them, would be the device gone
    try testing.expectEqual(@as(usize, 31), (try reportsOf(device.read(&out))).len);
    try testing.expect(device.levels_owed);
    // the second leaves nothing queued: the press and the release as they were written, and
    // then the levels asked for
    const reports = try goneWith(&device, fds[0], device.read(&out));
    try testing.expectEqual(@as(usize, 2), reports.len);
    try testing.expectEqual(pointer.Report{ .at_ns = 50_000, .changed = .{ .primary = true }, .held = .{ .primary = true } }, reports[0]);
    try testing.expectEqual(pointer.Report{ .at_ns = 51_000, .changed = .{ .primary = true }, .held = .{} }, reports[1]);
}

test "after a loss in a read that took all it has room for and left nothing, the levels are asked for by the read that finds nothing waiting" {
    const fds = try pair();
    defer os.sys.close(fds[1]);
    var device: PointerDevice = .{ .fd = fds[0] };
    var out: [PointerDevice.reports_a_read]pointer.Report = undefined;
    try send(fds[1], &lossFillingARead());
    try testing.expectEqual(@as(usize, 31), (try reportsOf(device.read(&out))).len);
    try testing.expectEqual(@as(usize, 0), (try goneWith(&device, fds[0], device.read(&out))).len);
}
