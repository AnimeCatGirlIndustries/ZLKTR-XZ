//! A pointing device's event node, owned: its descriptor taken once the node is open, its
//! clock set, and read a batch of events at a time through the decoder. The one way the
//! program reaches a pointer.
//!
//! The node's open and the close of a device that went are not here: both wait in the
//! kernel, in the thread that makes them. The first open of a USB device's node sleeps
//! 50 ms in the kernel's HID driver, after waking the device if it was suspended, whatever
//! the open's flags (drivers/hid/usbhid/hid-core.c, `usbhid_open`, reached from the event
//! driver's open through `input_open_device` and `hidinput_open`). The close of a node's
//! last descriptor waits for every reader of the device's list of openers to be done
//! (drivers/input/evdev.c, `evdev_release` to `evdev_detach_client`, `synchronize_rcu`).
//! Its owner has both made where the wait holds nothing up, the controls thread on its
//! ring's worker (`os.uring.openAside`, `os.uring.closeAside`): it gives the descriptor
//! here once the node is open (`adopt`), and is given it back when the device has gone
//! (`Read.gone`) or would not be taken.
//!
//! Bounds: taking a descriptor is two calls on it. A read is one read of the node, of at
//! most `events_a_read` events into a buffer on its stack, and gives at most
//! `reports_a_read` reports; after a loss, one call more for the levels. None of these
//! waits, and nothing is allocated.
const std = @import("std");
const os = @import("os");
const pointer = @import("pointer.zig");

const PointerDevice = @This();

/// The node's descriptor while it is open.
fd: ?i32 = null,
decoder: pointer.Decoder = .{},
/// A loss has ended in what was read, and the buttons' levels have not been read since:
/// they are, once a read has left the node with no event queued.
levels_owed: bool = false,

/// The events read at a time: what one read takes off the node. The kernel queues more for
/// a reader before it drops: eight reports of the most events the device says a report of
/// its has, and no fewer than 64, rounded up to a power of two (drivers/input/evdev.c,
/// `evdev_compute_buffer_size`), which for a node with relative X and Y is 128 or more. So a
/// read can leave events queued, and the node then stays readable.
const events_a_read = 64;

/// The most reports one read gives: its events', and the levels' after them.
pub const reports_a_read = pointer.mostReports(events_a_read) + 1;

/// Take `fd`, a node just opened read-only and never to wait at a read (`os.input.open_flags`),
/// by a device that is not open: its clock is set to the monotonic clock, so that a report's
/// time is on the clock the program reads, and its buttons' levels are read once, as what
/// the decoder starts from. A button found held is not told (`pointer.Decoder.start`).
/// Whether the device is open: a node that will not take the clock or does not say its
/// levels is not taken, and stays the caller's to close.
pub fn adopt(self: *PointerDevice, fd: i32) bool {
    std.debug.assert(self.fd == null);
    const keys = (if (os.input.setMonotonic(fd)) os.input.keyLevels(fd) else null) orelse return false;
    self.* = .{ .fd = fd, .decoder = .start(pointer.held(&keys)) };
    return true;
}

/// The device closed here, in the thread that calls, which may wait for it: for an owner
/// that has stopped. Nothing is told of what was held.
pub fn close(self: *PointerDevice) void {
    const fd = self.fd orelse return;
    os.sys.close(fd);
    self.* = .{};
}

/// What one read gave.
pub const Read = union(enum) {
    /// The reports the events read made, in order: none when they ended no report.
    reports: []const pointer.Report,
    /// Nothing was waiting.
    nothing,
    /// The device went.
    gone: Gone,
};

/// A device that went: the reports made before it went, the last of them the release of
/// whatever was held, none when nothing was; and its descriptor, the device's no longer and
/// the caller's to close.
pub const Gone = struct {
    released: []const pointer.Report,
    fd: i32,
};

/// One read of the node of a device that is open: its events through the decoder, the
/// reports written to `out`.
///
/// When a loss has ended in what was read, the buttons' levels are read from the node once
/// a read has left no event queued there: one that gave fewer events than it has room for,
/// or found nothing waiting. The buttons that differ from what was last told are then a
/// report more, the last, at the program's time. The kernel's call for the levels takes
/// the button events still queued with it (drivers/input/evdev.c, `evdev_handle_get_val`):
/// made with events queued, as it would be after the first read of a loss, which leaves as
/// many queued as it took or more, it would take a button's press and its release from the
/// queue and give levels that say nothing of either. Read with the queue empty, the levels
/// are newer than every event read, and the call takes only what came between the read and
/// itself, which the levels carry. Its owner reads again while `levels_owed` stands though
/// the node says nothing is readable: the last read of a wake can be one that took all it
/// has room for and left nothing.
///
/// An error of the read other than that nothing waits or that it was interrupted, a read
/// that gives no bytes, and a node that will not say its levels, is the device gone. A read
/// of no bytes is a descriptor at its end, which stays readable: the kernel's event node
/// never gives one, and answers a read with nothing waiting by that error
/// (drivers/input/evdev.c, `evdev_read`).
pub fn read(self: *PointerDevice, out: *[reports_a_read]pointer.Report) Read {
    const fd = self.fd.?;
    var events: [events_a_read]os.input.Event = undefined;
    switch (os.sys.read(fd, std.mem.sliceAsBytes(&events))) {
        .bytes => |got| {
            if (got.len == 0) return self.went(out, 0);
            // the kernel gives whole events; a part of one is no event
            const read_events = events[0 .. got.len / @sizeOf(os.input.Event)];
            const taken = self.decoder.take(read_events, out);
            self.levels_owed = self.levels_owed or taken.levels_owed;
            // a read that filled its room may have left events queued: the levels wait
            if (!self.levels_owed or read_events.len == events.len) return .{ .reports = out[0..taken.reports] };
            return self.readLevels(out, taken.reports) orelse .{ .reports = out[0..taken.reports] };
        },
        .err => |e| switch (e) {
            .AGAIN => return if (self.levels_owed) self.readLevels(out, 0) orelse .nothing else .nothing,
            .INTR => return .nothing,
            else => return self.went(out, 0),
        },
    }
}

/// The levels owed, read after `n` reports of this read: the buttons that differ from what
/// was last told as one report more, or null when none differs. A node that will not say
/// them is the device gone.
fn readLevels(self: *PointerDevice, out: *[reports_a_read]pointer.Report, n: usize) ?Read {
    const keys = os.input.keyLevels(self.fd.?) orelse return self.went(out, n);
    self.levels_owed = false;
    out[n] = self.decoder.levels(pointer.held(&keys), os.sys.monotonicNs()) orelse return null;
    return .{ .reports = out[0 .. n + 1] };
}

/// The device has gone, with `n` reports made of this read: what was held is released as
/// one report more, at the program's time now, and the descriptor given up.
fn went(self: *PointerDevice, out: *[reports_a_read]pointer.Report, n: usize) Read {
    const fd = self.fd.?;
    var released = out[0..n];
    if (self.decoder.end(os.sys.monotonicNs())) |release| {
        out[n] = release;
        released = out[0 .. n + 1];
    }
    self.* = .{};
    return .{ .gone = .{ .released = released, .fd = fd } };
}
