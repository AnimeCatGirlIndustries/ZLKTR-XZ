//! The decks' traces, kept by the main thread:
//! each beat it drains every deck's trace ring (`threads/deck.zig`, `Shared.trace`) into a
//! history of that deck's last lines, and when the file `ask_path` is there it writes each
//! deck's history into /run as text and takes the file away. A deck's thread only pushes;
//! nothing of this is done in a turn.
//!
//! The text, a line a record, every number whole, in the order the deck's thread took them
//! (docs/unit.md, "The jog's trace"):
//!
//! - `r NS COUNT PERIOD DOWN TOUCH PLAY CUE WAKE`: a reply of the jog (the period in ticks of
//!   1.92 us, 0 for none), and the wake of the turn that took it;
//! - `l WAKE`: the jog's link not answering;
//! - `u WAKE SHIFT BRAKE START LIFT ADJUST SLIDER READINGS QUANTIZE`: the surface, when new
//!   (the slider `-` and its readings `-` before it is read);
//! - `c WAKE KIND FRAMES SHIFT VALUE`: a command (a load's track length; the command's flag,
//!   which is SHIFT at TEMPO RESET, at a pad and at 4 BEAT, CALL to the loop before, and a
//!   jump of beats back; its number, which is a hot cue's or a power of two of beats);
//! - `s WAKE PLAYING TEMPO LOCKED CAUGHT FRAMES CUE LOOP IN OUT`: the deck, when an input or a
//!   block changed it;
//! - `b WAKE STATE PAST PLACE SPEED AT STEP CORRECTION`: a block (the place in counts in
//!   2^-16; the speed, the step and the correction in 2^-32 of the record's own speed; the
//!   deck's place in 2^-32 of a frame).
//!
//! A history keeps, besides its last lines, the last `s` and `u` lines it gave up, and writes
//! them first: a replay of the history starts from what the deck and its surface were.
const std = @import("std");
const os = @import("os");
const board = @import("board");
const config = @import("config");
const engine = @import("../engine/root.zig");
const deck_thread = @import("../threads/deck.zig");

const linux = std.os.linux;
const log = std.log.scoped(.trace);

/// The file whose being there asks for the traces.
pub const ask_path = config.deck.trace.ask_path;

/// The lines a deck's history keeps.
const kept = config.deck.trace.kept;

/// A deck's last lines, the oldest replaced.
const History = struct {
    lines: [kept]engine.report.Trace = undefined,
    /// Where the next line goes, and how many are held.
    next: u32 = 0,
    len: u32 = 0,
    /// The last state and surface given up, to start a replay of the lines from.
    state: ?engine.report.Trace = null,
    surface: ?engine.report.Trace = null,

    fn add(self: *History, line: engine.report.Trace) void {
        if (self.len == kept) switch (self.lines[self.next]) {
            .state => self.state = self.lines[self.next],
            .surface => self.surface = self.lines[self.next],
            else => {},
        };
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
        const name = std.fmt.bufPrintSentinel(&path, config.deck.trace.path, .{deck_thread.name(which)}, 0) catch unreachable;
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
    var written: u32 = 0;
    for ([_]?engine.report.Trace{ history.state, history.surface }) |head| if (head) |line| {
        try writeLine(fd, line);
        written += 1;
    };
    const first = (history.next + kept - history.len) % kept;
    for (0..history.len) |n| try writeLine(fd, history.lines[(first + n) % kept]);
    return written + history.len;
}

fn writeLine(fd: i32, line: engine.report.Trace) error{Write}!void {
    var buf: [160]u8 = undefined;
    switch (os.sys.write(fd, format(&buf, line))) {
        .wrote => {},
        .err => return error.Write,
    }
}

/// A line of the trace as text: the program's, and the replay's (`tools/jog-replay/`).
pub fn format(buf: []u8, line: engine.report.Trace) []const u8 {
    return switch (line) {
        .reply => |r| std.fmt.bufPrint(buf, "r {d} {d} {d} {d} {d} {d} {d} {d}\n", .{ r.ns, r.count, r.period, @intFromBool(r.down), @intFromBool(r.touch), @intFromBool(r.play), @intFromBool(r.cue), r.wake }),
        .lost => |wake| std.fmt.bufPrint(buf, "l {d}\n", .{wake}),
        .surface => |u| if (u.slider) |slider|
            std.fmt.bufPrint(buf, "u {d} {d} {d} {d} {d} {t} {d} {d} {d} {d}\n", .{ u.wake, @intFromBool(u.shift), u.brake_ms, u.start_ms, u.lift_ms, u.adjust, slider.ppm, slider.readings, @intFromBool(u.quantize), @intFromBool(u.slip) })
        else
            std.fmt.bufPrint(buf, "u {d} {d} {d} {d} {d} {t} - - {d} {d}\n", .{ u.wake, @intFromBool(u.shift), u.brake_ms, u.start_ms, u.lift_ms, u.adjust, @intFromBool(u.quantize), @intFromBool(u.slip) }),
        .command => |c| std.fmt.bufPrint(buf, "c {d} {t} {d} {d} {d}\n", .{ c.wake, c.kind, c.frames, @intFromBool(c.shift), c.value }),
        .state => |d| std.fmt.bufPrint(buf, "s {d} {d} {d} {d} {d} {d} {d} {t} {d} {d}\n", .{ d.wake, @intFromBool(d.playing), d.tempo, @intFromBool(d.locked), @intFromBool(d.caught), d.frames, d.cue, d.loop, d.in, d.out }),
        .block => |b| std.fmt.bufPrint(buf, "b {d} {t} {d} {d} {d} {d} {d} {d}\n", .{ b.wake, b.state, @intFromBool(b.past_newest), b.place, b.speed, b.at, b.step, b.correction }),
    } catch unreachable;
}

const testing = std.testing;

test "a line of the trace is its numbers, whole" {
    var buf: [160]u8 = undefined;
    try testing.expectEqualStrings("r 5 1000 289 0 1 0 1 8\n", format(&buf, .{ .reply = .{ .ns = 5, .count = 1000, .period = 289, .down = false, .touch = true, .play = false, .cue = true, .wake = 8 } }));
    try testing.expectEqualStrings("l 6\n", format(&buf, .{ .lost = 6 }));
    try testing.expectEqualStrings("u 9 1 300 400 500 out -20000 7 1 0\n", format(&buf, .{ .surface = .{ .wake = 9, .shift = true, .brake_ms = 300, .start_ms = 400, .lift_ms = 500, .adjust = .out, .slider = .{ .ppm = -20000, .readings = 7 }, .quantize = true } }));
    try testing.expectEqualStrings("u 9 0 0 0 500 none - - 0 1\n", format(&buf, .{ .surface = .{ .wake = 9, .shift = false, .brake_ms = 0, .start_ms = 0, .lift_ms = 500, .adjust = .none, .slider = null, .slip = true } }));
    try testing.expectEqualStrings("c 10 load 44100 0 0\n", format(&buf, .{ .command = .{ .wake = 10, .kind = .load, .frames = 44100, .shift = false } }));
    try testing.expectEqualStrings("c 10 hot_cue 0 1 3\n", format(&buf, .{ .command = .of(10, .{ .hot_cue = .{ .n = 3, .shift = true } }) }));
    try testing.expectEqualStrings("c 10 beat_jump 0 1 -2\n", format(&buf, .{ .command = .of(10, .{ .beat_jump = .{ .exp = -2, .back = true } }) }));
    try testing.expectEqualStrings("c 10 slip_loop 0 0 -1\n", format(&buf, .{ .command = .of(10, .{ .slip_loop = -1 }) }));
    try testing.expectEqualStrings("c 10 slip_loop_up 0 0 3\n", format(&buf, .{ .command = .of(10, .{ .slip_loop_up = 3 }) }));
    try testing.expectEqualStrings("s 11 1 -500 0 1 44100 30 looping 100 200\n", format(&buf, .{ .state = .{ .wake = 11, .playing = true, .tempo = -500, .locked = false, .caught = true, .frames = 44100, .cue = 30, .loop = .looping, .in = 100, .out = 200 } }));
    try testing.expectEqualStrings("b 7 held 1 65536 4294967296 8 -2 3\n", format(&buf, .{ .block = .{ .wake = 7, .state = .held, .past_newest = true, .place = 65536, .speed = 1 << 32, .at = 8, .step = -2, .correction = 3 } }));
}

test "the history keeps the last lines, the oldest replaced" {
    var h: History = .{};
    for (0..kept + 3) |n| h.add(.{ .reply = .{ .ns = n, .count = 0, .period = 0, .down = false, .touch = false, .play = false, .cue = false, .wake = n } });
    try testing.expectEqual(@as(u32, kept), h.len);
    const first = (h.next + kept - h.len) % kept;
    try testing.expectEqual(@as(u64, 3), h.lines[first].reply.ns);
}

test "the history keeps the last state and surface it gave up" {
    var h: History = .{};
    const state: engine.report.TraceState = .{ .wake = 1, .playing = true, .tempo = 0, .locked = false, .caught = true, .frames = 10, .cue = 0, .loop = .none, .in = 0, .out = 0 };
    h.add(.{ .state = state });
    var later = state;
    later.wake = 2;
    h.add(.{ .state = later });
    for (0..kept) |n| h.add(.{ .lost = n });
    try testing.expect(h.surface == null);
    try testing.expectEqual(@as(u64, 2), h.state.?.state.wake);
}
