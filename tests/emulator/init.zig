//! /init of the emulator's test machine: the first and only program the kernel starts from
//! the test initramfs (zig build test-deck). It runs each test binary under /tests, in the
//! order /tests.list names them, each for no longer than the seconds the list gives it (its
//! budget, from the catalog), says how each ended on the console and how long it took, says
//! when all are done, and turns the machine off. A binary still running at its budget is
//! ended and said to have timed out, and the next is run: one that hangs costs its budget,
//! not the machine's whole time.
//! When a binary has ended, by itself or at its budget, every other process on the machine
//! is ended too and taken in: what a test started (a program, a helper) and left running
//! would hold what the next binary needs, a device or a link, and take it down with it.
//! There is no root image, no shell and no network: a kernel, this, and the tests.
//!
//! What it writes is what tools/emu_test.zig reads from the machine's console log, each on
//! a line of its own, written in one write:
//!
//!   zlktr-test: start                              before the first binary
//!   zlktr-test: <name> exit=<status> ms=<taken>    the binary ended by itself
//!   zlktr-test: <name> killed=<signal> ms=<taken>  a signal ended it
//!   zlktr-test: <name> timeout=<seconds> ms=<taken>  it was still running at its budget
//!   zlktr-test: done                               every binary has been run
//!
//! A test binary's own output goes to the console too, so a failure is read there.
//!
//! What it relies on in the kernel's command line, which is the emulator tree's own
//! `/chosen/bootargs` (`console=ttymxc0,115200 loglevel=7 isolcpus=3 nohz_full=3
//! irqaffinity=0-1 dev emu rdinit=/init`). The words are a seam with the kernel project: they
//! change on both sides together.
//!
//!   rdinit=/init          this program is what the kernel runs; there is no other
//!   loglevel=7            every kernel message is on the console too, which is why a line
//!                         of this program's begins on a line of its own
//!   isolcpus=3 nohz_full=3 irqaffinity=0-1
//!                         as on the deck, core 3 is kept from the scheduler, has no tick
//!                         and takes no device interrupt: a test that pins a thread there
//!                         or times something there meets that
const std = @import("std");
const os = @import("os");

const linux = std.os.linux;

const tests_dir = "/tests";
/// The tests, one to a line, in the order they are run: a name, a space, its budget in
/// seconds (tools/initramfs.zig).
const tests_list = "/tests.list";
const mark = "zlktr-test: ";

pub fn main() void {
    // the kernel's devices, and what a test may read of the system
    _ = os.mount.mount("devtmpfs", "/dev", "devtmpfs", .{}, null);
    _ = os.mount.mount("proc", "/proc", "proc", .{}, null);
    _ = os.mount.mount("sysfs", "/sys", "sysfs", .{}, null);
    // the console, for this program and every test it starts
    if (os.sys.open("/dev/console", .{ .ACCMODE = .RDWR }, 0)) |console| {
        for (0..3) |fd| _ = linux.dup3(console, @intCast(fd), 0);
    }

    say("start", .{});
    runAll();
    say("done", .{});

    linux.sync();
    _ = os.power.powerOff();
    // a machine that keeps its power (the emulator's does, until it is stopped) stays here:
    // the first program may never end
    while (true) {
        const hour: linux.timespec = .{ .sec = 3600, .nsec = 0 };
        _ = linux.nanosleep(&hour, null);
    }
}

/// Every test the list names, in its order, one at a time, each to its end or its budget.
fn runAll() void {
    var list: [4096]u8 = undefined;
    const tests = switch (os.sys.readFile(tests_list, &list)) {
        .whole => |text| text,
        .too_long, .err => return say("no " ++ tests_list, .{}),
    };
    var lines = std.mem.tokenizeScalar(u8, tests, '\n');
    while (lines.next()) |line| {
        const space = std.mem.indexOfScalar(u8, line, ' ') orelse return say("{s} exit=no-budget", .{line});
        const budget_s = std.fmt.parseInt(u32, line[space + 1 ..], 10) catch return say("{s} exit=no-budget", .{line[0..space]});
        runOne(line[0..space], budget_s);
    }
}

fn runOne(name: []const u8, budget_s: u32) void {
    var path_buf: [256]u8 = undefined;
    const path = std.fmt.bufPrintSentinel(&path_buf, tests_dir ++ "/{s}", .{name}, 0) catch return say("{s} exit=name-too-long", .{name});
    const argv = [_:null]?[*:0]const u8{path.ptr};
    const envp = [_:null]?[*:0]const u8{};
    const began = os.sys.monotonicNs();
    const pid = os.process.spawn(path.ptr, &argv, &envp, null) orelse return say("{s} exit=not-started", .{name});
    const until = began + @as(u64, budget_s) * std.time.ns_per_s;
    var timed_out = false;
    while (true) {
        // this is the first program: a child of anyone that was left behind ends up its own,
        // and is taken in here on the way to the test's end
        while (os.process.reap()) |ended| {
            if (ended.pid != pid) continue;
            const ms = (os.sys.monotonicNs() - began) / std.time.ns_per_ms;
            // the binary's time is its own; then what it left running is ended
            endTheRest();
            if (timed_out) return say("{s} timeout={d} ms={d}", .{ name, budget_s, ms });
            return switch (ended.how) {
                .exited => |status| say("{s} exit={d} ms={d}", .{ name, status, ms }),
                .killed => |signal| say("{s} killed={d} ms={d}", .{ name, signal, ms }),
            };
        }
        if (!timed_out and os.sys.monotonicNs() >= until) {
            // past its budget: ended, with no say in it, and then taken in above
            timed_out = true;
            _ = os.process.signal(pid, .KILL);
        }
        const nap: linux.timespec = .{ .sec = 0, .nsec = 2 * std.time.ns_per_ms };
        _ = linux.nanosleep(&nap, null);
    }
}

/// End every process but this one and take each in: this is the first program, so the
/// kernel sends the signal to every other process there is, and an orphan of a test's is
/// this program's child to take in. Bounded: what the kernel cannot end in two seconds is
/// left, and the next binary meets it.
fn endTheRest() void {
    _ = linux.kill(-1, .KILL);
    const until = os.sys.monotonicNs() + 2 * std.time.ns_per_s;
    while (os.sys.monotonicNs() < until) {
        var status: u32 = 0;
        const rc = linux.wait4(-1, @ptrCast(&status), linux.W.NOHANG, null);
        // no child left at all: every one has been taken in
        if (linux.errno(rc) == .CHILD) return;
        if (rc != 0 and !os.sys.failed(rc)) continue;
        const nap: linux.timespec = .{ .sec = 0, .nsec = 2 * std.time.ns_per_ms };
        _ = linux.nanosleep(&nap, null);
    }
}

/// One marked line, in one write, begun on a line of its own whatever the console held.
fn say(comptime fmt: []const u8, args: anytype) void {
    var line: [320]u8 = undefined;
    const text = std.fmt.bufPrint(&line, "\n" ++ mark ++ fmt ++ "\n", args) catch return;
    _ = os.sys.write(1, text);
}
