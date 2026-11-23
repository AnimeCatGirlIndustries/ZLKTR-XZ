//! What every input means: one function, `step`, which is the only writer of the
//! controller's state (zlktr-core's review, R21) and says what is to be done as effects.
//! Pure: it reads no link, pushes no ring and makes no call. The controls thread feeds it
//! each input and carries out each effect, and nothing else decides what a control does.
//!
//! Its inputs and its effects are each one union, switched in full
//! (docs/components/deck/notes/controls-plan.md, One function).
//!
//! A load is two steps with the disk thread between them. LOAD pressed asks the disk
//! thread for a load into that deck's lane, under a number of this function's; the lane's
//! state, when it says `ready` with that number, is what the deck is sent. A lane that
//! says `ready` for a number this function did not last ask is an older load's answer and
//! sends nothing.
const std = @import("std");
const board = @import("board");
const config = @import("../config.zig");
const engine = @import("../engine/root.zig");
const control_map = @import("../links/control_map.zig");
const disk = @import("../disk/root.zig");
const tempo = @import("tempo.zig");

pub const State = struct {
    /// Each deck's tempo as its slider last gave it, in parts a million; null until the
    /// slider has been read. What a deck is sent again when a tempo found no room in its ring.
    tempo: [board.decks]?i32 = @splat(null),
    /// What was last asked of the analogue outputs.
    outputs: Outputs = .down,
    /// The number given to the load last asked of the disk thread, by any deck: the next
    /// is one more.
    request: u32 = 0,
    /// Each deck's load as last asked of the disk thread: its number. Null until LOAD has
    /// been pressed for it.
    asked: [board.decks]?u32 = @splat(null),
    /// The load each deck was last sent, by its number; null while the deck holds none.
    holds: [board.decks]?u32 = @splat(null),
    /// Changes of a control this function has no rule for.
    unruled: u32 = 0,
};

pub const Outputs = enum { down, up };

pub const Input = union(enum) {
    /// One change the control map's decoder told: which control, its value, and whether it
    /// is the control as it stands and not a change seen.
    control: control_map.Change,
    /// A deck's lane as the disk thread last published it, read on the thread's tick. The
    /// same state told again changes nothing.
    lane: struct { deck: board.Deck, said: disk.lane.Said },
    /// The decks as the thread found them on its tick: whether each has its device and has
    /// published a block, and how long it is since the kernel's start.
    decks: struct { in_place: bool, since_start_ms: u64 },
    /// The program is stopping and the decks have said they are done.
    stopped,
};

pub const Effect = union(enum) {
    /// Send this deck this command.
    deck: struct { deck: board.Deck, command: engine.Command },
    /// Ask this of the disk thread.
    disk: disk.Request,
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
            // LOAD pressed asks the disk thread for a load into the deck's lane, under the
            // next number. What is loaded is the disk thread's rule. Pressed again before
            // the first is ready, it asks again: the first's answer is then an older
            // number's, and is passed over.
            .load => |deck| {
                if (!change.level and change.value != 0) {
                    state.request +%= 1;
                    state.asked[@backingInt(deck)] = state.request;
                    effects.add(.{ .disk = .{ .load = .{ .deck = deck, .request = state.request } } });
                }
            },
            .browse => state.unruled +%= 1,
        },
        .lane => |lane| {
            const d = @backingInt(lane.deck);
            switch (lane.said) {
                // The track can be played: the deck is sent it, once, when it answers the
                // load this function last asked for that deck. A deck keeps its tempo
                // across loads, so nothing else is sent.
                .ready => |track| {
                    if (state.asked[d] == track.request and state.holds[d] != track.request) {
                        state.holds[d] = track.request;
                        effects.add(.{ .deck = .{ .deck = lane.deck, .command = .{ .load = .{ .of = track.loaded, .frames = track.frames } } } });
                    }
                },
                // The lane holds nothing a deck can play: a deck that was sent a load is
                // told to let it go. Its reads of the lane are silence already.
                .empty, .loading => {
                    if (state.holds[d] != null) {
                        state.holds[d] = null;
                        effects.add(.{ .deck = .{ .deck = lane.deck, .command = .unload } });
                    }
                },
                // The drive left: the deck plays on what is resident. A load refused: the
                // deck is sent nothing, and why is the screen's to show.
                .gone, .refused => {},
            }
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

/// A deck's lane as the disk thread publishes it.
fn laneSaid(deck: board.Deck, said: disk.lane.Said) Input {
    return .{ .lane = .{ .deck = deck, .said = said } };
}

/// A track a lane holds, answering the request numbered `request`: the load numbered
/// `load` of the deck's lane, `frames` long.
fn trackOf(deck: board.Deck, request: u32, load: u24, frames: u32) disk.lane.Track {
    return .{ .request = request, .loaded = .{ .lane = disk.lane.of(deck, 0), .load = load }, .frames = frames, .name = .of("a track.wav") };
}

fn expectDisk(request: disk.Request, effects: Effects) !void {
    try testing.expectEqual(@as(usize, 1), effects.slice().len);
    try testing.expectEqual(Effect{ .disk = request }, effects.slice()[0]);
}

test "LOAD pressed asks the disk thread for a load into its deck's lane, each under the next number; let go, or found down after a gap, nothing" {
    var state: State = .{};
    try expectDisk(.{ .load = .{ .deck = .left, .request = 1 } }, step(&state, changed(.{ .load = .left }, 1)));
    try expectNothing(step(&state, changed(.{ .load = .left }, 0)));
    try expectDisk(.{ .load = .{ .deck = .right, .request = 2 } }, step(&state, changed(.{ .load = .right }, 1)));
    try expectNothing(step(&state, level(.{ .load = .right }, 1)));
    try testing.expectEqual([board.decks]?u32{ 1, 2 }, state.asked);
}

test "a lane that says ready with the number asked sends its deck the load, once, with the lane's handle and length" {
    var state: State = .{};
    _ = step(&state, changed(.{ .load = .left }, 1));
    // while the disk thread opens the file and fills its first pages, nothing is sent
    try expectNothing(step(&state, laneSaid(.left, .{ .loading = .{ .request = 1 } })));
    // ready: load 7 of the left deck's lane, 441,000 frames long
    const ready = trackOf(.left, 1, 7, 441_000);
    try expectCommand(.left, .{ .load = .{ .of = ready.loaded, .frames = 441_000 } }, step(&state, laneSaid(.left, .{ .ready = ready })));
    try testing.expectEqual(@as(?u32, 1), state.holds[0]);
    // the same state read again at the next tick, and the next, sends nothing more
    try expectNothing(step(&state, laneSaid(.left, .{ .ready = ready })));
    try expectNothing(step(&state, laneSaid(.left, .{ .ready = ready })));
    // and the right deck, which asked nothing, is sent nothing
    try testing.expectEqual(@as(?u32, null), state.holds[1]);
}

test "a lane that is ready for a load this function did not last ask sends nothing" {
    var state: State = .{};
    // a track was in the lane before LOAD was ever pressed here
    try expectNothing(step(&state, laneSaid(.left, .{ .ready = trackOf(.left, 9, 1, 1000) })));
    // LOAD pressed twice: the first load's answer arrives after the second was asked
    _ = step(&state, changed(.{ .load = .left }, 1));
    _ = step(&state, changed(.{ .load = .left }, 0));
    _ = step(&state, changed(.{ .load = .left }, 1));
    try expectNothing(step(&state, laneSaid(.left, .{ .ready = trackOf(.left, 1, 2, 1000) })));
    // the second's does send
    const second = trackOf(.left, 2, 3, 2000);
    try expectCommand(.left, .{ .load = .{ .of = second.loaded, .frames = 2000 } }, step(&state, laneSaid(.left, .{ .ready = second })));
}

test "a deck that was sent a load is told to let it go when its lane holds nothing to play, once" {
    var state: State = .{};
    _ = step(&state, changed(.{ .load = .right }, 1));
    _ = step(&state, laneSaid(.right, .{ .ready = trackOf(.right, 1, 4, 5000) }));
    // LOAD again: the lane lets its track go and is loading the next
    _ = step(&state, changed(.{ .load = .right }, 0));
    try expectDisk(.{ .load = .{ .deck = .right, .request = 2 } }, step(&state, changed(.{ .load = .right }, 1)));
    try expectCommand(.right, .unload, step(&state, laneSaid(.right, .{ .loading = .{ .request = 2 } })));
    try expectNothing(step(&state, laneSaid(.right, .{ .loading = .{ .request = 2 } })));
    // the next is ready and is sent; then the lane is empty and the deck lets that go too
    const next = trackOf(.right, 2, 5, 6000);
    try expectCommand(.right, .{ .load = .{ .of = next.loaded, .frames = 6000 } }, step(&state, laneSaid(.right, .{ .ready = next })));
    try expectCommand(.right, .unload, step(&state, laneSaid(.right, .empty)));
    try expectNothing(step(&state, laneSaid(.right, .empty)));
    // a deck that holds nothing is not told to let go of it
    try expectNothing(step(&state, laneSaid(.left, .empty)));
}

test "a drive that left and a load refused send a deck nothing" {
    var state: State = .{};
    _ = step(&state, changed(.{ .load = .left }, 1));
    const held = trackOf(.left, 1, 2, 3000);
    _ = step(&state, laneSaid(.left, .{ .ready = held }));
    // its drive is pulled: the deck plays on what is resident and is told nothing
    try expectNothing(step(&state, laneSaid(.left, .{ .gone = held })));
    try testing.expectEqual(@as(?u32, 1), state.holds[0]);
    // the right deck's load is refused: the file's rate is not one the loader takes
    _ = step(&state, changed(.{ .load = .right }, 1));
    try expectNothing(step(&state, laneSaid(.right, .{ .refused = .{ .request = 2, .why = .unsupported_rate } })));
    try testing.expectEqual(@as(?u32, null), state.holds[1]);
}

test "no input leaves more to be done than an input may" {
    // every input the function takes, on a state at its start and on one with the outputs up
    const inputs = [_]Input{
        level(.{ .tempo = .left }, 0),                           changed(.{ .tempo = .right }, 16383),
        changed(.{ .play = .left }, 1),                          level(.{ .play = .right }, 1),
        changed(.browse, 1),                                     .{ .decks = .{ .in_place = true, .since_start_ms = 1 << 40 } },
        .stopped,                                                changed(.{ .load = .left }, 1),
        laneSaid(.left, .{ .ready = trackOf(.left, 1, 1, 10) }), laneSaid(.left, .empty),
    };
    for (inputs) |first| {
        var state: State = .{};
        try testing.expect(step(&state, first).len <= Effects.max);
        for (inputs) |second| try testing.expect(step(&state, second).len <= Effects.max);
    }
}
