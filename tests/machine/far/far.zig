//! What a test asks of the far ends: one line on the console, which the test runner reads
//! and acts on (tools/emu_test.zig, `Mark`). The line is one write, and begins a line of its
//! own whatever the console held before it.
const std = @import("std");
const os = @import("os");
const board = @import("board");

const linux = std.os.linux;

fn say(comptime format: []const u8, args: anytype) void {
    var buf: [512]u8 = undefined;
    const line = std.fmt.bufPrint(&buf, "\nzlktr-far: " ++ format ++ "\n", args) catch unreachable;
    _ = os.sys.write(2, line);
}

/// The microcontroller of `link` answers `frame`: from now on if it is polled, once if it
/// is gated.
pub fn reply(link: board.links.Id, frame: []const u8) void {
    say("reply {s} {x}", .{ board.links.of(link).label, frame });
}

/// The run fails unless `link` has been sent `frame` by its end.
pub fn sent(link: board.links.Id, frame: []const u8) void {
    say("sent {s} {x}", .{ board.links.of(link).label, frame });
}

/// A touch at the controller's raw X and Y, with this resistance.
pub fn touch(x: u16, y: u16, ohms: u32) void {
    say("touch {d} {d} {d}", .{ x, y, ohms });
}

pub fn touchUp() void {
    say("touch up", .{});
}

pub fn sleepMs(ms: u64) void {
    const t: linux.timespec = .{ .sec = @intCast(ms / 1000), .nsec = @intCast((ms % 1000) * std.time.ns_per_ms) };
    _ = linux.nanosleep(&t, null);
}
