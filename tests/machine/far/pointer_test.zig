//! The pointer's reader against the kernel's own HID and event drivers, with the emulator's
//! USB pointing device plugged, moved and pulled by the test runner. No controls thread
//! runs: the cases find the pointer's node themselves, open it and read it with a reader of
//! their own. The thread that finds, opens and reads one in the program is the controls
//! thread, whose cases are in controls_test.zig. Each thing asked of the runner is waited
//! for in the machine's time while the runner acts in the host's, so the cases ask for as
//! little as shows each thing once.
//!
//! What the kernel writes of the device here, read beside the reader by the first case
//! (kernel 01f713c15a6d, emulator v20270101-1, QEMU 10.2.1's `usb-mouse`):
//!   - a motion as `REL_X` and `REL_Y` with the signs it was sent with, X counting up to the
//!     right and Y counting up downwards, no more than 127 a way in one report: a motion of
//!     300 across and 200 up is three reports, (127, -127), (127, -73) and (46, 0);
//!   - a button as `MSC_SCAN` with its HID usage, then `BTN_LEFT`, `BTN_RIGHT` or
//!     `BTN_MIDDLE`, one report at its press and one at its release;
//!   - a notch of the wheel as `REL_WHEEL` 1 then `REL_WHEEL_HI_RES` 120 for a turn away
//!     from the hand, and -1 then -120 for a turn towards it: the sign the decoder turns;
//!   - a motion and a button's press asked as one change (`far.pointer.press`) as one
//!     report: the button's `MSC_SCAN` and code, then `REL_X` and `REL_Y`, before one
//!     `SYN_REPORT`;
//!   - at a pull, the node gone and a read of it refused.
const std = @import("std");
const os = @import("os");
const deck = @import("deck");
const far = @import("far");

const testing = std.testing;
const input = os.input;
const pointer = deck.links.pointer;
const PointerDevice = deck.links.PointerDevice;

/// How long a report is waited for.
const read_within_ms = 5_000;

/// A report's time is on the monotonic clock: not before the clock read before what made
/// it was asked for, and not after the clock read once it was read. A stamp of the kernel's
/// is whole microseconds, so the time before is taken in whole microseconds too.
fn expectStamped(before_ns: u64, report: pointer.Report) !void {
    const after_ns = os.sys.monotonicNs();
    const from_ns = before_ns - before_ns % std.time.ns_per_us;
    if (report.at_ns >= from_ns and report.at_ns <= after_ns) return;
    std.debug.print("a report at {d} ns, read between {d} and {d} ns of the monotonic clock\n", .{ report.at_ns, before_ns, after_ns });
    return error.TestUnexpectedResult;
}

/// The runner's pointing device as a case has it: in or out, its node's number while it is
/// in, and the reader on it with its reports one at a time.
const Plugged = struct {
    in: bool = false,
    node: u32 = 0,
    device: PointerDevice = .{},
    buf: [PointerDevice.reports_a_read]pointer.Report = undefined,
    pending: []const pointer.Report = &.{},

    /// No pointer is in, a case's start: none of the kernel's event nodes is one. Waited
    /// for, since a case that failed leaves its pointer pulled and not yet let go.
    fn begin() !Plugged {
        _ = try far.pointer.awaitFound(0);
        return .{};
    }

    /// A pointer plugged in and found as the kernel's one pointer.
    fn plug(self: *Plugged) !void {
        far.pointer.plug();
        self.in = true;
        self.node = try far.pointer.awaitFound(1);
    }

    /// The pointer's node opened and given the reader, which takes it with `held` held and
    /// nothing told. The node's entry in the kernel's list is made a moment before its file
    /// in /dev (drivers/base/core.c, `device_add`), so the open is waited for.
    fn open(self: *Plugged, held: pointer.Buttons) !void {
        const wait: far.Wait = .within(read_within_ms);
        while (true) {
            if (input.open(self.node)) |fd| {
                try testing.expect(self.device.adopt(fd));
                try testing.expectEqual(pointer.Decoder.start(held), self.device.decoder);
                return;
            }
            try wait.again(1);
        }
    }

    /// The reader's next report, waited for.
    fn next(self: *Plugged) !pointer.Report {
        const wait: far.Wait = .within(read_within_ms);
        while (self.pending.len == 0) switch (self.device.read(&self.buf)) {
            .reports => |got| self.pending = got,
            .nothing => try wait.again(1),
            .gone => return error.TestUnexpectedResult,
        };
        defer self.pending = self.pending[1..];
        return self.pending[0];
    }

    /// The pointer pulled and the kernel's node for it gone.
    fn pull(self: *Plugged) !void {
        far.pointer.pull();
        self.in = false;
        _ = try far.pointer.awaitFound(0);
    }

    /// The reader read until it says the device is gone: every report of those reads, into
    /// `out`. The reader has given the descriptor up by then, and it is closed here.
    fn readToGone(self: *Plugged, out: *[PointerDevice.reports_a_read]pointer.Report) ![]const pointer.Report {
        try testing.expectEqual(@as(usize, 0), self.pending.len);
        var n: usize = 0;
        const wait: far.Wait = .within(read_within_ms);
        while (true) {
            const got, const gone = switch (self.device.read(&self.buf)) {
                .nothing => {
                    try wait.again(1);
                    continue;
                },
                .reports => |reports| .{ reports, false },
                .gone => |gone| gone: {
                    try testing.expectEqual(@as(?i32, null), self.device.fd);
                    os.sys.close(gone.fd);
                    break :gone .{ gone.released, true };
                },
            };
            if (n + got.len > out.len) return error.TestUnexpectedResult;
            @memcpy(out[n..][0..got.len], got);
            n += got.len;
            if (gone) return out[0..n];
        }
    }

    /// A case's end, passed or failed: the reader closed, and a pointer still in pulled.
    fn end(self: *Plugged) void {
        self.device.close();
        if (self.in) far.pointer.pull();
    }
};

/// An event as the kernel wrote it, less its time.
const Written = struct { type: u16, code: u16, value: i32 };

// linux/input-event-codes.h: a value that is neither a key's nor an axis's, and its code for
// the scan code of the key that follows, which for a HID device is the usage
const ev_msc = 0x04;
const msc_scan = 0x04;

/// The HID usage of a button: the button page, and the button's number from 1.
fn buttonUsage(number: u16) i32 {
    return 0x9_0000 | @as(i32, number);
}

/// A node read as the kernel writes it, beside the reader: an open of its own, which the
/// kernel queues for apart from the reader's.
const Node = struct {
    fd: i32,

    /// Waited for, as the reader's open is.
    fn open(n: u32) !Node {
        const wait: far.Wait = .within(read_within_ms);
        while (true) {
            if (input.open(n)) |fd| return .{ .fd = fd };
            try wait.again(1);
        }
    }

    /// One read of one event, or the kernel's refusal.
    fn read(self: Node) union(enum) { event: input.Event, err: std.os.linux.E } {
        var event: [1]input.Event = undefined;
        return switch (os.sys.read(self.fd, std.mem.sliceAsBytes(&event))) {
            .bytes => |got| if (got.len == @sizeOf(input.Event)) .{ .event = event[0] } else .{ .err = .IO },
            .err => |e| .{ .err = e },
        };
    }

    /// The node's next report: its events before the `SYN_REPORT`, waited for.
    fn report(self: Node, out: *[8]Written) ![]const Written {
        var n: usize = 0;
        const wait: far.Wait = .within(read_within_ms);
        while (true) switch (self.read()) {
            .event => |event| {
                if (event.type == input.EV_SYN and event.code == input.SYN_REPORT) return out[0..n];
                if (n == out.len) return error.TestUnexpectedResult;
                out[n] = .{ .type = event.type, .code = event.code, .value = event.value };
                n += 1;
            },
            .err => |e| if (e == .AGAIN) try wait.again(1) else return error.TestUnexpectedResult,
        };
    }

    /// The device has gone: a read is refused as of no device, waited for.
    fn refused(self: Node) !void {
        const wait: far.Wait = .within(read_within_ms);
        while (true) switch (self.read()) {
            .event => return error.TestUnexpectedResult,
            .err => |e| {
                if (e == .NODEV) return;
                try testing.expectEqual(std.os.linux.E.AGAIN, e);
                try wait.again(1);
            },
        };
    }
};

test "a pointer plugged is the kernel's one pointer and opens with nothing held; a motion, each button, a notch each way and a motion with a button's press are the kernel's events and the reader's reports, on the monotonic clock; pulled, it is gone with nothing to release" {
    // before a plug no event node is a pointer: the touch controller's has no relative axis
    var plugged: Plugged = try .begin();
    defer plugged.end();
    try plugged.plug();
    try plugged.open(.{});
    const node: Node = try .open(plugged.node);
    defer os.sys.close(node.fd);
    var written: [8]Written = undefined;

    // a motion the device reports at once: the two axes as they were sent
    var before = os.sys.monotonicNs();
    far.pointer.move(7, -3);
    try testing.expectEqualSlices(Written, &.{
        .{ .type = input.EV_REL, .code = input.REL_X, .value = 7 },
        .{ .type = input.EV_REL, .code = input.REL_Y, .value = -3 },
    }, try node.report(&written));
    const moved = try plugged.next();
    try expectStamped(before, moved);
    try testing.expectEqual(pointer.Report{ .at_ns = moved.at_ns, .dx = 7, .dy = -3 }, moved);

    // one longer than a report carries: 127 a way at a time, and the sums are the motion
    before = os.sys.monotonicNs();
    far.pointer.move(300, -200);
    for ([_][2]i32{ .{ 127, -127 }, .{ 127, -73 }, .{ 46, 0 } }) |part| {
        // an axis that did not move is not written
        const axes = [_]Written{
            .{ .type = input.EV_REL, .code = input.REL_X, .value = part[0] },
            .{ .type = input.EV_REL, .code = input.REL_Y, .value = part[1] },
        };
        try testing.expectEqualSlices(Written, axes[0..if (part[1] == 0) 1 else 2], try node.report(&written));
        const report = try plugged.next();
        try expectStamped(before, report);
        try testing.expectEqual(pointer.Report{ .at_ns = report.at_ns, .dx = part[0], .dy = part[1] }, report);
    }

    // each button down, then up: its usage and then its code; that button changed, held and
    // then not, and nothing else in the report, so no motion was left over
    const buttons = [_]struct { far.pointer.Button, u16, u16, pointer.Buttons }{
        .{ .primary, 1, input.BTN_LEFT, .{ .primary = true } },
        .{ .secondary, 2, input.BTN_RIGHT, .{ .secondary = true } },
        .{ .middle, 3, input.BTN_MIDDLE, .{ .middle = true } },
    };
    for (buttons) |button| for ([_]bool{ true, false }) |down| {
        before = os.sys.monotonicNs();
        far.pointer.button(button[0], down);
        try testing.expectEqualSlices(Written, &.{
            .{ .type = ev_msc, .code = msc_scan, .value = buttonUsage(button[1]) },
            .{ .type = input.EV_KEY, .code = button[2], .value = @intFromBool(down) },
        }, try node.report(&written));
        const report = try plugged.next();
        try expectStamped(before, report);
        try testing.expectEqual(pointer.Report{ .at_ns = report.at_ns, .changed = button[3], .held = if (down) button[3] else .{} }, report);
    };

    // a notch of the wheel and its 120ths. Away from the hand the kernel counts up, which is
    // towards a list's start, -1; towards the hand it counts down, towards the list's end, 1
    for ([_]struct { far.pointer.Turn, i32 }{ .{ .away, 1 }, .{ .towards, -1 } }) |notch| {
        before = os.sys.monotonicNs();
        far.pointer.wheel(notch[0]);
        try testing.expectEqualSlices(Written, &.{
            .{ .type = input.EV_REL, .code = input.REL_WHEEL, .value = notch[1] },
            .{ .type = input.EV_REL, .code = input.REL_WHEEL_HI_RES, .value = 120 * notch[1] },
        }, try node.report(&written));
        const turned = try plugged.next();
        try expectStamped(before, turned);
        try testing.expectEqual(pointer.Report{ .at_ns = turned.at_ns, .wheel = -notch[1] }, turned);
    }

    // a motion and a button's press asked as one change: one report of the kernel's, the
    // button and the two axes before its one end, and one report of the reader's with both
    before = os.sys.monotonicNs();
    far.pointer.press(.primary, 7, -3);
    try testing.expectEqualSlices(Written, &.{
        .{ .type = ev_msc, .code = msc_scan, .value = buttonUsage(1) },
        .{ .type = input.EV_KEY, .code = input.BTN_LEFT, .value = 1 },
        .{ .type = input.EV_REL, .code = input.REL_X, .value = 7 },
        .{ .type = input.EV_REL, .code = input.REL_Y, .value = -3 },
    }, try node.report(&written));
    const pressed = try plugged.next();
    try expectStamped(before, pressed);
    try testing.expectEqual(pointer.Report{ .at_ns = pressed.at_ns, .dx = 7, .dy = -3, .changed = .{ .primary = true }, .held = .{ .primary = true } }, pressed);
    far.pointer.button(.primary, false);
    try testing.expectEqualSlices(Written, &.{
        .{ .type = ev_msc, .code = msc_scan, .value = buttonUsage(1) },
        .{ .type = input.EV_KEY, .code = input.BTN_LEFT, .value = 0 },
    }, try node.report(&written));
    const let_go = try plugged.next();
    try testing.expectEqual(pointer.Report{ .at_ns = let_go.at_ns, .changed = .{ .primary = true }, .held = .{} }, let_go);

    // pulled with nothing held: the kernel refuses a read of the node; the reader says gone,
    // with nothing to release, and gives its descriptor up
    try plugged.pull();
    try node.refused();
    var released: [PointerDevice.reports_a_read]pointer.Report = undefined;
    try testing.expectEqual(@as(usize, 0), (try plugged.readToGone(&released)).len);
    try testing.expectEqual(@as(?i32, null), plugged.device.fd);
}

test "a button held when the pointer is pulled is released as the device goes, once, and the descriptor given up; plugged again, a pointer is there again, opens and is read" {
    var plugged: Plugged = try .begin();
    defer plugged.end();
    try plugged.plug();
    try plugged.open(.{});
    far.pointer.button(.primary, true);
    const down = try plugged.next();
    try testing.expectEqual(pointer.Report{ .at_ns = down.at_ns, .changed = .{ .primary = true }, .held = .{ .primary = true } }, down);

    // the release is told once: by the read that says the device is gone, at the program's
    // time; or, when a read falls between the kernel's own release of the button and the
    // end of its node, as the kernel's report, and then the read that says gone has none
    const before = os.sys.monotonicNs();
    try plugged.pull();
    var released: [PointerDevice.reports_a_read]pointer.Report = undefined;
    const reports = try plugged.readToGone(&released);
    try testing.expectEqual(@as(usize, 1), reports.len);
    try expectStamped(before, reports[0]);
    try testing.expectEqual(pointer.Report{ .at_ns = reports[0].at_ns, .changed = .{ .primary = true }, .held = .{} }, reports[0]);
    try testing.expectEqual(@as(?i32, null), plugged.device.fd);

    // plugged again: a new device to the kernel, its node's number the kernel's to give,
    // with nothing held; and a motion the other way on each axis
    try plugged.plug();
    try plugged.open(.{});
    far.pointer.move(-4, 9);
    const moved = try plugged.next();
    try testing.expectEqual(pointer.Report{ .at_ns = moved.at_ns, .dx = -4, .dy = 9 }, moved);
    try plugged.pull();
    try testing.expectEqual(@as(usize, 0), (try plugged.readToGone(&released)).len);
}

test "a button held when the reader takes the node is not told as a press: a motion says it held and not changed, and its release is the button changed" {
    var plugged: Plugged = try .begin();
    defer plugged.end();
    try plugged.plug();
    // the node open beside the reader first, so that the kernel reads the device and has the
    // button's level before the reader takes the node: the kernel asks a USB device for its
    // reports only while a node of it is open (drivers/hid/usbhid/hid-core.c, `usbhid_open`)
    const node: Node = try .open(plugged.node);
    defer os.sys.close(node.fd);
    var written: [8]Written = undefined;
    far.pointer.button(.primary, true);
    try testing.expectEqualSlices(Written, &.{
        .{ .type = ev_msc, .code = msc_scan, .value = buttonUsage(1) },
        .{ .type = input.EV_KEY, .code = input.BTN_LEFT, .value = 1 },
    }, try node.report(&written));

    try plugged.open(.{ .primary = true });
    far.pointer.move(5, 0);
    const moved = try plugged.next();
    try testing.expectEqual(pointer.Report{ .at_ns = moved.at_ns, .dx = 5, .held = .{ .primary = true } }, moved);
    far.pointer.button(.primary, false);
    const up = try plugged.next();
    try testing.expectEqual(pointer.Report{ .at_ns = up.at_ns, .changed = .{ .primary = true }, .held = .{} }, up);
    try plugged.pull();
    var released: [PointerDevice.reports_a_read]pointer.Report = undefined;
    try testing.expectEqual(@as(usize, 0), (try plugged.readToGone(&released)).len);
}
