//! What the stand-ins for the deck program share (standin_deck.zig, standin_restart.zig,
//! standin_hung.zig): the supervisor's view of the program it supervises is that it beats,
//! that it ends with status 0 at SIGTERM, and what it says on the console.
const std = @import("std");
const os = @import("os");

const linux = std.os.linux;

const beat_ms = 500;

pub fn say(comptime text: []const u8) void {
    _ = os.sys.write(1, "standin: " ++ text ++ "\n");
}

/// The program's heartbeat file touched, and the half second to the next.
pub fn beat() void {
    os.heartbeat.touch();
    sleepMs(beat_ms);
}

pub fn sleepMs(ms: u32) void {
    const t: linux.timespec = .{ .sec = @intCast(ms / 1000), .nsec = @intCast(ms % 1000 * std.time.ns_per_ms) };
    _ = linux.nanosleep(&t, null);
}
