//! A tool started, heard and taken in by the kernel's calls, with a shell's script for the tool:
//! by the run that started it, and by a later one that finds its note. In the container alone:
//! the emulator's tests have no shell.
const std = @import("std");
const os = @import("os");
const maintenance = @import("maintenance");

const testing = std.testing;
const Follow = maintenance.Follow;

const files: Follow.Files = .{ .note = "/tmp/follow.tool", .progress = "/tmp/follow.progress", .output = "/tmp/follow.output" };
/// How long a thing is waited for that is to come: a bound, not a time anything is judged by.
const patience_ns = 20 * std.time.ns_per_s;

fn line(comptime does: []const u8) []const u8 {
    return "{\"tool\":\"t\",\"step\":1,\"steps\":1,\"region\":\"kernel_a\",\"does\":\"" ++ does ++ "\",\"blocks\":1,\"of\":2}";
}

fn script(comptime text: [:0]const u8) Follow.Command {
    return .{ .path = "/bin/sh", .args = &.{ "-c", text } };
}

/// Wait until the held tool has ended.
fn gone(follow: *const Follow) !void {
    var fds = [_]std.posix.pollfd{.{ .fd = follow.held.?, .events = std.posix.POLL.IN, .revents = 0 }};
    if (try std.posix.poll(&fds, patience_ns / std.time.ns_per_ms) != 1) return error.StillRuns;
}

test "a tool is heard while it runs, its output is kept apart from its progress, and its end is its last line's word; its note is there as long as it runs" {
    var follow: Follow = .{ .files = files };
    try testing.expect(follow.start("read", script("echo '" ++ line("reads") ++ "' >&2; echo what it says; sleep 0.2; echo '" ++ line("done") ++ "' >&2")));
    const until = os.sys.monotonicNs() + patience_ns;
    while (!follow.heard()) {
        if (os.sys.monotonicNs() >= until) return error.NeverHeard;
        os.sys.sleepNs(std.time.ns_per_ms);
    }
    try testing.expectEqualStrings("kernel_a", follow.line.?.region.?);
    try testing.expect(os.sys.exists(files.note));
    // in a group of its own: what ends this one's ends nothing of it
    const pid: i32 = @intCast(follow.pid.?);
    try testing.expectEqual(pid, @as(i32, @intCast(std.os.linux.syscall1(.getpgid, @intCast(pid)))));
    try gone(&follow);
    try testing.expectEqual(.done, follow.ended());
    var buf: [64]u8 = undefined;
    try testing.expectEqualStrings("what it says\n", follow.output(&buf).?);
    try testing.expect(!os.sys.exists(files.note));
}

test "a later run finds the tool by its note, hears it from its first line and takes its end in; told to stop, it is told by what is held" {
    var first: Follow = .{ .files = files };
    try testing.expect(first.start("load_release", script("echo '" ++ line("reads") ++ "' >&2; trap 'echo \"" ++ "{\\\"tool\\\":\\\"t\\\",\\\"step\\\":1,\\\"steps\\\":1,\\\"region\\\":null,\\\"does\\\":\\\"stopped\\\"}" ++ "\" >&2; exit 1' TERM; echo ready; while :; do sleep 0.01; done")));
    // the trap stands once it has said so
    var said: [64]u8 = undefined;
    const until = os.sys.monotonicNs() + patience_ns;
    while ((first.output(&said) orelse @as([]const u8, "")).len == 0) {
        if (os.sys.monotonicNs() >= until) return error.NeverReady;
        os.sys.sleepNs(std.time.ns_per_ms);
    }
    var next: Follow = .{ .files = files };
    var name: [96]u8 = undefined;
    try testing.expectEqualStrings("load_release", next.find(&name).?);
    try testing.expectEqual(.reads, next.line.?.does);
    next.tell(.TERM);
    try gone(&next);
    try testing.expectEqual(.stopped, next.ended());
    // its note has gone with it
    var after: Follow = .{ .files = files };
    try testing.expect(after.find(&name) == null);
}

test "a tool that was ended says no result, and a note whose number is another process's finds nothing and is removed" {
    var follow: Follow = .{ .files = files };
    try testing.expect(follow.start("read", script("echo '" ++ line("reads") ++ "' >&2; while :; do sleep 0.01; done")));
    follow.tell(.KILL);
    try gone(&follow);
    try testing.expectEqual(.died, follow.ended());
    // this process's number, and another start than its own
    var text: [64]u8 = undefined;
    const fd = os.sys.open(files.note, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true }, 0o600).?;
    _ = os.sys.write(fd, try std.fmt.bufPrint(&text, "read {d} {d}\n", .{ std.os.linux.getpid(), os.process.startOf(@intCast(std.os.linux.getpid())).? + 1 }));
    os.sys.close(fd);
    var next: Follow = .{ .files = files };
    var name: [96]u8 = undefined;
    try testing.expect(next.find(&name) == null);
    try testing.expect(!os.sys.exists(files.note));
}
