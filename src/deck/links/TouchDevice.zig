//! The touch controller's input device, owned: found by its name among the kernel's input
//! devices, opened never to wait, read a batch of events at a time through the decoder, and
//! closed. The one way the program and its tests reach the touch screen.
//!
//! An input device takes any number of readers, unlike a link's node, so a test may open it
//! beside the thread that has it.
const std = @import("std");
const os = @import("os");
const config = @import("../config.zig");
const touch = @import("touch.zig");

const TouchDevice = @This();

/// The device's descriptor while it is open.
fd: ?i32 = null,
decoder: touch.Decoder = .{},

/// The input devices looked through for the touch controller's name: the kernel numbers
/// them from 0 in the order it finds them, and this machine has a few.
const looked_through = 16;

/// The events read at a time: what one read takes off the device.
pub const events_a_read = 16;

/// Find the device by its name and open it. False when no input device has the name or it
/// does not open; a device that is open stays as it is.
pub fn open(self: *TouchDevice) bool {
    if (self.fd != null) return true;
    for (0..looked_through) |n| {
        var path_buf: [64]u8 = undefined;
        var name_buf: [64]u8 = undefined;
        const name_path = std.fmt.bufPrintSentinel(&path_buf, "/sys/class/input/event{d}/device/name", .{n}, 0) catch unreachable;
        const name = switch (os.sys.readFile(name_path, &name_buf)) {
            .whole => |text| text,
            .too_long, .err => continue,
        };
        if (!std.mem.eql(u8, std.mem.trimEnd(u8, name, "\n"), config.touch.name)) continue;
        const node = std.fmt.bufPrintSentinel(&path_buf, "/dev/input/event{d}", .{n}, 0) catch unreachable;
        self.fd = os.sys.open(node, .{ .ACCMODE = .RDONLY, .NONBLOCK = true }, 0) orelse return false;
        self.decoder = .{};
        return true;
    }
    return false;
}

pub fn close(self: *TouchDevice) void {
    const fd = self.fd orelse return;
    os.sys.close(fd);
    self.fd = null;
}

/// What one read gave.
pub const Read = union(enum) {
    /// The reports the events read made, in order: none when they ended no report.
    reports: []const touch.Report,
    /// Nothing was waiting.
    nothing,
    /// The device went: it is closed, and opened again when it is back.
    gone,
};

/// One read of the device: its events through the decoder, the reports written to `out`.
pub fn read(self: *TouchDevice, out: *[events_a_read]touch.Report) Read {
    const fd = self.fd orelse return .gone;
    var events: [events_a_read]touch.Event = undefined;
    switch (os.sys.read(fd, std.mem.sliceAsBytes(&events))) {
        .bytes => |got| {
            if (got.len == 0) return .nothing;
            var n: usize = 0;
            // the kernel gives whole events; a part of one is no event
            for (events[0 .. got.len / @sizeOf(touch.Event)]) |e| {
                if (self.decoder.feed(e)) |report| {
                    out[n] = report;
                    n += 1;
                }
            }
            return .{ .reports = out[0..n] };
        },
        .err => |e| switch (e) {
            .AGAIN, .INTR => return .nothing,
            else => {
                self.close();
                return .gone;
            },
        },
    }
}
