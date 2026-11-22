//! The supervisor: PID 1 on the deck. It brings the system up and runs the deck program,
//! gates the watchdog on the program's heartbeat, restarts what exits, and turns the machine
//! off when the power switch says so. Moving in from xzii a piece at a time: the decisions
//! are here, each a function of what it is given; the start as a list of steps, the
//! services, the calls into the kernel and this program's sequence follow.
//!
//!   backoff     when a process that exited is started again, and when it is given up
//!   watchdog    whether the watchdog is kicked: the gate on the program's heartbeat
//!   wake        how long the loop sleeps
//!   stop        switching off: what is done between the power switch and the power-off
//!   cmdline     the kernel's command line: a key's value, and whether the audio core is isolated
//!   identity    the unit's Ethernet address and serial number, from the loader's environment
//!   irq         the audio interrupt and its thread, by name
//!   plan        the duties as data: each plan's list of steps, and the loop's numbers
//!   services    a supervised process as a machine: when it is started, what its exit means
//!   loop        a turn of the loop as two decisions: the kick, the exits, the stop, the sleep
//!   start       the start's steps carried out against the kernel
pub const backoff = @import("backoff.zig");
pub const watchdog = @import("watchdog.zig");
pub const wake = @import("wake.zig");
pub const stop = @import("stop.zig");
pub const cmdline = @import("cmdline.zig");
pub const identity = @import("identity.zig");
pub const irq = @import("irq.zig");
pub const plan = @import("plan.zig");
pub const services = @import("services.zig");
pub const loop = @import("loop.zig");
pub const start = @import("start.zig");

pub fn main() void {}

test {
    _ = backoff;
    _ = watchdog;
    _ = wake;
    _ = stop;
    _ = cmdline;
    _ = identity;
    _ = irq;
    _ = plan;
    _ = services;
    _ = loop;
    _ = start;
}
