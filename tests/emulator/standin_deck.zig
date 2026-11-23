//! A stand-in for the deck program, for the supervisor's boot on the emulator's machine
//! (zig build test-deck): a test fixture, never shipped, and nothing of the deck program.
//! It does the two things the supervisor needs of the program it supervises, and says so on
//! the console:
//!
//!   it beats: it touches the program's heartbeat file every half second
//!   it stops when told: at SIGTERM it ends with status 0, as the deck program does
//!
//! With `/standin.stall` in the root it beats for two seconds and then goes on running
//! without a beat: a program that has hung. With `/standin.slow` it takes a second to end
//! after it is told to stop: a program with something to put away.
const std = @import("std");
const os = @import("os");

const linux = std.os.linux;

const beat_ms = 500;
const stall_after_ms = 2000;
const slow_stop_ms = 1000;

fn say(comptime text: []const u8) void {
    _ = os.sys.write(1, "standin: " ++ text ++ "\n");
}

pub fn main() u8 {
    const stalls = !os.sys.failed(linux.faccessat(linux.AT.FDCWD, "/standin.stall", linux.F_OK, 0));
    const slow = !os.sys.failed(linux.faccessat(linux.AT.FDCWD, "/standin.slow", linux.F_OK, 0));
    const told = os.signals.open(&.{.TERM}) catch return 1;
    say("started");
    var ran_ms: u32 = 0;
    var said_stalled = false;
    while (true) {
        if (os.signals.next(told)) |_| {
            say("told to stop");
            if (slow) {
                const putting_away: linux.timespec = .{ .sec = slow_stop_ms / 1000, .nsec = (slow_stop_ms % 1000) * std.time.ns_per_ms };
                _ = linux.nanosleep(&putting_away, null);
            }
            return 0;
        }
        if (!stalls or ran_ms < stall_after_ms) {
            os.heartbeat.touch();
        } else if (!said_stalled) {
            say("no beat from here");
            said_stalled = true;
        }
        const nap: linux.timespec = .{ .sec = 0, .nsec = beat_ms * std.time.ns_per_ms };
        _ = linux.nanosleep(&nap, null);
        ran_ms += beat_ms;
    }
}
