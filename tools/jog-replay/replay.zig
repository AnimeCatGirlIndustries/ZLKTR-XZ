//! A deck's trace replayed through the program's own tracker, platter and deck code, on this
//! machine: every input line (a reply, a link lost, a command) applied in the
//! trace's order at its turn's wake, and a block made at each block line's wake.
//!
//! usage: replay TRACE [THRESHOLD=VALUE ...] > OUT.trace
//!
//! A threshold of the platter's (`engine.platter.Limits`: `hold_band=16`, `release_ms=40`)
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
//! free. A trace written before the pads has no number after a command's flag: it is
//! read as 0. A trace written while the controls published a deck its levels has `u` lines
//! (`u WAKE SHIFT BRAKE START LIFT ADJUST SLIDER READINGS [QUANTIZE [SLIP]]`) and no levels
//! on its `s` lines: each `u` line is applied as the events that set what it changed, and
//! SHIFT on its TEMPO RESET and 4 BEAT lines is as the line says. A trace written while the
//! controls chose what a pad sent has `hot_cue`, `beat_loop`, `slip_loop` and `beat_jump`
//! lines: each is followed from and not written to the replay's own trace, and a
//! `hot_cue_up` or `slip_loop_up` is applied as the pad's let-go.
//!
//! A block line of its wake alone (`b WAKE`, as `chart_trace.py` writes) asks for a block and
//! checks nothing. A loaded deck taken from an `s` line before any block says where it is
//! stands at its track's middle.
const std = @import("std");
const deck_lib = @import("deck");
const engine = deck_lib.engine;
const report = engine.report;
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
    var buffer: [64 * 1024]u8 = undefined;
    var stdout = std.Io.File.stdout().writer(io, &buffer);
    const out = &stdout.interface;
    a.init(&memory);

    var r: Replay = .{ .out = out };
    for (args[2..]) |arg| set(&r.limits, arg) catch |e| {
        std.debug.print("{s}: {t}; the thresholds are engine.platter.Limits' fields\n", .{ arg, e });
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
    try out.flush();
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
    keys: deck_lib.jog.reply.Keys = .{},
    /// The platter's thresholds: the deck's, but for those the command line names.
    limits: engine.platter.Limits = deck_lib.jog.limits,
    seq: u32 = 0,
    wake: u64 = 0,
    /// Following the trace, not yet comparing with it.
    following: bool = true,
    /// The trace has `u` lines: written while the controls published a deck its levels.
    levelled: bool = false,
    /// The slider's readings as such a trace's last `u` line counted them.
    readings: ?u32 = null,
    synced_at: ?u32 = null,
    said: ?report.TraceState = null,
    replies: u32 = 0,
    blocks: u32 = 0,
    compared: u32 = 0,
    differ: u32 = 0,
    states_compared: u32 = 0,
    states_differ: u32 = 0,
    first: ?struct { line: u32, said: [400]u8, len: usize } = null,

    fn take(self: *Replay, line: []const u8, number: u32) !void {
        var w = std.mem.tokenizeScalar(u8, line, ' ');
        const kind = w.next() orelse return;
        if (std.mem.eql(u8, kind, "#")) {
            self.following = true;
            return;
        }
        if (kind.len != 1) return error.UnknownLine;
        switch (kind[0]) {
            'r' => {
                const ns = try num(u64, &w);
                const count = try num(u16, &w);
                const period = try num(u16, &w);
                const down = try flag(&w);
                const touch = try flag(&w);
                const play = try flag(&w);
                const cue = try flag(&w);
                self.wake = try num(u64, &w);
                const reply: deck_lib.jog.reply.Reply = .{ .play = play, .cue = cue, .down = down, .touch = touch, .count = count, .period = if (period == 0) null else period };
                try self.write(.{ .reply = .{ .ns = ns, .count = count, .period = period, .down = down, .touch = touch, .play = play, .cue = cue, .wake = self.wake } });
                const edges = self.jog.feed(reply.sample(), .from(ns), self.seq);
                self.seq +%= 1;
                self.replies += 1;
                self.apply(.{ .reply = .{ .edges = edges, .pressed = self.keys.feed(reply), .ns = ns } });
            },
            'l' => {
                self.wake = try num(u64, &w);
                try self.write(.{ .lost = self.wake });
                self.apply(.{ .reply = .{ .edges = self.jog.lost(.from(self.wake)), .pressed = self.keys.lost(), .ns = self.wake } });
            },
            // a trace written while the controls published a deck its levels: the line's
            // levels as the events that set them, each that differs from the deck's
            'u' => {
                self.wake = try num(u64, &w);
                self.levelled = true;
                const shift = try flag(&w);
                const brake_ms = try num(u16, &w);
                const start_ms = try num(u16, &w);
                const lift_ms = try num(u16, &w);
                const adjust = try tag(engine.command.Adjust, &w);
                const ppm = w.next() orelse return error.Short;
                const readings = w.next() orelse return error.Short;
                const quantize = if (w.peek() != null) try flag(&w) else false;
                const slip = if (w.peek() != null) try flag(&w) else false;
                if (brake_ms != self.deck.settings.brake_ms) try self.level(.{ .brake_ms = brake_ms });
                if (start_ms != self.deck.settings.start_ms) try self.level(.{ .start_ms = start_ms });
                if (lift_ms != self.deck.settings.lift_ms) try self.level(.{ .lift_ms = lift_ms });
                if (shift != self.deck.shift) try self.level(.{ .shift = shift });
                if (adjust != self.deck.holds.adjust()) self.keyed(adjust);
                if (quantize != self.deck.quantize) try self.level(.{ .quantize_kept = quantize });
                if (slip != self.deck.slip) try self.level(.slip);
                if (!std.mem.eql(u8, ppm, "-")) {
                    const n = try std.fmt.parseInt(u32, readings, 10);
                    if (self.readings != n) try self.level(.{ .slide = try std.math.mul(i32, older_place, try std.fmt.parseInt(i32, ppm, 10)) });
                    self.readings = n;
                }
            },
            // the thread's phase: no input of a deck
            'p' => {},
            // a key the deck held its time: what it made reads the track's grid
            'h' => {
                self.wake = try num(u64, &w);
                try self.write(.{ .held = .{ .wake = self.wake, .four_beat = try flag(&w), .loop_in = try flag(&w) } });
                self.following = true;
            },
            'c' => {
                self.wake = try num(u64, &w);
                // three events of traces written while the controls timed a hold and said
                // which loop key was down: the key held, IN's hold, and 4 BEAT's
                const name = w.peek() orelse return error.Short;
                if (std.mem.eql(u8, name, "adjust")) {
                    _ = w.next();
                    _ = try num(u32, &w);
                    _ = try flag(&w);
                    self.keyed(std.enums.fromInt(engine.command.Adjust, try num(i32, &w)) orelse return error.Overflow);
                    return;
                }
                // a pad's events of traces written while the controls chose what a pad sent:
                // a press reads the track's marks, and a let-go is the pad's. The press is
                // not written to the replay's trace, which has no line for it: a pad's line
                // of today is read by the deck's mode, which such a trace does not say
                if (older_pad.get(name)) |pad| {
                    _ = w.next();
                    _ = try num(u32, &w);
                    _ = try flag(&w);
                    const value = try num(i32, &w);
                    switch (pad) {
                        .press => self.following = true,
                        .hot_up => self.apply(.{ .command = .{ .pad_up = std.math.cast(u8, value) orelse return error.Overflow } }),
                        .slip_up => self.apply(.{ .command = .{ .pad_up = std.math.cast(u8, value + 2) orelse return error.Overflow } }),
                    }
                    return;
                }
                // a deck's thread's stream begun and faded, of traces written while they rode
                // the deck's ring: no event of a deck, which they never changed
                if (std.mem.eql(u8, name, "fade") or std.mem.eql(u8, name, "start")) return;
                // a trace written while the slider's event was the tempo it asked over the one
                // range there was: the place that asks it over the range a deck begins at
                if (std.mem.eql(u8, name, "slider")) {
                    _ = w.next();
                    _ = try num(u32, &w);
                    _ = try flag(&w);
                    try self.level(.{ .slide = try std.math.mul(i32, older_place, try num(i32, &w)) });
                    return;
                }
                const in_held = std.mem.eql(u8, name, "loop_in_held");
                if (in_held or std.mem.eql(u8, name, "loop_double")) {
                    try self.write(.{ .held = .{ .wake = self.wake, .four_beat = !in_held, .loop_in = in_held } });
                    self.following = true;
                    return;
                }
                const which = try tag(std.meta.Tag(engine.Command), &w);
                const frames = try num(u32, &w);
                const shift = try flag(&w);
                const value = if (w.peek() != null) try num(i32, &w) else 0;
                const said: report.TraceCommand = .{ .wake = self.wake, .kind = which, .frames = frames, .flag = shift, .value = value };
                try self.write(.{ .command = said });
                if (readsMarks(which, self.deck.quantize)) {
                    self.following = true;
                    return;
                }
                // such a trace's TEMPO RESET and 4 BEAT carry SHIFT as it was at the press
                const carried = self.levelled and (which == .tempo_reset or which == .four_beat) and shift != self.deck.shift;
                if (carried) self.apply(.{ .command = .{ .shift = shift } });
                self.apply(.{ .command = try sent(said) });
                if (carried) self.apply(.{ .command = .{ .shift = !shift } });
            },
            's' => {
                self.wake = try num(u64, &w);
                var s: report.TraceState = .{
                    .wake = self.wake,
                    .playing = try flag(&w),
                    .tempo = try num(i32, &w),
                    .locked = try flag(&w),
                    .caught = try flag(&w),
                    .frames = try num(u32, &w),
                    .cue = try num(u32, &w),
                    .loop = try tag(std.meta.Tag(engine.deck.Loop), &w),
                    .in = try num(u32, &w),
                    .out = try num(u32, &w),
                };
                const made: report.TraceState = .of(self.wake, &self.deck);
                // the deck's levels, which a trace written before they were the deck's does not say
                const levels = w.peek() != null;
                if (levels) {
                    s.shift = try flag(&w);
                    s.brake_ms = try num(u16, &w);
                    s.start_ms = try num(u16, &w);
                    s.lift_ms = try num(u16, &w);
                    s.adjust = try tag(engine.command.Adjust, &w);
                    s.slip = try flag(&w);
                    s.quantize = try flag(&w);
                } else inline for (.{ "shift", "brake_ms", "start_ms", "lift_ms", "adjust", "slip", "quantize" }) |field| @field(s, field) = @field(made, field);
                if (self.following) {
                    adopt(&self.deck, s);
                    return;
                }
                self.states_compared += 1;
                if (!made.same(s)) {
                    self.states_differ += 1;
                    self.differs(number, "the deck: the trace's {any}, the replay's {any}", .{ s, made });
                }
            },
            'b' => {
                self.wake = try num(u64, &w);
                try self.stateSaid(self.wake);
                var made: [engine.block.block_frames][2]f32 = undefined;
                const rendered = engine.deck.make(A, &a, &made, self.deck, engine.deck.step(self.deck, &self.jog, &self.limits, self.wake));
                self.deck = rendered.deck;
                self.blocks += 1;
                const ours = report.traced(self.wake, &rendered).block;
                if (w.peek() != null) {
                    const theirs: report.TraceBlock = .{
                        .wake = self.wake,
                        .state = try tag(engine.platter.Tag, &w),
                        .past_newest = try flag(&w),
                        .place = try num(i64, &w),
                        .speed = try num(i64, &w),
                        .at = try num(u64, &w),
                        .step = try num(i64, &w),
                        .correction = try num(i64, &w),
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
                            self.differs(number, "the block: the trace's {any}, the replay's {any}", .{ theirs, ours });
                        }
                    }
                }
                try self.write(report.traced(self.wake, &rendered));
                try self.stateSaid(self.wake);
            },
            else => return error.UnknownLine,
        }
    }

    /// An event the trace's line stands for, written as its own line and applied.
    fn level(self: *Replay, sent_: engine.Command) !void {
        try self.write(.{ .command = .of(self.wake, sent_) });
        self.apply(.{ .command = sent_ });
    }

    /// The loop key the deck holds down, as an older trace says it: set, and the deck told
    /// an event that changes nothing else, so that the jog is the loop's or the platter's.
    fn keyed(self: *Replay, adjust: engine.command.Adjust) void {
        // a key that is down already keeps what it holds: only a change is made
        if ((adjust == .in) != self.deck.holds.on(.loop_in)) {
            if (adjust == .in) self.deck.holds.begin(.loop_in, .down) else self.deck.holds.end(.loop_in);
        }
        if ((adjust == .out) != self.deck.holds.on(.loop_out)) {
            if (adjust == .out) self.deck.holds.begin(.loop_out, .down) else self.deck.holds.end(.loop_out);
        }
        self.apply(.{ .command = .{ .shift = self.deck.shift } });
    }

    fn apply(self: *Replay, event: engine.deck.Event) void {
        // the trace holds no marks and no event that reads them is replayed (`readsMarks`)
        var no_marks: engine.deck.TrackMarks = .{};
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
        var buf: [160]u8 = undefined;
        try self.out.writeAll(deck_lib.trace.format(&buf, l));
    }

    fn differs(self: *Replay, number: u32, comptime fmt: []const u8, args: anytype) void {
        if (self.first != null) return;
        self.first = .{ .line = number, .said = undefined, .len = 0 };
        const f = &self.first.?;
        f.len = if (std.fmt.bufPrint(&f.said, fmt, args)) |s| s.len else |_| f.said.len;
    }
};

/// The pad events an older trace names, by what the replay makes of each.
const older_pad: std.StaticStringMap(enum { press, hot_up, slip_up }) = .initComptime(.{
    .{ "hot_cue", .press },
    .{ "beat_loop", .press },
    .{ "slip_loop", .press },
    .{ "beat_jump", .press },
    .{ "hot_cue_up", .hot_up },
    .{ "slip_loop_up", .slip_up },
});

/// What an older trace's slider tempo, parts a million over the one range there was (a
/// tenth), is times as a place: parts a million of the slider's travel.
const older_place = @divExact(deck_lib.core.control.tempo.travel, 100_000);
comptime {
    // the range such a trace's slider asked over is the one a deck begins at
    std.debug.assert(deck_lib.core.control.tempo.ranges_ppm[deck_lib.core.control.tempo.range_default] == 100_000);
}

/// Whether a command reads the track's marks, which the trace does not hold. With QUANTIZE
/// on, LOOP IN, LOOP OUT and RELOOP read the grid too.
fn readsMarks(kind: std.meta.Tag(engine.Command), quantize: bool) bool {
    return switch (kind) {
        .load, .unload, .tempo_reset, .pad_up, .pad_mode, .shift, .loop_in_up, .loop_out_up, .four_beat_up, .slide, .tempo_range, .tempo_range_kept, .brake_ms, .start_ms, .lift_ms, .slip, .quantize, .quantize_kept, .released, .reverse, .reverse_up => false,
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
        .pad_mode => .{ .pad_mode = std.enums.fromInt(engine.command.PadMode, c.value) orelse return error.Overflow },
        .shift => .{ .shift = c.flag },
        .quantize_kept => .{ .quantize_kept = c.flag },
        .slide => .{ .slide = c.value },
        .tempo_range_kept => .{ .tempo_range_kept = for (deck_lib.core.control.tempo.ranges_ppm, 0..) |range, place| {
            if (range == c.value) break @intCast(place);
        } else return error.NoSuchRange },
        inline .brake_ms, .start_ms, .lift_ms => |k| @unionInit(engine.Command, @tagName(k), std.math.cast(u16, c.value) orelse return error.Overflow),
        .loop_call => .{ .loop_call = if (c.flag) .previous else .next },
        inline .search, .search_up => |k| @unionInit(engine.Command, @tagName(k), if (c.flag) .back else .forward),
        inline .unload, .tempo_reset, .tempo_range, .four_beat, .slip, .quantize, .released, .loop_in, .loop_out, .reloop, .loop_in_up, .loop_out_up, .four_beat_up, .loop_store, .loop_delete, .reverse, .reverse_up => |k| @unionInit(engine.Command, @tagName(k), {}),
    };
}

/// A threshold set from `NAME=VALUE`.
fn set(limits: *engine.platter.Limits, arg: []const u8) !void {
    const eq = std.mem.indexOfScalar(u8, arg, '=') orelse return error.NoValue;
    const info = @typeInfo(engine.platter.Limits).@"struct";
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
    try testing.expectEqual(engine.command.Adjust.in, r.deck.holds.adjust());
    r.following = false;
    try r.take("h 720 0 1", 3);
    try testing.expect(r.following);
    try r.take("c 800 loop_in_up 0 0 0", 4);
    // a mode's key and a pad's let-go are applied; a pad's press reads the marks
    try r.take("c 810 pad_mode 0 0 3", 5);
    try testing.expectEqual(engine.command.PadMode.beat_jump, r.deck.pads);
    r.following = false;
    try r.take("c 820 pad_up 0 0 1", 6);
    try testing.expect(!r.following);
    try r.take("c 830 pad 0 0 1", 7);
    try testing.expect(r.following);
    try testing.expectEqual(engine.command.Adjust.none, r.deck.holds.adjust());
    try testing.expect(std.mem.indexOf(u8, out.buffered(), "h 720 0 1\n") != null);
    try testing.expect(std.mem.indexOf(u8, out.buffered(), "c 800 loop_in_up 0 0 0\n") != null);
}

test "a history written while the controls timed the holds: its adjust lines set the key the deck holds, and its loop_in_held and loop_double lines are the holds, followed from" {
    var buf: [2048]u8 = undefined;
    var out: std.Io.Writer = .fixed(&buf);
    var r = try replayed(&.{
        "c 10 load 100000 0 0",
        "c 20 loop_in 0 0 0",
        "c 20 adjust 0 0 1",
    }, &out);
    try testing.expectEqual(engine.command.Adjust.in, r.deck.holds.adjust());
    r.following = false;
    try r.take("c 720 loop_in_held 0 0 0", 4);
    try testing.expect(r.following);
    try r.take("c 800 adjust 0 0 2", 5);
    try testing.expectEqual(engine.command.Adjust.out, r.deck.holds.adjust());
    try r.take("c 900 adjust 0 0 0", 6);
    try testing.expectEqual(engine.command.Adjust.none, r.deck.holds.adjust());
    r.following = false;
    try r.take("c 1700 loop_double 0 0 0", 7);
    try testing.expect(r.following);
    try testing.expect(std.mem.indexOf(u8, out.buffered(), "h 720 0 1\n") != null);
    try testing.expect(std.mem.indexOf(u8, out.buffered(), "h 1700 1 0\n") != null);
    // an older trace's pads: a press is followed from, a let-go is the pad's
    r.following = false;
    try r.take("c 1750 hot_cue_up 0 0 3", 8);
    try r.take("c 1760 slip_loop_up 0 0 -2", 8);
    try testing.expect(!r.following);
    try r.take("c 1770 beat_jump 0 1 2", 8);
    try testing.expect(r.following);
    // an older trace's slider, the tempo it asked over the one range there was: the place
    // that asks it over the range a deck begins at; and this program's, a place
    try r.take("c 1760 slider 0 0 -40000", 8);
    try testing.expectEqual(@as(i32, -40_000), r.deck.tempo.ppm);
    try testing.expectError(error.Overflow, r.take("c 1762 slider 0 0 300000000", 8));
    try r.take("c 1765 slide 0 0 250000", 8);
    try testing.expectEqual(@as(i32, 25_000), r.deck.tempo.ppm);
    try r.take("c 1770 tempo_range 0 0 0", 8);
    try testing.expectEqual(@as(i32, 40_000), r.deck.tempo.ppm);
    try r.take("c 1775 tempo_range_kept 0 0 100000", 8);
    try testing.expectEqual(@as(i32, 25_000), r.deck.tempo.ppm);
    // a kept range this program's decks do not have: refused, never read as another
    try testing.expectError(error.NoSuchRange, r.take("c 1776 tempo_range_kept 0 0 80000", 8));
    try testing.expectError(error.NoSuchRange, r.take("c 1777 tempo_range_kept 0 0 2", 8));
    // an older trace's thread's start and fade, which rode the ring, and the thread's phase
    // of today: passed over
    const deck_before = r.deck;
    try r.take("p 1775 running", 8);
    try r.take("c 1780 start 0 0 0", 8);
    try r.take("c 1790 fade 0 0 0", 8);
    try testing.expectEqual(deck_before, r.deck);
    try testing.expect(std.mem.indexOf(u8, out.buffered(), "start 0") == null and std.mem.indexOf(u8, out.buffered(), "fade") == null);
    // no line of the older kinds is written: the replay's trace is the program's of today
    try testing.expect(std.mem.indexOf(u8, out.buffered(), "adjust") == null);
    try testing.expectError(error.UnknownName, r.take("c 1800 loop_halve 0 0 0", 8));
}
