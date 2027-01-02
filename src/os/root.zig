//! The kernel as the programs call it: the one way each program here makes a system call.
//! Linux only, and the kernel's own calls; no C library. A caller never calls the kernel
//! itself where a function here does it. This file is the map: one line a file.
//!
//! Nothing here imports a program's numbers: a core, a priority or a ring's size is an
//! argument.
//!
//!   sys         open, close, ioctl, read, write, a whole file read, whether a path is there,
//!               a file removed, a wait for a descriptor, what was written put on its device,
//!               a shared mapping, random bytes, a sleep, the monotonic clock
//!   ioctl       request numbers in the encoding ARM uses
//!   uring       a thread's io_uring: its one wait, its polls taken back, an open under a
//!               directory
//!   dir         a directory's entries, one name at a time
//!   cmdline     the kernel's command line: a word on it, a key's value
//!   mount       a file system put in its place and taken out; what is mounted where
//!   process     a child started; a child that ended taken in; a process held by a descriptor,
//!               and when it was started
//!   watch       what happens to a directory's files, by name
//!   timer       a time of the monotonic clock as a descriptor
//!   power       the machine turned off, restarted
//!   signals     the handled signals as a descriptor
//!   watchdog    the hardware watchdog: armed by its opening, kicked
//!   net         an interface brought up and found, the sockets, the kernel's word that the
//!               network changed
//!   uevent      the kernel's device events
//!   input       an input device found by its name, or opened by its number: an event and its
//!               codes, the relative axes and the keys a node has, its clock, its keys' and
//!               buttons' levels
//!   sched       a thread's name, core and class; memory locked in place
//!   Thread      the frame a program's threads are started in
//!   flock       a file locked, and whether one is, by the kernel's list
//!   futex       a word one thread sleeps on until another changes it
//!   log         std.log's sink: the console, and a copy to the kernel's log
//!   heartbeat   the deck program's beat to the supervisor, and its age
//!   identity    the unit's identity record: where it is, and an Ethernet address read
pub const sys = @import("sys.zig");
pub const ioctl = @import("ioctl.zig");
pub const uring = @import("uring.zig");
pub const dir = @import("dir.zig");
pub const cmdline = @import("cmdline.zig");
pub const mount = @import("mount.zig");
pub const process = @import("process.zig");
pub const watch = @import("watch.zig");
pub const timer = @import("timer.zig");
pub const power = @import("power.zig");
pub const signals = @import("signals.zig");
pub const watchdog = @import("watchdog.zig");
pub const net = @import("net.zig");
pub const uevent = @import("uevent.zig");
pub const input = @import("input.zig");
pub const sched = @import("sched.zig");
pub const Thread = @import("Thread.zig");
pub const flock = @import("flock.zig");
pub const futex = @import("futex.zig");
pub const log = @import("log.zig");
pub const heartbeat = @import("heartbeat.zig");
pub const identity = @import("identity.zig");

test {
    _ = sys;
    _ = ioctl;
    _ = uring;
    _ = dir;
    _ = cmdline;
    _ = mount;
    _ = process;
    _ = watch;
    _ = timer;
    _ = power;
    _ = signals;
    _ = watchdog;
    _ = net;
    _ = uevent;
    _ = input;
    _ = sched;
    _ = Thread;
    _ = flock;
    _ = futex;
    _ = log;
    _ = heartbeat;
    _ = identity;
}
