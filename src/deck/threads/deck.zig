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
//!   3  up to `config.deck.commands_a_turn` commands taken and applied
//!   4  the deck's block made (`engine.deck.render`) and turned into the device's words
//!   5  one write; after an underrun, one prepare and the same block written once more
//!   6  the device's status: one call
//!   7  the report published: one copy; the counts, when one has moved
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
const os = @import("os");
const board = @import("board");
const rt = @import("zlktr_core").rt;
const config = @import("../config.zig");
const Thread = @import("../app/Thread.zig");
const engine = @import("../engine/root.zig");
const Output = @import("../audio/Output.zig");
const words = @import("../audio/words.zig");
const timing = @import("../timing/report.zig");
const phase = @import("deck_phase.zig");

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

/// What every other thread reaches of a deck. Placed once, by whoever starts the deck's
/// thread, and never moved.
pub const Shared = struct {
    /// What the deck is sent: pushed by the one thread that sends, popped by the deck's.
    commands: engine.command.Ring = .{},
    /// What the deck says of itself, once a turn: read by any thread, one attempt.
    report: rt.Published(engine.Report) = .{},
    /// What the deck counts: published when one has moved.
    counts: rt.Published(engine.report.Counts) = .{},
};

/// What is queued on the thread's ring at once: its one wait.
const ring_entries = 2;

/// A deck's thread over an arena of type `A`.
pub fn Of(comptime A: type) type {
    return struct {
        const Self = @This();

        which: board.Deck,
        shared: *Shared,
        /// The arena the deck's audio is in: read through the deck's block, by the load a
        /// `load` command carries, and by no other call.
        arena: *A,
        thread: Thread,

        pub fn init(self: *Self, which: board.Deck, shared: *Shared, arena: *A) void {
            self.* = .{
                .which = which,
                .shared = shared,
                .arena = arena,
                .thread = .init(.{ .name = name(which), .cpu = board.cores.audio, .class = .{ .fifo = board.fifo.deck_thread }, .stack_bytes = config.audio.stack_bytes }),
            };
        }

        pub fn start(self: *Self) std.Thread.SpawnError!void {
            try self.thread.start(Self, self, null, body);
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
            thread.inPlace();
            const ended = self.run(thread, &out, &io);
            if (ended == .failed) log.err("{s}: its device said what it cannot go on from", .{name(self.which)});
            return ended;
        }

        /// The thread's turns, until it is done or its device fails it.
        fn run(self: *Self, thread: *Thread, out: *Output, io: *linux.IoUring) Thread.Ended {
            var deck: engine.Deck = .{};
            var state: phase.State = .running;
            var counts: engine.report.Counts = .{};
            var published = counts;
            var clock: timing.Report = .{};
            const stream = config.audio.streams[@backingInt(self.which)];
            const silence: words.Block = .silent(stream);
            // TRIAL, never for main: a four-channel deck sounds only with the trial's file there
            // at its start; otherwise every slot it writes is silent
            const trial_silent = stream.channels == 4 and os.sys.failed(linux.faccessat(linux.AT.FDCWD, config.audio.trial_sound_file, linux.F_OK, 0));
            if (stream.channels == 4) log.info("{s}: TRIAL: four slots, {s}", .{ name(self.which), if (trial_silent) "all silent (no " ++ config.audio.trial_sound_file ++ ")" else "the track on 1 and 2, the probe on 3 and 4" });
            const retry: linux.kernel_timespec = .{ .sec = 0, .nsec = config.audio.retry_ms * std.time.ns_per_ms };
            while (true) {
                // 1: the one wait; a state that waits on nothing is the thread's end, already said
                const waits = phase.waits(state);
                if (waits == .nothing) return if (state == .done) .requested else .failed;
                const sqe = io.get_sqe() catch return .failed;
                switch (waits) {
                    .device => sqe.prep_poll_add(out.fd, linux.POLL.OUT),
                    .timer => sqe.prep_timeout(&retry, 0, 0),
                    .nothing => unreachable,
                }
                var cqes: [ring_entries]linux.io_uring_cqe = undefined;
                _ = os.uring.wait(io, &cqes) catch return .failed;

                // 2: the turn the phase names
                const woke = os.sys.monotonicNs();
                const now, const does = phase.turn(state, thread.stopAsked());
                state = now;

                // 3: what the deck was sent
                var taken: u32 = 0;
                var sent: engine.Command = undefined;
                while (taken < config.deck.commands_a_turn and self.shared.commands.pop(&sent)) : (taken += 1) {
                    const next = engine.deck.next(deck, sent);
                    deck = next.deck;
                    if (next.cut) |cut| counts.cut(cut);
                }

                // 4 and 5: the block made and written, or what else the turn is
                var last: engine.report.Last = .{};
                const said: Output.Said = switch (does) {
                    .block => |level| block: {
                        var made: [words.block_frames][2]f32 = undefined;
                        const rendered = engine.deck.render(A, self.arena, &made, deck);
                        var as_words: words.Block = .silent(stream);
                        counts.clipped +%= words.make(stream, &as_words, &made, level.from, level.to);
                        // TRIAL, never for main: the probe tone on a four-channel stream's slots 3 and 4
                        words.probe(stream, &as_words, out.written);
                        const wrote = write(out, if (trial_silent) &silence else &as_words, &counts);
                        // the deck moves only by a block the device took
                        if (wrote == .done) {
                            deck = rendered.deck;
                            counts.rendered(&rendered);
                            last = .of(&rendered);
                        }
                        break :block wrote;
                    },
                    .silence => write(out, &silence, &counts),
                    .prepare => out.prepare(),
                    .end => {
                        self.shared.report.publish(&engine.report.of(&deck, .{}, .{ .clock = clock, .written = out.written, .phase = state }));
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

                // 7: what the deck says
                self.shared.report.publish(&engine.report.of(&deck, last, .{ .clock = clock, .written = out.written, .phase = state }));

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

/// One block written, and what the device said to it, counted. An underrun is prepared
/// over and the block written once more: one prepare and one write at the most, so the
/// turn's bound holds.
fn write(out: *Output, block: *const words.Block, counts: *engine.report.Counts) Output.Said {
    var said = out.write(block);
    if (said == .underrun) {
        counts.underruns +%= 1;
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

test "a deck's thread is named by its deck's number, within the kernel's length" {
    try std.testing.expectEqualStrings("deck-1", name(.left));
    try std.testing.expectEqualStrings("deck-2", name(.right));
    try std.testing.expect(name(.right).len <= os.sched.max_name);
}
