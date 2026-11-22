//! /init of the emulator's test machine: the first and only program the kernel starts from
//! the test initramfs (zig build test-deck). It runs each test binary under /tests in turn,
//! says how each ended on the console, says when all are done, and turns the machine off.
//! There is no root image, no shell and no network: a kernel, this, and the tests.
//!
//! What it writes is what tools/emu_test.zig reads from the machine's console log, each on
//! a line of its own, written in one write:
//!
//!   zlktr-test: start                     before the first binary
//!   zlktr-test: <name> exit=<status>      the binary ended by itself
//!   zlktr-test: <name> killed=<signal>    a signal ended it
//!   zlktr-test: done                      every binary has been run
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
const mark = "zlktr-test: ";

pub fn main() void {
    // the kernel's devices, and what a test may read of the system
    _ = os.mount.mount("devtmpfs", "/dev", "devtmpfs", null);
    _ = os.mount.mount("proc", "/proc", "proc", null);
    _ = os.mount.mount("sysfs", "/sys", "sysfs", null);
    // the console, for this program and every test it starts
    if (os.sys.open("/dev/console", .{ .ACCMODE = .RDWR }, 0)) |console| {
        for (0..3) |fd| _ = linux.dup3(console, @intCast(fd), 0);
    }

    say("start", .{});
    runAll();
    say("done", .{});

    os.power.sync();
    _ = os.power.powerOff();
    // a machine that keeps its power (the emulator's does, until it is stopped) stays here:
    // the first program may never end
    while (true) {
        const hour: linux.timespec = .{ .sec = 3600, .nsec = 0 };
        _ = linux.nanosleep(&hour, null);
    }
}

/// Every file in /tests, one at a time, each to its end.
fn runAll() void {
    const dir = os.sys.open(tests_dir, .{ .ACCMODE = .RDONLY, .DIRECTORY = true }, 0) orelse return say("no " ++ tests_dir, .{});
    defer os.sys.close(dir);
    var entries: [4096]u8 align(@alignOf(linux.dirent64)) = undefined;
    while (true) {
        const got = linux.getdents64(dir, &entries, entries.len);
        if (os.sys.failed(got) or got == 0) return;
        var at: usize = 0;
        while (at < got) {
            const entry: *align(1) linux.dirent64 = @ptrCast(&entries[at]);
            at += entry.reclen;
            const name = std.mem.sliceTo(@as([*:0]const u8, @ptrCast(&entry.name)), 0);
            if (name[0] != '.') runOne(name);
        }
    }
}

fn runOne(name: []const u8) void {
    var path_buf: [256]u8 = undefined;
    const path = std.fmt.bufPrintSentinel(&path_buf, tests_dir ++ "/{s}", .{name}, 0) catch return say("{s} exit=name-too-long", .{name});
    const argv = [_:null]?[*:0]const u8{path.ptr};
    const envp = [_:null]?[*:0]const u8{};
    const pid = os.process.spawn(path.ptr, &argv, &envp) orelse return say("{s} exit=not-started", .{name});
    // this is the first program: a child of anyone that was left behind ends up its own, and
    // is taken in here on the way to the test's end
    while (os.process.reap(.wait)) |ended| {
        if (ended.pid != pid) continue;
        return switch (ended.how) {
            .exited => |status| say("{s} exit={d}", .{ name, status }),
            .killed => |signal| say("{s} killed={d}", .{ name, signal }),
        };
    }
    say("{s} exit=not-waited", .{name});
}

/// One marked line, in one write, begun on a line of its own whatever the console held.
fn say(comptime fmt: []const u8, args: anytype) void {
    var line: [320]u8 = undefined;
    const text = std.fmt.bufPrint(&line, "\n" ++ mark ++ fmt ++ "\n", args) catch return;
    _ = os.sys.write(1, text);
}
