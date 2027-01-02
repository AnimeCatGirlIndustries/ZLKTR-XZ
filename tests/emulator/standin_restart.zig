//! A stand-in for the deck program, for the start on the emulator's machine where the
//! supervisor is asked to restart by a signal (zig build test-deck, the area restart): a
//! test fixture, never shipped, and nothing of the deck program. It is what a person typing
//! `reboot` on the unit with a stick in is, to the supervisor, and says each thing on the
//! console:
//!
//!   it mounts a file system under the sticks' directory, as a stick is, for the supervisor
//!   to unmount before the restart
//!   it beats: it touches the program's heartbeat file every half second
//!   after its first second it sends PID 1 SIGTERM, as busybox's `reboot` does; before that,
//!   in a root that has a `/restart.mode`, it writes what that holds to the supervisor's file,
//!   as who asks for a restart into the maintenance program does
//!   it stops when told: at SIGTERM it ends with status 0, as the deck program does
const os = @import("os");
const standin = @import("standin.zig");
const say = standin.say;

/// Beats before it asks for the restart: a second, with the supervisor's loop long open.
const beats_before_asking = 2;
/// The mode to ask for, in the root the build packs, and the file the supervisor reads
/// (`plan.restart_mode_path`; a fixture is built with `os` alone).
const mode_path = "/restart.mode";
const asked_path = "/run/zlktr-restart.mode";
/// Where it mounts: a directory of the sticks' directory (`board.usb.sticks_dir`, which a
/// fixture built with `os` alone does not import), as a stick's is. The restart's start
/// looks for the supervisor's line unmounting it (zbuild/emulator.zig).
pub const mounted = "/run/stick/standin";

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
        beats += 1;
        if (beats == beats_before_asking) {
            if (os.sys.exists(mode_path) and !askMode()) {
                say("could not write the restart's mode");
                return 1;
            }
            // said before it is sent: the supervisor's own line may come at once after it
            say("sends the supervisor TERM");
            if (os.process.signal(1, .TERM) != .SUCCESS) {
                say("could not send the supervisor TERM");
                return 1;
            }
        }
        standin.beat();
    }
}

/// The mode written for the supervisor, whole: false when it was not.
fn askMode() bool {
    var text: [32]u8 = undefined;
    const mode = switch (os.sys.readFile(mode_path, &text)) {
        .whole => |whole| whole,
        else => return false,
    };
    const fd = os.sys.open(asked_path, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true }, 0o644) orelse return false;
    defer os.sys.close(fd);
    return switch (os.sys.write(fd, mode)) {
        .wrote => |n| n == mode.len,
        .err => false,
    };
}
