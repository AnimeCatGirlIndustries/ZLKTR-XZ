//! A stand-in for the deck program, for the start on the emulator's machine where the
//! supervisor is asked to restart by a signal (zig build test-deck, the area restart): a
//! test fixture, never shipped, and nothing of the deck program. It is what a person typing
//! `reboot` on the unit with a stick in is, to the supervisor, and says each thing on the
//! console:
//!
//!   it mounts a file system under the sticks' directory, as a stick is, for the supervisor
//!   to unmount before the restart
//!   it beats: it touches the program's heartbeat file every half second
//!   after its first second it sends PID 1 SIGTERM, as busybox's `reboot` does
//!   it stops when told: at SIGTERM it ends with status 0, as the deck program does
const std = @import("std");
const os = @import("os");

const linux = std.os.linux;

const beat_ms = 500;
/// Beats before it asks for the restart: a second, with the supervisor's loop long open.
const beats_before_asking = 2;
/// Where it mounts: a directory of the sticks' directory (`board.usb.sticks_dir`, which a
/// fixture built with `os` alone does not import), as a stick's is. The restart's start
/// looks for the supervisor's line unmounting it (zbuild/emulator.zig).
pub const mounted = "/run/stick/standin";

fn say(comptime text: []const u8) void {
    _ = os.sys.write(1, "standin: " ++ text ++ "\n");
}

pub fn main() u8 {
    const told = os.signals.open(&.{.TERM}) catch return 1;
    say("started");
    os.mount.makeDirs(mounted);
    if (os.mount.mount("standin", mounted, "tmpfs", .{}, null) != .SUCCESS) {
        say("could not mount " ++ mounted);
        return 1;
    }
    say("mounted " ++ mounted);
    var beats: u32 = 0;
    while (true) {
        if (os.signals.next(told)) |_| {
            say("told to stop");
            return 0;
        }
        os.heartbeat.touch();
        beats += 1;
        if (beats == beats_before_asking) {
            // said before it is sent: the supervisor's own line may come at once after it
            say("sends the supervisor TERM");
            if (os.process.signal(1, .TERM) != .SUCCESS) {
                say("could not send the supervisor TERM");
                return 1;
            }
        }
        const nap: linux.timespec = .{ .sec = 0, .nsec = beat_ms * std.time.ns_per_ms };
        _ = linux.nanosleep(&nap, null);
    }
}
