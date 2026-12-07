//! The deck program's heartbeat to the supervisor: touching `/run/deck.heartbeat` is the
//! beat the watchdog is gated on. A touch that fails is a beat missed, which is what the
//! supervisor watches for; it is not reported here.
const std = @import("std");
const sys = @import("sys.zig");

const linux = std.os.linux;

pub const beat_path = "/run/deck.heartbeat";

pub fn touch() void {
    const fd = sys.open(beat_path, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true }, 0o644) orelse return;
    sys.close(fd);
}

/// How long ago the last beat was, in nanoseconds; null when there has been none. The beat
/// is the time the file was last written, which the kernel keeps by the wall clock: its age
/// is taken from that clock, and a beat ahead of it is one just made.
pub fn age() ?u64 {
    var sx: linux.Statx = undefined;
    if (sys.failed(linux.statx(linux.AT.FDCWD, beat_path, 0, .{ .MTIME = true }, &sx))) return null;
    var real: linux.timespec = undefined;
    if (sys.failed(linux.clock_gettime(.REALTIME, &real))) return null;
    const wall: i128 = @as(i128, real.sec) * std.time.ns_per_s + real.nsec;
    const beat: i128 = @as(i128, sx.mtime.sec) * std.time.ns_per_s + sx.mtime.nsec;
    if (beat > wall) return 0;
    return @intCast(wall - beat);
}
