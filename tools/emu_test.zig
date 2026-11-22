//! Starts the emulator's machine once on an initramfs (zig build test-deck) and says whether
//! what ran there did what was expected. The one way anything built for the deck is run.
//! Two kinds of start, by what it is given:
//!
//!   emu_test --lock kernel.lock --xzk DIR --xz-emu FILE --runs DIR --initramfs FILE --wait SECONDS NAME...
//!   emu_test --lock kernel.lock --xzk DIR --xz-emu FILE --runs DIR --initramfs FILE --wait SECONDS
//!            --says TEXT... [--off-says TEXT...] [--also TEXT...]
//!
//! It boots the kernel kernel.lock names, with the emulator's device tree from the same
//! build. The machine is started by the emulator project's command, which takes a place of
//! the emulator's lease itself; `--wait` is how long it may queue for one, 0 to be refused
//! at once. A wait is never silent: when no place is free this program says so at once, with
//! the holders as the lease names them and how long it will wait, and says again when it has
//! its place.
//!
//! Each start has a run directory of its own, made in `--runs`: the machine's sockets, its
//! console's log, and the chip's cells while it runs. A pass removes it, and so does a start
//! that got no place of the lease, which had no machine; any other failure keeps it.
//!
//! Every start has this program at the far end of the machine's power controller (the run
//! directory's `power` socket), standing in for it: its reply says the power switch is on
//! from the start, and off once what the start is for has been said. The machine's first
//! program then turns the machine off, and the machine itself is asked whether its power is
//! off (over its monitor, the run directory's `qmp` socket).
//!
//! With NAMEs, the initramfs is the tests' (tools/initramfs.zig), whose init
//! (tests/emulator/init.zig) runs each binary and writes how it ended to the console. It
//! passes only when the console says every NAME ended with status 0 and that all were run,
//! having started once, and the power is then off. The switch goes off at the init's last
//! line.
//!
//! With `--says`, the initramfs's first program is the one under test (the supervisor). The
//! console is to hold every `--says` TEXT, each after the one before; then the switch goes
//! off, and the console is to hold every `--off-says` TEXT after those, in order; and every
//! `--also` TEXT anywhere (what another process says in its own time). It passes when it
//! holds them all, having started once, and the power is then off.
//!
//! Everything else is a failure, never a pass and never a skip: no place of the lease within
//! the wait (exit status 75, with the holders' line), a machine that did not start, a kernel panic, a machine that
//! reset and started again, a run directory whose path is too long for the machine's sockets,
//! the time limit, a binary with no result or another status, a
//! TEXT the console never held, a machine left on. The machine is stopped on every way out.
//!
//! A pass is one line (after the two of a wait, when it waited): what ran, how long the lease
//! and the machine took, on which kernel and which emulator. A failure says what failed with what the console held, keeps the run
//! directory and names its console log.
const std = @import("std");
const Io = std.Io;

/// The kernel store's variant the tests boot, and its files: the kernel, and the device
/// tree of the emulator's machine.
const variant = "utility";
const kernel_file = "zImage";
const tree_file = "imx6q-xdj-xz-emu.dtb";

/// The emulator's NAND chip: 2048 blocks of 64 pages, each 2048 data and 64 spare bytes. A
/// blank chip is all ones; the tests do not touch it, but the machine is not started
/// without its cells.
const nand_bytes = 2048 * 64 * (2048 + 64);

/// What tests/emulator/init.zig begins each of its lines with.
const mark = "zlktr-test: ";

/// The kernel's first line at every start of the machine: more than one is a machine that
/// reset.
const kernel_starts = "Booting Linux on physical CPU";

/// How long the machine may take from its start to the init's last line, or to the last
/// text it is to say.
const limit_seconds = 300;
/// How long the emulator's command may take to start the machine once it has its place.
const start_seconds = 60;
/// How long the machine may take from the init's last line to its power going: the guest's
/// own way from one to the other can be seconds on a busy host.
const off_seconds = 30;

/// What a run directory's path must be shorter than, in bytes: the emulator names the
/// machine's sockets inside it, and a socket's path is at most 104. The emulator's own rule.
const run_dir_limit = 80;

/// The lease's refusal (sysexits' EX_TEMPFAIL), passed on as this program's own status.
const refused_status = 75;

/// What the lease's command begins its one line with when it starts to wait for a place; the
/// rest of the line is the holders.
const lease_waits = "waiting for emulator: ";

const Args = struct {
    lock: []const u8 = "",
    xzk: []const u8 = "",
    xz_emu: []const u8 = "",
    /// The directory the run directories are made in.
    runs: []const u8 = "",
    initramfs: []const u8 = "",
    wait: u32 = 0,
    /// The test binaries the tests' init is to run.
    names: []const []const u8 = &.{},
    /// What the console is to hold, in order, when the first program is the one under test.
    says: []const []const u8 = &.{},
    /// What it is to hold after those, in order, once the power switch has gone off.
    off_says: []const []const u8 = &.{},
    /// What the console is to hold as well, wherever: another process's lines.
    also: []const []const u8 = &.{},
};

pub fn main(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();
    const io = init.io;
    const args = try parse(arena, try init.minimal.args.toSlice(arena));
    var report: std.Io.Writer.Allocating = .init(arena);
    const say = &report.writer;
    var facts: Facts = .{};
    const status = run(arena, io, args, &facts, say) catch |e| failed: {
        try say.print("test-deck: {t}\n", .{e});
        break :failed 1;
    };
    if (status == 0) {
        var what: [96]u8 = undefined;
        const did = if (args.names.len != 0)
            try std.fmt.bufPrint(&what, "{d} test binaries passed on the emulator's machine", .{args.names.len})
        else
            try std.fmt.bufPrint(&what, "the machine's first program said all {d} expected lines and turned the machine off at its switch", .{args.says.len + args.off_says.len + args.also.len});
        std.debug.print("test-deck: {s} in {d} ms (lease wait {d} ms; kernel {s} {s}; emulator {s})\n", .{ did, facts.machine_ms, facts.lease_wait_ms, facts.kernel[0..@min(12, facts.kernel.len)], variant, facts.emulator });
    } else {
        std.debug.print("{s}", .{report.written()});
    }
    return status;
}

/// What a run found out of itself on the way, for the line a pass is.
const Facts = struct {
    kernel: []const u8 = "",
    emulator: []const u8 = "",
    lease_wait_ms: i96 = 0,
    machine_ms: i96 = 0,
};

fn run(arena: std.mem.Allocator, io: Io, args: Args, facts: *Facts, say: *std.Io.Writer) !u8 {
    const cwd = Io.Dir.cwd();

    // the kernel: the build kernel.lock names, found and checked by the kernel project's command
    const key = try lockValue(arena, io, args.lock, "key");
    if (key.len != 64) return error.KernelLockKey;
    const found = try std.process.run(arena, io, .{ .argv = &.{ "uv", "run", "--quiet", "--project", args.xzk, "xzk", "path", key, variant } });
    if (!found.term.success()) {
        try say.print("test-deck: the kernel store has no checked build {s} ({s}):\n{s}", .{ key, variant, found.stderr });
        return 1;
    }
    const kernel_dir = std.mem.trim(u8, found.stdout, " \n");
    // `xzk path` checks the build against its own manifest, here and now, which is why it is
    // asked at every run and its answer never kept. It does not know what kernel.lock says
    // the build was made from: that is checked here, so the lock's `commit` is true or the
    // run fails
    const lock_commit = try lockValue(arena, io, args.lock, "commit");
    const built_from = try manifestCommit(arena, io, kernel_dir);
    if (!std.mem.eql(u8, lock_commit, built_from)) {
        try say.print("test-deck: kernel.lock says commit {s}; the build {s} was made from {s}\n", .{ lock_commit, key, built_from });
        return 1;
    }
    facts.kernel = key;
    try say.print("kernel {s} ({s})\n", .{ key, variant });

    // the run directory, named by the time: refused before anything is made when its path is
    // too long for the sockets the machine is to have inside it
    const run_dir = try std.fmt.allocPrint(arena, "{s}/{x:0>16}", .{ args.runs, @as(u64, @truncate(@as(u96, @bitCast(Io.Timestamp.now(io, .real).nanoseconds)))) });
    if (run_dir.len >= run_dir_limit) {
        try say.print("test-deck: the run directory's path is {d} bytes, and the machine's sockets inside it need it under {d}: {s}\n", .{ run_dir.len, run_dir_limit, run_dir });
        return 1;
    }
    try cwd.createDirPath(io, run_dir);
    const console_path = try std.fs.path.join(arena, &.{ run_dir, "console.log" });
    const nand_path = try std.fs.path.join(arena, &.{ run_dir, "nand.img" });
    const machine_log = try std.fs.path.join(arena, &.{ run_dir, "machine.log" });
    // what is left behind, once the machine is stopped (the deferred steps below run before
    // these): a run that passed leaves nothing, and neither does one refused its place, whose
    // one log is in what this program says; one that failed keeps its directory for its
    // console's log, without the chip's cells, a quarter of a gibibyte that hold nothing
    var passed = false;
    var refused = false;
    defer if (passed or refused) cwd.deleteTree(io, run_dir) catch {};
    try blankNand(io, nand_path);
    defer cwd.deleteFile(io, nand_path) catch {};

    // the machine: what it and the lease's command say goes to a file, read if it fails
    const log = try cwd.createFile(io, machine_log, .{});
    defer log.close(io);
    const wait_text = try std.fmt.allocPrint(arena, "{d}", .{args.wait});
    const asked = Io.Timestamp.now(io, .awake);
    var machine = try std.process.spawn(io, .{
        .argv = &.{
            args.xz_emu, "direct",
            "--run",     run_dir,
            "--kernel",  try std.fs.path.join(arena, &.{ kernel_dir, kernel_file }),
            "--dtb",     try std.fs.path.join(arena, &.{ kernel_dir, tree_file }),
            "--initrd",  args.initramfs,
            "--nand",    nand_path,
            "--wait",    wait_text,
        },
        .stdin = .ignore,
        .stdout = .{ .file = log },
        .stderr = .{ .file = log },
    });
    const machine_pid = machine.id.?;
    var waiter: Waiter = .{ .machine = &machine, .io = io };
    const waiting = try std.Thread.spawn(.{}, Waiter.wait, .{&waiter});
    // on every way out the machine is stopped and seen to be gone, so no run keeps a place of
    // the lease: by the emulator's own command, and by a signal to the machine itself if that
    // command could not do it
    defer {
        if (!waiter.gone.load(.acquire)) {
            const stopped = std.process.run(arena, io, .{ .argv = &.{ args.xz_emu, "stop", "--run", run_dir } }) catch null;
            if (stopped == null or !stopped.?.term.success()) std.posix.kill(machine_pid, .TERM) catch {};
        }
        waiting.join();
    }

    // until the machine starts: it queues for its place first, which is said here as soon as
    // the lease's command says it, and at the wait's end it is refused
    const start_limit: i96 = (@as(i96, args.wait) + start_seconds) * std.time.ns_per_s;
    var queued = false;
    while (true) {
        if (cwd.access(io, console_path, .{})) |_| break else |_| {}
        const said = cwd.readFileAlloc(io, machine_log, arena, .unlimited) catch "";
        if (!queued) if (lineAfter(said, lease_waits)) |holders| {
            queued = true;
            std.debug.print("test-deck: no place of the emulator's lease is free; waiting up to {d} s for one: {s}\n", .{ args.wait, holders });
        };
        if (waiter.gone.load(.acquire)) {
            if (waiter.status == refused_status) {
                refused = true;
                if (args.wait == 0)
                    try say.print("test-deck: no place of the emulator's lease is free, and -Demulator-wait=0 is to be refused at once:\n{s}", .{said})
                else
                    try say.print("test-deck: no place of the emulator's lease came free in {d} s:\n{s}", .{ args.wait, said });
                return refused_status;
            }
            try say.print("test-deck: the machine did not start (status {d}):\n{s}", .{ waiter.status, said });
            return 1;
        }
        if (asked.untilNow(io, .awake).nanoseconds > start_limit) {
            try say.print("test-deck: no machine after {d} s (log: {s})\n", .{ @divTrunc(start_limit, std.time.ns_per_s), machine_log });
            return 1;
        }
        try io.sleep(.fromMilliseconds(100), .awake);
    }
    const started = Io.Timestamp.now(io, .awake);
    facts.lease_wait_ms = @divTrunc(asked.durationTo(started).nanoseconds, std.time.ns_per_ms);
    if (queued) std.debug.print("test-deck: a place of the emulator's lease after {d} ms\n", .{facts.lease_wait_ms});
    facts.emulator = try qemuBuild(arena, io, run_dir);
    try say.print("lease wait {d} ms\nemulator build {s}\n", .{ facts.lease_wait_ms, facts.emulator });

    // the power controller's far end: the switch on from the start
    var power = Power.connect(io, try std.fs.path.join(arena, &.{ run_dir, "power" })) catch |e| {
        try say.print("test-deck: the machine's power controller could not be reached ({t})\n", .{e});
        return 1;
    };
    defer power.close();
    try power.stand(&Power.reply(.on));

    // until what the start is for has been said; then the switch off, and until the power goes
    var console: []const u8 = "";
    var done_at: ?Io.Timestamp = null;
    const monitor = try std.fs.path.join(arena, &.{ run_dir, "qmp" });
    const outcome: enum { off, left_on, no_monitor, panic, reset, limit, gone } = while (true) {
        console = readConsole(arena, io, console_path);
        if (std.mem.indexOf(u8, console, "Kernel panic") != null) break .panic;
        // the kernel says so once a start of the machine: twice is a machine that reset
        if (std.mem.count(u8, console, kernel_starts) > 1) break .reset;
        const said = if (args.names.len != 0)
            std.mem.indexOf(u8, console, "\n" ++ mark ++ "done\n") != null
        else
            missingOf(console, args.says, &.{}) == null;
        if (said) {
            // The switch goes off, and stays off: the kernel sends the controller its last
            // frame until the supply goes, and the controller lets it go only while its
            // reply has the switch off. Then the machine is asked whether its power
            // controller has taken the supply, which is the one thing its `shutdown` means.
            if (done_at == null) try power.stand(&Power.reply(.off));
            const status = Qmp.ask(arena, io, monitor, Qmp.Status, "{\"execute\":\"query-status\"}") catch |e| {
                try say.print("test-deck: the machine's monitor could not be asked whether the power is off ({t})\n", .{e});
                break .no_monitor;
            };
            if (std.mem.eql(u8, status.status, "shutdown")) break .off;
            if (done_at == null) done_at = Io.Timestamp.now(io, .awake);
            if (done_at.?.untilNow(io, .awake).nanoseconds > off_seconds * std.time.ns_per_s) break .left_on;
        }
        if (waiter.gone.load(.acquire)) break .gone;
        if (started.untilNow(io, .awake).nanoseconds > limit_seconds * std.time.ns_per_s) break .limit;
        try io.sleep(.fromMilliseconds(50), .awake);
    };
    facts.machine_ms = @divTrunc(started.untilNow(io, .awake).nanoseconds, std.time.ns_per_ms);
    try say.print("machine ran {d} ms\n", .{facts.machine_ms});

    passed = outcome == .off;
    switch (outcome) {
        .off => {},
        .left_on => {
            // why: whether the kernel's last frame ever reached the power controller
            const frames = Qmp.ask(arena, io, monitor, i64, "{\"execute\":\"qom-get\",\"arguments\":{\"path\":\"/machine/mcu-power\",\"property\":\"last-frames\"}}") catch -1;
            try say.print("test-deck: the power switch went off and the machine was not powered off within {d} s: {s}\n", .{ off_seconds, switch (frames) {
                -1 => "and its monitor does not say how many last frames the power controller got",
                0 => "the power controller got no last frame (the kernel was not asked to power off, or did not get that far)",
                else => "the power controller got the last frame and kept the supply (its switch read on)",
            } });
        },
        .no_monitor => {},
        .panic => try say.print("test-deck: the kernel panicked\n", .{}),
        .reset => try say.print("test-deck: the machine reset and started again\n", .{}),
        .limit => try say.print("test-deck: not done after {d} s\n", .{limit_seconds}),
        .gone => try say.print("test-deck: the machine stopped before the tests were done\n", .{}),
    }
    // by this program's own list of what was packed, never by what the machine says it ran:
    // an init that found no tests, or fewer, says `done` and still fails here
    for (args.names) |name| {
        const result = resultOf(console, name);
        if (result.passed) {
            try say.print("{s}: passed\n", .{name});
        } else {
            passed = false;
            try say.print("{s}: FAILED ({s})\n{s}\n", .{ name, result.how, result.output });
        }
    }
    const all_said = try std.mem.concat(arena, []const u8, &.{ args.says, args.off_says });
    if (missingOf(console, all_said, args.also)) |text| {
        passed = false;
        // from the first program's first line on: what it did say
        const from = std.mem.indexOf(u8, console, "Run /init as init process") orelse 0;
        try say.print("test-deck: the console never said, after what came before it: {s}\n{s}\n", .{ text, console[from..] });
    }
    if (passed) return 0;
    try say.print("test-deck: the console's log is {s}\n", .{console_path});
    return 1;
}

/// This program at the far end of the machine's power controller: the run directory's
/// `power` socket. The emulator's model answers the kernel's link driver with whatever
/// reply was last written here whole; this program writes the two a controller has for its
/// switch.
const Power = struct {
    io: Io,
    stream: Io.net.Stream,
    discarding: std.Thread,

    /// A reply is 36 bytes: the switch in byte 27 (any value but 0 is on; the unit's
    /// controller sends 1), a check over bytes 0 to 31 in bytes 32 and 33, high byte first,
    /// and two bytes nobody reads. The kernel's driver drops a reply whose check fails,
    /// which is why a machine with nobody here reads its switch as unknown.
    const reply_bytes = 36;
    const switch_byte = 27;
    const checked_bytes = 32;

    fn reply(level: enum { on, off }) [reply_bytes]u8 {
        var bytes: [reply_bytes]u8 = @splat(0);
        bytes[switch_byte] = @intFromBool(level == .on);
        std.mem.writeInt(u16, bytes[checked_bytes..][0..2], check(bytes[0..checked_bytes]), .big);
        return bytes;
    }

    /// CRC-16/X-25: the polynomial 0x1021 reflected (0x8408), begun at 0xffff, complemented.
    fn check(bytes: []const u8) u16 {
        var crc: u16 = 0xffff;
        for (bytes) |byte| {
            crc ^= byte;
            for (0..8) |_| crc = if (crc & 1 != 0) (crc >> 1) ^ 0x8408 else crc >> 1;
        }
        return ~crc;
    }

    fn connect(io: Io, socket: []const u8) !Power {
        const address = try Io.net.UnixAddress.init(socket);
        const stream = try address.connect(io);
        // What the kernel sends the controller arrives here whenever it changes. It is read
        // and thrown away, so the socket never fills and holds the machine up.
        const discarding = try std.Thread.spawn(.{}, discard, .{ io, stream });
        return .{ .io = io, .stream = stream, .discarding = discarding };
    }

    /// The reply from now on: written whole in one write, which is when the model takes it.
    fn stand(p: *Power, bytes: *const [reply_bytes]u8) !void {
        var none: [0]u8 = undefined;
        var writer = p.stream.writer(p.io, &none);
        try writer.interface.writeAll(bytes);
        try writer.interface.flush();
    }

    fn close(p: *Power) void {
        p.stream.shutdown(p.io, .both) catch {};
        p.discarding.join();
        p.stream.close(p.io);
    }

    fn discard(io: Io, stream: Io.net.Stream) void {
        var buf: [256]u8 = undefined;
        var reader = stream.reader(io, &buf);
        // to the socket's end: when the machine goes, or this end is shut
        _ = reader.interface.discardRemaining() catch {};
    }
};

/// The first of `says` the console does not hold after the ones before it, or the first of
/// `also` it does not hold at all; null when it holds them all.
fn missingOf(console: []const u8, says: []const []const u8, also: []const []const u8) ?[]const u8 {
    var from: usize = 0;
    for (says) |text| {
        const at = std.mem.indexOfPos(u8, console, from, text) orelse return text;
        from = at + text.len;
    }
    for (also) |text| if (std.mem.indexOf(u8, console, text) == null) return text;
    return null;
}

/// The machine's monitor: QEMU's own protocol on the run directory's `qmp` socket, the
/// emulator project's interface for what the machine says of itself. It takes one client at
/// a time, so each question is a connection of its own: the greeting, the capabilities, the
/// command, its answer.
const Qmp = struct {
    /// `query-status`: `shutdown` once the power controller has taken the supply. Nothing
    /// else on this machine raises a shutdown.
    const Status = struct { status: []const u8 };

    fn ask(arena: std.mem.Allocator, io: Io, socket: []const u8, comptime Answer: type, command: []const u8) !Answer {
        const address = try Io.net.UnixAddress.init(socket);
        const stream = try address.connect(io);
        defer stream.close(io);
        var in: [4096]u8 = undefined;
        var out: [256]u8 = undefined;
        var reader = stream.reader(io, &in);
        var writer = stream.writer(io, &out);
        _ = try reader.interface.takeDelimiterInclusive('\n');
        try writer.interface.writeAll("{\"execute\":\"qmp_capabilities\"}\n");
        try writer.interface.flush();
        _ = try answer(&reader.interface);
        try writer.interface.writeAll(command);
        try writer.interface.writeAll("\n");
        try writer.interface.flush();
        const line = try arena.dupe(u8, try answer(&reader.interface));
        const parsed = try std.json.parseFromSliceLeaky(struct { @"return": Answer }, arena, line, .{ .ignore_unknown_fields = true });
        return parsed.@"return";
    }

    /// The next line that answers a command: what the machine says unasked (an event) is
    /// passed over.
    fn answer(reader: *std.Io.Reader) ![]const u8 {
        while (true) {
            const line = try reader.takeDelimiterInclusive('\n');
            if (std.mem.indexOf(u8, line, "\"event\"") == null) return line;
        }
    }
};

/// The machine's process, waited for on a thread of its own so that the run can watch the
/// console and the clock meanwhile.
const Waiter = struct {
    machine: *std.process.Child,
    io: Io,
    gone: std.atomic.Value(bool) = .init(false),
    /// Its exit status, or 255 when it did not end by itself. Read once `gone`.
    status: u8 = 255,

    fn wait(self: *Waiter) void {
        if (self.machine.wait(self.io)) |term| switch (term) {
            .exited => |code| self.status = code,
            else => {},
        } else |_| {}
        self.gone.store(true, .release);
    }
};

const Result = struct {
    passed: bool,
    /// The init's word for how the binary ended, or that it said none.
    how: []const u8,
    /// What the console held while the binary ran: its own output, for a failure.
    output: []const u8,
};

/// What the console says of one binary. The init's lines are each on a line of their own;
/// what lies between the line before a binary's and its own is what was written while it ran.
fn resultOf(console: []const u8, name: []const u8) Result {
    var before: usize = 0;
    var from: usize = 0;
    while (std.mem.indexOfPos(u8, console, from, "\n" ++ mark)) |at| {
        const line_start = at + 1 + mark.len;
        const line_end = std.mem.indexOfScalarPos(u8, console, line_start, '\n') orelse console.len;
        const line = console[line_start..line_end];
        if (std.mem.startsWith(u8, line, name) and line.len > name.len and line[name.len] == ' ') {
            const how = line[name.len + 1 ..];
            return .{ .passed = std.mem.eql(u8, how, "exit=0"), .how = how, .output = console[before..at] };
        }
        before = line_end;
        from = line_end;
    }
    return .{ .passed = false, .how = "no result on the console", .output = console[before..] };
}

/// The rest of the first line of `text` that begins with `prefix`, when a whole such line is
/// there: one still being written is not yet a line.
fn lineAfter(text: []const u8, prefix: []const u8) ?[]const u8 {
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (lines.peek() == null) return null;
        if (std.mem.cutPrefix(u8, line, prefix)) |rest| return rest;
    }
    return null;
}

/// The console's log so far, as lines ended by a line feed alone: a serial console ends each
/// with a carriage return too.
fn readConsole(arena: std.mem.Allocator, io: Io, path: []const u8) []const u8 {
    const raw = Io.Dir.cwd().readFileAlloc(io, path, arena, .unlimited) catch return "";
    var kept: usize = 0;
    for (raw) |byte| {
        if (byte == '\r') continue;
        raw[kept] = byte;
        kept += 1;
    }
    return raw[0..kept];
}

/// A value of kernel.lock: its line `<name> = "<value>"`.
fn lockValue(arena: std.mem.Allocator, io: Io, path: []const u8, comptime name: []const u8) ![]const u8 {
    const text = try Io.Dir.cwd().readFileAlloc(io, path, arena, .unlimited);
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        const value = std.mem.cutPrefix(u8, line, name ++ " = \"") orelse continue;
        return std.mem.trimEnd(u8, value, "\"");
    }
    return error.KernelLockValue;
}

/// The commit a build in the kernel store was made from: `source.commit` of the manifest in
/// the build's directory, which is the variant's parent.
fn manifestCommit(arena: std.mem.Allocator, io: Io, variant_dir: []const u8) ![]const u8 {
    const path = try std.fs.path.join(arena, &.{ std.fs.path.dirname(variant_dir) orelse return error.KernelManifest, "manifest.json" });
    const text = try Io.Dir.cwd().readFileAlloc(io, path, arena, .unlimited);
    const Manifest = struct { source: struct { commit: []const u8 } };
    const manifest = std.json.parseFromSliceLeaky(Manifest, arena, text, .{ .ignore_unknown_fields = true }) catch return error.KernelManifest;
    return manifest.source.commit;
}

/// A blank chip: every cell one.
fn blankNand(io: Io, path: []const u8) !void {
    const file = try Io.Dir.cwd().createFile(io, path, .{});
    defer file.close(io);
    const ones: [1024 * 1024]u8 = @splat(0xff);
    var written: u64 = 0;
    while (written < nand_bytes) {
        const part = @min(ones.len, nand_bytes - written);
        try file.writeStreamingAll(io, ones[0..part]);
        written += part;
    }
}

/// The emulator build the machine ran on, as its machine.json names it: the emulator
/// project's commit, and the QEMU program made from it by the start of its SHA-256.
fn qemuBuild(arena: std.mem.Allocator, io: Io, run_dir: []const u8) ![]const u8 {
    const path = try std.fs.path.join(arena, &.{ run_dir, "machine.json" });
    const text = Io.Dir.cwd().readFileAlloc(io, path, arena, .unlimited) catch return "unknown";
    const Note = struct { qemu_sha256: []const u8 = "", qemu_build: ?struct { commit: []const u8 } = null };
    const note = std.json.parseFromSliceLeaky(Note, arena, text, .{ .ignore_unknown_fields = true }) catch return "unknown";
    const commit = if (note.qemu_build) |build| build.commit else "unknown";
    return std.fmt.allocPrint(arena, "{s} (QEMU {s})", .{ commit, note.qemu_sha256[0..@min(12, note.qemu_sha256.len)] });
}

fn parse(arena: std.mem.Allocator, argv: []const []const u8) !Args {
    var args: Args = .{};
    var names: std.ArrayList([]const u8) = .empty;
    var says: std.ArrayList([]const u8) = .empty;
    var also: std.ArrayList([]const u8) = .empty;
    var off_says: std.ArrayList([]const u8) = .empty;
    var i: usize = 1;
    while (i < argv.len) : (i += 1) {
        const arg = argv[i];
        if (!std.mem.startsWith(u8, arg, "--")) {
            try names.append(arena, arg);
            continue;
        }
        i += 1;
        if (i == argv.len) return error.Usage;
        const value = argv[i];
        if (std.mem.eql(u8, arg, "--lock")) {
            args.lock = value;
        } else if (std.mem.eql(u8, arg, "--xzk")) {
            args.xzk = value;
        } else if (std.mem.eql(u8, arg, "--xz-emu")) {
            args.xz_emu = value;
        } else if (std.mem.eql(u8, arg, "--runs")) {
            args.runs = value;
        } else if (std.mem.eql(u8, arg, "--initramfs")) {
            args.initramfs = value;
        } else if (std.mem.eql(u8, arg, "--says")) {
            try says.append(arena, value);
        } else if (std.mem.eql(u8, arg, "--off-says")) {
            try off_says.append(arena, value);
        } else if (std.mem.eql(u8, arg, "--also")) {
            try also.append(arena, value);
        } else if (std.mem.eql(u8, arg, "--wait")) {
            args.wait = try std.fmt.parseInt(u32, value, 10);
        } else return error.Usage;
    }
    args.names = names.items;
    args.says = says.items;
    args.also = also.items;
    args.off_says = off_says.items;
    if (args.lock.len == 0 or args.xzk.len == 0 or args.xz_emu.len == 0 or args.runs.len == 0 or args.initramfs.len == 0) return error.Usage;
    // one kind of start or the other
    if ((args.names.len == 0) == (args.says.len == 0)) return error.Usage;
    return args;
}

const testing = std.testing;

const sample =
    \\[    1.9] Run /init as init process
    \\
    \\zlktr-test: start
    \\1/2 a...OK
    \\All 2 tests passed.
    \\
    \\zlktr-test: os exit=0
    \\1/3 b...FAIL
    \\
    \\zlktr-test: os-system exit=1
    \\
    \\zlktr-test: deck killed=11
    \\
    \\zlktr-test: done
    \\
;

test "a binary's result is its own line: status 0 passes, another status or a signal does not" {
    try testing.expect(resultOf(sample, "os").passed);
    const system = resultOf(sample, "os-system");
    try testing.expect(!system.passed);
    try testing.expectEqualStrings("exit=1", system.how);
    try testing.expect(std.mem.indexOf(u8, system.output, "1/3 b...FAIL") != null);
    try testing.expect(std.mem.indexOf(u8, system.output, "All 2 tests passed") == null);
    // the first binary's output begins after the init's first line, not with the kernel's start
    try testing.expect(std.mem.indexOf(u8, resultOf(sample, "os").output, "Run /init") == null);
    try testing.expectEqualStrings("killed=11", resultOf(sample, "deck").how);
}

test "a binary the console says nothing of has not passed, and a name is not matched by a longer one" {
    try testing.expect(!resultOf(sample, "missing").passed);
    try testing.expect(!resultOf("\n" ++ mark ++ "os-system exit=0\n", "os").passed);
}

test "what a first program is to say is found in order, each after the one before; the first that is missing is named" {
    const console = "a\nsupervisor: cannot run ip\nstandin: started\nsupervisor: udhcpc failed; restart in 500 ms\n";
    try testing.expect(missingOf(console, &.{ "cannot run ip", "standin: started", "restart in 500 ms" }, &.{}) == null);
    // there, but before what should come before it
    try testing.expectEqualStrings("cannot run ip", missingOf(console, &.{ "standin: started", "cannot run ip" }, &.{}).?);
    try testing.expectEqualStrings("restart in 1000 ms", missingOf(console, &.{ "standin: started", "restart in 1000 ms" }, &.{}).?);
    // said once is not said twice
    try testing.expectEqualStrings("standin: started", missingOf(console, &.{ "standin: started", "standin: started" }, &.{}).?);
    try testing.expect(missingOf(console, &.{}, &.{}) == null);
    // what is only to be there is found wherever it is, before what is in order or after
    try testing.expect(missingOf(console, &.{ "standin: started", "restart in 500 ms" }, &.{"cannot run ip"}) == null);
    try testing.expectEqualStrings("no such line", missingOf(console, &.{"cannot run ip"}, &.{"no such line"}).?);
}

test "the lease's wait is its command's own line, whole, with the holders after its first words" {
    const holders = "slot 1: a, for b, since c, pid 1; slot 2: d, for e, since f, pid 2";
    try testing.expectEqualStrings(holders, lineAfter("some warning\n" ++ lease_waits ++ holders ++ "\n", lease_waits).?);
    // a line still being written is not passed on in part
    try testing.expect(lineAfter(lease_waits ++ "slot 1: a, for", lease_waits) == null);
    // the refusal's line at the wait's end is another line
    try testing.expect(lineAfter("emulator is held: " ++ holders ++ "\n", lease_waits) == null);
    try testing.expect(lineAfter("", lease_waits) == null);
}

test "the power controller's two replies: the switch in byte 27 and the check over the first 32 bytes, high byte first" {
    // as the emulator's and the kernel's projects each worked them out from the link's spec
    var on: [Power.reply_bytes]u8 = undefined;
    var off: [Power.reply_bytes]u8 = undefined;
    _ = try std.fmt.hexToBytes(&on, "0000000000000000000000000000000000000000000000000000000100000000c6340000");
    _ = try std.fmt.hexToBytes(&off, "0000000000000000000000000000000000000000000000000000000000000000cd700000");
    try testing.expectEqualSlices(u8, &on, &Power.reply(.on));
    try testing.expectEqualSlices(u8, &off, &Power.reply(.off));
    // the check of 32 zero bytes, which is why a reply of all zeros is no reply
    try testing.expectEqual(@as(u16, 0xcd70), Power.check(&@as([32]u8, @splat(0))));
    // CRC-16/X-25's own check value
    try testing.expectEqual(@as(u16, 0x906e), Power.check("123456789"));
}
