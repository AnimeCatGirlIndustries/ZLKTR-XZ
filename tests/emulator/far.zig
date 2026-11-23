//! What a test asks of the far ends: one line on the console, which the test runner reads
//! and acts on (tools/emu_test.zig, `Mark`). The line is one write, and begins a line of its
//! own whatever the console held before it. A module of its own (`far`), so that every
//! machine test that asks has the one wording of each line.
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

/// The hub's port a socket is on, as the runner's lines name it: 1 or 2.
fn port(socket: board.usb.Socket) u8 {
    return @as(u8, @backingInt(socket)) + 1;
}

/// The start's stick is plugged into a socket: an exFAT volume behind a partition table,
/// empty the first time, and from then as this run left it.
pub fn stickPlug(socket: board.usb.Socket) void {
    say("stick plug {d}", .{port(socket)});
}

/// The socket's stick is pulled, with no word to the machine first.
pub fn stickPull(socket: board.usb.Socket) void {
    say("stick pull {d}", .{port(socket)});
}

/// The socket's stick reads and writes no faster than this, in bytes a second; 0 is no
/// limit. It holds for what is asked of the stick after it: a request already waiting
/// keeps the delay it was given.
pub fn stickSlow(socket: board.usb.Socket, read_bytes_a_second: u64, write_bytes_a_second: u64) void {
    say("stick slow {d} {d} {d}", .{ port(socket), read_bytes_a_second, write_bytes_a_second });
}

/// The run fails unless, at its end, the socket's stick has been pulled and what is on it
/// is a clean exFAT volume by the reference checker.
pub fn stickClean(socket: board.usb.Socket) void {
    say("stick clean {d}", .{port(socket)});
}

pub fn sleepMs(ms: u64) void {
    const t: linux.timespec = .{ .sec = @intCast(ms / 1000), .nsec = @intCast((ms % 1000) * std.time.ns_per_ms) };
    _ = linux.nanosleep(&t, null);
}
