//! A stand-in for the deck program, for the start on the emulator's machine where the
//! supervisor is asked to restart with a kernel loaded and a tool still changing the unit
//! (zig build test-deck, the area restart): a test fixture, never shipped, and nothing of
//! the deck program. It says each thing on the console:
//!
//!   it starts itself a second time as the tool, a process that holds the lock of the tools
//!   that change the unit and goes on for a while after the program that started it has ended
//!   it loads `kernel`, below, where a controller's `kexec -l` loads a kernel
//!   it beats, sends PID 1 SIGTERM once the tool holds the lock, and ends when it is told to
//!
//! So the supervisor's stop must outlast the tool, and only then start what is loaded. That
//! is a few instructions of this file's and no kernel: what is shown is that the stop ends in
//! the loaded image. That one kernel of ours starts another is the kernel's project's.
const std = @import("std");
const os = @import("os");
/// The unit's tools' package, for its lock.
const tools = @import("zlktr_tools");
const standin = @import("standin.zig");
const say = standin.say;

const linux = std.os.linux;

/// Left by the tool once it has the lock.
const holding_path = "/run/standin.holding";
/// How long the tool goes on after its program has ended.
const outlasts_ms = 1500;

pub fn main(init: std.process.Init.Minimal) u8 {
    if (init.args.vector.len > 1) return tool();
    const told = os.signals.open(&.{.TERM}) catch return 1;
    say("started");
    const argv = [_:null]?[*:0]const u8{ "deck", "tool" };
    const envp = [_:null]?[*:0]const u8{};
    _ = os.process.spawn("/proc/self/exe", &argv, &envp, null) orelse return 1;
    while (!os.sys.exists(holding_path)) standin.beat();
    if (!load()) {
        say("the kernel was not loaded");
        return 1;
    }
    say("loaded a kernel, and sends the supervisor TERM");
    if (os.process.signal(1, .TERM) != .SUCCESS) return 1;
    while (os.signals.next(told) == null) standin.beat();
    say("told to stop");
    return 0;
}

fn tool() u8 {
    const program = os.process.parent();
    // held until this process ends
    _ = tools.lock.take(tools.lock.path) catch return 1;
    say("the tool holds the lock");
    os.sys.close(os.sys.open(holding_path, .{ .ACCMODE = .WRONLY, .CREAT = true }, 0o644) orelse return 1);
    while (os.process.parent() == program) standin.sleepMs(50);
    standin.sleepMs(outlasts_ms);
    say("the tool has ended");
    return 0;
}

/// What is loaded: it writes one line to the console's port (UART1) and has the SoC's
/// watchdog reset the machine, as the kernel's own restart does. It runs wherever it is put,
/// with the address translation off.
/// (i.MX 6Dual/6Quad reference manual: UART1 at 0x02020000, its UCR2, UTS and UTXD at 0x84,
/// 0xb4 and 0x40; WDOG1 at 0x020bc000, WCR at 0, whose SRS bit 4 written 0 resets.)
extern const standin_kernel: [1]u8;
extern const standin_kernel_end: [1]u8;
comptime {
    asm (
        \\.pushsection .rodata.standin_kernel, "a"
        \\.arm
        \\.balign 4
        \\.global standin_kernel
        \\standin_kernel:
        \\  movw r1, #0x0000
        \\  movt r1, #0x0202
        \\  ldr r0, [r1, #0x84]
        \\  orr r0, r0, #0x5
        \\  str r0, [r1, #0x84]
        \\  adr r2, 5f
        \\1:
        \\  ldrb r0, [r2], #1
        \\  cmp r0, #0
        \\  beq 3f
        \\2:
        \\  ldr r3, [r1, #0xb4]
        \\  tst r3, #0x10
        \\  bne 2b
        \\  str r0, [r1, #0x40]
        \\  b 1b
        \\3:
        \\  movw r1, #0xc000
        \\  movt r1, #0x020b
        \\  mov r0, #0x24
        \\  strh r0, [r1]
        \\  strh r0, [r1]
        \\  strh r0, [r1]
        \\4:
        \\  b 4b
        \\5:
        \\  .asciz "\r\nstandin: the loaded kernel runs\r\n"
        \\.balign 4
        \\.global standin_kernel_end
        \\standin_kernel_end:
        \\.popsection
    );
}

/// `struct kexec_segment` (Linux include/uapi/linux/kexec.h).
const Segment = extern struct { buf: [*]const u8, bufsz: usize, mem: usize, memsz: usize };

/// Where it is loaded and entered: a page of the machine's memory, which starts at
/// 0x10000000, clear of its start.
const load_at = 0x1200_0000;

fn load() bool {
    const from: [*]const u8 = &standin_kernel;
    const segment: Segment = .{
        .buf = from,
        .bufsz = @intFromPtr(&standin_kernel_end) - @intFromPtr(from),
        .mem = load_at,
        .memsz = std.heap.pageSize(),
    };
    return !os.sys.failed(linux.syscall4(.kexec_load, load_at, 1, @intFromPtr(&segment), 0));
}
