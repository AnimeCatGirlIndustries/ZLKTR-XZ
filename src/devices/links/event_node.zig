//! A device's event node, owned: its descriptor taken once the node is open, its clock set,
//! and read a batch of events at a time through the decoder of what the device is. The one
//! way the program reaches an input device of the kernel's.
//!
//! The node's open and the close of a device that went are not here: both wait in the
//! kernel, in the thread that makes them. The first open of a USB device's node sleeps
//! 50 ms in the kernel's HID driver, after waking the device if it was suspended, whatever
//! the open's flags (drivers/hid/usbhid/hid-core.c, `usbhid_open`, reached from the event
//! driver's open through `input_open_device` and `hidinput_open`). The close of a node's
//! last descriptor waits for every reader of the device's list of openers to be done
//! (drivers/input/evdev.c, `evdev_release` to `evdev_detach_client`, `synchronize_rcu`).
//! Its owner has both made where the wait holds nothing up, on a ring's worker
//! (`os.uring.openAside`, `os.uring.closeAside`): it gives the descriptor here once the
//! node is open (`adopt`), and is given it back when the device has gone (`Read.gone`) or
//! would not be taken.
//!
//! What a device's events mean is its kind's, a file each (`pointer.zig`, `touch.zig`,
//! `keyboard.zig`), pure, which has `Report`, what one report of the kernel's comes to, and a
//! `Decoder` with:
//!
//!   Levels                    how the device stands, as read from its node
//!   axes                      the absolute axes that are part of it, by their codes
//!   levelsOf(keys, values)    the levels, of the node's keys and of those axes in order
//!   start(levels)             a decoder for a node just opened, standing so
//!   feed(event) ?Report       one event; at a SYN_REPORT a report, or nothing
//!   dropped()                 events were lost: what the report being read held is let go
//!   levels(levels, at_ns) ?Report
//!                             how the device stands after a loss: a report of what differs,
//!                             asked again until nothing does
//!   levels_most               the most reports that gives
//!
//! Bounds: taking a descriptor is two calls on it and one an axis. A read is one read of the
//! node, of at most `events_a_read` events into a buffer on its stack, and gives at most
//! `Device.reports_a_read` reports; after a loss, one call more for the keys and one an axis.
//! None of these waits, and nothing is allocated.
const std = @import("std");
const os = @import("os");

const input = os.input;

/// The events read at a time: what one read takes off the node. The kernel queues more for
/// a reader before it drops: eight reports of the most events the device says a report of
/// its has, and no fewer than 64, rounded up to a power of two (drivers/input/evdev.c,
/// `evdev_compute_buffer_size`). A read can leave events queued, and the node then stays
/// readable.
pub const events_a_read = 64;

/// A device of `kind`, one of those files.
pub fn Device(comptime kind: type) type {
    return struct {
        const Self = @This();
        const Decoder = kind.Decoder;
        pub const Report = kind.Report;

        /// The most reports one read gives: one an event, and the levels' after them.
        pub const reports_a_read = events_a_read + Decoder.levels_most;

        /// The node's descriptor while it is open.
        fd: ?i32 = null,
        decoder: Decoder = .{},
        /// Events are passed over, up to the SYN_REPORT that ends a loss.
        passing: bool = false,
        /// A loss has ended in what was read, and the device's levels have not been read
        /// since: they are, once a read has left the node with no event queued.
        levels_owed: bool = false,

        /// What one read gave.
        pub const Read = union(enum) {
            /// The reports the events read made, in order: none when they ended no report.
            reports: []const Report,
            /// Nothing was waiting.
            nothing,
            /// The device went.
            gone: Gone,
        };

        /// A device that went: the reports the read made before it did, and its descriptor,
        /// the device's no longer and the caller's to close. What it held is let go with it
        /// and is no report: a button that comes up, or a finger, is a hand's.
        pub const Gone = struct { reports: []const Report, fd: i32 };

        /// Take `fd`, a node just opened read-only and never to wait at a read
        /// (`os.input.open_flags`), by a device that is not open: its clock is set to the
        /// monotonic clock, so that a report's time is on the clock the program reads, and
        /// its levels are read once, as what the decoder starts from. Whether the device is
        /// open: a node that will not take the clock or does not say its levels is not
        /// taken, and stays the caller's to close.
        pub fn adopt(self: *Self, fd: i32) bool {
            std.debug.assert(self.fd == null);
            const levels = (if (input.setMonotonic(fd)) levelsAt(fd) else null) orelse return false;
            self.* = .{ .fd = fd, .decoder = .start(levels) };
            return true;
        }

        /// The device closed here, in the thread that calls, which may wait for it: for an
        /// owner that has stopped. Nothing is told of what was held.
        pub fn close(self: *Self) void {
            const fd = self.fd orelse return;
            os.sys.close(fd);
            self.* = .{};
        }

        /// One read of the node of a device that is open: its events through the decoder,
        /// the reports written to `out`.
        ///
        /// When a loss has ended in what was read, the levels are read from the node once a
        /// read has left no event queued there: one that gave fewer events than it has room
        /// for, or found nothing waiting. What differs from what was last told is then told
        /// last, at the program's time. The kernel's call for the keys'
        /// levels takes the key events still queued with it (drivers/input/evdev.c,
        /// `evdev_handle_get_val`): made with events queued, as it would be after the first
        /// read of a loss, which leaves as many queued as it took or more, it would take a
        /// button's press and its release from the queue and give levels that say nothing of
        /// either. Read with the queue empty, the levels are newer than every event read,
        /// and the call takes only what came between the read and itself, which the levels
        /// carry. Its owner reads again while `levels_owed` stands though the node says
        /// nothing is readable: the last read of a wake can be one that took all it has room
        /// for and left nothing.
        ///
        /// An error of the read other than that nothing waits or that it was interrupted, a
        /// read that gives no bytes, and a node that will not say its levels, is the device
        /// gone. A read of no bytes is a descriptor at its end, which stays readable: the
        /// kernel's event node never gives one, and answers a read with nothing waiting by
        /// that error (drivers/input/evdev.c, `evdev_read`).
        pub fn read(self: *Self, out: *[reports_a_read]Report) Read {
            const fd = self.fd.?;
            var events: [events_a_read]input.Event = undefined;
            switch (os.sys.read(fd, std.mem.sliceAsBytes(&events))) {
                .bytes => |got| {
                    if (got.len == 0) return self.went(&.{});
                    // the kernel gives whole events; a part of one is no event
                    const read_events = events[0 .. got.len / @sizeOf(input.Event)];
                    const n = self.take(read_events, out);
                    // a read that filled its room may have left events queued: the levels wait
                    if (!self.levels_owed or read_events.len == events.len) return .{ .reports = out[0..n] };
                    return self.readLevels(out, n) orelse .{ .reports = out[0..n] };
                },
                .err => |e| switch (e) {
                    .AGAIN => return if (self.levels_owed) self.readLevels(out, 0) orelse .nothing else .nothing,
                    .INTR => return .nothing,
                    else => return self.went(&.{}),
                },
            }
        }

        /// The events of one read, in order: their reports written to `out`, at most one an
        /// event, and how many they are.
        ///
        /// At `SYN_DROPPED` the kernel has dropped events: what the report being read held
        /// so far is let go, and the events up to and including the next SYN_REPORT are
        /// passed over, as the kernel's documentation says to. What was lost is gone and is
        /// not made up, but for the device's levels, which are owed from there.
        ///
        /// They are read once every event queued has been taken, in this read and the reads
        /// after it, and not where the loss ended. Read where the loss ended, they would be
        /// followed by events older than they are: a button down in those and up by the
        /// levels would be left held. An event after the loss's end is a true event, and the
        /// levels then tell what differs at the end.
        fn take(self: *Self, events: []const input.Event, out: []Report) usize {
            var n: usize = 0;
            for (events) |e| {
                if (e.type == input.EV_SYN and e.code == input.SYN_DROPPED) {
                    self.decoder.dropped();
                    self.passing = true;
                } else if (self.passing) {
                    if (e.type != input.EV_SYN or e.code != input.SYN_REPORT) continue;
                    self.passing = false;
                    self.levels_owed = true;
                } else if (self.decoder.feed(e)) |report| {
                    out[n] = report;
                    n += 1;
                }
            }
            return n;
        }

        /// The levels owed, read after `n` reports of this read: what differs from what was
        /// last told as reports more, or null when nothing does. A node that will not say
        /// them is the device gone.
        fn readLevels(self: *Self, out: *[reports_a_read]Report, n: usize) ?Read {
            const levels = levelsAt(self.fd.?) orelse return self.went(out[0..n]);
            self.levels_owed = false;
            const told = self.differing(levels, os.sys.monotonicNs(), out[n..]);
            return if (told == 0) null else .{ .reports = out[0 .. n + told] };
        }

        /// Everything that differs by the levels read at `now_ns`, into `out`, which has room
        /// for `Decoder.levels_most`; how many.
        fn differing(self: *Self, levels: Decoder.Levels, now_ns: u64, out: []Report) usize {
            var n: usize = 0;
            while (self.decoder.levels(levels, now_ns)) |report| : (n += 1) out[n] = report;
            return n;
        }

        /// A node's levels as it stands: its keys', then each of the decoder's axes, which
        /// takes nothing off the queue. Null when the node refuses one.
        fn levelsAt(fd: i32) ?Decoder.Levels {
            const keys = input.keyLevels(fd) orelse return null;
            var values: [Decoder.axes.len]i32 = undefined;
            for (&values, Decoder.axes) |*value, axis| value.* = input.axisLevel(fd, axis) orelse return null;
            return Decoder.levelsOf(&keys, &values);
        }

        /// The device has gone, with `reports` made of this read: its descriptor is given
        /// up, and what was held goes with it.
        fn went(self: *Self, reports: []const Report) Read {
            const fd = self.fd.?;
            self.* = .{};
            return .{ .gone = .{ .reports = reports, .fd = fd } };
        }
    };
}

const testing = std.testing;
const pointer = @import("pointer.zig");
const Pointer = Device(pointer);

/// An event at `us` microseconds of the node's clock.
fn at(us: usize, t: u16, c: u16, v: i32) input.Event {
    return .{ .sec = us / std.time.us_per_s, .usec = us % std.time.us_per_s, .type = t, .code = c, .value = v };
}

const syn = at(0, input.EV_SYN, input.SYN_REPORT, 0);
const dropped = at(0, input.EV_SYN, input.SYN_DROPPED, 0);

test "after SYN_DROPPED the events to the next SYN_REPORT are passed over with what the report held before it, and the levels are owed" {
    var d: Pointer = .{};
    var out: [16]pointer.Report = undefined;
    try testing.expectEqual(@as(usize, 1), d.take(&.{ at(0, input.EV_KEY, input.BTN_LEFT, 1), syn }, &out));
    try testing.expect(!d.levels_owed);
    try testing.expectEqual(@as(usize, 0), d.take(&.{
        at(0, input.EV_REL, input.REL_X, 100),
        dropped,
        at(0, input.EV_REL, input.REL_X, 9),
        at(0, input.EV_REL, input.REL_WHEEL, 1),
        at(0, input.EV_KEY, input.BTN_LEFT, 0),
        at(0, input.EV_KEY, input.BTN_RIGHT, 1),
        syn,
    }, &out));
    try testing.expect(d.levels_owed);
    // the next report is of its own events alone: no motion of before the loss is in it, and
    // the buttons stand as they were told until levels are given
    d.levels_owed = false;
    try testing.expectEqual(@as(usize, 1), d.take(&.{ at(0, input.EV_REL, input.REL_X, 1), syn }, &out));
    try testing.expectEqual(pointer.Report{ .at_ns = 0, .dx = 1, .held = .{ .primary = true } }, out[0]);
    try testing.expect(!d.levels_owed);
    // a second loss before the first has ended is the one loss, and a read that ends inside
    // one owes the levels in the read the loss ends in
    try testing.expectEqual(@as(usize, 0), d.take(&.{ dropped, at(0, input.EV_REL, input.REL_Y, 3), dropped, at(0, input.EV_REL, input.REL_Y, 3) }, &out));
    try testing.expect(!d.levels_owed);
    try testing.expectEqual(@as(usize, 0), d.take(&.{ at(0, input.EV_KEY, input.BTN_LEFT, 0), syn, syn }, &out));
    try testing.expect(d.levels_owed);
    try testing.expectEqual(@as(?pointer.Report, null), d.decoder.levels(.{ .primary = true }, 8_000));
}

test "every key that differs after a loss is told by the one reading of the levels" {
    const keyboard = @import("keyboard.zig");
    const Keyboard = Device(keyboard);
    var d: Keyboard = .{};
    var out: [Keyboard.reports_a_read]keyboard.Report = undefined;
    const p = 25;
    const l = 38;
    const up_arrow = 103;
    try testing.expectEqual(@as(usize, 1), d.take(&.{ at(1, input.EV_KEY, p, 1), syn }, &out));
    try testing.expectEqual(@as(usize, 0), d.take(&.{ dropped, syn }, &out));
    try testing.expect(d.levels_owed);
    var has: input.Keys = .empty;
    has.set(l);
    has.set(up_arrow);
    try testing.expectEqual(@as(usize, 3), d.differing(keyboard.Decoder.levelsOf(&has, &.{}), 9, &out));
    try testing.expectEqual(keyboard.Report{ .at_ns = 9, .key = .p, .down = false }, out[0]);
    for (out[1..3]) |report| try testing.expect(report.down and (report.key == .l or report.key == .up));
    try testing.expect(out[1].key != out[2].key);
}

test "the events after a loss's end are all taken before the levels are read: a button down in them and up by the levels is a press and a release" {
    var d: Pointer = .{};
    var out: [16]pointer.Report = undefined;
    try testing.expectEqual(@as(usize, 1), d.take(&.{
        dropped,
        at(4, input.EV_REL, input.REL_X, 40),
        at(4, input.EV_SYN, input.SYN_REPORT, 0),
        at(5, input.EV_KEY, input.BTN_LEFT, 1),
        at(5, input.EV_REL, input.REL_Y, 2),
        at(5, input.EV_SYN, input.SYN_REPORT, 0),
    }, &out));
    try testing.expect(d.levels_owed);
    try testing.expectEqual(pointer.Report{ .at_ns = 5_000, .dy = 2, .changed = .{ .primary = true }, .held = .{ .primary = true } }, out[0]);
    try testing.expectEqual(pointer.Report{ .at_ns = 6_000, .changed = .{ .primary = true }, .held = .{} }, d.decoder.levels(.{}, 6_000).?);
    // so the next press is a change
    try testing.expectEqual(@as(usize, 1), d.take(&.{ at(7, input.EV_KEY, input.BTN_LEFT, 1), at(7, input.EV_SYN, input.SYN_REPORT, 0) }, &out));
    try testing.expectEqual(pointer.Report{ .at_ns = 7_000, .changed = .{ .primary = true }, .held = .{ .primary = true } }, out[0]);
}

test "a button held before a loss, released inside it and pressed again in the read is told as held throughout" {
    var d: Pointer = .{};
    var out: [16]pointer.Report = undefined;
    const press = at(0, input.EV_KEY, input.BTN_LEFT, 1);
    try testing.expectEqual(@as(usize, 1), d.take(&.{ press, syn }, &out));
    // the release is lost; the press after the loss's end says the level already told
    try testing.expectEqual(@as(usize, 0), d.take(&.{ dropped, syn, press, syn }, &out));
    try testing.expectEqual(@as(?pointer.Report, null), d.decoder.levels(.{ .primary = true }, 1_000));
    // and the next release is a change
    try testing.expectEqual(@as(usize, 1), d.take(&.{ at(0, input.EV_KEY, input.BTN_LEFT, 0), syn }, &out));
    try testing.expectEqual(pointer.Report{ .at_ns = 0, .changed = .{ .primary = true }, .held = .{} }, out[0]);
}
