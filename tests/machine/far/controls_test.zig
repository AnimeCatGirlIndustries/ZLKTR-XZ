//! The controls thread on the machine, started as the program will start it: a slider moved
//! at the power controller's far end is a tempo on that deck's ring; the outputs are
//! brought up once the decks have published and the time since the kernel's start has
//! passed; a stop takes them down. It runs after the links' own cases and the charting
//! probe's, on links they have closed.
const std = @import("std");
const os = @import("os");
const board = @import("board");
const deck = @import("deck");
const far = @import("far");

const testing = std.testing;
const links = board.links;
const rt = deck.core.rt;
const engine = deck.engine;
const Controls = deck.threads.Controls;

/// The power controller's reply with the left TEMPO slider at `left` and the right at
/// `right`, the power switch on, and nothing else in it.
fn sliders(left: u16, right: u16) [links.of(.power).read]u8 {
    var frame: [links.of(.power).read]u8 = @splat(0);
    std.mem.writeInt(u16, frame[2..4], left, .big);
    std.mem.writeInt(u16, frame[14..16], right, .big);
    frame[links.power_switch_byte] = 1;
    links.stamp(&frame);
    return frame;
}

/// A deck's report as its thread publishes it once a block, at `phase`.
fn reportAt(phase: engine.report.Phase) engine.Report {
    return .{ .clock = .{}, .written = 0, .at = .{ .frame = 0 }, .step = 0, .of = null, .frames = 0, .tempo = 0, .transport = .stopped, .starved = 0, .phase = phase };
}

/// The thread with what the program's start hands it: a ring and a report a deck, and
/// the disk thread's ring, its wake and its lanes' states.
const Running = struct {
    rings: [board.decks]engine.command.Ring = @splat(.{}),
    reports: [board.decks]rt.Published(engine.Report) = @splat(.{}),
    requests: deck.disk.request.Ring = .{},
    lanes: [Controls.Disk.lane_count]rt.Published(deck.disk.lane.Said) = @splat(.{}),
    disk_wake: i32 = undefined,
    shared: Controls.Shared = undefined,
    controls: Controls = undefined,

    fn begin(self: *Running) !void {
        try self.shared.init();
        self.disk_wake = os.sys.eventfd() orelse return error.TestUnexpectedResult;
        var decks: [board.decks]Controls.Deck = undefined;
        for (&decks, &self.rings, &self.reports) |*d, *ring, *report| d.* = .{ .commands = ring, .report = report };
        self.controls.init(&self.shared, decks, .{ .requests = &self.requests, .wake = self.disk_wake, .lanes = &self.lanes });
        try self.controls.start();
        try testing.expectEqual(deck.Thread.Placed.in_place, self.controls.thread.awaitInPlace(5 * std.time.ns_per_s));
    }

    /// The next tempo a deck is sent that is `want`, waited for; tempos before it (the
    /// slider as it stood) are passed over. What is waited for is the command, not a time:
    /// the limit is only how long a machine that has stalled under a busy host is given.
    fn awaitTempo(self: *Running, of: board.Deck, want: i32) !void {
        const until = os.sys.monotonicNs() + 15 * std.time.ns_per_s;
        var last: ?engine.Command = null;
        while (os.sys.monotonicNs() < until) {
            var command: engine.Command = undefined;
            if (!self.rings[@backingInt(of)].pop(&command)) {
                far.sleepMs(1);
                continue;
            }
            last = command;
            switch (command) {
                .tempo => |got| if (got == want) return,
                else => return error.TestUnexpectedResult,
            }
        }
        std.debug.print("deck {t} was not sent a tempo of {d}; the last it was sent: {any}\n", .{ of, want, last });
        return error.TestUnexpectedResult;
    }

    /// What the thread last said of itself. A read is one attempt and gives nothing when it
    /// meets the thread publishing, which on a machine that stalls can be for a while: it
    /// is read until it is whole.
    fn said(self: *Running) !Controls.Said {
        const until = os.sys.monotonicNs() + 15 * std.time.ns_per_s;
        while (os.sys.monotonicNs() < until) {
            var value: Controls.Said = undefined;
            if (self.shared.said.read(&value) != null) return value;
            far.sleepMs(1);
        }
        return error.TestUnexpectedResult;
    }

    fn awaitOutputs(self: *Running, want: deck.control.step.Outputs, within_ms: u64) !void {
        const until = os.sys.monotonicNs() + within_ms * std.time.ns_per_ms;
        while (os.sys.monotonicNs() < until) {
            if ((try self.said()).outputs == want) return;
            far.sleepMs(5);
        }
        return error.TestUnexpectedResult;
    }
};

test "the controls thread: a slider moved at the power controller's far end is a tempo on its deck's ring, and on no other; the outputs come up when the decks have published and the time has passed, and go down at the stop" {
    var running: Running = .{};
    try running.begin();

    // The left slider at its top stop (16,354), the right at rest in its centre (7,678):
    // the left deck is sent a tenth slower, the right the track's own speed
    far.reply(.power, &sliders(16354, 7678));
    try running.awaitTempo(.left, -100_000);
    try running.awaitTempo(.right, 0);
    // The left slider to its bottom stop (17): a tenth faster, to the left deck alone
    far.reply(.power, &sliders(17, 7678));
    try running.awaitTempo(.left, 100_000);
    far.sleepMs(50);
    var command: engine.Command = undefined;
    try testing.expect(!running.rings[@backingInt(board.Deck.right)].pop(&command));

    // The outputs stay down while no deck has published a block
    try testing.expectEqual(deck.control.step.Outputs.down, (try running.said()).outputs);
    // Each deck publishes one, as its thread does once it has its device; the outputs come
    // up when the configuration's time since the kernel's start has passed, and not before
    for (&running.reports) |*report| report.publish(&reportAt(.running));
    const since_start_ms = os.sys.monotonicNs() / std.time.ns_per_ms;
    if (since_start_ms + 200 < deck.config.control.outputs_after_ms) {
        far.sleepMs(100);
        try testing.expectEqual(deck.control.step.Outputs.down, (try running.said()).outputs);
    }
    try running.awaitOutputs(.up, deck.config.control.outputs_after_ms + 15_000);

    // A stop: the decks say they are done, and the outputs are taken down
    for (&running.reports) |*report| report.publish(&reportAt(.done));
    running.controls.stop();
    const last = try running.said();
    try testing.expectEqual(deck.control.step.Outputs.down, last.outputs);
    try testing.expectEqual(@as(u32, 0), last.dropped);
    try testing.expect(last.sent >= 3);
    try testing.expectEqual(@as(?i32, 100_000), last.tempo[@backingInt(board.Deck.left)]);
    try testing.expectEqual(@as(?i32, 0), last.tempo[@backingInt(board.Deck.right)]);
    // no control here asks the disk thread anything: no row of the map is LOAD yet
    try testing.expectEqual(@as(u32, 0), last.asked);
    running.shared.deinit();
    os.sys.close(running.disk_wake);

    // The thread has let go of its links: each can be opened again at once, by a thread
    // it is lent to or, as here, by whoever comes after. (A poll left waiting in the
    // thread's ring kept a node open past its close, and the driver gives a node to one
    // opener: this open was refused one run in three until the ring let go first.)
    var power = deck.links.Link.init(.power);
    try testing.expect(power.open());
    // and the driver holds what was last asked of the outputs: down
    defer power.close();
    try testing.expectEqual(deck.links.Link.Outputs.down, power.outputsAsked().?);
}
