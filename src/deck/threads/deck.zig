//! A deck's thread (`deck-1`, `deck-2`): the one thread that makes a deck's sound. It holds
//! the deck's state and its device, and nobody else touches either. Each turn it waits for
//! the device, takes what it has been sent, makes the deck's block, writes it, and says
//! where the deck is.
//!
//! What decides is elsewhere and pure: a command applied and a block made
//! (`engine/deck.zig`), what the thread is at with its device (`deck_phase.zig`), the block
//! as the device's words (`audio/words.zig`). This file joins them to the two things that
//! call the kernel, the device (`audio/Output.zig`) and the thread's ring, and decides
//! nothing.
//!
//! A turn is a hot path, and each step of it has a bound that is a count:
//!
//!   1  one wait, in the ring: the device ready for a block; or, with the stream
//!      suspended, `config.audio.retry_ms`
//!   2  the clock; whether a stop is asked; the turn the phase names
//!   3  what the deck learns (spec/deck.md, "The deck's thread's turn"): the track its lane
//!      holds, what there is of one that can no longer be read, and the track's marks as its
//!      file had them, each one copy when the loader has published it anew; up to
//!      `config.deck.jog.records_a_turn` records read from its own jog's node, never
//!      waiting, each into its tracker and its edges applied; up to
//!      `config.deck.commands_a_turn` events taken from its ring; each in its own order
//!      and the two by their times, the earlier first
//!   4  the deck's block made (`engine.deck.step`, then `engine.deck.make`) and turned into
//!      the device's words
//!   5  one write; after an underrun, one prepare and the same block written once more
//!   6  the device's status: one call
//!   7  the report published: one copy; the track's points, when they have changed; the
//!      counts, when one has moved
//!   8  the clock: the turn's cost against its budget
//!
//! It allocates nothing, takes no lock and says nothing to the log in a turn: what it has
//! to say is its report and its counts. Everything it shares is placed before it starts
//! (`Shared`) and is never moved. An empty deck and a stopped one make their block of
//! silence by the same turn.
//!
//! The arena's type is a parameter: the program's decks read the deck's arena, and the
//! thread's tests one of a few pages.
const std = @import("std");
const core = @import("zlktr_core");
const os = @import("os");
const board = @import("board");
const rt = core.rt;
const config = @import("config");
const Thread = os.Thread;
const engine = @import("../engine/root.zig");
const Output = @import("../audio/Output.zig");
const words = @import("../audio/words.zig");
const Clock = @import("../audio/clock.zig").Clock;
const phase = @import("deck_phase.zig");
const devices = @import("devices");
const jog_reply = devices.links.jog_reply;
const lane = @import("../disk/lane.zig");
const preferences = @import("../disk/preferences.zig");
const Loaded = @import("../arena/arena.zig").Loaded;
const Tracker = @import("../jog/root.zig").Tracker;
/// The platter's thresholds, the deck's jog's.
const limits = &@import("../jog/root.zig").limits;

const linux = std.os.linux;
const log = std.log.scoped(.deck);

/// A deck's thread's name, as the kernel shows it: by the deck's number, as the card's
/// devices and the links are.
pub fn name(which: board.Deck) []const u8 {
    return switch (which) {
        .left => "deck-1",
        .right => "deck-2",
    };
}

comptime {
    for (std.enums.values(board.Deck)) |which| std.debug.assert(name(which).len <= os.sched.max_name);
}

/// What every other thread reaches of a deck. Placed once, by whoever starts the deck's
/// thread, and never moved.
pub const Shared = struct {
    /// What the deck is sent: pushed by the one thread that sends, popped by the deck's.
    commands: engine.command.Ring = .{},
    /// Its stream begun, and faded out: told by the owner of the machine's state, read by
    /// the deck's thread once a turn.
    told: phase.Told = .{},
    /// What the deck says of itself, once a turn: read by any thread, one attempt.
    report: rt.Published(engine.Report) = .{},
    /// What the deck says of its track's marks, its hot cues and its loop's beats:
    /// published when it has changed, read by the draw thread.
    points: rt.Published(engine.report.Points) = .{},
    /// What the deck counts: published when one has moved.
    counts: rt.Published(engine.report.Counts) = .{},
    /// The platter's held and spinning episodes as each ends: pushed by the deck's thread,
    /// popped and said by the main thread at its beat.
    episodes: Episodes = .{},
    /// The trace: every input the deck took and every block, pushed by the deck's thread,
    /// drained by the main thread at its beat into its history (`app/trace.zig`).
    trace: TraceRing = .{},
};

/// What is queued on the thread's ring at once: its one wait, and its jog's node's open
/// while the node is not open.
const ring_entries = 2;

/// The jog's open's completion, told from the wait's by this.
const jog_opened: u64 = 1;

/// A deck's thread over an arena of type `A`.
pub fn Of(comptime A: type) type {
    return struct {
        const Self = @This();

        which: board.Deck,
        shared: *Shared,
        /// The arena the deck's audio is in: read through the deck's block, by the load of
        /// the track the deck holds, and by no other call.
        arena: *A,
        /// What the disk thread says of the deck's lane: the track it holds is the deck's.
        lane_said: *rt.Published(lane.Said),
        /// The marks of the deck's lane's track as its file had them, published by the
        /// loader once a load (`disk/lane.zig`, `Marks`).
        file_marks: *rt.Published(lane.Marks),
        /// The marks of the track the deck holds: the thread's own, read by every event and
        /// changed as the deck takes one that sets or clears a point. Kept here, not on the thread's stack.
        track: Track = .{},
        thread: Thread,

        pub fn init(self: *Self, which: board.Deck, shared: *Shared, arena: *A, lane_said: *rt.Published(lane.Said), file_marks: *rt.Published(lane.Marks)) void {
            self.* = .{
                .which = which,
                .shared = shared,
                .arena = arena,
                .lane_said = lane_said,
                .file_marks = file_marks,
                .thread = .init(.{ .name = name(which), .cpu = board.cores.audio, .class = .{ .fifo = board.fifo.deck_thread }, .stack_bytes = config.audio.stack_bytes }),
            };
        }

        pub fn start(self: *Self) std.Thread.SpawnError!void {
            try self.thread.start(Self, self, body);
        }

        /// Ask the thread to stop and wait for it: a deck that is heard fades first, over
        /// `config.audio.fade_blocks` blocks.
        pub fn stop(self: *Self) void {
            self.thread.askToStop();
            self.thread.join();
        }

        fn body(self: *Self, thread: *Thread) Thread.Ended {
            var out = switch (Output.open(self.which)) {
                .device => |device| device,
                .refused => |why| {
                    log.err("{s}: its device could not be had ({t})", .{ name(self.which), why });
                    return .failed;
                },
            };
            defer out.close();
            var io = linux.IoUring.init(ring_entries, 0) catch |e| {
                log.err("{s}: its ring cannot be set up ({t})", .{ name(self.which), e });
                return .failed;
            };
            defer io.deinit();
            // its jog's node opened before it is in place, so that a reply that comes once it
            // is is read, and not met as the level of a node newly opened
            var jog: Jog = .{ .reader = .{ .link = board.links.jogOf(self.which) } };
            defer jog.close();
            var counts: engine.report.Counts = .{};
            jog.open(os.sys.monotonicNs(), &counts);
            thread.inPlace();
            const ended = self.run(thread, &out, &io, &jog, counts);
            if (ended == .failed) log.err("{s}: its device said what it cannot go on from", .{name(self.which)});
            return ended;
        }

        /// The thread's turns, until it is done or its device fails it.
        fn run(self: *Self, thread: *Thread, out: *Output, io: *linux.IoUring, jog: *Jog, opened: engine.report.Counts) Thread.Ended {
            // QUANTIZE as the settings have it before a drive's are read: the deck's own from here
            var deck: engine.Deck = .{ .quantize = (preferences.Preferences{}).quantize };
            // the deck as the trace last said it
            var said_state: ?engine.report.TraceState = null;
            var watch: engine.report.Watch = .{};
            // the stream not begun until the owner of the machine's state, or whatever runs the
            // deck with no owner, tells it (`Shared.told`)
            var state: phase.State = .opened;
            var said_phase: ?engine.report.Phase = null;
            var counts = opened;
            var published = counts;
            var clock: Clock = .{};
            // the last turn's wake: when the jog's node is next asked for
            var woke_before: u64 = 0;
            const silence: [words.block_frames]words.Frame = @splat(.{ 0, 0 });
            const retry: linux.kernel_timespec = .{ .sec = 0, .nsec = config.audio.retry_ms * std.time.ns_per_ms };
            const opened_wait: linux.kernel_timespec = .{ .sec = 0, .nsec = config.deck.opened_wait_ms * std.time.ns_per_ms };
            while (true) {
                // 1: the one wait; a state that waits on nothing is the thread's end, already said
                const waits = phase.waits(state);
                if (waits == .nothing) return if (state == .done) .requested else .failed;
                const sqe = io.get_sqe() catch return .failed;
                switch (waits) {
                    .device => sqe.prep_poll_add(out.fd, linux.POLL.OUT),
                    .timer => sqe.prep_timeout(&retry, 0, 0),
                    .opened => sqe.prep_timeout(&opened_wait, 0, 0),
                    .nothing => unreachable,
                }
                sqe.user_data = 0;
                // the jog's node asked for beside it, when it is not open and its next try is
                // due: opened by the kernel, never inside a turn
                jog.ask(io, woke_before);
                // the wait's own completion begins the turn: a wait a signal ended after its
                // request was taken has none, and the request stands; the open's alone gives
                // the jog its node and the wait goes on. Neither is queued twice
                var cqes: [ring_entries]linux.io_uring_cqe = undefined;
                var waited = false;
                while (!waited) {
                    const came = os.uring.wait(io, &cqes) catch return .failed;
                    for (cqes[0..came]) |cqe| {
                        if (cqe.user_data == jog_opened) jog.opened(cqe.res, &counts) else waited = true;
                    }
                }

                // 2: the turn the phase names
                const woke = os.sys.monotonicNs();
                woke_before = woke;
                const told = self.shared.told.read();
                const now, const does = phase.turn(state, told.fade or thread.stopAsked(), told.start);
                state = now;
                phaseTraced(self.shared, &counts, &said_phase, woke, state);

                // 3: what the deck learns: its track, the track's marks, its jog's replies,
                // its ring
                const marks = &self.track.marks;
                if (self.track.follow(self.lane_said, &deck)) |command| {
                    trace(self.shared, &counts, .{ .command = .of(woke, command) });
                    applied(&deck, &counts, engine.deck.next(deck, marks, &jog.tracker, limits, .{ .command = command }, woke));
                    self.track.begin();
                }
                self.track.remain(&deck, &counts, &jog.tracker, limits, woke);
                self.track.read(self.file_marks);
                self.track.fill(&deck, &counts, &jog.tracker, limits, woke);
                // the jog's records and the ring's events, each in its own order and the two
                // by their times: the earlier of the next of each is applied, a record first
                // when their times are one. At most the two budgets' sum of turns of this loop
                jog.turn();
                var taken: u32 = 0;
                var event: ?engine.command.Sent = null;
                while (true) {
                    const record_ns = jog.peek(woke);
                    if (event == null and taken < config.deck.commands_a_turn) {
                        var popped: engine.command.Sent = undefined;
                        if (self.shared.commands.pop(&popped)) {
                            event = popped;
                            taken += 1;
                        }
                    }
                    const sent = switch (phase.learnt(record_ns, if (event) |e| e.ns else null)) {
                        .nothing => break,
                        .record => {
                            jog.take(self.shared, &deck, marks, woke, &counts);
                            continue;
                        },
                        .event => event.?,
                    };
                    event = null;
                    trace(self.shared, &counts, .{ .command = .of(woke, sent.command) });
                    applied(&deck, &counts, engine.deck.next(deck, marks, &jog.tracker, limits, .{ .command = sent.command }, woke));
                }
                jog.counted(&counts);
                // a key the deck holds for its time: the wake alone, and what it made of it
                if (phase.holdTold(deck.holds.waiting(), self.shared.commands.len())) {
                    const was = deck.holds;
                    applied(&deck, &counts, engine.deck.next(deck, marks, &jog.tracker, limits, .wake, woke));
                    const four_beat = was.of(.four_beat).flag and !deck.holds.of(.four_beat).flag;
                    const loop_in = was.of(.loop_in).flag and !deck.holds.of(.loop_in).flag;
                    if (four_beat or loop_in) trace(self.shared, &counts, .{ .held = .{ .wake = woke, .four_beat = four_beat, .loop_in = loop_in } });
                }
                stateTraced(self.shared, &counts, &said_state, woke, &deck);
                // the platter's episode, when what was learnt ended one
                const t = woke -| config.deck.jog.look_back_ms * std.time.ns_per_ms;
                episodeEnded(self.shared, &counts, watch.saw(deck.platter, woke, jog.tracker.at(.from(t)).speed));

                // 4 and 5: the block made and written, or what else the turn is
                // the step its block was made at: 0 for a turn that made none
                var step: core.sinc.position.Step = 0;
                const said: Output.Said = switch (does) {
                    .block => |level| block: {
                        var made: [words.block_frames][2]f32 = undefined;
                        const rendered = engine.deck.make(A, self.arena, &made, deck, engine.deck.step(deck, &jog.tracker, limits, woke));
                        var as_words: [words.block_frames]words.Frame = undefined;
                        const clipped = words.make(&as_words, &made, level.from, level.to);
                        const wrote = write(out, clock, &as_words, &counts);
                        // the deck moves only by a block the device took, and its clips are
                        // counted then: a block refused is made again, and counted once
                        if (wrote == .done) {
                            counts.clipped +%= clipped;
                            deck = rendered.deck;
                            counts.rendered(&rendered);
                            step = rendered.step;
                            watch.block(&rendered, jog.tracker.at(.from(t)).speed);
                            trace(self.shared, &counts, engine.report.traced(woke, &rendered));
                            stateTraced(self.shared, &counts, &said_state, woke, &deck);
                            episodeEnded(self.shared, &counts, watch.saw(deck.platter, woke, jog.tracker.at(.from(t)).speed));
                        }
                        break :block wrote;
                    },
                    .silence => write(out, clock, &silence, &counts),
                    .prepare => out.prepare(),
                    // nothing written: the stream not begun
                    .learn => .done,
                    .end => {
                        self.shared.report.publish(&engine.report.of(&deck, 0, .{ .clock = clock, .written = out.written, .phase = state }));
                        return if (state == .done) .requested else .failed;
                    },
                };

                // 6: where the device is
                var edge = false;
                var after = said;
                switch (out.status()) {
                    .is => |status| {
                        clock = status.clock;
                        edge = status.clock.edge_ns != 0;
                    },
                    .failed => |e| after = .{ .failed = e },
                }
                state = phase.after(state, after, edge);
                phaseTraced(self.shared, &counts, &said_phase, woke, state);

                // 7: what the deck says
                self.shared.report.publish(&engine.report.of(&deck, step, .{ .clock = clock, .written = out.written, .phase = state }));
                self.track.say(&deck, &self.shared.points);

                // 8: what the turn cost
                const us: u32 = @intCast(@min((os.sys.monotonicNs() - woke) / std.time.ns_per_us, std.math.maxInt(u32)));
                counts.turn_us_most = @max(counts.turn_us_most, us);
                counts.turns +%= 1;
                counts.turn_us_total +%= us;
                counts.over_budget +%= @intFromBool(us > config.audio.turn_budget_us);
                if (!std.meta.eql(counts, published)) {
                    self.shared.counts.publish(&counts);
                    published = counts;
                }
            }
        }
    };
}

/// The ring a deck's platter episodes go by: a few a second at most come, and the beat takes
/// them every second.
pub const Episodes = rt.Ring(engine.report.Episode, .{ .capacity = config.deck.trace.episodes, .element_bytes = @sizeOf(engine.report.Episode) });

/// The trace's ring: a beat of a deck's lines, a reply every 0.6 to 1 ms while the jog
/// turns and a block every 2.9 ms (`config.deck.trace.ring` says how near that comes to it).
pub const TraceRing = rt.Ring(engine.report.Trace, .{ .capacity = config.deck.trace.ring, .element_bytes = @sizeOf(engine.report.Trace) });

/// A line onto the trace's ring; one that finds it full is counted.
fn trace(shared: *Shared, counts: *engine.report.Counts, line: engine.report.Trace) void {
    if (!shared.trace.push(&line)) counts.trace_dropped +%= 1;
}

/// The thread's phase onto the trace's ring when it is not the phase last said: once at the
/// thread's first turn, then at each change.
fn phaseTraced(shared: *Shared, counts: *engine.report.Counts, said: *?engine.report.Phase, wake: u64, state: phase.State) void {
    const now = std.meta.activeTag(state);
    if (said.* == now) return;
    said.* = now;
    trace(shared, counts, .{ .phase = .{ .wake = wake, .phase = now } });
}

/// The deck onto the trace's ring when the trace last said otherwise.
fn stateTraced(shared: *Shared, counts: *engine.report.Counts, said: *?engine.report.TraceState, wake: u64, deck: *const engine.Deck) void {
    const now: engine.report.TraceState = .of(wake, deck);
    if (said.*) |before| if (before.same(now)) return;
    said.* = now;
    trace(shared, counts, .{ .state = now });
}

/// The episode that ended, onto the main thread's ring; one that finds it full is counted.
fn episodeEnded(shared: *Shared, counts: *engine.report.Counts, ended: ?engine.report.Episode) void {
    const e = ended orelse return;
    if (!shared.episodes.push(&e)) counts.episodes_dropped +%= 1;
}

/// The track a deck holds, which is the track its lane holds, and its marks (spec/deck.md,
/// "The deck's track" and "The track's marks"). The marks begin empty
/// at a load; the file's, which the loader publishes once it has read the file's tags, are
/// taken once and leave what the deck has set or cleared by then (core's `TrackMarks.fill`).
/// They go with the track: nothing keeps a point set here past its unloading.
const Track = struct {
    marks: core.deck.model.TrackMarks = .{},
    /// The generation of the lane's word last read.
    lane_seen: u32 = 0,
    /// What there is of the lane's track, when no more of it will come and it is not whole; and
    /// whether the deck is still to be sent it.
    there: ?lane.There = null,
    there_new: bool = false,
    /// The lane's marks as last read, and the generation they were read at.
    file: lane.Marks = .{},
    seen: u32 = 0,
    /// The points last published, and the loop whose beats were last looked for.
    said: engine.report.Points = .{},
    beats: engine.report.Points.Beats = .{},

    /// The load or unload that makes the deck's track the one its lane holds, when the lane
    /// has said anew and its track is another than the deck's; null when they are one. The
    /// deck itself says which it has, so no other word of it is kept: one look at the
    /// generation a turn, one copy when it has moved. A read that meets the write is made
    /// again at the next turn.
    fn follow(self: *Track, published: *rt.Published(lane.Said), deck: *const engine.Deck) ?engine.Command {
        var said: lane.Said = undefined;
        if (published.news(&self.lane_seen, &said) != .read) return null;
        self.there_new = said.there != null or self.there != null;
        self.there = said.there;
        const has: ?Loaded = switch (deck.track) {
            .empty => null,
            .loaded => |playing| playing.of,
        };
        // a track nothing more is read of was ready, and is still the lane's: what is
        // resident plays
        const track = switch (said.held) {
            .ready, .gone => |track| track,
            .none => return if (has == null) null else .unload,
        };
        return if (has == track.loaded) null else .{ .load = .{ .of = track.loaded, .frames = track.frames } };
    }

    /// What there is of a track no more of which will come, sent the deck when the lane has said
    /// it, after the load of that track (spec/deck.md, "A track that can no longer be read").
    /// Not traced, as the marks are not: a trace holds no runs.
    fn remain(self: *Track, deck: *engine.Deck, counts: *engine.report.Counts, tracker: *const Tracker, platter_limits: *const core.jog.platter.Limits, woke: u64) void {
        if (!self.there_new) return;
        self.there_new = false;
        applied(deck, counts, engine.deck.next(deck.*, &self.marks, tracker, platter_limits, .{ .remains = if (self.there) |*there| there else null }, woke));
    }

    /// The lane's marks read when they have been published anew: one look at the generation
    /// a turn, one copy when it has moved. A read that meets the write is made again at the
    /// next turn.
    fn read(self: *Track, published: *rt.Published(lane.Marks)) void {
        // what a torn read leaves is never taken for a load's marks
        if (published.news(&self.seen, &self.file) == .torn) self.file.of = null;
    }

    /// The file's marks sent the deck, once, when they are of the load it holds: the deck
    /// takes from them what it has neither set nor cleared. The event is counted as any is
    /// and is not traced: a trace holds no marks, so its replay could not make it again.
    fn fill(self: *Track, deck: *engine.Deck, counts: *engine.report.Counts, tracker: *const Tracker, platter_limits: *const core.jog.platter.Limits, woke: u64) void {
        const of = switch (deck.track) {
            .empty => return,
            .loaded => |playing| playing.of,
        };
        if (self.marks.filled or self.file.of != of) return;
        applied(deck, counts, engine.deck.next(deck.*, &self.marks, tracker, platter_limits, .{ .marks = &self.file.marks }, woke));
        // the grid may be another: a loop's beats are looked for again
        self.beats = .{};
    }

    /// Another track, or none: the deck has emptied its marks, its file's not yet taken
    /// among them, and a loop's beats are looked for again.
    fn begin(self: *Track) void {
        self.beats = .{};
    }

    /// The deck's points published, when they are not as they were last published.
    fn say(self: *Track, deck: *const engine.Deck, published: *rt.Published(engine.report.Points)) void {
        const points: engine.report.Points = .standing(deck, &self.marks.marks, &self.beats);
        if (std.meta.eql(points, self.said)) return;
        published.publish(&points);
        self.said = points;
    }
};

/// The deck after an event, and what the event made counted.
fn applied(deck: *engine.Deck, counts: *engine.report.Counts, next: engine.deck.Next) void {
    deck.* = next.deck;
    if (next.cut) |cut| counts.cut(cut);
    if (next.refused != null) counts.refused +%= 1;
    if (next.noted) |noted| counts.noted(noted);
}

/// A deck's jog, read on its own thread: its node, open for reading when it is there, its
/// reader and its tracker. A node that is not there, or goes, is tried again every
/// `config.deck.jog.reopen_ms`; meanwhile the platter is as a link not answering, and the
/// deck plays on under its motor (spec/deck.md, "The deck's thread's turn").
const Jog = struct {
    fd: ?i32 = null,
    reader: devices.links.Reader,
    tracker: Tracker = .{},
    /// PLAY and CUE as the replies have had them.
    keys: jog_reply.Keys = .{},
    /// When the node is next tried, while it is not open.
    retry_ns: u64 = 0,
    /// Its open is on the ring.
    opening: bool = false,
    /// The record read and not yet applied (`peek`, `take`); the records read this turn; and
    /// that the node said it had no more this turn: it is not read again until the next, so
    /// a turn with no reply waiting makes one read, and a record that arrives within a turn
    /// is the next turn's.
    next: ?Record = null,
    read_n: u32 = 0,
    dry: bool = false,

    /// A turn begins: its reads are counted from here.
    fn turn(self: *Jog) void {
        self.read_n = 0;
        self.dry = false;
    }

    /// What a read gave that the deck is to learn: a reply and the time and number the
    /// driver gave it, or the link not answering, at the turn's wake.
    const Record = union(enum) {
        reply: struct { ns: u64, seq: u32, reply: jog_reply.Reply },
        lost: u64,

        fn ns(self: Record) u64 {
            return switch (self) {
                .reply => |r| r.ns,
                .lost => |at| at,
            };
        }
    };

    /// The time of the next record the deck is to learn, read now when none waits, never
    /// waiting; null when the node has said it has no more this turn or the turn has read
    /// `records_a_turn`.
    fn peek(self: *Jog, woke: u64) ?u64 {
        if (self.next) |record| return record.ns();
        const fd = self.fd orelse return null;
        while (!self.dry and self.read_n < config.deck.jog.records_a_turn) {
            self.read_n += 1;
            switch (self.reader.next(fd)) {
                .record => |record| switch (record) {
                    .frame => |frame| {
                        if (frame.bytes.len != jog_reply.len) continue;
                        self.next = .{ .reply = .{ .ns = frame.t_ns, .seq = frame.seq, .reply = jog_reply.read(frame.bytes[0..jog_reply.len]) } };
                        return frame.t_ns;
                    },
                    .state => |said| switch (said.now) {
                        .answering => {},
                        .not_answering => {
                            self.next = .{ .lost = woke };
                            return woke;
                        },
                    },
                },
                .skipped => {},
                .nothing => self.dry = true,
                .gone => {
                    self.close();
                    self.retry_ns = woke + config.deck.jog.reopen_ms * std.time.ns_per_ms;
                    self.next = .{ .lost = woke };
                    return woke;
                },
            }
        }
        return null;
    }

    /// The record `peek` found, learnt: a reply into the tracker and its edges applied to
    /// the deck at `woke`; the link not answering, as `lost` has it.
    fn take(self: *Jog, shared: *Shared, deck: *engine.Deck, marks: *core.deck.model.TrackMarks, woke: u64, counts: *engine.report.Counts) void {
        const record = self.next.?;
        self.next = null;
        switch (record) {
            .reply => |r| {
                const reply = r.reply;
                trace(shared, counts, .{ .reply = .{ .ns = r.ns, .count = reply.count, .period = reply.period orelse 0, .down = reply.down, .touch = reply.touch, .play = reply.play, .cue = reply.cue, .wake = woke } });
                const edges = self.tracker.feed(reply.sample(), .from(r.ns), r.seq);
                const pressed = self.keys.feed(reply);
                counts.jog_replies +%= 1;
                counts.jog_gaps +%= @intFromBool(edges.gap);
                applied(deck, counts, engine.deck.next(deck.*, marks, &self.tracker, limits, .{ .reply = .{ .edges = edges, .pressed = pressed, .ns = r.ns } }, woke));
            },
            .lost => self.lost(shared, deck, marks, woke, counts),
        }
    }

    /// The reader's totals of what went wrong at the link, as the deck's counts have them.
    fn counted(self: *const Jog, counts: *engine.report.Counts) void {
        counts.jog_replies_lost = self.reader.lost;
        counts.jog_malformed = self.reader.malformed;
        counts.jog_unknown = self.reader.unknown;
    }

    /// The node opened for reading at once, before the thread's first turn: counted.
    fn open(self: *Jog, now: u64, counts: *engine.report.Counts) void {
        self.retry_ns = now + config.deck.jog.reopen_ms * std.time.ns_per_ms;
        self.fd = os.sys.open(self.node(), flags, 0) orelse return;
        self.reader.begin();
        counts.jog_opens +%= 1;
    }

    /// The node's open queued on the ring, when it is not open, none is on the ring and its
    /// next try is due at `now`. A ring with no room tries at the next turn.
    fn ask(self: *Jog, io: *linux.IoUring, now: u64) void {
        if (self.fd != null or self.opening or now < self.retry_ns) return;
        os.uring.open(io, jog_opened, self.node(), flags) catch return;
        self.retry_ns = now + config.deck.jog.reopen_ms * std.time.ns_per_ms;
        self.opening = true;
    }

    /// The open's completion: the node read from here, counted; or not there, tried again at
    /// `retry_ns`.
    fn opened(self: *Jog, res: i32, counts: *engine.report.Counts) void {
        self.opening = false;
        if (res < 0) return;
        self.fd = res;
        self.reader.begin();
        counts.jog_opens +%= 1;
    }

    fn node(self: *const Jog) [*:0]const u8 {
        return board.links.of(self.reader.link).node;
    }

    const flags: linux.O = .{ .ACCMODE = .RDONLY, .NONBLOCK = true };

    /// The link not answering: the speed 0 and the touch let go, applied to the deck.
    fn lost(self: *Jog, shared: *Shared, deck: *engine.Deck, marks: *core.deck.model.TrackMarks, woke: u64, counts: *engine.report.Counts) void {
        counts.jog_lost +%= 1;
        trace(shared, counts, .{ .lost = woke });
        const edges = self.tracker.lost(.from(woke));
        applied(deck, counts, engine.deck.next(deck.*, marks, &self.tracker, limits, .{ .reply = .{ .edges = edges, .pressed = self.keys.lost(), .ns = woke } }, woke));
    }

    fn close(self: *Jog) void {
        if (self.fd) |fd| os.sys.close(fd);
        self.fd = null;
    }
};

/// One block written, and what the device said to it, counted. An underrun is prepared
/// over and the block written once more: one prepare and one write at the most, so the
/// turn's bound holds. One the device took after all before it was played is an underrun too:
/// the kernel does not say so until a period later.
fn write(out: *Output, clock: Clock, block: *const [words.block_frames]words.Frame, counts: *engine.report.Counts) Output.Said {
    const dry = clock.ranDry(out.stream, out.written, os.sys.monotonicNs());
    var said = out.write(block);
    counts.underruns +%= @intFromBool(said == .underrun or (said == .done and dry));
    if (said == .underrun) {
        said = out.prepare();
        if (said == .done) said = out.write(block);
    }
    switch (said) {
        .suspended => counts.suspensions +%= 1,
        .no_room => counts.no_room +%= 1,
        .done, .underrun, .failed => {},
    }
    return said;
}

test "a deck's track is the one its lane holds: taken once when the lane is ready, kept through a load asked, refused or a drive that left, let go when the lane holds none, and taken from a lane first seen gone" {
    const testing = std.testing;
    const S = struct {
        var said: rt.Published(lane.Said) = .{};
    };
    const idle: Tracker = .{};
    var track: Track = .{};
    var deck: engine.Deck = .{};
    const first: lane.Track = .{ .loaded = .{ .lane = 0, .load = 7 }, .frames = 441_000, .name = .cut("first.wav") };
    const next: lane.Track = .{ .loaded = .{ .lane = 0, .load = 8 }, .frames = 6_000, .name = .cut("next.wav") };
    const loading: lane.Asked = .{ .loading = .{ .name = .cut("next.wav") } };
    // before the lane has said anything, nothing
    try testing.expectEqual(@as(?engine.Command, null), track.follow(&S.said, &deck));
    const turns = [_]struct { lane.Said, ?engine.Command }{
        .{ .{ .asked = loading }, null },
        .{ .{ .held = .{ .ready = first } }, .{ .load = .{ .of = first.loaded, .frames = first.frames } } },
        .{ .{ .held = .{ .ready = first } }, null },
        .{ .{ .held = .{ .ready = first }, .asked = loading }, null },
        .{ .{ .held = .{ .ready = first }, .asked = .{ .refused = .{ .why = .unknown_format } } }, null },
        .{ .{ .held = .{ .gone = first } }, null },
        .{ .{ .asked = loading }, .unload },
        .{ .{}, null },
        .{ .{ .held = .{ .ready = first } }, .{ .load = .{ .of = first.loaded, .frames = first.frames } } },
        // the lane let go and ready with the next between two looks: the one load
        .{ .{ .held = .{ .ready = next } }, .{ .load = .{ .of = next.loaded, .frames = next.frames } } },
        .{ .{}, .unload },
        .{ .{ .held = .{ .gone = first } }, .{ .load = .{ .of = first.loaded, .frames = first.frames } } },
    };
    for (turns, 0..) |turn, i| {
        errdefer std.debug.print("turn {d}\n", .{i});
        S.said.publish(&turn[0]);
        const command = track.follow(&S.said, &deck);
        try testing.expectEqual(turn[1], command);
        if (command) |c| deck = engine.deck.next(deck, &track.marks, &idle, limits, .{ .command = c }, 0).deck;
        // the same word looked at again is nothing
        try testing.expectEqual(@as(?engine.Command, null), track.follow(&S.said, &deck));
    }
}

test "a deck's track's marks: a point the deck set before its file's marks came stays, the file's others are taken, once, and counted as nothing; marks of another load are not taken, and a load empties them" {
    const testing = std.testing;
    const first: Loaded = .{ .lane = 0, .load = 1 };
    const second: Loaded = .{ .lane = 0, .load = 2 };
    const frames = 400_000;
    const idle: Tracker = .{};
    var track: Track = .{};
    var counts: engine.report.Counts = .{};
    var deck: engine.Deck = .{};
    applied(&deck, &counts, engine.deck.next(deck, &track.marks, &idle, limits, .{ .command = .{ .load = .{ .of = first, .frames = frames } } }, 0));
    track.begin();

    // the deck sets hot cue 0 where it stands, before the loader has said the file's marks
    applied(&deck, &counts, engine.deck.next(deck, &track.marks, &idle, limits, .{ .command = .{ .pad = 0 } }, 0));
    try testing.expectEqual(@as(?u64, 0), track.marks.marks.points.hotCue(0));
    track.fill(&deck, &counts, &idle, limits, 0);
    try testing.expect(!track.marks.filled);

    track.file = .{ .of = first };
    try track.file.marks.points.set(.{ .hot_cue = 0 }, 1_000, frames);
    try track.file.marks.points.set(.{ .hot_cue = 1 }, 2_000, frames);
    const before = counts;
    track.fill(&deck, &counts, &idle, limits, 0);
    try testing.expect(track.marks.filled);
    try testing.expectEqual(@as(?u64, 0), track.marks.marks.points.hotCue(0));
    try testing.expectEqual(@as(?u64, 2_000), track.marks.marks.points.hotCue(1));
    try testing.expectEqual(before, counts);

    // another load: the deck's marks are empty, and the first file's are none of its
    applied(&deck, &counts, engine.deck.next(deck, &track.marks, &idle, limits, .{ .command = .{ .load = .{ .of = second, .frames = frames } } }, 0));
    track.begin();
    track.fill(&deck, &counts, &idle, limits, 0);
    try testing.expectEqual(core.deck.model.TrackMarks{}, track.marks);
    try testing.expect(!track.marks.filled);
    // its own file's, when they come, are taken whole
    track.file.of = second;
    track.fill(&deck, &counts, &idle, limits, 0);
    try testing.expectEqual(@as(?u64, 1_000), track.marks.marks.points.hotCue(0));
}

test "what there is of a track no more of which will come is the deck's from the turn its lane says so, a track first seen gone among them; sent once, and another track has none of it" {
    const testing = std.testing;
    const S = struct {
        var said: rt.Published(lane.Said) = .{};
    };
    const idle: Tracker = .{};
    var track: Track = .{};
    var counts: engine.report.Counts = .{};
    var deck: engine.Deck = .{};
    const first: lane.Track = .{ .loaded = .{ .lane = 0, .load = 7 }, .frames = 441_000, .name = .cut("first.wav") };
    const next: lane.Track = .{ .loaded = .{ .lane = 0, .load = 8 }, .frames = 441_000, .name = .cut("next.wav") };
    var there: lane.There = .{};
    there.add(.{ .in = 0, .out = 200_000 }, first.frames);
    for ([_]struct { lane.Said, ?u32 }{
        .{ .{ .held = .{ .ready = first } }, null },
        .{ .{ .held = .{ .gone = first }, .there = there }, 200_000 },
        .{ .{ .held = .{ .gone = first }, .there = there, .asked = .{ .loading = .{ .name = .cut("next.wav") } } }, 200_000 },
        .{ .{ .held = .{ .ready = next } }, null },
        // whole when its drive left: nothing to say
        .{ .{ .held = .{ .gone = next } }, null },
        .{ .{}, null },
        .{ .{ .held = .{ .gone = first }, .there = there }, 200_000 },
    }, 0..) |turn, i| {
        errdefer std.debug.print("turn {d}\n", .{i});
        S.said.publish(&turn[0]);
        for (0..2) |_| {
            if (track.follow(&S.said, &deck)) |command| applied(&deck, &counts, engine.deck.next(deck, &track.marks, &idle, limits, .{ .command = command }, 0));
            track.remain(&deck, &counts, &idle, limits, 0);
            try testing.expect(!track.there_new);
            const out: ?u32 = switch (deck.track) {
                .empty => null,
                .loaded => |now| if (now.remains) |r| r.out else null,
            };
            try testing.expectEqual(turn[1], out);
        }
    }
    try testing.expectEqual(@as(u32, 0), counts.refused);
}

test "a deck's counts have its jog's reader's totals, each in its own place" {
    const jog: Jog = .{ .reader = .{ .link = .jog_l, .lost = 3, .malformed = 2, .unknown = 1 } };
    var counts: engine.report.Counts = .{};
    jog.counted(&counts);
    try std.testing.expectEqual(engine.report.Counts{ .jog_replies_lost = 3, .jog_malformed = 2, .jog_unknown = 1 }, counts);
}

test "the thread's phase is traced once at its first turn and at each change, with the turn's wake; a turn in the same phase says nothing" {
    const S = struct {
        var shared: Shared = .{};
    };
    var counts: engine.report.Counts = .{};
    var said: ?engine.report.Phase = null;
    phaseTraced(&S.shared, &counts, &said, 100, .opened);
    phaseTraced(&S.shared, &counts, &said, 200, .opened);
    phaseTraced(&S.shared, &counts, &said, 300, .running);
    phaseTraced(&S.shared, &counts, &said, 400, .{ .fading = 3 });
    phaseTraced(&S.shared, &counts, &said, 500, .{ .fading = 2 });
    phaseTraced(&S.shared, &counts, &said, 600, .done);
    const expected = [_]engine.report.TracePhase{
        .{ .wake = 100, .phase = .opened },
        .{ .wake = 300, .phase = .running },
        .{ .wake = 400, .phase = .fading },
        .{ .wake = 600, .phase = .done },
    };
    for (expected) |want| {
        var line: engine.report.Trace = undefined;
        try std.testing.expect(S.shared.trace.pop(&line));
        try std.testing.expectEqual(want, line.phase);
    }
    var none: engine.report.Trace = undefined;
    try std.testing.expect(!S.shared.trace.pop(&none));
    try std.testing.expectEqual(@as(u32, 0), counts.trace_dropped);
}
