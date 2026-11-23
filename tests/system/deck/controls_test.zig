//! What the controls thread carries out of what its step says, with no thread running and
//! no link read: an input fed, and what lands on a deck's ring and on the disk thread's.
//! The thread's wait and its links are its machine case's (tests/machine/far/); the step's
//! own rules are beside it (src/deck/control/step.zig).
const std = @import("std");
const os = @import("os");
const board = @import("board");
const deck = @import("deck");

const testing = std.testing;
const rt = deck.core.rt;
const engine = deck.engine;
const lane = deck.disk.lane;
const Controls = deck.threads.Controls;

/// The thread's value with what it is handed, as the program's start will hand it.
const Made = struct {
    rings: [board.decks]engine.command.Ring = @splat(.{}),
    reports: [board.decks]rt.Published(engine.Report) = @splat(.{}),
    requests: deck.disk.request.Ring = .{},
    lanes: [Controls.Disk.lane_count]rt.Published(lane.Said) = @splat(.{}),
    disk_wake: i32 = undefined,
    shared: Controls.Shared = undefined,
    controls: Controls = undefined,

    fn begin(self: *Made) !void {
        try self.shared.init();
        self.disk_wake = os.sys.eventfd() orelse return error.TestUnexpectedResult;
        var decks: [board.decks]Controls.Deck = undefined;
        for (&decks, &self.rings, &self.reports) |*d, *ring, *report| d.* = .{ .commands = ring, .report = report };
        self.controls.init(&self.shared, decks, .{ .requests = &self.requests, .wake = self.disk_wake, .lanes = &self.lanes });
    }

    fn end(self: *Made) void {
        os.sys.close(self.disk_wake);
        self.shared.deinit();
    }

    /// The next command on a deck's ring, or null when it holds none.
    fn sent(self: *Made, of: board.Deck) ?engine.Command {
        var command: engine.Command = undefined;
        return if (self.rings[@backingInt(of)].pop(&command)) command else null;
    }
};

/// A control's change as the decoder tells it.
fn changed(control: deck.links.control_map.Control, value: u16) deck.control.step.Input {
    return .{ .control = .{ .control = control, .value = value, .t_ns = 0, .level = false } };
}

test "LOAD pressed is a request on the disk thread's ring and its wake; its lane ready is a load on that deck's ring, once" {
    var made: Made = .{};
    try made.begin();
    defer made.end();
    const controls = &made.controls;

    // LOAD for the left deck: one request, numbered, and the disk thread woken once
    controls.feed(changed(.{ .load = .left }, 1));
    var request: deck.disk.Request = undefined;
    try testing.expect(made.requests.pop(&request));
    try testing.expectEqual(deck.disk.Request{ .load = .{ .deck = .left, .request = 1 } }, request);
    try testing.expect(!made.requests.pop(&request));
    try testing.expectEqual(@as(u64, 1), os.sys.taken(made.disk_wake));
    try testing.expectEqual(@as(u32, 1), controls.asked);

    // the disk thread says the lane is loading: nothing reaches the deck
    made.lanes[lane.of(.left, 0)].publish(&.{ .loading = .{ .request = 1 } });
    controls.look();
    try testing.expectEqual(@as(?engine.Command, null), made.sent(.left));

    // ready, with that number: the left deck is sent the load, with the lane's handle and
    // the track's length, and the right deck nothing
    const loaded: deck.arena.Loaded = .{ .lane = lane.of(.left, 0), .load = 3 };
    made.lanes[lane.of(.left, 0)].publish(&.{ .ready = .{ .request = 1, .loaded = loaded, .frames = 441_000, .name = .of("tone.wav") } });
    controls.look();
    try testing.expectEqual(@as(?engine.Command, .{ .load = .{ .of = loaded, .frames = 441_000 } }), made.sent(.left));
    try testing.expectEqual(@as(?engine.Command, null), made.sent(.right));
    // looked at again, tick after tick, the same state sends nothing more
    controls.look();
    controls.look();
    try testing.expectEqual(@as(?engine.Command, null), made.sent(.left));

    // the lane lets the track go: the deck is told to
    made.lanes[lane.of(.left, 0)].publish(&.empty);
    controls.look();
    try testing.expectEqual(@as(?engine.Command, .unload), made.sent(.left));
}

test "a request the disk thread's ring has no room for is counted and wakes nobody" {
    var made: Made = .{};
    try made.begin();
    defer made.end();
    const controls = &made.controls;
    // LOAD pressed and let go more times than the ring holds, with the disk thread not running
    var presses: u32 = 0;
    while (presses < deck.disk.request.waiting + 3) : (presses += 1) {
        controls.feed(changed(.{ .load = .right }, 1));
        controls.feed(changed(.{ .load = .right }, 0));
    }
    try testing.expectEqual(@as(u32, deck.disk.request.waiting), controls.asked);
    try testing.expectEqual(@as(u32, 3), controls.refused);
    try testing.expectEqual(@as(u64, deck.disk.request.waiting), os.sys.taken(made.disk_wake));
}

test "a tempo a deck's ring had no room for is sent again when it has, and a press it had no room for is only counted" {
    var made: Made = .{};
    try made.begin();
    defer made.end();
    const controls = &made.controls;
    // the left deck's ring is full: its thread has not run
    const filler: engine.Command = .{ .press = .play };
    while (made.rings[0].push(&filler)) {}

    // the left slider to its top stop, and PLAY: neither has room
    controls.feed(changed(.{ .tempo = .left }, 16354));
    controls.feed(changed(.{ .play = .left }, 1));
    try testing.expectEqual(@as(u32, 2), controls.dropped);
    try testing.expectEqual(@as(u32, 0), controls.sent);

    // the deck's thread runs and takes what its ring held
    while (made.sent(.left) != null) {}
    // at the next look the slider's level is sent again; the press is not
    controls.look();
    try testing.expectEqual(@as(?engine.Command, .{ .tempo = -100_000 }), made.sent(.left));
    try testing.expectEqual(@as(?engine.Command, null), made.sent(.left));
    // and once sent it is not owed: another look sends nothing
    controls.look();
    try testing.expectEqual(@as(?engine.Command, null), made.sent(.left));
    try testing.expectEqual(@as(u32, 1), controls.sent);
}
