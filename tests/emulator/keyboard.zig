//! A hand at a USB keyboard: the emulator's own, which the runner plugs into a free one of the
//! machine's two USB-A sockets, presses and pulls (tools/emu_test.zig, `Keyboard`). One at a
//! time. The kernel finds it as any USB device, so a case waits for what its reader says and
//! never a length of time. A key held is repeated by the kernel on the machine's clock, as
//! often as the runner leaves it down: a case counts nothing a repeat can move.
const far = @import("far.zig");

/// A keyboard is plugged in. The kernel's event node for it comes later.
pub fn plug() void {
    far.say("keyboard plug", .{});
}

/// It is pulled, with no word to the machine first.
pub fn pull() void {
    far.say("keyboard pull", .{});
}

/// The keys the runner presses, by the monitor's names for them.
pub const Key = enum { f1, ctrl, pgdn };

/// A key of it goes down, or comes up.
pub fn key(which: Key, down: bool) void {
    far.say("keyboard key {t} {s}", .{ which, if (down) "down" else "up" });
}
