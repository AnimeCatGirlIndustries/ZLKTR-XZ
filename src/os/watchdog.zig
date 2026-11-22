//! The hardware watchdog as the kernel gives it: a device that, once opened, resets the
//! machine unless it is written to within its period. Whoever opens it holds the machine's
//! life: it is opened once, by the first program, and never closed.
const sys = @import("sys.zig");

pub const device = "/dev/watchdog";

/// Open the watchdog, which arms it. Null when there is none to open.
pub fn open() ?i32 {
    return sys.open(device, .{ .ACCMODE = .WRONLY }, 0);
}

/// Start its period again.
pub fn kick(fd: i32) void {
    _ = sys.write(fd, "\n");
}
