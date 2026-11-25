//! The decks' traces, kept by the main thread (a diagnostic, the coordinator, 2026-11-25):
//! each beat it drains every deck's trace ring (`threads/deck.zig`, `Shared.trace`) into a
//! history of that deck's last lines, and when the file `ask_path` is there it writes each
//! deck's history into /run as text and takes the file away. A deck's thread only pushes;
//! nothing of this is done in a turn.
//!
//! The text, a line a record, every number whole: `r NS COUNT PERIOD DOWN TOUCH PLAY` for a
//! reply (the period in ticks of 1.92 us, 0 for none), `b WAKE STATE PAST PLACE SPEED AT STEP
//! CORRECTION` for a block (the place in counts in 2^-16; the speed, the step and the
//! correction in 2^-32 of the record's own speed; the deck's place in 2^-32 of a frame).
const std = @import("std");
const os = @import("os");
const board = @import("board");
const engine = @import("../engine/root.zig");
const deck_thread = @import("../threads/deck.zig");

const linux = std.os.linux;
const log = std.log.scoped(.trace);

/// The file whose being there asks for the traces.
pub const ask_path = "/run/deck-trace.ask";

/// The lines a deck's history keeps: about four seconds of a turning jog.
const kept = 8192;

/// A deck's last lines, the oldest replaced.
const History = struct {
    lines: [kept]engine.report.Trace = undefined,
    /// Where the next line goes, and how many are held.
    next: u32 = 0,
    len: u32 = 0,

    fn add(self: *History, line: engine.report.Trace) void {
        self.lines[self.next] = line;
        self.next = (self.next + 1) % kept;
        self.len = @min(self.len + 1, kept);
    }
};

var histories: [board.decks]History = @splat(.{});

/// Every deck's trace ring drained into its history: at each beat, by the main thread.
pub fn gather(decks: []deck_thread.Shared) void {
    for (decks, &histories) |*shared, *history| {
        var line: engine.report.Trace = undefined;
        var taken: u32 = 0;
        while (taken < deck_thread.TraceRing.capacity and shared.trace.pop(&line)) : (taken += 1) history.add(line);
    }
}

/// When the ask is there: each deck's history written to `/run/deck-N.trace`, said in the log,
/// and then the ask taken away, so that its going says the traces are written.
pub fn dumpIfAsked() void {
    if (os.sys.failed(linux.faccessat(linux.AT.FDCWD, ask_path, linux.F_OK, 0))) return;
    defer _ = linux.unlink(ask_path);
    for (&histories, std.enums.values(board.Deck)) |*history, which| {
        var path: [32]u8 = undefined;
        const name = std.fmt.bufPrintSentinel(&path, "/run/{s}.trace", .{deck_thread.name(which)}, 0) catch unreachable;
        const written = write(name, history) catch |e| {
            log.err("{s} could not be written: {t}", .{ name, e });
            continue;
        };
        log.info("{s}: {d} lines written", .{ name, written });
    }
}

fn write(path: [:0]const u8, history: *const History) error{ Open, Write }!u32 {
    const fd = os.sys.open(path, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true }, 0o644) orelse return error.Open;
    defer os.sys.close(fd);
    var lines: u32 = 0;
    const first = (history.next + kept - history.len) % kept;
    while (lines < history.len) : (lines += 1) {
        var buf: [160]u8 = undefined;
        const text = format(&buf, history.lines[(first + lines) % kept]);
        switch (os.sys.write(fd, text)) {
            .wrote => {},
            .err => return error.Write,
        }
    }
    return lines;
}

/// A line of the trace as text.
fn format(buf: []u8, line: engine.report.Trace) []const u8 {
    return switch (line) {
        .reply => |r| std.fmt.bufPrint(buf, "r {d} {d} {d} {d} {d} {d}\n", .{ r.ns, r.count, r.period, @intFromBool(r.down), @intFromBool(r.touch), @intFromBool(r.play) }),
        .block => |b| std.fmt.bufPrint(buf, "b {d} {t} {d} {d} {d} {d} {d} {d}\n", .{ b.wake, b.state, @intFromBool(b.past_newest), b.place, b.speed, b.at, b.step, b.correction }),
    } catch unreachable;
}

const testing = std.testing;

test "a line of the trace is its numbers, whole" {
    var buf: [160]u8 = undefined;
    try testing.expectEqualStrings("r 5 1000 289 0 1 0\n", format(&buf, .{ .reply = .{ .ns = 5, .count = 1000, .period = 289, .down = false, .touch = true, .play = false } }));
    try testing.expectEqualStrings("b 7 held 1 65536 4294967296 8 -2 3\n", format(&buf, .{ .block = .{ .wake = 7, .state = .held, .past_newest = true, .place = 65536, .speed = 1 << 32, .at = 8, .step = -2, .correction = 3 } }));
}

test "the history keeps the last lines, the oldest replaced" {
    var h: History = .{};
    for (0..kept + 3) |n| h.add(.{ .reply = .{ .ns = n, .count = 0, .period = 0, .down = false, .touch = false, .play = false } });
    try testing.expectEqual(@as(u32, kept), h.len);
    const first = (h.next + kept - h.len) % kept;
    try testing.expectEqual(@as(u64, 3), h.lines[first].reply.ns);
}
