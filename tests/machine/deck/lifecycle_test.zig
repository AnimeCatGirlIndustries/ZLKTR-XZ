//! The deck program's life on the machine: `lifecycle.run` in a child of the test's, as the
//! program's `main` calls it. It locks its memory, places its arena, starts its disk thread
//! and its two decks' threads on the machine's card, beats to the supervisor's file, again
//! each period, and ends with the status of a requested stop when it is sent either of the
//! signals that ask for one. Only the machine has the card the decks' threads open.
const std = @import("std");
const os = @import("os");
const deck = @import("deck");
const far = @import("far");

const linux = std.os.linux;
const testing = std.testing;

/// How long the program is given to start and to end: its memory is half a gigabyte to
/// lock, and its decks fade before they end.
const limit_ms = 30_000;

/// The program's life in a child: its process number. The child ends with the status
/// `run` gives, as `main` does.
fn started() !u32 {
    const pid = linux.fork();
    if (os.sys.failed(pid)) return error.NoChild;
    if (pid == 0) linux.exit_group(@backingInt(deck.lifecycle.run()));
    return @intCast(pid);
}

fn beaten() bool {
    return !os.sys.failed(linux.faccessat(linux.AT.FDCWD, os.heartbeat.beat_path, linux.F_OK, 0));
}

/// Wait for a beat: the file is there. False when none has come in `ms`.
fn awaitBeat(ms: u64) bool {
    const wait: far.Wait = .within(ms);
    while (!beaten()) wait.again(5) catch return false;
    return true;
}

/// How the child ended, waited for up to the limit.
fn ended(pid: u32) !os.process.Ended {
    const wait: far.Wait = .within(limit_ms);
    while (!wait.over()) {
        if (os.process.reap()) |child| {
            try testing.expectEqual(pid, child.pid);
            return child;
        }
        far.sleepMs(5);
    }
    _ = os.process.signal(pid, .KILL);
    return error.StillRunning;
}

test "the program beats at its start and again a period later, and told to stop by TERM ends with status 0" {
    _ = linux.unlink(os.heartbeat.beat_path);
    const pid = try started();
    errdefer _ = os.process.signal(pid, .KILL);
    // the first beat comes once the signals are read from their descriptor: from here a
    // stop is a stop and not the signal's own end of the program
    try testing.expect(awaitBeat(limit_ms));
    // the beat taken away, the next one puts it back: within a period and half as much again
    try testing.expect(!os.sys.failed(linux.unlink(os.heartbeat.beat_path)));
    try testing.expect(!awaitBeat(deck.config.heartbeat.period_ms / 4));
    try testing.expect(awaitBeat(deck.config.heartbeat.period_ms * 5 / 4));
    try testing.expectEqual(linux.E.SUCCESS, os.process.signal(pid, .TERM));
    try testing.expectEqual(os.process.Ended.How{ .exited = @backingInt(deck.lifecycle.Exit.stopped) }, (try ended(pid)).how);
}

/// The kilobytes `/proc/PID/status` gives on its line `field:`, or null when it has none.
fn statusKb(pid: u32, comptime field: []const u8) ?u64 {
    var path: [32]u8 = undefined;
    var buf: [2048]u8 = undefined;
    const status_path = std.fmt.bufPrintSentinel(&path, "/proc/{d}/status", .{pid}, 0) catch return null;
    const text = switch (os.sys.readFile(status_path, &buf)) {
        .whole => |whole| whole,
        .too_long, .err => return null,
    };
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (!std.mem.startsWith(u8, line, field ++ ":")) continue;
        var words = std.mem.tokenizeAny(u8, line[field.len + 1 ..], " \t");
        return std.fmt.parseInt(u64, words.next() orelse return null, 10) catch null;
    }
    return null;
}

test "it locks the memory it has at its start, and not the arena it maps after: a few megabytes of half a gigabyte" {
    _ = linux.unlink(os.heartbeat.beat_path);
    const pid = try started();
    errdefer _ = os.process.signal(pid, .KILL);
    try testing.expect(awaitBeat(limit_ms));
    const locked = statusKb(pid, "VmLck") orelse return error.TestUnexpectedResult;
    const mapped = statusKb(pid, "VmSize") orelse return error.TestUnexpectedResult;
    std.debug.print("the program has {d} kB locked of {d} kB mapped\n", .{ locked, mapped });
    // its code, its data and what its threads share are locked; the 512 MiB of the
    // arena are mapped and none of it locked
    try testing.expect(locked > 0);
    try testing.expect(locked < 32 * 1024);
    try testing.expect(mapped > deck.arena.Deck.memory_bytes / 1024);
    try testing.expectEqual(linux.E.SUCCESS, os.process.signal(pid, .TERM));
    try testing.expectEqual(os.process.Ended.How{ .exited = 0 }, (try ended(pid)).how);
}

test "told to stop by INT, as from a terminal, it ends with status 0 too" {
    _ = linux.unlink(os.heartbeat.beat_path);
    const pid = try started();
    errdefer _ = os.process.signal(pid, .KILL);
    try testing.expect(awaitBeat(limit_ms));
    try testing.expectEqual(linux.E.SUCCESS, os.process.signal(pid, .INT));
    try testing.expectEqual(os.process.Ended.How{ .exited = 0 }, (try ended(pid)).how);
}

fn there(path: [*:0]const u8) bool {
    return !os.sys.failed(linux.faccessat(linux.AT.FDCWD, path, linux.F_OK, 0));
}

/// The frames deck `which`'s line of the counts file says were written to its device, its
/// stream running; null for no such line.
fn writtenOf(comptime which: []const u8) ?u64 {
    var buf: [1024]u8 = undefined;
    const text = switch (os.sys.readFile(deck.config.heartbeat.counts_path, &buf)) {
        .whole => |whole| whole,
        .too_long, .err => return null,
    };
    const begins = which ++ " phase running written ";
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| if (std.mem.startsWith(u8, line, begins)) {
        const end = std.mem.indexOfScalarPos(u8, line, begins.len, ' ') orelse return null;
        return std.fmt.parseInt(u64, line[begins.len..end], 10) catch null;
    };
    return null;
}

test "the running program says both outputs running in its counts file, and more frames written to each than its device holds; stopped, it leaves no such file" {
    _ = linux.unlink(os.heartbeat.beat_path);
    _ = linux.unlink(deck.config.heartbeat.counts_path);
    const pid = try started();
    errdefer _ = os.process.signal(pid, .KILL);
    inline for (.{ "deck-1", "deck-2" }) |which| {
        const wait: far.Wait = .within(limit_ms);
        var first: ?u64 = null;
        while (true) {
            if (writtenOf(which)) |now| {
                if (first) |was| if (now > was + deck.audio.Output.buffer_frames) break;
                if (first == null or now < first.?) first = now;
            }
            wait.again(20) catch |e| {
                std.debug.print("{s}'s output did not play on: {?d} frames\n", .{ which, first });
                return e;
            };
        }
    }
    try testing.expectEqual(linux.E.SUCCESS, os.process.signal(pid, .TERM));
    try testing.expectEqual(os.process.Ended.How{ .exited = 0 }, (try ended(pid)).how);
    try testing.expect(!there(deck.config.heartbeat.counts_path));
}

test "asked by its file, the running program writes each deck's trace into /run and takes the ask away" {
    _ = linux.unlink(os.heartbeat.beat_path);
    _ = linux.unlink("/run/deck-1.trace");
    _ = linux.unlink("/run/deck-2.trace");
    const pid = try started();
    errdefer _ = os.process.signal(pid, .KILL);
    try testing.expect(awaitBeat(limit_ms));
    const fd = os.sys.open(deck.trace.ask_path, .{ .ACCMODE = .WRONLY, .CREAT = true }, 0o644) orelse {
        std.debug.print("the ask could not be made\n", .{});
        return error.TestUnexpectedResult;
    };
    os.sys.close(fd);
    // taken at a beat
    const wait: far.Wait = .within(3 * deck.config.heartbeat.period_ms);
    while (there(deck.trace.ask_path)) wait.again(20) catch |e| {
        std.debug.print("the ask was not taken within three beats\n", .{});
        return e;
    };
    if (!there("/run/deck-1.trace") or !there("/run/deck-2.trace")) {
        std.debug.print("the ask was taken but a deck's trace is not in /run\n", .{});
        return error.TestUnexpectedResult;
    }
    // the blocks the decks made are in it
    var buf: [1024]u8 = undefined;
    const text = switch (os.sys.readFile("/run/deck-1.trace", &buf)) {
        .whole, .too_long => buf[0..],
        .err => return error.TestUnexpectedResult,
    };
    if (!(std.mem.startsWith(u8, text, "b ") or std.mem.indexOf(u8, text, "\nb ") != null)) {
        std.debug.print("deck 1's trace holds no block: it begins {s}\n", .{text[0..80]});
        return error.TestUnexpectedResult;
    }
    try testing.expectEqual(linux.E.SUCCESS, os.process.signal(pid, .TERM));
    try testing.expectEqual(os.process.Ended.How{ .exited = 0 }, (try ended(pid)).how);
}
