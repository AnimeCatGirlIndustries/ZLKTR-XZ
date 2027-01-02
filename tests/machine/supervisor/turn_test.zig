//! A turn's effects on the machine, with a program to supervise: the deck program as it is
//! installed on the deck, which the test initramfs carries at /fixtures/deck. It starts its
//! threads whole (both decks' devices, the control surface's links, the display), beats while
//! they go on, and ends with status 0 when told to stop, after its decks have faded.
//!
//! A case that starts the program ends it and takes it in on every way out, a failed one
//! too (`Held`), so that what it holds is never left to the next case or binary. And a
//! case waits for what the program says of itself (its name, its beat, its end), within
//! a limit sized for its whole start and stop on a busy emulator, never for a fixed time.
const std = @import("std");
const os = @import("os");
const board = @import("board");
const far = @import("far");
const supervisor = @import("supervisor");
const start = supervisor.start;
const kernel = supervisor.kernel;
const turn = supervisor.turn;
const services = supervisor.services;
const plan = supervisor.plan;

const linux = std.os.linux;
const testing = std.testing;

const program = "/fixtures/deck";
const deck: plan.Service = .{ .name = "deck", .path = program, .cgroup = "rt" };

fn textOf(comptime fmt: []const u8, pid: u32, buf: []u8) []const u8 {
    var path: [48]u8 = undefined;
    return kernel.readText(std.fmt.bufPrintSentinel(&path, fmt, .{pid}, 0) catch unreachable, buf);
}

/// How long the program is given to say something of itself: to become itself, to beat once
/// it is in place, to end once told to. Its start and stop on a busy emulator are seconds;
/// this is only a bound for one that hangs.
const patience_ms = 15_000;

/// A program a case has started, held until it has been taken in: `end` on every way out
/// of the case kills it, if it has not ended already, and waits for it to be taken in.
const Held = struct {
    pid: u32,
    taken: bool = false,

    /// Wait for this program to end, at most the patience, and take it in.
    fn ended(self: *Held) ?os.process.Ended {
        var out: [turn.max_reaped]os.process.Ended = undefined;
        const wait: far.Wait = .within(patience_ms);
        while (!wait.over()) : (far.sleepMs(20)) {
            for (turn.reap(&out)) |exit| if (exit.pid == self.pid) {
                self.taken = true;
                return exit;
            };
        }
        return null;
    }

    fn end(self: *Held) void {
        if (self.taken) return;
        turn.signal(&.{self.pid}, &.{.kill});
        _ = self.ended();
    }
};

/// Wait for a started child to have become its program: until then its name is its parent's.
fn becomes(pid: u32, name: []const u8) bool {
    var buf: [32]u8 = undefined;
    const wait: far.Wait = .within(patience_ms);
    while (!std.mem.eql(u8, std.mem.trimEnd(u8, textOf("/proc/{d}/comm", pid, &buf), "\n"), name)) wait.again(20) catch return false;
    return true;
}

/// Wait until the program has beaten, which it does once it is ready to be told to stop:
/// a signal sent before that ends it as any signal ends a program that has not asked for it.
fn beats() bool {
    var seen: turn.Beats = .{};
    const wait: far.Wait = .within(patience_ms);
    while (seen.last(os.sys.monotonicNs()) == null) wait.again(20) catch return false;
    return true;
}

/// The one child of the test's that has ended, waited for at most the patience.
fn ended() ?os.process.Ended {
    var out: [turn.max_reaped]os.process.Ended = undefined;
    const wait: far.Wait = .within(patience_ms);
    while (!wait.over()) : (far.sleepMs(20)) {
        const got = turn.reap(&out);
        if (got.len != 0) return got[0];
    }
    return null;
}

/// The cgroup tree as a plan makes it, once.
fn cgroups() void {
    start.mount(.{ .source = "cgroup2", .target = "/sys/fs/cgroup", .fstype = "cgroup2" });
    for (plan.of(.release, true).steps) |step| switch (step) {
        .write => |w| if (std.mem.startsWith(u8, w.path, "/sys/fs/cgroup/")) {
            kernel.write(w.path, w.value);
        },
        else => {},
    };
}

test "a program is started in its service's cgroup, named for its file, and is taken in when it is told to stop or ended" {
    cgroups();
    var buf: [64]u8 = undefined;
    // this process, like the supervisor, is outside the application's group
    try testing.expectEqualStrings("0::/\n", kernel.readText("/proc/self/cgroup", &buf));

    _ = os.sys.unlink(os.heartbeat.beat_path);
    var first: Held = .{ .pid = turn.spawn(deck, program, &.{}).? };
    defer first.end();
    try testing.expect(becomes(first.pid, "deck"));
    try testing.expectEqualStrings("0::/rt\n", textOf("/proc/{d}/cgroup", first.pid, &buf));
    // what freezes and ends the application as one is there to be written
    for ([_][*:0]const u8{ "/sys/fs/cgroup/rt/cgroup.freeze", "/sys/fs/cgroup/rt/cgroup.kill" }) |file| {
        try testing.expect(!os.sys.failed(linux.faccessat(linux.AT.FDCWD, file, linux.W_OK, 0)));
    }
    try testing.expect(os.sys.exists("/sys/fs/cgroup/rt/cgroup.events"));

    // told to stop once it is ready to be, it ends with status 0: a stop that was asked for
    try testing.expect(beats());
    turn.signal(&.{first.pid}, &.{.term});
    const stopped = first.ended() orelse return error.NotEnded;
    try testing.expectEqual(os.process.Ended.How{ .exited = 0 }, stopped.how);

    // ended, it is a child a signal ended
    var again: Held = .{ .pid = turn.spawn(deck, program, &.{}).? };
    defer again.end();
    try testing.expect(becomes(again.pid, "deck"));
    turn.signal(&.{again.pid}, &.{.kill});
    try testing.expectEqual(os.process.Ended.How{ .killed = 9 }, (again.ended() orelse return error.NotEnded).how);
}

test "a development binary named by the path file is a process called deck in the same group" {
    cgroups();
    kernel.write("/tmp/turn/deck.path", "/tmp/turn/dev/deck\n");
    _ = linux.mkdir("/tmp/turn/dev", 0o755);
    try testing.expect(!os.sys.failed(linux.symlink(program, "/tmp/turn/dev/deck")));
    var it: services.Supervised = .{ .service = .{ .name = "deck", .path = "/usr/bin/deck", .path_file = "/tmp/turn/deck.path", .cgroup = "rt" }, .is_program = true };
    var binary: [services.path_max + 1]u8 = undefined;
    var report: services.Report = .{};
    const launch = it.launch(turn.find(it.service, &binary), &report).start;
    try testing.expectEqualStrings("/tmp/turn/dev/deck", launch.path);
    var held: Held = .{ .pid = turn.spawn(it.service, launch.path, launch.args).? };
    defer held.end();
    try testing.expect(becomes(held.pid, "deck"));
    var buf: [32]u8 = undefined;
    try testing.expectEqualStrings("0::/rt\n", textOf("/proc/{d}/cgroup", held.pid, &buf));
}

test "the program's last beat is when its heartbeat file's stamp was seen to change, by the monotonic clock, and none before it has beaten" {
    _ = os.sys.unlink(os.heartbeat.beat_path);
    var seen: turn.Beats = .{};
    try testing.expectEqual(@as(?u64, null), seen.last(os.sys.monotonicNs()));
    var held: Held = .{ .pid = turn.spawn(.{ .name = "deck", .path = program, .cgroup = "rt" }, program, &.{}).? };
    defer held.end();
    // it beats once it is in place
    const first: far.Wait = .within(patience_ms);
    const beat = while (true) {
        if (seen.last(os.sys.monotonicNs())) |at| break at;
        first.again(20) catch return error.NoBeat;
    };
    const now = os.sys.monotonicNs();
    try testing.expect(beat <= now and now - beat < 2 * std.time.ns_per_s);
    // and again, about a second later: a later beat is a later time
    const second: far.Wait = .within(patience_ms);
    const later = while (true) {
        if (seen.last(os.sys.monotonicNs())) |at| if (at > beat) break at;
        second.again(20) catch return error.NoSecondBeat;
    };
    try testing.expect(later > beat);
}

test "what a process that is due finds: its hold file, the binary its path file names" {
    const sv: plan.Service = .{ .name = "deck", .path = program, .path_file = "/tmp/turn/find.path", .hold_file = "/tmp/turn/find.hold", .cgroup = "rt" };
    var binary: [services.path_max + 1]u8 = undefined;
    // neither of its files there
    const nothing = turn.find(sv, &binary);
    try testing.expect(!nothing.held and nothing.binary == null);
    // both
    kernel.write("/tmp/turn/find.hold", "");
    kernel.write("/tmp/turn/find.path", program ++ "\n");
    const found = turn.find(sv, &binary);
    try testing.expect(found.held);
    try testing.expectEqualStrings(program, found.binary.?.path);
    try testing.expect(found.binary.?.executable);
    // a path file that names a file that is no program
    kernel.write("/tmp/turn/find.path", "/tests.list\n");
    try testing.expect(!turn.find(sv, &binary).binary.?.executable);
}

test "the power switch reads off only when its level says off; on this machine, with nothing at its controller, it does not" {
    try testing.expect(!turn.switchOff(plan.of(.release, true).switch_level));
    kernel.write("/tmp/turn/switch", "off\n");
    try testing.expect(turn.switchOff("/tmp/turn/switch"));
    kernel.write("/tmp/turn/switch", "on\n");
    try testing.expect(!turn.switchOff("/tmp/turn/switch"));
    try testing.expect(!turn.switchOff("/tmp/turn/no-such-switch"));
}

test "everything mounted under the sticks' directory is unmounted, and nothing else" {
    for ([_][:0]const u8{ "/run/stick/a", "/run/stick/b", "/run/sticky" }) |target| {
        start.mount(.{ .source = "tmpfs", .target = target, .fstype = "tmpfs", .data = "size=64k" });
        try testing.expect(far.mounted(target));
    }
    turn.unmountUnder("/run/stick/");
    try testing.expect(!far.mounted("/run/stick/a") and !far.mounted("/run/stick/b"));
    try testing.expect(far.mounted("/run/sticky"));
}

test "the NAND's volumes are let go of at the stop: one unmounted, one held by a reader made read-only, one held by a writer left mounted, a place with nothing mounted passed over" {
    const Volume = struct {
        fn writable(dir: []const u8) bool {
            var buf: [96]u8 = undefined;
            const path = std.fmt.bufPrintSentinel(&buf, "{s}/new", .{dir}, 0) catch unreachable;
            const fd = linux.open(path, .{ .ACCMODE = .WRONLY, .CREAT = true }, 0o644);
            if (linux.errno(fd) != .SUCCESS) return false;
            _ = linux.close(@intCast(fd));
            return true;
        }
    };
    // tmpfs stands in for UBIFS: what is checked is the order and the fall-back, not the type
    for ([_][:0]const u8{ "/run/volumes/data", "/run/volumes/read", "/run/volumes/write" }) |target| {
        start.mount(.{ .source = "tmpfs", .target = target, .fstype = "tmpfs", .data = "size=64k" });
        try testing.expect(far.mounted(target));
    }
    // a file made, then held open for reading on one, and one held open for writing on the
    // other, as a service still running would
    const made = linux.open("/run/volumes/read/held", .{ .ACCMODE = .WRONLY, .CREAT = true }, 0o644);
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(made));
    _ = linux.close(@intCast(made));
    const reader = linux.open("/run/volumes/read/held", .{ .ACCMODE = .RDONLY }, 0);
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(reader));
    defer _ = linux.close(@intCast(reader));
    const writer = linux.open("/run/volumes/write/held", .{ .ACCMODE = .WRONLY, .CREAT = true }, 0o644);
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(writer));
    defer _ = linux.close(@intCast(writer));

    // as a plan lists them, in their mounting's order: let go of in the reverse
    const volume = struct {
        fn at(target: [:0]const u8) plan.Mount {
            return .{ .source = "tmpfs", .target = target, .fstype = "tmpfs" };
        }
    }.at;
    turn.letGoVolumes(&.{ volume("/run/volumes/none"), volume("/run/volumes/write"), volume("/run/volumes/read"), volume("/run/volumes/data") });
    try testing.expect(!far.mounted("/run/volumes/data"));
    // held by a reader: still there, and read-only
    try testing.expect(far.mounted("/run/volumes/read") and !Volume.writable("/run/volumes/read"));
    // held by a writer: the kernel refuses read-only, and it is left as it was
    try testing.expect(far.mounted("/run/volumes/write") and Volume.writable("/run/volumes/write"));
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
    const pid = os.process.spawn("/no/such/program", &argv, &turn.environment, null).?;
    const asleep = os.sys.monotonicNs();
    w.wait(asleep + 10 * std.time.ns_per_s);
    try testing.expect(os.sys.monotonicNs() - asleep < 2 * std.time.ns_per_s);
    try testing.expectEqual(pid, ended().?.pid);
}

/// The panel's light, as its file says it.
fn light() !u32 {
    var text: [16]u8 = undefined;
    return std.fmt.parseInt(u32, std.mem.trimEnd(u8, kernel.readText(board.panel.light.path, &text), "\n"), 10);
}

/// The loop's turns with one process of the utility plan, its program or a service, the switch on,
/// and the tools' lock a file of the case's own.
fn turnsOf(of_program: bool, lock: [*:0]const u8) turn.Turns {
    var l: supervisor.loop.Loop = .init(plan.of(.utility, false));
    l.items[0] = for (l.items[0..l.n]) |it| {
        if (it.is_program == of_program) break it;
    } else unreachable;
    l.n = 1;
    return .{ .machine = l, .watchdog = null, .switch_level = "/none", .lock = lock };
}

/// A tool's lock, in a file of the case's own.
const Lock = struct {
    const path = "/run/turn-test.lock";
    fd: i32,

    fn init() Lock {
        return .{ .fd = os.sys.open(path, .{ .ACCMODE = .RDWR, .CREAT = true }, 0o600).? };
    }

    fn deinit(l: Lock) void {
        os.sys.close(l.fd);
        _ = os.sys.unlink(path);
    }

    fn hold(l: Lock, held: bool) !void {
        const exclusive = 2;
        const unlock = 8;
        try testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.flock(l.fd, if (held) exclusive else unlock)));
    }
};

test "the program given up puts the panel's light out, once no tool holds the lock; each failure before it, and a service given up, leave it" {
    var text: [16]u8 = undefined;
    const before = kernel.readText(board.panel.light.path, &text);
    defer kernel.write(board.panel.light.path, before);
    const lock: Lock = .init();
    defer lock.deinit();
    const now = os.sys.monotonicNs();
    for ([_]struct { bool, bool }{ .{ false, false }, .{ true, false }, .{ true, true } }) |case| {
        const of_program, const held = case;
        kernel.write(board.panel.light.path, "40");
        try lock.hold(held);
        var turns = turnsOf(of_program, Lock.path);
        const it = &turns.machine.items[0];
        for (1..6) |failure| {
            // a program that cannot be run ends at once, a failure
            it.ran(turn.spawn(it.service, "/none", &.{}).?, now);
            var waited_ms: u32 = 0;
            while (it.state == .running) : (waited_ms += 10) {
                try testing.expect(waited_ms < patience_ms);
                os.sys.sleepNs(10 * std.time.ns_per_ms);
                _ = turns.begin(now);
            }
            _ = turns.end(now, null);
            try testing.expectEqual(@as(u32, if (of_program and !held and failure == 5) 0 else 40), try light());
        }
        try testing.expect(it.state == .failed);
        try lock.hold(false);
        _ = turns.begin(now);
        _ = turns.end(now, null);
        try testing.expectEqual(@as(u32, if (of_program) 0 else 40), try light());
    }
}

test "a hung program that its SIGKILL does not end: the kicks stop, and go on for as long as a tool holds the lock" {
    // the kernel's thread that makes its threads takes no signal: it stands for such a program
    const unkillable = 2;
    var text: [16]u8 = undefined;
    try testing.expectEqualStrings("kthreadd\n", textOf("/proc/{d}/comm", unkillable, &text));
    const lock: Lock = .init();
    defer lock.deinit();
    const now = os.sys.monotonicNs();
    const s = std.time.ns_per_s;
    var turns = turnsOf(true, Lock.path);
    turns.machine.items[0].ran(unkillable, now);
    try testing.expect(turns.begin(now));
    try testing.expect(turns.machine.hung_ended == null);
    // ended, and given its second
    try testing.expect(turns.begin(now + 11 * s));
    try testing.expect(turns.machine.hung_ended != null);
    for ([_]bool{ false, true, false }) |held| {
        try lock.hold(held);
        try testing.expectEqual(held, turns.begin(now + 12 * s));
    }
    try testing.expectEqualStrings("kthreadd\n", textOf("/proc/{d}/comm", unkillable, &text));
}

test "what a restart is for is the file's word; the player with no file, or with one that names no mode" {
    const path = "/tmp/a restart.mode";
    defer _ = os.sys.unlink(path);
    try testing.expectEqual(.normal, turn.restartMode(path));
    kernel.write(path, "secondary-maintenance\n");
    try testing.expectEqual(.@"secondary-maintenance", turn.restartMode(path));
    kernel.write(path, "failed\n");
    try testing.expectEqual(.normal, turn.restartMode(path));
}
