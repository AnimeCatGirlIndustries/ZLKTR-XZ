//! The coordinator: every clock there is, kept at once, and what each of the timing
//! thread's own followers is given of them. One step a turn of the timing thread, with no
//! thread, device or clock of its own: what it is told goes in as values and what it
//! decides comes out as values.
//!
//! The clocks: the machine's own (global), and the Link session's while Link is on. The
//! followers: a MIDI port out, the Link session, and the mixer, each following the clock
//! the settings in force name, or none.
//!
//! What it holds for a reader that has not moved here yet is said where it is held, with
//! the reader; NOT-MOVED.md has what was left in xzii.
const std = @import("std");
const units = @import("zlktr_core").units;
const Shape = @import("shape.zig").Shape;
const link_policy = @import("link_policy.zig");
const midi_out = @import("midi_out.zig");
const relation = @import("relation.zig");
const Report = @import("report.zig").Report;
const timeline = @import("timeline.zig");

const Timeline = timeline.Timeline;
const Source = timeline.Source;

pub fn Coordinator(comptime shape: Shape) type {
    return struct {
        const Self = @This();

        global: Timeline,
        link: link_policy.Link = .off,
        relation: relation.Relation(shape) = .{},
        follows: Follows = .{},
        midi_out: [shape.midi_ports]midi_out.Port = @splat(.{}),

        /// The clock each of the timing thread's followers follows, or none.
        pub const Follows = struct {
            midi_out: [shape.midi_ports]?Source = @splat(null),
            link: ?Source = null,
            /// Nothing here acts on it yet: it is the setting in force, held for the stats'
            /// `timing.mixer_follows` (xzii runtime/counters.zig:190). The tempo it means the
            /// mixer to be told is xzii's task deck.mixer-thread, the written side.
            mixer: ?Source = null,
        };

        /// What of musical time is a setting, as the settings in force have it.
        pub const Settings = struct {
            /// Beats a bar.
            quantum: u8,
            /// Link on.
            link: bool,
            follows: Follows,
        };

        /// What a turn is told.
        pub const Inputs = struct {
            now_ns: u64,
            /// Each deck's report, where one has been published.
            reports: [shape.streams]?Report = @splat(null),
            /// The Link session, while Link is on and the SDK has one.
            link: ?link_policy.Session = null,
        };

        /// What a turn decides.
        pub const Outputs = struct {
            link_commit: ?link_policy.Commit = null,
        };

        /// What the stats are told, and nothing else reads yet. Each field is for a line of
        /// /run/deck.stats that xzii's runtime/counters.zig prints (its lines 176 to 203);
        /// when the stats move here, a field they do not print goes then.
        pub const State = struct {
            /// `timing.tempo_ubpm` and `timing.quantum` (counters.zig:180, 188).
            global: Timeline,
            /// With `global`, how many clocks exist: `timing.clocks_count` (:176-178).
            link: ?Timeline,
            /// `timing.mixer_follows`, by its number (:190).
            follows: Follows,
            /// `timing.link_on` (:202).
            link_on: bool,
            /// `timing.link_peers` (:203).
            link_peers: u32,
            /// No relation yet between a deck's stream and the host clock:
            /// `timing.clock_unlocked` counts them (:182-184).
            clock_unlocked: [shape.streams]bool,
            /// The audio clock's rate: `timing.clock_millihertz` (:181).
            clock_millihertz: ?u64,
        };

        pub fn init(now_ns: u64) Self {
            return .{ .global = .{
                .source = .global,
                .quantum = shape.quantum_default,
                .beat_ns = units.beatNsFromMicroBpm(shape.tempo_default),
                .origin_ns = now_ns,
            } };
        }

        /// The clock a source names, when it exists.
        pub fn clock(self: *const Self, source: Source) ?Timeline {
            return switch (source) {
                .global => self.global,
                .link => self.link.clock(),
            };
        }

        /// What the settings in force say, whole; what already stands is left as it is.
        pub fn apply(self: *Self, settings: Settings) void {
            // one quantum for every clock; one out of range is refused
            if (settings.quantum != self.global.quantum and settings.quantum >= 1 and settings.quantum <= shape.quantum_max) {
                self.global.quantum = settings.quantum;
                self.global.gen +%= 1;
                self.link.requantize(settings.quantum);
            }
            self.link.set(settings.link);
            for (&self.follows.midi_out, &self.midi_out, settings.follows.midi_out) |*follows, *port, source| {
                if (follows.* == source) continue;
                follows.* = source;
                port.refollowed();
            }
            // the Link session cannot be set from itself
            if (settings.follows.link != self.follows.link and settings.follows.link != @as(?Source, .link)) {
                self.follows.link = settings.follows.link;
                self.link.refollowed();
            }
            self.follows.mixer = settings.follows.mixer;
        }

        /// One turn.
        pub fn step(self: *Self, in: Inputs) Outputs {
            // each deck's edge to the relation; a report with no edge yet is passed over
            for (in.reports, 0..) |reported, stream| {
                const r = reported orelse continue;
                if (r.edge_ns == 0) continue;
                _ = self.relation.update(stream, r.stream, .{ .frames = r.edge_frames, .ns = r.edge_ns });
            }
            if (in.link) |session| self.link.take(session, in.now_ns, self.global.quantum);

            // the thread's own followers
            var out: Outputs = .{};
            if (self.follows.link) |source| if (self.clock(source)) |ours| {
                out.link_commit = self.link.commit(ours, in.link);
            };
            for (self.follows.midi_out, &self.midi_out) |follows, *port| {
                const source = follows orelse continue;
                const followed = self.clock(source) orelse continue;
                if (!followed.playing) port.clockStopped();
            }
            return out;
        }

        /// The next bytes for a MIDI port after `after_ns`, and when; null for a port that
        /// follows no clock that exists and owes no stop.
        pub fn midiNext(self: *const Self, port: usize, after_ns: u64) ?midi_out.Bytes {
            const followed = if (self.follows.midi_out[port]) |source| self.clock(source) else null;
            return self.midi_out[port].next(followed, after_ns);
        }

        /// The bytes `midiNext` gave were written.
        pub fn midiSent(self: *Self, port: usize, written: midi_out.Bytes) void {
            self.midi_out[port].sent(written);
        }

        pub fn state(self: *const Self) State {
            var unlocked: [shape.streams]bool = undefined;
            for (&unlocked, 0..) |*u, stream| u.* = !self.relation.locked(stream);
            return .{
                .global = self.global,
                .link = self.link.clock(),
                .follows = self.follows,
                .link_on = self.link == .on,
                .link_peers = self.link.peers(),
                .clock_unlocked = unlocked,
                .clock_millihertz = self.relation.millihertz(),
            };
        }
    };
}

const testing = std.testing;

const test_shape: Shape = .{
    .streams = 2,
    .clock_window = 32,
    .clock_lock_edges = 4,
    .clock_reject_ns = 500_000,
    .midi_ports = 2,
    .tempo_default = 120_000_000,
    .quantum_default = 4,
    .quantum_max = 16,
};
const TestCoordinator = Coordinator(test_shape);
const TestSettings = TestCoordinator.Settings;

/// A deck's stream as a test sees it: 44,100 frames a second exactly, a period of 128
/// frames, started at `start_ns`; and the deck's report after each period.
const TestDeck = struct {
    start_ns: u64,
    stream: u32 = 1,
    periods: u64 = 0,

    fn next(self: *TestDeck) Report {
        self.periods += 1;
        const frames = self.periods * 128;
        return .{ .stream = self.stream, .edge_frames = frames, .edge_ns = self.start_ns + frames * std.time.ns_per_s / 44_100 };
    }
};

test "the machine's own clock at its start: the shape's tempo and quantum, standing still; nothing follows anything" {
    const c: TestCoordinator = .init(1_000_000_000);
    const global = c.clock(.global).?;
    try testing.expectEqual(@as(units.BeatNs, 500_000_000), global.beat_ns);
    try testing.expectEqual(@as(u8, 4), global.quantum);
    try testing.expect(!global.playing);
    try testing.expectEqual(@as(units.Beats, 0), global.beatAt(1_000_000_000));
    try testing.expectEqual(@as(?Timeline, null), c.clock(.link));
    const s = c.state();
    try testing.expect(!s.link_on and s.link == null and s.link_peers == 0);
    try testing.expect(s.follows.link == null and s.follows.mixer == null and s.follows.midi_out[0] == null);
    try testing.expect(s.clock_unlocked[0] and s.clock_unlocked[1]);
    try testing.expectEqual(@as(?u64, null), s.clock_millihertz);
}

test "one quantum for every clock; a quantum out of range is refused" {
    var c: TestCoordinator = .init(0);
    c.apply(.{ .quantum = 4, .link = true, .follows = .{} });
    _ = c.step(.{ .now_ns = 1_000_000_000, .link = .{ .beat_ns = 480_000_000, .beat = 0, .playing = false, .peers = 0 } });
    const before = c.clock(.global).?.gen;
    c.apply(.{ .quantum = 3, .link = true, .follows = .{} });
    try testing.expectEqual(@as(u8, 3), c.clock(.global).?.quantum);
    try testing.expectEqual(@as(u8, 3), c.clock(.link).?.quantum);
    try testing.expectEqual(before +% 1, c.clock(.global).?.gen);
    for ([_]u8{ 0, 17 }) |out_of_range| {
        c.apply(.{ .quantum = out_of_range, .link = true, .follows = .{} });
        try testing.expectEqual(@as(u8, 3), c.clock(.global).?.quantum);
        try testing.expectEqual(@as(u8, 3), c.clock(.link).?.quantum);
    }
}

test "the settings in force applied whole: what already stands is left as it is, and the Link session cannot follow itself" {
    var c: TestCoordinator = .init(0);
    const settings: TestSettings = .{ .quantum = 4, .link = true, .follows = .{ .midi_out = .{ .global, null }, .link = .global, .mixer = .global } };
    c.apply(settings);
    var s = c.state();
    try testing.expect(s.link_on);
    try testing.expectEqual(@as(?Source, .global), s.follows.midi_out[0]);
    try testing.expectEqual(@as(?Source, null), s.follows.midi_out[1]);
    try testing.expectEqual(@as(?Source, .global), s.follows.link);
    try testing.expectEqual(@as(?Source, .global), s.follows.mixer);
    // the session's first commit is forced; the same settings again change nothing, so the
    // next is not asked for a second time
    try testing.expect(c.step(.{ .now_ns = 1_000_000_000 }).link_commit.?.force);
    const gen = c.clock(.global).?.gen;
    c.apply(settings);
    try testing.expectEqual(gen, c.clock(.global).?.gen);
    try testing.expectEqual(@as(?link_policy.Commit, null), c.step(.{ .now_ns = 1_100_000_000 }).link_commit);
    // the session asked to follow itself: refused, and what it followed stands
    var itself = settings;
    itself.follows.link = .link;
    c.apply(itself);
    try testing.expectEqual(@as(?Source, .global), c.state().follows.link);
    // what the mixer follows is the setting, whatever it names
    var mixer = settings;
    mixer.follows.mixer = .link;
    c.apply(mixer);
    try testing.expectEqual(@as(?Source, .link), c.state().follows.mixer);
    // Link off: its clock goes, and the session is no longer set
    var off = settings;
    off.link = false;
    c.apply(off);
    s = c.state();
    try testing.expect(!s.link_on and s.link == null);
    try testing.expectEqual(@as(?link_policy.Commit, null), c.step(.{ .now_ns = 1_200_000_000 }).link_commit);
}

test "Link: the session is a clock; set from the machine's own it is forced once, and a peer's change is answered" {
    var c: TestCoordinator = .init(0);
    c.apply(.{ .quantum = 4, .link = true, .follows = .{} });
    var session: link_policy.Session = .{ .beat_ns = 480_000_000, .beat = 16 * units.beat, .playing = true, .peers = 1 };
    // nothing set from ours yet: the session is only taken
    try testing.expectEqual(@as(?link_policy.Commit, null), c.step(.{ .now_ns = 2_000_000_000, .link = session }).link_commit);
    const link = c.clock(.link).?;
    try testing.expectEqual(@as(units.BeatNs, 480_000_000), link.beat_ns);
    try testing.expectEqual(16 * units.beat, link.beatAt(2_000_000_000));
    try testing.expectEqual(@as(u32, 1), c.state().link_peers);
    // the same session a moment later is the same clock
    session.beat = link.beatAt(2_100_000_000);
    _ = c.step(.{ .now_ns = 2_100_000_000, .link = session });
    try testing.expectEqual(link.gen, c.clock(.link).?.gen);
    // the session set from the machine's own clock: forced the first time, then not again
    // while ours stands
    c.apply(.{ .quantum = 4, .link = true, .follows = .{ .link = .global } });
    var out = c.step(.{ .now_ns = 2_300_000_000, .link = session });
    try testing.expect(out.link_commit.?.force);
    try testing.expectEqual(@as(units.BeatNs, 500_000_000), out.link_commit.?.clock.beat_ns);
    session.beat_ns = 500_000_000;
    out = c.step(.{ .now_ns = 2_400_000_000, .link = session });
    try testing.expectEqual(@as(?link_policy.Commit, null), out.link_commit);
    // ours moves (its quantum, the one thing of it a setting changes): set again, not forced
    c.apply(.{ .quantum = 3, .link = true, .follows = .{ .link = .global } });
    out = c.step(.{ .now_ns = 2_500_000_000, .link = session });
    try testing.expect(!out.link_commit.?.force);
    try testing.expectEqual(@as(u8, 3), out.link_commit.?.clock.quantum);
    // a peer changes the session's tempo: answered with ours
    session.beat_ns = 400_000_000;
    out = c.step(.{ .now_ns = 2_600_000_000, .link = session });
    try testing.expectEqual(@as(units.BeatNs, 500_000_000), out.link_commit.?.clock.beat_ns);
}

test "a deck's stream is unlocked until its edges place it, and again when its device is prepared anew" {
    var c: TestCoordinator = .init(0);
    var a: TestDeck = .{ .start_ns = 1_000_000_000 };
    // a report with no edge yet is passed over
    _ = c.step(.{ .now_ns = 1_000_000_000, .reports = .{ .{ .stream = 1 }, null } });
    try testing.expect(c.state().clock_unlocked[0]);
    for (0..3) |_| _ = c.step(.{ .now_ns = 1_000_000_000, .reports = .{ a.next(), null } });
    try testing.expect(c.state().clock_unlocked[0]);
    _ = c.step(.{ .now_ns = 1_000_000_000, .reports = .{ a.next(), null } });
    var s = c.state();
    try testing.expect(!s.clock_unlocked[0]);
    // the other deck has reported nothing
    try testing.expect(s.clock_unlocked[1]);
    // 44,100 frames a second, to a part in a hundred thousand over four edges
    try testing.expect(s.clock_millihertz.? > 44_099_500 and s.clock_millihertz.? < 44_100_500);
    // the same report again changes nothing
    _ = c.step(.{ .now_ns = 1_000_000_000, .reports = .{ .{ .stream = 1, .edge_frames = a.periods * 128, .edge_ns = a.start_ns + a.periods * 128 * std.time.ns_per_s / 44_100 }, null } });
    try testing.expect(!c.state().clock_unlocked[0]);
    // the device prepared again: its new stream is not placed until it has its edges
    var again: TestDeck = .{ .start_ns = 2_000_000_000, .stream = 2 };
    _ = c.step(.{ .now_ns = 2_000_000_000, .reports = .{ again.next(), null } });
    try testing.expect(c.state().clock_unlocked[0]);
    for (0..3) |_| _ = c.step(.{ .now_ns = 2_000_000_000, .reports = .{ again.next(), null } });
    s = c.state();
    try testing.expect(!s.clock_unlocked[0]);
}

test "MIDI out: ticks of the followed clock, a start on a bar's first beat once its transport runs, a stop at once when it stops" {
    var c: TestCoordinator = .init(1_000_000_000);
    // a port that follows nothing is written nothing
    try testing.expectEqual(@as(?midi_out.Bytes, null), c.midiNext(0, 1_000_000_000));
    // the machine's own clock stands still in transport: ticks, no start
    c.apply(.{ .quantum = 4, .link = true, .follows = .{ .midi_out = .{ .global, .link } } });
    var after: u64 = 1_000_000_000;
    for (0..30) |_| {
        const due = c.midiNext(0, after).?;
        try testing.expectEqual(@as(u8, 1), due.len);
        try testing.expect(due.t_ns > after);
        c.midiSent(0, due);
        after = due.t_ns;
    }
    // the other port follows the Link session, which does not exist yet: nothing
    try testing.expectEqual(@as(?midi_out.Bytes, null), c.midiNext(1, after));
    // the session comes, playing, at 120 beats a minute, its beat 1.5 at this moment: ticks
    // at once, and the start with the tick on the next bar's first beat (beat 4, 1.25 s on)
    const from = after;
    const session: link_policy.Session = .{ .beat_ns = 500_000_000, .beat = 1_500_000, .playing = true, .peers = 1 };
    _ = c.step(.{ .now_ns = from, .link = session });
    var started_at: ?u64 = null;
    for (0..200) |_| {
        const due = c.midiNext(1, after).?;
        c.midiSent(1, due);
        after = due.t_ns;
        if (due.len == 2) {
            try testing.expectEqual(@import("midi.zig").byte.start, due.bytes[0]);
            started_at = due.t_ns;
            break;
        }
    }
    try testing.expectEqual(@as(?u64, from + 1_250_000_000), started_at);
    // one start only
    try testing.expectEqual(@as(u8, 1), c.midiNext(1, after).?.len);
    // the session's transport stops: a stop at once, then ticks again
    var stopped = session;
    stopped.playing = false;
    stopped.beat = c.clock(.link).?.beatAt(after);
    _ = c.step(.{ .now_ns = after, .link = stopped });
    const stop = c.midiNext(1, after).?;
    try testing.expectEqual(@import("midi.zig").byte.stop, stop.bytes[0]);
    try testing.expectEqual(after, stop.t_ns);
    c.midiSent(1, stop);
    try testing.expectEqual(@import("midi.zig").byte.clock, c.midiNext(1, after).?.bytes[0]);
    // the first port, never started, was owed no stop through any of it
    try testing.expectEqual(@import("midi.zig").byte.clock, c.midiNext(0, after).?.bytes[0]);
    // a started port given another clock is owed a stop before that clock's ticks
    _ = c.step(.{ .now_ns = after, .link = session });
    var restart: u64 = after;
    while (c.midi_out[1].state != .started) {
        const due = c.midiNext(1, restart).?;
        c.midiSent(1, due);
        restart = due.t_ns;
    }
    c.apply(.{ .quantum = 4, .link = true, .follows = .{ .midi_out = .{ .global, .global } } });
    try testing.expectEqual(@import("midi.zig").byte.stop, c.midiNext(1, restart).?.bytes[0]);
}
