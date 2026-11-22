//! A turn's effects on the machine, with a program to supervise: the stand-in for the deck
//! program (tests/emulator/standin_deck.zig), which the test initramfs carries at
//! /fixtures/deck. It beats, and ends with status 0 when told to stop.
const std = @import("std");
const os = @import("os");
const supervisor = @import("supervisor");
const start = supervisor.start;
const turn = supervisor.turn;
const services = supervisor.services;
const plan = supervisor.plan;

const linux = std.os.linux;
const testing = std.testing;

const standin = "/fixtures/deck";
const deck: plan.Service = .{ .name = "deck", .path = standin, .cgroup = "rt" };

fn sleepMs(n: u32) void {
    const t: linux.timespec = .{ .sec = @intCast(n / 1000), .nsec = @intCast(@as(u64, n % 1000) * std.time.ns_per_ms) };
    _ = linux.nanosleep(&t, null);
}

fn textOf(comptime fmt: []const u8, pid: u32, buf: []u8) []const u8 {
    var path: [48]u8 = undefined;
    return start.readText(std.fmt.bufPrintSentinel(&path, fmt, .{pid}, 0) catch unreachable, buf);
}

/// Wait for a started child to have become its program: until then its name is its parent's.
fn becomes(pid: u32, name: []const u8) bool {
    var buf: [32]u8 = undefined;
    for (0..100) |_| {
        if (std.mem.eql(u8, std.mem.trimEnd(u8, textOf("/proc/{d}/comm", pid, &buf), "\n"), name)) return true;
        sleepMs(20);
    }
    return false;
}

/// Wait until the stand-in has beaten, which it does once it is ready to be told to stop:
/// a signal sent before that ends it as any signal ends a program that has not asked for it.
fn beats() bool {
    for (0..150) |_| {
        if (turn.lastBeat(os.sys.monotonicNs()) != null) return true;
        sleepMs(20);
    }
    return false;
}

/// The one child of the test's that has ended, waited for up to two seconds.
fn ended() ?services.Exit {
    var out: [turn.max_reaped]services.Exit = undefined;
    for (0..100) |_| {
        const got = turn.reap(&out);
        if (got.len != 0) return got[0];
        sleepMs(20);
    }
    return null;
}

/// The cgroup tree as a plan makes it, once.
fn cgroups() void {
    _ = start.mount(.{ .source = "cgroup2", .target = "/sys/fs/cgroup", .fstype = "cgroup2" });
    for (plan.of(.release, true).steps) |step| switch (step) {
        .write => |w| if (std.mem.startsWith(u8, w.path, "/sys/fs/cgroup/")) {
            _ = start.write(w.path, w.value);
        },
        else => {},
    };
}

test "a program is started in its service's cgroup, named for its file, and is taken in when it is told to stop or ended" {
    cgroups();
    var buf: [64]u8 = undefined;
    // this process, like the supervisor, is outside the application's group
    try testing.expectEqualStrings("0::/\n", start.readText("/proc/self/cgroup", &buf));

    _ = linux.unlink(os.heartbeat.beat_path);
    const pid = turn.spawn(deck, standin, &.{"--tone"}).?;
    try testing.expect(becomes(pid, "deck"));
    try testing.expectEqualStrings("0::/rt\n", textOf("/proc/{d}/cgroup", pid, &buf));
    // what freezes and ends the application as one is there to be written
    for ([_][*:0]const u8{ "/sys/fs/cgroup/rt/cgroup.freeze", "/sys/fs/cgroup/rt/cgroup.kill" }) |file| {
        try testing.expect(!os.sys.failed(linux.faccessat(linux.AT.FDCWD, file, linux.W_OK, 0)));
    }
    try testing.expect(start.exists("/sys/fs/cgroup/rt/cgroup.events"));

    // told to stop once it is ready to be, it ends with status 0: a stop that was asked for
    try testing.expect(beats());
    turn.signal(&.{pid}, .term);
    const stopped = ended().?;
    try testing.expectEqual(pid, stopped.pid);
    try testing.expectEqual(services.Exit.How{ .exited = 0 }, stopped.how);
    try testing.expect(stopped.clean());

    // ended, it is a child a signal ended
    const again = turn.spawn(deck, standin, &.{}).?;
    try testing.expect(becomes(again, "deck"));
    turn.signal(&.{again}, .kill);
    try testing.expectEqual(services.Exit.How{ .killed = 9 }, ended().?.how);
}

test "a development binary named by the path file is a process called deck in the same group" {
    cgroups();
    _ = start.write("/tmp/turn/deck.path", "/tmp/turn/dev/deck\n");
    _ = linux.mkdir("/tmp/turn/dev", 0o755);
    try testing.expect(!os.sys.failed(linux.symlink(standin, "/tmp/turn/dev/deck")));
    var it: services.Supervised = .{ .service = .{ .name = "deck", .path = "/usr/bin/deck", .path_file = "/tmp/turn/deck.path", .cgroup = "rt" }, .is_program = true };
    var args: services.FileArgs = .{};
    var args_text: [services.args_file_max + 1]u8 = undefined;
    var binary: [services.path_max + 1]u8 = undefined;
    var report: services.Report = .{};
    const launch = it.launch(turn.find(it.service, &args_text, &binary), &args, &report).start;
    try testing.expectEqualStrings("/tmp/turn/dev/deck", launch.path);
    const pid = turn.spawn(it.service, launch.path, launch.args).?;
    try testing.expect(becomes(pid, "deck"));
    var buf: [32]u8 = undefined;
    try testing.expectEqualStrings("0::/rt\n", textOf("/proc/{d}/cgroup", pid, &buf));
    turn.signal(&.{pid}, .kill);
    try testing.expect(ended() != null);
}

test "the program's last beat is the time its heartbeat file was written, and none before it has beaten" {
    _ = linux.unlink(os.heartbeat.beat_path);
    try testing.expectEqual(@as(?u64, null), turn.lastBeat(os.sys.monotonicNs()));
    const pid = turn.spawn(.{ .name = "deck", .path = standin, .cgroup = "rt" }, standin, &.{}).?;
    // it beats twice a second
    const beat = for (0..100) |_| {
        if (turn.lastBeat(os.sys.monotonicNs())) |at| break at;
        sleepMs(20);
    } else return error.NoBeat;
    const now = os.sys.monotonicNs();
    try testing.expect(beat <= now and now - beat < 2 * std.time.ns_per_s);
    // a later beat is a later time
    sleepMs(700);
    try testing.expect(turn.lastBeat(os.sys.monotonicNs()).? > beat);
    turn.signal(&.{pid}, .kill);
    try testing.expect(ended() != null);
}

test "what a process that is due finds: its hold file, its arguments file's text, the binary its path file names" {
    const sv: plan.Service = .{ .name = "deck", .path = standin, .args_file = "/tmp/turn/find.args", .path_file = "/tmp/turn/find.path", .hold_file = "/tmp/turn/find.hold", .cgroup = "rt" };
    var args_text: [services.args_file_max + 1]u8 = undefined;
    var binary: [services.path_max + 1]u8 = undefined;
    // none of its files there
    const nothing = turn.find(sv, &args_text, &binary);
    try testing.expect(!nothing.held and nothing.args_text.len == 0 and nothing.binary == null);
    // all three
    _ = start.write("/tmp/turn/find.hold", "");
    _ = start.write("/tmp/turn/find.args", "--play=/tmp/a b.wav\n");
    _ = start.write("/tmp/turn/find.path", standin ++ "\n");
    const found = turn.find(sv, &args_text, &binary);
    try testing.expect(found.held);
    try testing.expectEqualStrings("--play=/tmp/a b.wav\n", found.args_text);
    try testing.expectEqualStrings(standin, found.binary.?.path);
    try testing.expect(found.binary.?.executable);
    // a path file that names a file that is no program
    _ = start.write("/tmp/turn/find.path", "/tests.list\n");
    try testing.expect(!turn.find(sv, &args_text, &binary).binary.?.executable);
    // an arguments file too long to take is passed on as too long, and refused by name
    const long: [services.args_file_max + 2]u8 = @splat('a');
    _ = start.write("/tmp/turn/find.args", &long);
    var parsed: services.FileArgs = .{};
    try testing.expectEqual(services.FileArgs.Parsed.refused, parsed.parse(turn.find(sv, &args_text, &binary).args_text));
}

test "the power switch reads off only when its level says off; on this machine, with nothing at its controller, it does not" {
    try testing.expect(!turn.switchOff(plan.of(.release, true).switch_level));
    _ = start.write("/tmp/turn/switch", "off\n");
    try testing.expect(turn.switchOff("/tmp/turn/switch"));
    _ = start.write("/tmp/turn/switch", "on\n");
    try testing.expect(!turn.switchOff("/tmp/turn/switch"));
    try testing.expect(!turn.switchOff("/tmp/turn/no-such-switch"));
}

test "everything mounted under the sticks' directory is unmounted, and nothing else" {
    const Mounts = struct {
        var text: [8192]u8 = undefined;
        fn has(target: []const u8) bool {
            var lines = std.mem.splitScalar(u8, start.readText("/proc/mounts", &text), '\n');
            while (lines.next()) |line| {
                var words = std.mem.splitScalar(u8, line, ' ');
                _ = words.next();
                if (std.mem.eql(u8, words.next() orelse continue, target)) return true;
            }
            return false;
        }
    };
    for ([_][:0]const u8{ "/run/stick/a", "/run/stick/b", "/run/sticky" }) |target| {
        try testing.expectEqual(linux.E.SUCCESS, start.mount(.{ .source = "tmpfs", .target = target, .fstype = "tmpfs", .data = "size=64k" }));
    }
    turn.unmountUnder("/run/stick/");
    try testing.expect(!Mounts.has("/run/stick/a") and !Mounts.has("/run/stick/b"));
    try testing.expect(Mounts.has("/run/sticky"));
}

test "the loop's sleep ends at its deadline, or at once when a child has ended" {
    var w = supervisor.wakes.open("xdj-xz power switch").?;
    // the power switch's input device is on this machine
    try testing.expect(w.switch_fd != null);
    const before = os.sys.monotonicNs();
    w.wait(before + 300 * std.time.ns_per_ms);
    const slept = os.sys.monotonicNs() - before;
    try testing.expect(slept >= 300 * std.time.ns_per_ms and slept < 2 * std.time.ns_per_s);
    // a child that ends wakes it long before a deadline ten seconds away
    const argv = [_:null]?[*:0]const u8{"/no/such/program"};
    const pid = os.process.spawn("/no/such/program", &argv, &start.environment).?;
    const asleep = os.sys.monotonicNs();
    w.wait(asleep + 10 * std.time.ns_per_s);
    try testing.expect(os.sys.monotonicNs() - asleep < 2 * std.time.ns_per_s);
    try testing.expectEqual(pid, ended().?.pid);
}
