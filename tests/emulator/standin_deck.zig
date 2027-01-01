//! A stand-in for the deck program, for the one start on the emulator's machine that needs
//! of its program what the deck program must not do (zig build test-deck, the restart): a
//! test fixture, never shipped, and nothing of the deck program. It does the two things the
//! supervisor needs of the program it supervises, and says so on the console:
//!
//!   it beats: it touches the program's heartbeat file every half second
//!   it stops when told: at SIGTERM it ends with status 0, as the deck program does, but
//!   takes a second over it: a program with something to put away
//!
//! That second is what it is for: the restart's far end moves the power switch back on
//! while the program is being stopped, and needs the stop to last longer than its look at
//! the console.
const os = @import("os");
const standin = @import("standin.zig");
const say = standin.say;

const stop_ms = 1000;

pub fn main() u8 {
    const told = os.signals.open(&.{.TERM}) catch return 1;
    say("started");
    while (true) {
        if (os.signals.next(told)) |_| {
            say("told to stop");
            standin.sleepMs(stop_ms);
            return 0;
        }
        standin.beat();
    }
}
