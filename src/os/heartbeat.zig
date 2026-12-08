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

/// The beat's stamp: the time the file was last written, as the kernel keeps it by the wall
/// clock; null when there has been no beat. Only whether it has changed means anything: the
/// wall clock can be set back or forward under it, so its age is never taken from it.
pub fn stamp() ?i128 {
    var sx: linux.Statx = undefined;
    if (sys.failed(linux.statx(linux.AT.FDCWD, beat_path, 0, .{ .MTIME = true }, &sx))) return null;
    return @as(i128, sx.mtime.sec) * std.time.ns_per_s + sx.mtime.nsec;
}
