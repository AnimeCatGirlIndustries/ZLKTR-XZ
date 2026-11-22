//! The audio interrupt: the sound chip's DMA period interrupt, found by its name in
//! /proc/interrupts, and its interrupt thread, found by the name the kernel gives it.
const std = @import("std");

/// The interrupt's number: the first field of the /proc/interrupts line whose last field is
/// `name`; null when no line is.
pub fn number(interrupts: []const u8, name: []const u8) ?u32 {
    var lines = std.mem.splitScalar(u8, interrupts, '\n');
    while (lines.next()) |line| {
        const colon = std.mem.indexOfScalar(u8, line, ':') orelse continue;
        var fields = std.mem.tokenizeAny(u8, line[colon + 1 ..], " \t");
        var last: []const u8 = "";
        while (fields.next()) |f| last = f;
        if (!std.mem.eql(u8, last, name)) continue;
        return std.fmt.parseInt(u32, std.mem.trim(u8, line[0..colon], " \t"), 10) catch null;
    }
    return null;
}

/// The longest thread name looked for: `irq/`, a number, `-`, the interrupt's name.
pub const thread_name_max = 64;

/// The name the kernel gives interrupt `n`'s thread, `irq/<n>-<name>`, as its comm reads.
pub fn threadName(buf: *[thread_name_max]u8, n: u32, name: []const u8) ?[]const u8 {
    return std.fmt.bufPrint(buf, "irq/{d}-{s}", .{ n, name }) catch null;
}

const testing = std.testing;

test "the interrupt is found by its name, not its number" {
    const text =
        \\           CPU0       CPU1       CPU2       CPU3
        \\  24:      14477      14227      14601       3016  GIC-0  29 Edge      twd
        \\ 267:     102334          0          0          0  GPC   2 Level     20ec000.dma-controller
        \\ 284:          0          0          0          0  GPC  46 Level     2028000.ssi
        \\IPI0:          0          0          0          0  CPU wakeup interrupts
    ;
    try testing.expectEqual(@as(?u32, 267), number(text, "20ec000.dma-controller"));
    try testing.expectEqual(@as(?u32, 284), number(text, "2028000.ssi"));
    // a name that is part of another line's text is not that line's name
    try testing.expectEqual(@as(?u32, null), number(text, "dma-controller"));
    try testing.expectEqual(@as(?u32, null), number(text, "interrupts"));
    try testing.expectEqual(@as(?u32, null), number("", "20ec000.dma-controller"));
}

test "the thread's name is the kernel's" {
    var buf: [thread_name_max]u8 = undefined;
    try testing.expectEqualStrings("irq/267-20ec000.dma-controller", threadName(&buf, 267, "20ec000.dma-controller").?);
}
