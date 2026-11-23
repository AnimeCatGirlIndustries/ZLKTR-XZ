//! The deck program's entry: its lines go where the supervisor's do, and its life is
//! `deck.lifecycle`. It reads no arguments: nothing in it has one to take yet.
const std = @import("std");
const os = @import("os");
const deck = @import("deck");

/// Every line goes to the console and, once the kernel's log is open, there too.
pub const std_options: std.Options = .{ .logFn = os.log.write };

pub fn main() u8 {
    // the supervisor has lifted the kernel's limit on user lines before it starts this
    os.log.openKernelLog();
    return @backingInt(deck.lifecycle.run());
}
