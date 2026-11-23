//! What every input means: one function, `step`, which is the only writer of the
//! controller's state (zlktr-core's review, R21) and says what is to be done as effects.
//! Pure: it reads no link, pushes no ring and makes no call. The controls thread feeds it
//! each input and carries out each effect, and nothing else decides what a control does.
//!
//! Its inputs and its effects are each one union, switched in full. A rule is here when
//! what it sends exists: a load asked of the disk thread, and a deck sent its load when
//! its lane is ready, arrive with the disk thread's own types
//! (docs/components/deck/notes/controls-plan.md, One function).
const std = @import("std");
const board = @import("board");
const config = @import("../config.zig");
const engine = @import("../engine/root.zig");
const control_map = @import("../links/control_map.zig");
const tempo = @import("tempo.zig");

pub const State = struct {
    /// Each deck's tempo as its slider last gave it, in parts a million; null until the
    /// slider has been read. What a deck is sent again when a tempo found no room in its ring.
    tempo: [board.decks]?i32 = @splat(null),
    /// What was last asked of the analogue outputs.
    outputs: Outputs = .down,
    /// Changes of a control this function has no rule for.
    unruled: u32 = 0,
};

pub const Outputs = enum { down, up };

pub const Input = union(enum) {
    /// One change the control map's decoder told: which control, its value, and whether it
    /// is the control as it stands and not a change seen.
    control: control_map.Change,
    /// The decks as the thread found them on its tick: whether each has its device and has
    /// published a block, and how long it is since the kernel's start.
    decks: struct { in_place: bool, since_start_ms: u64 },
    /// The program is stopping and the decks have said they are done.
    stopped,
};

pub const Effect = union(enum) {
    /// Send this deck this command.
    deck: struct { deck: board.Deck, command: engine.Command },
    /// Bring the analogue outputs up, or take them down.
    outputs: Outputs,
};

/// What one input leaves to be done: one effect at most, today.
pub const Effects = struct {
    list: [max]Effect = undefined,
    len: u8 = 0,

    pub const max = 1;

    pub fn slice(self: *const Effects) []const Effect {
        return self.list[0..self.len];
    }

    fn add(self: *Effects, effect: Effect) void {
        self.list[self.len] = effect;
        self.len += 1;
    }
};

/// One input applied: the state as it is after it, and what is to be done.
pub fn step(state: *State, input: Input) Effects {
    var effects: Effects = .{};
    switch (input) {
        .control => |change| switch (change.control) {
            // A slider is where it stands. Its tempo is sent when it is a level (the
            // link's first reply, or the first after replies were lost) and when it is not
            // the tempo last given: a slider's readings wander at rest, and most of that
            // wandering is the same tempo.
            .tempo => |deck| {
                const d = @backingInt(deck);
                const asked = tempo.of(deck, change.value);
                if (change.level or state.tempo[d] != asked) effects.add(.{ .deck = .{ .deck = deck, .command = .{ .tempo = asked } } });
                state.tempo[d] = asked;
            },
            // A press is the key going down, seen as a change. As a level it is not one:
            // after a gap in a link's replies a key that is down was not pressed just now.
            // The key let go sends nothing: a deck has no use for it until CUE is bound.
            .play => |deck| {
                if (!change.level and change.value != 0) effects.add(.{ .deck = .{ .deck = deck, .command = .{ .press = .play } } });
            },
            .browse => state.unruled +%= 1,
        },
        .decks => |decks| {
            if (state.outputs == .down and decks.in_place and decks.since_start_ms >= config.control.outputs_after_ms) {
                state.outputs = .up;
                effects.add(.{ .outputs = .up });
            }
        },
        .stopped => {
            if (state.outputs == .up) {
                state.outputs = .down;
                effects.add(.{ .outputs = .down });
            }
        },
    }
    return effects;
}

const testing = std.testing;

/// A control's change as the decoder tells it.
fn changed(control: control_map.Control, value: u16) Input {
    return .{ .control = .{ .control = control, .value = value, .t_ns = 0, .level = false } };
}

/// A control as it stands: a link's first reply, or the first after a gap.
fn level(control: control_map.Control, value: u16) Input {
    return .{ .control = .{ .control = control, .value = value, .t_ns = 0, .level = true } };
}

fn expectNothing(effects: Effects) !void {
    try testing.expectEqual(@as(usize, 0), effects.slice().len);
}

fn expectCommand(deck: board.Deck, command: engine.Command, effects: Effects) !void {
    try testing.expectEqual(@as(usize, 1), effects.slice().len);
    try testing.expectEqual(Effect{ .deck = .{ .deck = deck, .command = command } }, effects.slice()[0]);
}

test "a TEMPO slider moved sends its deck the tempo its reading asks, and the other deck nothing" {
    var state: State = .{};
    // the left slider at its top stop: a tenth slower
    try expectCommand(.left, .{ .tempo = -100_000 }, step(&state, changed(.{ .tempo = .left }, 16354)));
    try testing.expectEqual(@as(?i32, -100_000), state.tempo[0]);
    try testing.expectEqual(@as(?i32, null), state.tempo[1]);
    // the right slider at its bottom stop: a tenth faster
    try expectCommand(.right, .{ .tempo = 100_000 }, step(&state, changed(.{ .tempo = .right }, 15)));
}

test "a slider at rest in its centre sends the track's own speed, once: its wandering there sends nothing more" {
    var state: State = .{};
    try expectCommand(.left, .{ .tempo = 0 }, step(&state, level(.{ .tempo = .left }, 8130)));
    // readings a few either side of the centre are all the same tempo
    for ([_]u16{ 8131, 8128, 8140, 8100, 8130 }) |reading| try expectNothing(step(&state, changed(.{ .tempo = .left }, reading)));
    // out of the hold it is a tempo again
    try expectCommand(.left, .{ .tempo = -12 }, step(&state, changed(.{ .tempo = .left }, 8130 + 97)));
}

test "a slider as it stands is sent though its tempo is the one last given: a level is where the control is" {
    var state: State = .{};
    try expectCommand(.right, .{ .tempo = 100_000 }, step(&state, changed(.{ .tempo = .right }, 15)));
    // the link's replies were lost and it answers again: the slider has not moved
    try expectCommand(.right, .{ .tempo = 100_000 }, step(&state, level(.{ .tempo = .right }, 15)));
}

test "PLAY pressed sends its deck a press of play; let go, nothing" {
    var state: State = .{};
    try expectCommand(.left, .{ .press = .play }, step(&state, changed(.{ .play = .left }, 1)));
    try expectNothing(step(&state, changed(.{ .play = .left }, 0)));
    // and again: a second press is a second command, which the deck takes as a pause
    try expectCommand(.left, .{ .press = .play }, step(&state, changed(.{ .play = .left }, 1)));
    try expectCommand(.right, .{ .press = .play }, step(&state, changed(.{ .play = .right }, 1)));
}

test "a key found down after a gap is not a press" {
    var state: State = .{};
    try expectNothing(step(&state, level(.{ .play = .left }, 1)));
    try expectNothing(step(&state, level(.{ .play = .left }, 0)));
    // let go and pressed again, seen as changes, it is one
    try expectNothing(step(&state, changed(.{ .play = .left }, 0)));
    try expectCommand(.left, .{ .press = .play }, step(&state, changed(.{ .play = .left }, 1)));
}

test "a control with no rule changes nothing and is counted" {
    var state: State = .{};
    try expectNothing(step(&state, changed(.browse, 0x8001)));
    try expectNothing(step(&state, level(.browse, 0x8000)));
    try testing.expectEqual(@as(u32, 2), state.unruled);
    try testing.expectEqual(State{ .unruled = 2 }, state);
}

test "the outputs are brought up once: when the decks are in place and the time since the kernel's start has passed" {
    var state: State = .{};
    // the time has passed and a deck is not yet in place; the decks are in place too soon
    try expectNothing(step(&state, .{ .decks = .{ .in_place = false, .since_start_ms = 60_000 } }));
    try expectNothing(step(&state, .{ .decks = .{ .in_place = true, .since_start_ms = 9_999 } }));
    try testing.expectEqual(Outputs.down, state.outputs);
    const up = step(&state, .{ .decks = .{ .in_place = true, .since_start_ms = 10_000 } });
    try testing.expectEqual(@as(usize, 1), up.slice().len);
    try testing.expectEqual(Effect{ .outputs = .up }, up.slice()[0]);
    // and not again, tick after tick
    try expectNothing(step(&state, .{ .decks = .{ .in_place = true, .since_start_ms = 10_010 } }));
    try expectNothing(step(&state, .{ .decks = .{ .in_place = true, .since_start_ms = 99_999 } }));
}

test "at a stop the outputs are taken down if they were up, once" {
    var state: State = .{};
    // stopped before they were ever up: nothing to take down
    try expectNothing(step(&state, .stopped));
    _ = step(&state, .{ .decks = .{ .in_place = true, .since_start_ms = 20_000 } });
    const down = step(&state, .stopped);
    try testing.expectEqual(@as(usize, 1), down.slice().len);
    try testing.expectEqual(Effect{ .outputs = .down }, down.slice()[0]);
    try expectNothing(step(&state, .stopped));
}

test "no input leaves more to be done than an input may" {
    // every input the function takes, on a state at its start and on one with the outputs up
    const inputs = [_]Input{
        level(.{ .tempo = .left }, 0),  changed(.{ .tempo = .right }, 16383),
        changed(.{ .play = .left }, 1), level(.{ .play = .right }, 1),
        changed(.browse, 1),            .{ .decks = .{ .in_place = true, .since_start_ms = 1 << 40 } },
        .stopped,
    };
    for (inputs) |first| {
        var state: State = .{};
        try testing.expect(step(&state, first).len <= Effects.max);
        for (inputs) |second| try testing.expect(step(&state, second).len <= Effects.max);
    }
}
