//! An input device, found by the name its driver gives it (`/sys/class/input/eventN/device/
//! name`): the kernel numbers the devices in the order their drivers come up, so the number
//! is not the caller's to know.
const std = @import("std");
const sys = @import("sys.zig");

/// The devices looked through, `event0` on: more than the machine has.
pub const looked_through = 32;

/// The longest name read.
const name_max = 96;

/// The input device named `name`, opened for reading without waiting; null when none has
/// the name, or the one that has does not open.
pub fn findByName(name: []const u8) ?i32 {
    for (0..looked_through) |n| {
        var path: [64]u8 = undefined;
        var text: [name_max]u8 = undefined;
        const name_path = std.fmt.bufPrintSentinel(&path, "/sys/class/input/event{d}/device/name", .{n}, 0) catch unreachable;
        const found = switch (sys.readFile(name_path, &text)) {
            .whole => |whole| whole,
            .too_long, .err => continue,
        };
        if (!std.mem.eql(u8, std.mem.trimEnd(u8, found, "\n"), name)) continue;
        const node = std.fmt.bufPrintSentinel(&path, "/dev/input/event{d}", .{n}, 0) catch unreachable;
        return sys.open(node, .{ .ACCMODE = .RDONLY, .NONBLOCK = true }, 0);
    }
    return null;
}
