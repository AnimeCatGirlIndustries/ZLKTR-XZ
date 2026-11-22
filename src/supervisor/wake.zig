//! What the loop sleeps until: the earliest time at which it has something to do by the
//! clock, and never longer than the kick period. Everything else that wants the loop (a
//! child that exited, the power switch's key) wakes it through a descriptor.
const std = @import("std");

/// The earliest of `now + period` and the times in `due` that are set.
pub fn deadline(now: u64, period: u64, due: []const ?u64) u64 {
    var at = now + period;
    for (due) |d| if (d) |t| {
        at = @min(at, t);
    };
    return at;
}

test "with nothing due the loop sleeps one kick period" {
    try std.testing.expectEqual(@as(u64, 12), deadline(10, 2, &.{ null, null }));
}

test "something due sooner shortens the sleep, something due later does not lengthen it" {
    try std.testing.expectEqual(@as(u64, 11), deadline(10, 2, &.{ 11, null, 15 }));
    try std.testing.expectEqual(@as(u64, 12), deadline(10, 2, &.{ 15, null }));
    // already past: at once
    try std.testing.expectEqual(@as(u64, 4), deadline(10, 2, &.{4}));
}
