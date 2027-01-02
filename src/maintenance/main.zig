//! The maintenance program's entry: its lines go where the supervisor's do, and the rest is
//! `maintenance.Program`. It reads no arguments.
const std = @import("std");
const os = @import("os");
const maintenance = @import("maintenance");

/// Every line goes to the console and, once the kernel's log is open, there too.
pub const std_options: std.Options = .{ .logFn = os.log.write };

/// It holds two pictures and what the flash said: too much for a stack.
var program: maintenance.Program = undefined;

pub fn main() u8 {
    // the supervisor has lifted the kernel's limit on user lines before it starts this
    os.log.openKernelLog();
    return program.run();
}
