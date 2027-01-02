//! A deck's trace replayed through the program's own tracker, platter and deck code, on this
//! machine: every input line (a reply, a link lost, a command) applied in the
//! trace's order at its turn's wake, and a block made at each block line's wake.
//!
//! usage: replay TRACE [THRESHOLD=VALUE ...] > OUT.trace
//!
//! A threshold of the platter's (`deck_lib.core.jog.platter.Limits`: `hold_band=16`, `release_ms=40`)
//! replaces the deck's for the replay, so that one recording tries a value without a
//! rebuild; the blocks then differ from the trace's where the value changes them.
//!
//! Writes the replay's own trace, in the program's text (`src/deck/app/trace.zig`), and says
//! on stderr how it compares. A trace kept by the program begins part way through a run, so
//! the replay first follows it: it takes the deck from its `s` lines and the deck's place and
//! step from its blocks, until a block the trace and the replay both make with the platter
//! free. From there each block and each `s` line is compared with what the replay makes (the
//! tracker's place modulo 2^16 counts, the origin of its count being the run's), and the first
//! that differs is said; the exit status is 1 when one does. A `#` line (lines
//! lost, `capture.py`) begins the following again.
//!
//! A trace does not hold a track's marks, its stored points and its beat grid. So a command
//! that reads them (a pad, 4 BEAT, a stored loop; and LOOP IN, LOOP OUT
//! and RELOOP while QUANTIZE is on) is written and not applied, and the replay follows the
//! trace again from it, as from a `#` line, until the next block both make with the platter
//! free.
//!
//! A block line of its wake alone (`b WAKE`, as `chart_trace.py` writes) asks for a block and
//! checks nothing. A loaded deck taken from an `s` line before any block says where it is
//! stands at its track's middle.
const std = @import("std");
const deck_lib = @import("deck");
const devices = @import("devices");
const core = deck_lib.core;
const engine = deck_lib.engine;
const report = engine.report;
const trace_line_max = deck_lib.trace.line_max;
const arena_mod = deck_lib.arena;
const config = deck_lib.config;
const Tracker = deck_lib.jog.Tracker;
const Position = deck_lib.core.sinc.position.Position;

const page_frames = config.arena.page_frames;
/// No page is ever resident: a block reads silence, and the deck moves as it would.
const A = arena_mod.Arena(.{ .pages = 1, .page_bytes = page_frames * arena_mod.sample.frame_bytes, .lanes = 1, .max_track_pages = config.arena.max_track_frames / page_frames + 1, .filling = 1 });
var memory: [A.memory_bytes]u8 = undefined;
var a: A = undefined;

pub fn main(init: std.process.Init) !u8 {
    const gpa = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(gpa);
    if (args.len < 2) {
        std.debug.print("run as: replay TRACE [THRESHOLD=VALUE ...] > OUT.trace\n", .{});
        return 2;
    }
    const text = try std.Io.Dir.cwd().readFileAlloc(io, args[1], gpa, .unlimited);
    // the whole of the replay's trace, written out once every line was taken: a trace refused
    // at any line writes nothing
    var made: std.Io.Writer.Allocating = .init(gpa);
    const out = &made.writer;
    a.init(&memory);

    var r: Replay = .{ .out = out };
    for (args[2..]) |arg| set(&r.limits, arg) catch |e| {
        std.debug.print("{s}: {t}; the thresholds are deck_lib.core.jog.platter.Limits' fields\n", .{ arg, e });
        return 2;
    };
    var lines = std.mem.splitScalar(u8, text, '\n');
    var number: u32 = 0;
    while (lines.next()) |line| {
        number += 1;
        if (line.len == 0) continue;
        r.take(line, number) catch |e| {
            std.debug.print("{s}:{d}: {t}: {s}\n", .{ args[1], number, e, line });
            return 2;
        };
    }
    try r.stateSaid(r.wake);
    try std.Io.File.stdout().writeStreamingAll(io, made.written());
    std.debug.print("{d} replies, {d} blocks; ", .{ r.replies, r.blocks });
    if (r.synced_at) |at| {
        std.debug.print("followed from line {d}: {d} blocks and {d} states compared, {d} blocks and {d} states differ\n", .{ at, r.compared, r.states_compared, r.differ, r.states_differ });
    } else std.debug.print("no block compared\n", .{});
    if (r.first) |first| std.debug.print("first difference at line {d}: {s}\n", .{ first.line, first.said[0..first.len] });
    return @intFromBool(r.first != null);
}

const Replay = struct {
    out: *std.Io.Writer,
    deck: engine.Deck = .{},
    jog: Tracker = .{},
    keys: devices.links.jog_reply.Keys = .{},
    /// The platter's thresholds: the deck's, but for those the command line names.
    limits: deck_lib.core.jog.platter.Limits = deck_lib.jog.limits,
    seq: u32 = 0,
    wake: u64 = 0,
    /// Following the trace, not yet comparing with it.
    following: bool = true,
    synced_at: ?u32 = null,
    said: ?report.TraceState = null,
    replies: u32 = 0,
    blocks: u32 = 0,
    compared: u32 = 0,
    differ: u32 = 0,
    states_compared: u32 = 0,
    states_differ: u32 = 0,
    first: ?struct { line: u32, said: [2 * trace_line_max + 64]u8, len: usize } = null,

    fn take(self: *Replay, line: []const u8, number: u32) !void {
        var w = std.mem.tokenizeScalar(u8, line, ' ');
        const kind = w.next() orelse return;
        if (std.mem.eql(u8, kind, "#")) {
            self.following = true;
            return;
        }
        if (kind.len != 1) return error.UnknownLine;
        try self.fields(kind[0], &w, number);
        if (w.next() != null) return error.Long;
    }

    /// A line of `kind`, its fields taken from `w`.
    fn fields(self: *Replay, kind: u8, w: *std.mem.TokenIterator(u8, .scalar), number: u32) !void {
        switch (kind) {
            'r' => {
                const ns = try num(u64, w);
                const count = try num(u16, w);
                const period = try num(u16, w);
                const down = try flag(w);
                const touch = try flag(w);
                const play = try flag(w);
                const cue = try flag(w);
                self.wake = try num(u64, w);
                const reply: devices.links.jog_reply.Reply = .{ .play = play, .cue = cue, .down = down, .touch = touch, .count = count, .period = if (period == 0) null else period };
                try self.write(.{ .reply = .{ .ns = ns, .count = count, .period = period, .down = down, .touch = touch, .play = play, .cue = cue, .wake = self.wake } });
                const edges = self.jog.feed(reply.sample(), .from(ns), self.seq);
                self.seq +%= 1;
                self.replies += 1;
                self.apply(.{ .reply = .{ .edges = edges, .pressed = self.keys.feed(reply), .ns = ns } });
            },
            'l' => {
                self.wake = try num(u64, w);
                try self.write(.{ .lost = self.wake });
                self.apply(.{ .reply = .{ .edges = self.jog.lost(.from(self.wake)), .pressed = self.keys.lost(), .ns = self.wake } });
            },
            // the thread's phase: no input of a deck
            'p' => {
                _ = try num(u64, w);
                _ = try tag(@FieldType(report.TracePhase, "phase"), w);
            },
            // a key the deck held its time: what it made reads the track's grid
            'h' => {
                self.wake = try num(u64, w);
                try self.write(.{ .held = .{ .wake = self.wake, .four_beat = try flag(w), .loop_in = try flag(w) } });
                self.following = true;
            },
            'c' => {
                self.wake = try num(u64, w);
                const which = try tag(std.meta.Tag(engine.Command), w);
                const frames = try num(u32, w);
                const shift = try flag(w);
                const value = try num(i32, w);
                const said: report.TraceCommand = .{ .wake = self.wake, .kind = which, .frames = frames, .flag = shift, .value = value };
                try self.write(.{ .command = said });
                if (readsMarks(which, self.deck.quantize)) {
                    self.following = true;
                    return;
                }
                self.apply(.{ .command = try sent(said) });
            },
            's' => {
                self.wake = try num(u64, w);
                const s: report.TraceState = .{
                    .wake = self.wake,
                    .playing = try flag(w),
                    .tempo = try num(i32, w),
                    .locked = try flag(w),
                    .caught = try flag(w),
                    .frames = try num(u32, w),
                    .cue = try num(u32, w),
                    .loop = try tag(std.meta.Tag(deck_lib.core.deck.model.Loop), w),
                    .in = try num(u32, w),
                    .out = try num(u32, w),
                    .shift = try flag(w),
                    .brake_ms = try num(u16, w),
                    .start_ms = try num(u16, w),
                    .lift_ms = try num(u16, w),
                    .adjust = try tag(core.deck.sent.Adjust, w),
                    .slip = try flag(w),
                    .quantize = try flag(w),
                    .range = try num(u32, w),
                    .slider = try place(w),
                };
                _ = try rangePlace(s.range);
                if (self.following) {
                    adopt(&self.deck, s);
                    return;
                }
                self.states_compared += 1;
                const made: report.TraceState = .of(self.wake, &self.deck);
                if (!made.same(s)) {
                    self.states_differ += 1;
                    self.differs(number, "the deck", .{ .state = s }, .{ .state = made });
                }
            },
            'b' => {
                self.wake = try num(u64, w);
                try self.stateSaid(self.wake);
                var made: [engine.block.block_frames][2]f32 = undefined;
                const rendered = engine.deck.make(A, &a, &made, self.deck, engine.deck.step(self.deck, &self.jog, &self.limits, self.wake));
                self.deck = rendered.deck;
                self.blocks += 1;
                const ours = report.traced(self.wake, &rendered).block;
                if (w.peek() != null) {
                    const theirs: report.TraceBlock = .{
                        .wake = self.wake,
                        .state = try tag(deck_lib.core.jog.platter.Tag, w),
                        .past_newest = try flag(w),
                        .place = try num(i64, w),
                        .speed = try num(i64, w),
                        .at = try num(u64, w),
                        .step = try num(i64, w),
                        .correction = try num(i64, w),
                    };
                    if (self.following) {
                        self.follow(theirs);
                        if (theirs.state == .free and ours.state == .free) {
                            self.following = false;
                            if (self.synced_at == null) self.synced_at = number;
                        }
                    } else {
                        self.compared += 1;
                        // the tracker's count goes on from the run's first reply: a replay
                        // begun part way has its own origin, a whole number of 2^16 counts off
                        var same_origin = ours;
                        if (@as(u32, @truncate(@as(u64, @bitCast(ours.place)))) == @as(u32, @truncate(@as(u64, @bitCast(theirs.place))))) same_origin.place = theirs.place;
                        if (!std.meta.eql(same_origin, theirs)) {
                            self.differ += 1;
                            self.differs(number, "the block", .{ .block = theirs }, .{ .block = ours });
                        }
                    }
                }
                try self.write(report.traced(self.wake, &rendered));
                try self.stateSaid(self.wake);
            },
            else => return error.UnknownLine,
        }
    }

    fn apply(self: *Replay, event: engine.deck.Event) void {
        // the trace holds no marks and no event that reads them is replayed (`readsMarks`)
        var no_marks: deck_lib.core.deck.model.TrackMarks = .{};
        self.deck = engine.deck.next(self.deck, &no_marks, &self.jog, &self.limits, event, self.wake).deck;
    }

    /// The deck put where the trace's block left it, while the replay follows the trace: its
    /// place, its step, and its platter when the trace's is free.
    fn follow(self: *Replay, b: report.TraceBlock) void {
        if (b.state == .free) self.deck.platter = .{ .free = .{} };
        switch (self.deck.track) {
            .empty => {},
            .loaded => |*playing| {
                playing.at = Position.of(b.at);
                playing.step = b.step;
                playing.motor = b.step;
                playing.made_as = b.state;
            },
        }
    }

    /// The deck onto the replay's trace when it last said otherwise, as the program's thread
    /// says it.
    fn stateSaid(self: *Replay, wake: u64) !void {
        const now: report.TraceState = .of(wake, &self.deck);
        if (self.said) |before| if (before.same(now)) return;
        self.said = now;
        try self.write(.{ .state = now });
    }

    fn write(self: *Replay, l: report.Trace) !void {
        var buf: [trace_line_max]u8 = undefined;
        try self.out.writeAll(deck_lib.trace.format(&buf, l));
    }

    /// The first difference kept, as the trace's line and the replay's.
    fn differs(self: *Replay, number: u32, what: []const u8, theirs: report.Trace, ours: report.Trace) void {
        if (self.first != null) return;
        self.first = .{ .line = number, .said = undefined, .len = 0 };
        const f = &self.first.?;
        var a_line: [trace_line_max]u8 = undefined;
        var b_line: [trace_line_max]u8 = undefined;
        f.len = (std.fmt.bufPrint(&f.said, "{s}: the trace's {s}; the replay's {s}", .{ what, lineOf(&a_line, theirs), lineOf(&b_line, ours) }) catch unreachable).len;
    }
};

/// A line of a trace without its end.
fn lineOf(buf: *[trace_line_max]u8, line: report.Trace) []const u8 {
    return std.mem.trimEnd(u8, deck_lib.trace.format(buf, line), "\n");
}

/// Whether a command reads the track's marks, which the trace does not hold. With QUANTIZE
/// on, LOOP IN, LOOP OUT and RELOOP read the grid too.
fn readsMarks(kind: std.meta.Tag(engine.Command), quantize: bool) bool {
    return switch (kind) {
        .load, .unload, .tempo_reset, .pad_up, .pad_mode, .shift, .loop_in_up, .loop_out_up, .four_beat_up, .slide, .tempo_range, .tempo_range_kept, .brake_ms, .start_ms, .lift_ms, .slip, .quantize, .released, .reverse, .reverse_up => false,
        .loop_in, .loop_out, .reloop => quantize,
        // a SEARCH key's tap reads the grid at its let-go; its press goes with it, or the
        // replay's deck would hold a key that never comes up
        .pad, .four_beat, .loop_store, .loop_call, .loop_delete, .search, .search_up => true,
    };
}

/// The command a `c` line says.
fn sent(c: report.TraceCommand) !engine.Command {
    return switch (c.kind) {
        .load => .{ .load = .{ .of = a.loaded(0), .frames = c.frames } },
        inline .pad, .pad_up => |k| @unionInit(engine.Command, @tagName(k), std.math.cast(u8, c.value) orelse return error.Overflow),
        .pad_mode => .{ .pad_mode = std.enums.fromInt(core.deck.sent.PadMode, c.value) orelse return error.Overflow },
        .shift => .{ .shift = c.flag },
        .quantize => .{ .quantize = c.flag },
        .slide => .{ .slide = c.value },
        .tempo_range_kept => .{ .tempo_range_kept = try rangePlace(c.value) },
        inline .brake_ms, .start_ms, .lift_ms => |k| @unionInit(engine.Command, @tagName(k), std.math.cast(u16, c.value) orelse return error.Overflow),
        .loop_call => .{ .loop_call = if (c.flag) .previous else .next },
        inline .search, .search_up => |k| @unionInit(engine.Command, @tagName(k), if (c.flag) .back else .forward),
        inline .unload, .tempo_reset, .tempo_range, .four_beat, .slip, .released, .loop_in, .loop_out, .reloop, .loop_in_up, .loop_out_up, .four_beat_up, .loop_store, .loop_delete, .reverse, .reverse_up => |k| @unionInit(engine.Command, @tagName(k), {}),
    };
}

/// A range the trace says, as its place among the deck's; refused when the deck has none such.
fn rangePlace(ppm: i64) !u8 {
    return report.rangePlace(ppm) orelse error.NoSuchRange;
}

/// A threshold set from `NAME=VALUE`.
fn set(limits: *deck_lib.core.jog.platter.Limits, arg: []const u8) !void {
    const eq = std.mem.indexOfScalar(u8, arg, '=') orelse return error.NoValue;
    const info = @typeInfo(deck_lib.core.jog.platter.Limits).@"struct";
    inline for (info.field_names, info.field_types) |name, T| {
        if (std.mem.eql(u8, arg[0..eq], name)) {
            @field(limits, name) = try std.fmt.parseInt(T, arg[eq + 1 ..], 10);
            return;
        }
    }
    return error.UnknownThreshold;
}

/// The deck as an `s` line says it, while the replay follows the trace.
fn adopt(deck: *engine.Deck, s: report.TraceState) void {
    s.level(deck);
    deck.tempo.ppm = s.tempo;
    deck.tempo.locked = s.locked;
    deck.tempo.caught = s.caught;
    if (s.frames == 0) {
        deck.track = .empty;
        return;
    }
    var playing: engine.deck.Playing = switch (deck.track) {
        .loaded => |playing| playing,
        .empty => .{ .of = a.loaded(0), .frames = s.frames, .at = .{ .frame = s.frames / 2 }, .transport = .stopped },
    };
    playing.frames = s.frames;
    playing.transport = if (s.playing) .playing else .stopped;
    playing.cue = s.cue;
    playing.loop = switch (s.loop) {
        .none => .none,
        .started => .{ .started = s.in },
        .set => .{ .set = .{ .in = s.in, .out = s.out } },
        .looping => .{ .looping = .{ .in = s.in, .out = s.out } },
    };
    deck.track = .{ .loaded = playing };
}

fn num(comptime T: type, w: *std.mem.TokenIterator(u8, .scalar)) !T {
    return std.fmt.parseInt(T, w.next() orelse return error.Short, 10);
}

/// The slider's place; null before its first reading.
fn place(w: *std.mem.TokenIterator(u8, .scalar)) !?i32 {
    const said = w.next() orelse return error.Short;
    return if (std.mem.eql(u8, said, "null")) null else try std.fmt.parseInt(i32, said, 10);
}

fn flag(w: *std.mem.TokenIterator(u8, .scalar)) !bool {
    return (try num(u1, w)) == 1;
}

fn tag(comptime E: type, w: *std.mem.TokenIterator(u8, .scalar)) !E {
    return std.meta.stringToEnum(E, w.next() orelse return error.Short) orelse error.UnknownName;
}

const testing = std.testing;

/// The lines replayed, the replay's own trace written into `into`.
fn replayed(lines: []const []const u8, out: *std.Io.Writer) !Replay {
    a.init(&memory);
    var r: Replay = .{ .out = out };
    for (lines, 1..) |line, number| try r.take(line, @intCast(number));
    return r;
}

test "a history as the program writes it: the loop keys are the deck's from their events, and a hold the deck made is written and followed from" {
    var buf: [2048]u8 = undefined;
    var out: std.Io.Writer = .fixed(&buf);
    var r = try replayed(&.{
        "c 10 load 100000 0 0",
        "c 20 loop_in 0 0 0",
    }, &out);
    try testing.expect(r.deck.holds.on(.loop_in) and r.deck.holds.waiting());
    try testing.expectEqual(core.deck.sent.Adjust.in, r.deck.holds.adjust());
    r.following = false;
    try r.take("h 720 0 1", 3);
    try testing.expect(r.following);
    try r.take("c 800 loop_in_up 0 0 0", 4);
    // a mode's key and a pad's let-go are applied; a pad's press reads the marks
    try r.take("c 810 pad_mode 0 0 3", 5);
    try testing.expectEqual(core.deck.sent.PadMode.beat_jump, r.deck.pads);
    r.following = false;
    try r.take("c 820 pad_up 0 0 1", 6);
    try testing.expect(!r.following);
    try r.take("c 830 pad 0 0 1", 7);
    try testing.expect(r.following);
    try testing.expectEqual(core.deck.sent.Adjust.none, r.deck.holds.adjust());
    try testing.expect(std.mem.indexOf(u8, out.buffered(), "h 720 0 1\n") != null);
    try testing.expect(std.mem.indexOf(u8, out.buffered(), "c 800 loop_in_up 0 0 0\n") != null);
}

test "a history's slider is a place over the deck's range, and a range no deck has is refused" {
    var buf: [1024]u8 = undefined;
    var out: std.Io.Writer = .fixed(&buf);
    var r = try replayed(&.{
        "c 10 load 100000 0 0",
        "c 20 slide 0 0 250000",
    }, &out);
    try testing.expectEqual(@as(i32, 25_000), r.deck.tempo.ppm);
    try r.take("c 30 tempo_range 0 0 0", 3);
    try testing.expectEqual(@as(i32, 40_000), r.deck.tempo.ppm);
    try r.take("c 40 tempo_range_kept 0 0 100000", 4);
    try testing.expectEqual(@as(i32, 25_000), r.deck.tempo.ppm);
    try testing.expectError(error.NoSuchRange, r.take("c 50 tempo_range_kept 0 0 80000", 5));
    // the thread's phase is no input of the deck's
    const before = r.deck;
    try r.take("p 60 running", 6);
    try testing.expectEqual(before, r.deck);
}

test "a replay begun part way has the deck's range, slider and levels from its first `s` line" {
    var buf: [2048]u8 = undefined;
    var out: std.Io.Writer = .fixed(&buf);
    var r = try replayed(&.{"s 11 0 0 0 1 100000 0 none 0 0 1 300 400 500 none 0 1 160000 null"}, &out);
    try testing.expect(r.deck.shift and r.deck.quantize);
    try testing.expectEqual(@as(u16, 500), r.deck.times.lift_ms);
    try r.take("c 20 slide 0 0 250000", 2);
    try testing.expectEqual(@as(i32, 40_000), r.deck.tempo.ppm);
    // the slider's place is the deck's from the line: a range pressed before it moves again
    // gives the tempo it asks over the next
    try r.take("s 30 0 50000 0 1 100000 0 none 0 0 1 300 400 500 none 0 1 100000 500000", 3);
    try r.take("c 40 tempo_range 0 0 0", 4);
    try testing.expectEqual(@as(i32, 80_000), r.deck.tempo.ppm);
    // compared, a line that says another range alone is a difference
    r.following = false;
    try r.take("s 50 0 80000 0 1 100000 0 none 0 0 1 300 400 500 none 0 1 160000 500000", 5);
    try testing.expectEqual(@as(u32, 0), r.states_differ);
    try r.take("s 60 0 80000 0 1 100000 0 none 0 0 1 300 400 500 none 0 1 500000 500000", 6);
    try testing.expectEqual(@as(u32, 1), r.states_differ);
    const first = r.first.?;
    try testing.expectEqualStrings("the deck: the trace's s 60 0 80000 0 1 100000 0 none 0 0 1 300 400 500 none 0 1 500000 500000; the replay's s 60 0 80000 0 1 100000 0 none 0 0 1 300 400 500 none 0 1 160000 500000", first.said[0..first.len]);
    // a range no deck has is refused, compared or followed, and so is a line cut short or with more on it
    for ([_]bool{ false, true }) |following| {
        r.following = following;
        try testing.expectError(error.NoSuchRange, r.take("s 70 0 0 0 1 100000 0 none 0 0 1 300 400 500 none 0 1 80000 null", 7));
        try testing.expectError(error.Short, r.take("s 80 0 0 0 1 100000 0 none 0 0 1 300 400 500 none 0 1 100000", 8));
        try testing.expectError(error.Long, r.take("s 90 0 0 0 1 100000 0 none 0 0 1 300 400 500 none 0 1 100000 null 7", 9));
    }
}
