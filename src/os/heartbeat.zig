//! The deck program's heartbeat to the supervisor: touching `/run/deck.heartbeat` is the
//! beat the watchdog is gated on. A touch that fails is a beat missed, which is what the
//! supervisor watches for; it is not reported here.
const sys = @import("sys.zig");

pub const beat_path = "/run/deck.heartbeat";

pub fn touch() void {
    const fd = sys.open(beat_path, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true }, 0o644) orelse return;
    sys.close(fd);
}
