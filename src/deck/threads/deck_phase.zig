//! What a deck's thread is at with its device, as one union and two functions: what a turn
//! is to do in a state, and the state after what the device said to it. Pure: the thread's body does what `turn` names and hands `after` what came of
//! it, and decides nothing itself.
//!
//!   opened     the device and the jog open, nothing written: the stream not begun. The
//!              turn reads the jog and the ring, and publishes the report, on
//!              its own short wait; `start` begins the stream, a fade ends the thread
//!   running    a block of the deck a period
//!   suspended  the card's driver suspended the stream (its link has no clock, or the
//!              machine stood still for eight periods, which the driver cannot tell from
//!              it): nothing is written, the deck's position holds, and after a wait of
//!              `config.audio.retry_ms` the device is prepared again
//!   trying     prepared again: silence is written, the deck still held, until a period of
//!              the new stream has ended, which is the clock seen running
//!   fading     told to fade (by the owner of the machine's state at a stop, or the thread
//!              asked to stop): the deck's last blocks, each quieter, then the device's
//!              buffer of silence, so that what the card plays once the stream is written
//!              no more is silence
//!   done       the thread returns: its fade is written
//!   failed     the thread returns: the device said what it cannot go on from
const std = @import("std");
const config = @import("config");
const report = @import("../engine/report.zig");
const Output = @import("../audio/Output.zig");

/// A stop's blocks: the fade, then the device's buffer of silence.
pub const stop_blocks: u16 = config.audio.fade_blocks + config.audio.periods;

pub const State = union(report.Phase) {
    running,
    suspended,
    trying,
    /// Blocks of the stop still to be written.
    fading: u16,
    done,
    failed,
    opened,
};

/// What a state waits on before its turn.
pub const Waits = enum {
    /// The device, ready for a block: a period at the most, or the driver's eight to
    /// twelve when a link's clock stops under it.
    device,
    /// `config.audio.retry_ms`.
    timer,
    /// `config.deck.opened_wait_ms`: the deck learns, writing nothing.
    opened,
    /// Nothing: the thread returns.
    nothing,
};

pub fn waits(state: State) Waits {
    return switch (state) {
        .running, .trying, .fading => .device,
        .suspended => .timer,
        .opened => .opened,
        .done, .failed => .nothing,
    };
}

/// What a deck's thread is told of its stream by the owner of the machine's state, or by
/// whatever runs a deck with no owner (a test, a measuring program): to begin it, and to
/// fade it out and end. Neither is an event of the deck: they are one word the teller
/// sets and the thread reads once a turn, so a full ring loses neither, and each stays
/// told.
pub const Told = struct {
    bits: std.atomic.Value(u8) = .init(0),

    const start_bit: u8 = 1;
    const fade_bit: u8 = 2;

    /// The stream is to begin: an opened thread writes from its next turn.
    pub fn start(self: *Told) void {
        _ = self.bits.fetchOr(start_bit, .release);
    }

    /// The sound is to fade to silence and the thread to end.
    pub fn fade(self: *Told) void {
        _ = self.bits.fetchOr(fade_bit, .release);
    }

    /// What has been told so far.
    pub fn read(self: *const Told) struct { start: bool, fade: bool } {
        const bits = self.bits.load(.acquire);
        return .{ .start = bits & start_bit != 0, .fade = bits & fade_bit != 0 };
    }
};

/// What a turn does.
pub const Turn = union(enum) {
    /// The deck's block is made and written, at a level that moves from `from` to `to`.
    block: struct { from: f32, to: f32 },
    /// A block of silence is written; the deck is not moved.
    silence,
    /// Nothing is written: the device is prepared.
    prepare,
    /// Nothing is written nor prepared: the deck only learns, its stream not begun.
    learn,
    /// The thread returns.
    end,
};

/// The level of the fade with `left` of its blocks still to be written: 1 before the
/// first, 0 after the last.
fn level(left: u16) f32 {
    return @as(f32, @floatFromInt(left)) / config.audio.fade_blocks;
}

/// The state a turn is made in, and what the turn does. A fade told is taken here, at a
/// turn's start: a deck that is heard fades; one that is not is done. `start` told begins
/// an opened deck's stream; a fade told with it wins.
pub fn turn(state: State, fade: bool, start: bool) struct { State, Turn } {
    const begun: State = if (start and state == .opened) .running else state;
    const now: State = if (!fade) begun else switch (state) {
        .running => .{ .fading = stop_blocks },
        .opened, .suspended, .trying => .done,
        .fading, .done, .failed => state,
    };
    return .{ now, switch (now) {
        .running => .{ .block = .{ .from = 1, .to = 1 } },
        .suspended => .prepare,
        .opened => .learn,
        .trying => .silence,
        .fading => |left| if (left > config.audio.periods)
            .{ .block = .{ .from = level(left - config.audio.periods), .to = level(left - config.audio.periods - 1) } }
        else
            .silence,
        .done, .failed => .end,
    } };
}

/// The state after a turn: `said` is what the device said to the turn's write, or to its
/// prepare; `edge` is whether the device then showed a period of its stream ended.
pub fn after(state: State, said: Output.Said, edge: bool) State {
    return switch (said) {
        .done => switch (state) {
            .running => .running,
            .opened => .opened,
            // prepared: silence until the clock is seen running
            .suspended => .trying,
            .trying => if (edge) .running else .trying,
            .fading => |left| if (left > 1) .{ .fading = left - 1 } else .done,
            .done, .failed => state,
        },
        // suspended while it was heard or was trying; a prepare that was refused the same
        // way is tried again after the wait. A stop under way has nothing more to be heard
        .suspended => switch (state) {
            .running, .suspended, .trying => .suspended,
            .opened => .opened,
            .fading, .done => .done,
            .failed => .failed,
        },
        // a block the device had no room for is a block lost: the state stands
        .no_room => state,
        // an underrun the body could not prepare over, and anything else
        .underrun, .failed => .failed,
    };
}

/// What a deck learns next of the two it learns from: its jog's next record and its ring's
/// next event, each given by its time in ns on the monotonic clock, null when there is none.
pub const Learnt = enum { nothing, record, event };

/// Whether a deck whose key waits its hold is told this turn's wake: only once its ring is
/// empty. A let-go still on the ring, behind the turn's budget of events, came before this
/// wake, and the hold is not made ahead of it.
pub fn holdTold(key_waits: bool, events_left: u32) bool {
    return key_waits and events_left == 0;
}

/// The earlier of the two is learnt first; a record first when their times are one, for the
/// driver gave it that time and the event's sender read its control no sooner. Each of the
/// two comes in its own order, so the presses and the jog's replies a deck learns in a turn
/// are in the order they happened. The track its lane holds is learnt before them all.
pub fn learnt(record_ns: ?u64, event_ns: ?u64) Learnt {
    const record = record_ns orelse return if (event_ns == null) .nothing else .event;
    const event = event_ns orelse return .record;
    return if (record <= event) .record else .event;
}

const testing = std.testing;

test "a deck learns its jog's records and its ring's events by their times: the earlier first, a record first at one time, either alone, nothing when there is neither" {
    try testing.expectEqual(Learnt.nothing, learnt(null, null));
    try testing.expectEqual(Learnt.record, learnt(5, null));
    try testing.expectEqual(Learnt.event, learnt(null, 5));
    try testing.expectEqual(Learnt.record, learnt(5, 6));
    try testing.expectEqual(Learnt.event, learnt(6, 5));
    try testing.expectEqual(Learnt.record, learnt(5, 5));
    // SHIFT down at 10, the jog turned at 11 and 12, SHIFT up at 13, a turn at 14: as they
    // happened, whichever the thread read first
    const records = [_]u64{ 11, 12, 14 };
    const events = [_]u64{ 10, 13 };
    var r: usize = 0;
    var e: usize = 0;
    var order: [5]u64 = undefined;
    for (&order) |*at| switch (learnt(if (r < records.len) records[r] else null, if (e < events.len) events[e] else null)) {
        .record => {
            at.* = records[r];
            r += 1;
        },
        .event => {
            at.* = events[e];
            e += 1;
        },
        .nothing => unreachable,
    };
    try testing.expectEqual([_]u64{ 10, 11, 12, 13, 14 }, order);
}

test "a stop is the fade's blocks and the device's buffer of silence" {
    try testing.expectEqual(@as(u16, config.audio.fade_blocks + config.audio.periods), stop_blocks);
}

test "running: a block at its level a turn, for as long as the device takes it" {
    const state, const does = turn(.running, false, false);
    try testing.expectEqual(State.running, state);
    try testing.expectEqual(Turn{ .block = .{ .from = 1, .to = 1 } }, does);
    try testing.expectEqual(Waits.device, waits(state));
    try testing.expectEqual(State.running, after(.running, .done, true));
    try testing.expectEqual(State.running, after(.running, .done, false));
    // a block with no room is lost, and the deck plays on
    try testing.expectEqual(State.running, after(.running, .no_room, false));
}

test "a stream the driver suspends: nothing written while the wait runs, then prepared, then silence until a period ends" {
    try testing.expectEqual(State.suspended, after(.running, .suspended, false));
    try testing.expectEqual(Waits.timer, waits(.suspended));
    const state, const does = turn(.suspended, false, false);
    try testing.expectEqual(State.suspended, state);
    try testing.expectEqual(Turn.prepare, does);
    // prepared: trying. A prepare refused as suspended is tried again after the wait
    try testing.expectEqual(State.trying, after(.suspended, .done, false));
    try testing.expectEqual(State.suspended, after(.suspended, .suspended, false));
    // trying: silence, on the device's own wake, until its stream has an edge
    try testing.expectEqual(Waits.device, waits(.trying));
    try testing.expectEqual(Turn.silence, turn(.trying, false, false)[1]);
    try testing.expectEqual(State.trying, after(.trying, .done, false));
    try testing.expectEqual(State.running, after(.trying, .done, true));
    // the clock still away: suspended again, from trying as from running
    try testing.expectEqual(State.suspended, after(.trying, .suspended, false));
}

test "a stop asked of a deck that is heard: the fade from the next block, each block quieter, then silence, then done" {
    var state, var does = turn(.running, true, false);
    try testing.expectEqual(State{ .fading = stop_blocks }, state);
    // the first block begins at the deck's level and the last of the fade ends at nothing
    try testing.expectEqual(@as(f32, 1), does.block.from);
    var last_to: f32 = 1;
    var blocks: u32 = 0;
    var silent: u32 = 0;
    while (state != .done) {
        switch (does) {
            .block => |b| {
                // each block begins where the one before ended, and ends lower
                try testing.expectEqual(last_to, b.from);
                try testing.expect(b.to < b.from);
                last_to = b.to;
                blocks += 1;
                try testing.expectEqual(@as(u32, 0), silent);
            },
            .silence => silent += 1,
            .prepare, .learn, .end => return error.TestUnexpectedResult,
        }
        try testing.expectEqual(Waits.device, waits(state));
        state = after(state, .done, true);
        // asked again every turn, as the thread's frame says it: nothing begins again
        state, does = turn(state, true, false);
    }
    try testing.expectEqual(@as(f32, 0), last_to);
    try testing.expectEqual(@as(u32, config.audio.fade_blocks), blocks);
    try testing.expectEqual(@as(u32, config.audio.periods), silent);
    try testing.expectEqual(Turn.end, does);
    try testing.expectEqual(Waits.nothing, waits(state));
}

test "a stop asked of a deck that is not heard is done at once; a stream suspended under a fade ends it" {
    try testing.expectEqual(State.done, turn(.suspended, true, false)[0]);
    try testing.expectEqual(Turn.end, turn(.suspended, true, false)[1]);
    try testing.expectEqual(State.done, turn(.trying, true, false)[0]);
    try testing.expectEqual(State.done, after(.{ .fading = 20 }, .suspended, false));
    // a block of the fade with no room is written again next turn: the fade does not skip
    try testing.expectEqual(State{ .fading = 20 }, after(.{ .fading = 20 }, .no_room, false));
}

test "what the device says that a deck cannot go on from ends the thread as failed, from any state" {
    for ([_]State{ .running, .suspended, .trying, .{ .fading = 3 } }) |state| {
        try testing.expectEqual(State.failed, after(state, .{ .failed = .NODEV }, false));
        try testing.expectEqual(State.failed, after(state, .underrun, false));
    }
    try testing.expectEqual(Turn.end, turn(.failed, false, false)[1]);
    try testing.expectEqual(State.failed, turn(.failed, true, false)[0]);
    try testing.expectEqual(Waits.nothing, waits(.failed));
}

test "opened: the deck learns on its own short wait and writes nothing until start; start begins the stream; a fade, with start or not, ends it unheard" {
    const state, const does = turn(.opened, false, false);
    try testing.expectEqual(State.opened, state);
    try testing.expectEqual(Turn.learn, does);
    try testing.expectEqual(Waits.opened, waits(.opened));
    try testing.expectEqual(State.opened, after(.opened, .done, false));
    const begun, const first = turn(.opened, false, true);
    try testing.expectEqual(State.running, begun);
    try testing.expectEqual(Turn{ .block = .{ .from = 1, .to = 1 } }, first);
    try testing.expectEqual(State.done, turn(.opened, true, false)[0]);
    try testing.expectEqual(State.done, turn(.opened, true, true)[0]);
    // start told to a deck already running changes nothing
    try testing.expectEqual(State.running, turn(.running, false, true)[0]);
}

test "a hold is told the wake only by a turn that emptied the ring: an event left behind the budget may be its key's let-go" {
    try std.testing.expect(holdTold(true, 0));
    try std.testing.expect(!holdTold(true, 1));
    try std.testing.expect(!holdTold(false, 0));
}

test "told before the thread's first read: start told while it is opened begins its stream at its first turn, and not before it is told; fade told with it, or alone, ends an unheard thread; fade told a running one fades it" {
    var told: Told = .{};
    // nothing told: an opened thread only learns
    var read = told.read();
    try std.testing.expectEqual(State.opened, turn(.opened, read.fade, read.start)[0]);
    // start set before any read of it: the first turn that reads it runs
    told.start();
    read = told.read();
    try std.testing.expectEqual(State.running, turn(.opened, read.fade, read.start)[0]);
    // fade set before that same first read: the fade wins, and the thread is done unheard
    told.fade();
    read = told.read();
    try std.testing.expectEqual(State.done, turn(.opened, read.fade, read.start)[0]);
    try std.testing.expect(turn(.running, read.fade, read.start)[0] == .fading);
    // fade alone, never started
    var only: Told = .{};
    only.fade();
    read = only.read();
    try std.testing.expectEqual(State.done, turn(.opened, read.fade, read.start)[0]);
}

test "what a thread is told stays told, each apart; nothing told at first" {
    var told: Told = .{};
    try std.testing.expectEqual(@as(@TypeOf(told.read()), .{ .start = false, .fade = false }), told.read());
    told.start();
    try std.testing.expect(told.read().start and !told.read().fade);
    told.fade();
    told.fade();
    try std.testing.expect(told.read().start and told.read().fade);
}
