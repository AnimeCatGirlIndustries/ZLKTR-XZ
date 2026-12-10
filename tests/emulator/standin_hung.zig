//! A stand-in for the deck program, for the start on the emulator's machine where the
//! supervisor must end a program itself (zig build test-deck, the area boot, "hung"): a test
//! fixture, never shipped, and nothing of the deck program. It says each thing on the
//! console:
//!
//!   its first run beats a few times, then hangs: it never beats again and takes no signal
//!   but KILL, so the supervisor ends it when its beat stalls and starts it again
//!   its second run beats, but is deaf to TERM: at the switch's going off the supervisor's
//!   stop must end it with KILL at its deadline before it powers off
//!
//! Which run it is, a file in /run says: the first leaves it.
const std = @import("std");
const os = @import("os");

const linux = std.os.linux;

const beat_ms = 500;
/// Beats before the first run hangs.
const beats_before_hanging = 3;
/// Left by the first run, read by the second.
const ran_path = "/run/standin.hung";

fn say(comptime text: []const u8) void {
    _ = os.sys.write(1, "standin: " ++ text ++ "\n");
}

fn nap() void {
    const t: linux.timespec = .{ .sec = 0, .nsec = beat_ms * std.time.ns_per_ms };
    _ = linux.nanosleep(&t, null);
}

pub fn main() u8 {
    // TERM taken in and never read: it ends nothing
    _ = os.signals.open(&.{.TERM}) catch return 1;
    if (!os.sys.exists(ran_path)) {
        const fd = os.sys.open(ran_path, .{ .ACCMODE = .WRONLY, .CREAT = true }, 0o644) orelse return 1;
        os.sys.close(fd);
        say("started");
        for (0..beats_before_hanging) |_| {
            os.heartbeat.touch();
            nap();
        }
        say("hangs");
        while (true) nap();
    }
    say("started, beating and deaf to TERM");
    while (true) {
        os.heartbeat.touch();
        nap();
    }
}
