//! A hand at a USB pointing device: the emulator's own, which the runner plugs into a free
//! one of the machine's two USB-A sockets, moves and pulls (tools/emu_test.zig, `Pointer`).
//! One at a time. The kernel finds it as any USB device, so a case waits for what the
//! kernel then has (`awaitFound`), and for what its reader reads, never a length of time.
const std = @import("std");
const os = @import("os");
const far = @import("far.zig");

/// How long the kernel is given to find a device plugged into the hub, or to let one go.
const found_within_ms = 15_000;

/// The kernel's event nodes that are pointers, by the relative axes each says it has: how
/// many, and the number of the first.
pub fn found() struct { count: usize, node: u32 } {
    var count: usize = 0;
    var first: u32 = 0;
    for (0..os.input.looked_through) |n| {
        if (!os.input.isPointer(os.input.relativeAxes(@intCast(n)))) continue;
        if (count == 0) first = @intCast(n);
        count += 1;
    }
    return .{ .count = count, .node = first };
}

/// Waits until the kernel has exactly `count` pointers, and gives the first one's number.
pub fn awaitFound(count: usize) !u32 {
    const wait: far.Wait = .within(found_within_ms);
    while (true) {
        const now = found();
        if (now.count == count) return now.node;
        wait.again(5) catch |e| {
            std.debug.print("wanted {d} event nodes that are pointers; the kernel has {d}\n", .{ count, now.count });
            return e;
        };
    }
}

/// A pointing device is plugged in. The kernel's event node for it comes later.
pub fn plug() void {
    far.say("pointer plug", .{});
}

/// It is pulled, with no word to the machine first.
pub fn pull() void {
    far.say("pointer pull", .{});
}

/// It is moved `dx` counts across and `dy` down, each from -32767 to 32767. The device
/// reports no more than 127 a way at once, so a longer motion is read as several reports.
pub fn move(dx: i32, dy: i32) void {
    far.say("pointer move {d} {d}", .{ dx, dy });
}

pub const Button = enum { primary, secondary, middle };

/// A button of it goes down, or comes up.
pub fn button(which: Button, down: bool) void {
    far.say("pointer button {t} {s}", .{ which, if (down) "down" else "up" });
}

/// It is moved `dx` counts across and `dy` down and a button of it goes down, in one report
/// of the device: each from -127 to 127, what a report carries, and not both 0. Its reader
/// takes the motion before the button, so the press is where the motion ends.
pub fn press(which: Button, dx: i32, dy: i32) void {
    far.say("pointer press {t} {d} {d}", .{ which, dx, dy });
}

/// Which way its wheel is turned, by the hand on it.
pub const Turn = enum { away, towards };

/// Its wheel is turned one notch.
pub fn wheel(turn: Turn) void {
    far.say("pointer wheel {t}", .{turn});
}
