//! A deck's thread started as the program starts it, with the test where the controls thread
//! is: it writes the jog's display, sends the deck its commands on its ring and reads what the
//! deck publishes. The deck's arena, its lane and its marks are the case's.
//!
//! A jog takes its far end's inputs only with a frame that passes its check, and its link
//! sends zeros until a frame is written (xz-linux jog.md, "The transfer"): in the program the
//! controls thread writes the jog's display, so a case writes its first frame (`show`) before
//! the deck reads its jog.
//!
//! The emulator's machine stands still for tens of milliseconds, more on a loaded host, and
//! then the card underruns or its driver suspends the stream. So no case says that neither
//! happened, and none waits a length of time: each waits for the runner to have acted
//! (`far.caughtUp`, `far.replied`) and for what the deck says of itself (`until`), and a take
//! is judged over a run of blocks the deck's own counts say no stall fell in (`cleanRun`).
const std = @import("std");
const os = @import("os");
const board = @import("board");
const deck = @import("deck");
const far = @import("far.zig");

const testing = std.testing;
const engine = deck.engine;
const rt = deck.core.rt;

/// How long a deck is given to say something: only what a machine that stalls under a busy
/// host needs. What is waited for is what the deck says, never the time.
pub const patience_ns = 20 * std.time.ns_per_s;

/// A jog's display's frame with nothing loaded and nothing yet known of its deck, which is
/// what the controls thread first writes: record 0 with a status that says no track, in the
/// simple mode, SLIP off. A jog answers with its platter's inputs only once it is written one.
pub fn unloaded(which: board.Deck) [deck.links.jog_display.frame_len]u8 {
    var out: [deck.links.jog_display.frame_len]u8 = undefined;
    deck.links.jog_display.frame(.{ .number = 0, .body = .{ .status = .{} } }, which, .simple, (deck.lights.Lights{}).jogAt(which, 0), false, &out);
    return out;
}

/// The seat at a deck whose arena is an `Arena`.
pub fn Seat(comptime Arena: type) type {
    return struct {
        const Self = @This();

        which: board.Deck,
        shared: *deck.threads.deck.Shared,
        thread: deck.threads.deck.Of(Arena) = undefined,
        /// The thread runs: started, and not yet stopped and waited for.
        going: bool = false,
        /// The jog's display, written once as the controls thread first writes it.
        display: deck.links.Link,
        /// What the deck last said whole: its report, its counts, and from its trace the
        /// platter's state after its last block, and the count and touch of the last reply it read.
        report: engine.Report = undefined,
        counts: engine.report.Counts = .{},
        platter: deck.core.jog.platter.Tag = .free,
        jog_count: ?u16 = null,
        /// The jog's top touched, as the last reply it read had it; off once the link is lost.
        touch: bool = false,

        pub fn init(which: board.Deck, shared: *deck.threads.deck.Shared) Self {
            return .{ .which = which, .shared = shared, .display = .init(board.links.jogOf(which), .write) };
        }

        /// The jog's display opened and written its first frame with nothing loaded, as the
        /// controls thread does at the start and when the node comes back. The open is tried
        /// until the node is there, as that thread tries at its tick: a driver told to bind
        /// adds its node when it gets to it.
        pub fn show(self: *Self) !void {
            self.display.close();
            const limit = os.sys.monotonicNs() + patience_ns;
            while (!self.display.open()) {
                if (os.sys.monotonicNs() > limit) {
                    std.debug.print("the jog's display never opened\n", .{});
                    return error.TestUnexpectedResult;
                }
                far.sleepMs(10);
            }
            const shown = unloaded(self.which);
            // refused as busy where a display's frame written before still waits: the
            // emulator's locked model clocks a jog only when its far end has a reply for it.
            // That frame is a display's too, and goes first
            switch (self.display.write(&shown)) {
                .wrote, .busy => {},
                .failed => return error.TestUnexpectedResult,
            }
        }

        /// The jog's display written and its far end answering untouched, before the deck opens
        /// it: what an earlier binary left there is not this case's.
        pub fn atRest(self: *Self) !void {
            try self.show();
            far.jog.play(self.which, false);
            try far.replied(board.links.jogOf(self.which));
        }

        /// The deck's thread started over `arena`, and its stream begun, as the owner of the
        /// machine's state begins it in the program.
        pub fn begin(self: *Self, arena: *Arena, lane: *rt.Published(deck.disk.lane.Said), marks: *rt.Published(deck.disk.lane.Marks)) !void {
            self.thread.init(self.which, self.shared, arena, lane, marks);
            try self.thread.start();
            self.going = true;
            try testing.expectEqual(deck.Thread.Placed.in_place, self.thread.thread.awaitInPlace(5 * std.time.ns_per_s));
            self.shared.told.start();
        }

        /// The thread stopped as the program stops it, its last word read, and the display let
        /// go: on every way out of a case, so that the thread never runs on into what the case
        /// has let go. Nothing the second time.
        pub fn end(self: *Self) void {
            if (self.going) self.thread.stop();
            self.going = false;
            self.display.close();
            self.look();
        }

        pub fn send(self: *Self, command: engine.Command) !void {
            try testing.expect(self.shared.commands.push(&.at(os.sys.monotonicNs(), command)));
        }

        /// PLAY pressed at the deck's jog.
        pub fn play(self: *Self) !void {
            try far.jog.pressPlay(self.which);
        }

        /// The tempo slider read where it asks `ppm` over the range a deck begins at, a tenth,
        /// sent as the controls send it.
        pub fn tempo(self: *Self, ppm: i32) !void {
            try self.send(.{ .slide = ppm * 10 });
        }

        /// What the deck says as it now stands: a read that met a write keeps the one before.
        pub fn look(self: *Self) void {
            var line: engine.report.Trace = undefined;
            while (self.shared.trace.pop(&line)) switch (line) {
                .reply => |reply| {
                    self.jog_count = reply.count;
                    self.touch = reply.touch;
                },
                .lost => self.touch = false,
                .block => |block| self.platter = block.state,
                else => {},
            };
            var report: engine.Report = undefined;
            if (self.shared.report.read(&report) != null) self.report = report;
            var counts: engine.report.Counts = undefined;
            if (self.shared.counts.read(&counts) != null) self.counts = counts;
        }

        /// Wait until `is` holds of the deck and `args`.
        pub fn until(self: *Self, comptime is: anytype, args: anytype, what: []const u8) !void {
            const limit = os.sys.monotonicNs() + patience_ns;
            while (true) {
                self.look();
                if (self.shared.report.generation() != 0 and @call(.auto, is, .{@as(*const Self, self)} ++ args)) return;
                if (os.sys.monotonicNs() > limit) {
                    std.debug.print("the deck never said {s} {any}: the platter {t}, its report {any}, its counts {any}\n", .{ what, args, self.platter, self.report, self.counts });
                    return error.TestUnexpectedResult;
                }
                far.sleepMs(2);
            }
        }

        /// The stalls the deck has counted: an underrun, a suspension, a block with no room.
        fn stalls(self: *const Self) u32 {
            return self.counts.underruns +% self.counts.suspensions +% self.counts.no_room;
        }

        /// Wait until the device has been written `frames` frames in one stream with no stall
        /// counted, the deck running throughout and its transport `transport`: a stretch the far
        /// end can judge, gathered over as long as it takes. A deck whose track has run out fails
        /// it by name: what it plays from then is not the track.
        pub fn cleanRun(self: *Self, frames: u64, transport: deck.core.deck.model.Transport) !void {
            const limit = os.sys.monotonicNs() + patience_ns;
            self.look();
            var stream = self.report.clock.stream;
            var from = self.report.written;
            var stalled = self.stalls();
            while (true) {
                far.sleepMs(2);
                self.look();
                if (self.report.view.of != null and self.report.view.at.frame >= self.report.view.frames) {
                    std.debug.print("the deck's track ran out before it wrote {d} frames with no stall: its report is {any}, its counts {any}\n", .{ frames, self.report, self.counts });
                    return error.TestUnexpectedResult;
                }
                if (self.report.clock.stream != stream or self.stalls() != stalled or self.report.phase != .running or !std.meta.eql(self.report.view.transport, transport) or self.report.written < from) {
                    stream = self.report.clock.stream;
                    from = self.report.written;
                    stalled = self.stalls();
                } else if (self.report.written - from >= frames) return;
                if (os.sys.monotonicNs() > limit) {
                    std.debug.print("the deck never wrote {d} frames with no stall: its report is {any}, its counts {any}\n", .{ frames, self.report, self.counts });
                    return error.TestUnexpectedResult;
                }
            }
        }

        // What a case waits for more than once.

        pub fn playing(self: *const Self) bool {
            return self.report.view.transport == .playing and self.report.step != 0 and self.report.phase == .running;
        }

        pub fn stopped(self: *const Self) bool {
            return self.report.view.transport == .stopped and self.report.step == 0;
        }
    };
}
