//! What every input means to the controls: one function, `step`, which is the only writer of
//! the controls' state (zlktr-core's review, R21) and says what is to be done as effects.
//! Pure: it reads no link, pushes no ring and makes no call. The controls thread feeds it
//! each input and carries out each effect, and nothing else decides what a control does.
//!
//! It is what is not the platter (spec/controls.md, "The controls thread's state"): SHIFT and
//! its cool-down, the brake, start and lift settings with the knob and the overlay, the TEMPO
//! slider's reading and TEMPO RESET's press, LOAD, the outputs and a drive's settings. The
//! jog, PLAY and the platter's state are the deck's, read from its own link (D44, D55); the
//! tempo and its lock are the deck's too (D51). What the deck is given goes two ways: events
//! on its ring (load, unload, TEMPO RESET), and levels in its published surface.
//!
//! A load is two steps with the disk thread between them. LOAD pressed asks the disk
//! thread for a load into that deck's lane, under a number of this function's; the lane's
//! state, when it says `ready` with that number, is what the deck is sent. A lane that
//! says `ready` for a number this function did not last ask is an older load's answer and
//! sends nothing.
const std = @import("std");
const board = @import("board");
const engine = @import("../engine/root.zig");
const control_map = @import("../links/control_map.zig");
const disk = @import("../disk/root.zig");
const tempo = @import("tempo.zig");
const surface = @import("surface.zig");
const settings = @import("settings.zig");
const touch = @import("../links/touch.zig");
const targets = @import("../scene/targets.zig");
const jog_display = @import("../links/jog_display.zig");

pub const State = struct {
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
    /// Each deck's controls: SHIFT, the jog's top as reported, the settings, the slider.
    surface: [board.decks]surface.Deck = @splat(.{}),
    /// A finger on the touch screen, as its last report said.
    touching: bool = false,
    /// Changes a hand has made to what is kept on a drive (brake, start, lift, the lock): a
    /// knob's turn that set a value, a preset, the lock touched. Not what a drive's file
    /// brought. While it is 0 nothing was changed since the start, and a drive's file is
    /// applied.
    changed: u32 = 0,
    /// What the jogs' displays show, one for the machine: a setting of the menu's, kept on a
    /// drive, SIMPLE by default (Colin, the jog display plan's JDQ2).
    jog_display: jog_display.Mode = .simple,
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
    /// The decks as the thread found them on its tick: whether every deck's stream is
    /// running and its last block was silent (its report's phase `running` and its step 0);
    /// each deck's jog top touched, as its report says; and how long it is since the
    /// kernel's start (the monotonic clock, the one a reply's time is on).
    decks: struct { ready: bool, touched: [board.decks]bool, since_start_ms: u64 },
    /// The touch screen: a finger at a pixel of the panel, or lifted, and when it was read
    /// (the monotonic clock).
    touch: struct { at: ?touch.Point, t_ns: u64 },
    /// The settings read from a drive's `deck.conf`, as the disk thread published them.
    preferences: disk.preferences.Preferences,
    /// The program is stopping and the decks have said they are done.
    stopped,
};

pub const Effect = union(enum) {
    /// Put this event on this deck's ring.
    deck: struct { deck: board.Deck, command: engine.Command },
    /// Publish this deck's surface, as `surfaceOf` makes it: its levels moved.
    surface: board.Deck,
    /// Ask this of the disk thread.
    disk: disk.Request,
    /// Bring the analogue outputs up, or take them down.
    outputs: Outputs,
};

/// What one input leaves to be done: one effect at most, but on a drive's settings, which
/// may move every deck's surface.
pub const Effects = struct {
    list: [max]Effect = undefined,
    len: u8 = 0,

    pub const max = board.decks;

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
        .control => |change| {
            const now_ms = change.t_ns / std.time.ns_per_ms;
            switch (change.control) {
                // A slider is where it stands: the tempo it asks goes to the deck, which
                // decides whether it moves the tempo (locked, or not yet caught: D50, D53).
                .tempo => |deck| {
                    const d = &state.surface[@backingInt(deck)];
                    if (d.slide(tempo.of(deck, change.value), change.level)) effects.add(.{ .surface = deck });
                },
                // LOAD pressed asks the disk thread for a load into the deck's lane, under
                // the next number. What is loaded is the disk thread's rule. Pressed again
                // before the first is ready, it asks again: the first's answer is then an
                // older number's, and is passed over. A key found down at a link's first
                // reply, or the first after a gap, is a level, not a press.
                .load => |deck| {
                    if (!change.level and change.value != 0) {
                        state.request +%= 1;
                        state.asked[@backingInt(deck)] = state.request;
                        effects.add(.{ .disk = .{ .load = .{ .deck = deck, .request = state.request } } });
                    }
                },
                // REBUILD: PLAY, the jog and its touch are the deck's, read from its own link
                // (spec/controls.md, "Who owns what"); their rows leave the control map with
                // the jog's reply table, and these cases with them.
                .browse, .play, .jog, .jog_touch => state.unruled +%= 1,
                // SHIFT: held, or let go into its cool-down, which is the knob's alone (D120).
                // The deck is given only whether it is down.
                .shift => |deck| {
                    const d = &state.surface[@backingInt(deck)];
                    const was = d.down();
                    d.shift = d.shiftTo(change.value != 0, now_ms);
                    d.settings.follow(d.knob(now_ms));
                    if (d.down() != was) effects.add(.{ .surface = deck });
                },
                // JOG MODE: read, and nothing while CDJ is paused (D111).
                .jog_mode => {},
                // TEMPO RESET pressed: the deck's rule (D51), sent with whether SHIFT is down,
                // not cooling (D53).
                .tempo_reset => |deck| {
                    if (!change.level and change.value != 0) {
                        const shift = state.surface[@backingInt(deck)].down();
                        effects.add(.{ .deck = .{ .deck = deck, .command = .{ .tempo_reset = .{ .shift = shift } } } });
                    }
                },
                // VINYL SPEED ADJUST: the brake, the start or the lift, whichever it sets now,
                // once it has caught the value; a turn past its dead band shows the overlay.
                .vinyl_speed => |deck| {
                    const d = &state.surface[@backingInt(deck)];
                    d.settings.follow(d.knob(now_ms));
                    if (d.settings.turned(change.value, change.level, change.t_ns)) {
                        state.changed +%= 1;
                        effects.add(.{ .surface = deck });
                    }
                },
            }
        },
        .lane => |lane| {
            const d = @backingInt(lane.deck);
            switch (lane.said) {
                // The track can be played: the deck is sent it, once, when it answers the
                // load this function last asked for that deck.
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
            // The outputs come up at the first tick the decks are ready, with no wait (D113).
            if (state.outputs == .down and decks.ready) {
                state.outputs = .up;
                effects.add(.{ .outputs = .up });
            }
            // What each knob sets, again: the jog's top held or let go (D117), and SHIFT's
            // cool-down ended. Neither moves a level the deck is given.
            for (&state.surface, decks.touched) |*d, touched| {
                d.touched = touched;
                d.settings.follow(d.knob(decks.since_start_ms));
            }
        },
        // A finger on a deck's block on its flank opens its overlay or keeps it up, at any
        // time, locked or not. On the overlay while it is whole it keeps it up, and put down
        // on a target it is that target's action: a preset sets brake and start, and the knob
        // catches up with it; the lock toggles, and unlocked the knob catches up. While locked
        // the lock is the only target; BEAT and the fractions are refused until a deck has a
        // beat grid. Anywhere else, or while the panel grows or shrinks, a touch is nothing to
        // the overlay.
        .touch => |t| {
            const down = t.at != null and !state.touching;
            state.touching = t.at != null;
            const at = t.at orelse return effects;
            for (&state.surface, std.enums.values(board.Deck)) |*d, deck| {
                const s = &d.settings;
                if (targets.opener(deck).holds(at.x, at.y)) {
                    s.shown(t.t_ns);
                    continue;
                }
                if (!s.overlay.whole(t.t_ns) or !targets.panel(deck).holds(at.x, at.y)) continue;
                s.shown(t.t_ns);
                if (!down) continue;
                const part = targets.hit(deck, at.x, at.y) orelse continue;
                if (s.locked and part != .lock) continue;
                const preset: settings.Preset = switch (part) {
                    .lock => {
                        s.toggleLock();
                        state.changed +%= 1;
                        continue;
                    },
                    .immediate => .immediate,
                    .turntable => .turntable,
                    .power => .power,
                    .beat, .eighth, .quarter, .half, .one => continue,
                    // the knob's rows: a touch does nothing to them, and `hit` gives none of them
                    .brake, .start, .lift => continue,
                };
                s.choose(preset);
                state.changed +%= 1;
                effects.add(.{ .surface = deck });
            }
        },
        // A drive's settings, applied only if no hand has changed anything since the start
        // (else what is held stands, and the disk thread writes it over the file): each
        // deck's times and lock, the knob catching up to them; the jogs' display. Not a
        // hand's change.
        .preferences => |read| {
            if (state.changed != 0) return effects;
            state.jog_display = read.jog_display;
            for (&state.surface, read.deck, std.enums.values(board.Deck)) |*d, kept, deck| {
                const was = d.published();
                d.settings.apply(kept);
                if (!std.meta.eql(was, d.published())) effects.add(.{ .surface = deck });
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

/// What a deck is given in its published surface.
pub fn surfaceOf(state: *const State, deck: board.Deck) engine.command.Surface {
    return state.surface[@backingInt(deck)].published();
}

/// What the controls hold of the settings kept on a drive, as the disk thread is given it.
pub fn preferences(state: *const State) disk.preferences.Preferences {
    var out: disk.preferences.Preferences = .{ .jog_display = state.jog_display };
    for (&out.deck, state.surface) |*kept, d| kept.* = d.settings.kept();
    return out;
}

const testing = std.testing;
const config = @import("../config.zig");

/// A control's change as the decoder tells it.
fn changed(control: control_map.Control, value: u16) Input {
    return .{ .control = .{ .control = control, .value = value, .t_ns = 0, .level = false } };
}

/// A control as it stands: a link's first reply, or the first after a gap.
fn level(control: control_map.Control, value: u16) Input {
    return .{ .control = .{ .control = control, .value = value, .t_ns = 0, .level = true } };
}

/// A control's change told at `ms` milliseconds of the monotonic clock.
fn changedAt(control: control_map.Control, value: u16, ms: u64) Input {
    return .{ .control = .{ .control = control, .value = value, .t_ns = ms * std.time.ns_per_ms, .level = false } };
}

/// The thread's tick at `ms`, the decks not yet running silent, with the jogs' tops as
/// `touched` says.
fn tickAt(ms: u64, touched: [board.decks]bool) Input {
    return .{ .decks = .{ .ready = false, .touched = touched, .since_start_ms = ms } };
}

/// A knob's change told at `ms` milliseconds.
fn knobAt(deck: board.Deck, value: u16, ms: u64) Input {
    return changedAt(.{ .vinyl_speed = deck }, value, ms);
}

fn expectNothing(effects: Effects) !void {
    try testing.expectEqual(@as(usize, 0), effects.slice().len);
}

fn expectCommand(deck: board.Deck, command: engine.Command, effects: Effects) !void {
    try testing.expectEqual(@as(usize, 1), effects.slice().len);
    try testing.expectEqual(Effect{ .deck = .{ .deck = deck, .command = command } }, effects.slice()[0]);
}

fn expectSurface(deck: board.Deck, effects: Effects) !void {
    try testing.expectEqual(@as(usize, 1), effects.slice().len);
    try testing.expectEqual(Effect{ .surface = deck }, effects.slice()[0]);
}

test "a TEMPO slider moved gives its deck the tempo its reading asks, and the other deck nothing" {
    var state: State = .{};
    // the left slider at its top stop: a tenth slower
    try expectSurface(.left, step(&state, changed(.{ .tempo = .left }, 16354)));
    try testing.expectEqual(engine.command.Slider{ .ppm = -100_000, .readings = 1 }, surfaceOf(&state, .left).slider.?);
    try testing.expectEqual(@as(?engine.command.Slider, null), surfaceOf(&state, .right).slider);
    // the right slider at its bottom stop: a tenth faster
    try expectSurface(.right, step(&state, changed(.{ .tempo = .right }, 15)));
    try testing.expectEqual(@as(i32, 100_000), surfaceOf(&state, .right).slider.?.ppm);
}

test "a slider at rest in its centre asks the track's own speed, once: its wandering there gives nothing more; a level is given again" {
    var state: State = .{};
    try expectSurface(.left, step(&state, level(.{ .tempo = .left }, 8130)));
    for ([_]u16{ 8131, 8128, 8140, 8100, 8130 }) |reading| try expectNothing(step(&state, changed(.{ .tempo = .left }, reading)));
    // the link's replies were lost and it answers again: the slider has not moved, and is
    // where it stands
    try expectSurface(.left, step(&state, level(.{ .tempo = .left }, 8130)));
    // out of the hold it is another tempo
    try expectSurface(.left, step(&state, changed(.{ .tempo = .left }, 8130 + 97)));
    try testing.expectEqual(engine.command.Slider{ .ppm = tempo.of(.left, 8130 + 97), .readings = 3 }, surfaceOf(&state, .left).slider.?);
}

test "PLAY, the jog and its touch are not the controls': counted as unruled, and nothing given" {
    var state: State = .{};
    try expectNothing(step(&state, changed(.{ .play = .left }, 1)));
    try expectNothing(step(&state, changed(.{ .jog = .left }, 9)));
    try expectNothing(step(&state, changed(.{ .jog_touch = .right }, 1)));
    try expectNothing(step(&state, changed(.browse, 0x8001)));
    try testing.expectEqual(@as(u32, 4), state.unruled);
}

test "JOG MODE pressed changes nothing: CDJ is paused" {
    var state: State = .{};
    try expectNothing(step(&state, changed(.{ .jog_mode = .left }, 1)));
    try expectNothing(step(&state, changed(.{ .jog_mode = .left }, 0)));
    try testing.expectEqual(State{}, state);
}

test "TEMPO RESET is sent with SHIFT down, and without in SHIFT's cool-down; a press found down after a gap is nothing; let go is nothing" {
    var state: State = .{};
    try expectCommand(.left, .{ .tempo_reset = .{ .shift = false } }, step(&state, changedAt(.{ .tempo_reset = .left }, 1, 10)));
    try expectNothing(step(&state, changedAt(.{ .tempo_reset = .left }, 0, 20)));
    // SHIFT held: SHIFT given the deck, and TEMPO RESET carries it
    try expectSurface(.left, step(&state, changedAt(.{ .shift = .left }, 1, 30)));
    try expectCommand(.left, .{ .tempo_reset = .{ .shift = true } }, step(&state, changedAt(.{ .tempo_reset = .left }, 1, 40)));
    _ = step(&state, changedAt(.{ .tempo_reset = .left }, 0, 50));
    // SHIFT let go: within its cool-down TEMPO RESET is not shifted (D53)
    try expectSurface(.left, step(&state, changedAt(.{ .shift = .left }, 0, 60)));
    try expectCommand(.left, .{ .tempo_reset = .{ .shift = false } }, step(&state, changedAt(.{ .tempo_reset = .left }, 1, 70)));
    // found down after a gap: no press; let go and pressed, one
    try expectNothing(step(&state, level(.{ .tempo_reset = .right }, 1)));
    try expectNothing(step(&state, changed(.{ .tempo_reset = .right }, 0)));
    try expectCommand(.right, .{ .tempo_reset = .{ .shift = false } }, step(&state, changed(.{ .tempo_reset = .right }, 1)));
}

test "SHIFT is given the deck down at once and up at once: its cool-down is the knob's alone" {
    var state: State = .{};
    try expectSurface(.right, step(&state, changedAt(.{ .shift = .right }, 1, 100)));
    try testing.expect(surfaceOf(&state, .right).shift);
    try expectSurface(.right, step(&state, changedAt(.{ .shift = .right }, 0, 200)));
    try testing.expect(!surfaceOf(&state, .right).shift);
    // up told again as a level: nothing
    try expectNothing(step(&state, level(.{ .shift = .right }, 0)));
    // nor the tick that ends the cool-down
    try expectNothing(step(&state, tickAt(200 + config.control.shift_cool_down_ms, @splat(false))));
}

test "a control with no rule changes nothing and is counted" {
    var state: State = .{};
    try expectNothing(step(&state, changed(.browse, 0x8001)));
    try expectNothing(step(&state, level(.browse, 0x8000)));
    try testing.expectEqual(State{ .unruled = 2 }, state);
}

test "the outputs are brought up once: at the first tick the decks are running and silent, however soon after the kernel's start" {
    var state: State = .{};
    try expectNothing(step(&state, .{ .decks = .{ .ready = false, .touched = @splat(false), .since_start_ms = 60_000 } }));
    try testing.expectEqual(Outputs.down, state.outputs);
    const up = step(&state, .{ .decks = .{ .ready = true, .touched = @splat(false), .since_start_ms = 1 } });
    try testing.expectEqual(@as(usize, 1), up.slice().len);
    try testing.expectEqual(Effect{ .outputs = .up }, up.slice()[0]);
    try expectNothing(step(&state, .{ .decks = .{ .ready = true, .touched = @splat(false), .since_start_ms = 11 } }));
    try expectNothing(step(&state, .{ .decks = .{ .ready = false, .touched = @splat(false), .since_start_ms = 21 } }));
    try testing.expectEqual(Outputs.up, state.outputs);
}

test "at a stop the outputs are taken down if they were up, once" {
    var state: State = .{};
    try expectNothing(step(&state, .stopped));
    _ = step(&state, .{ .decks = .{ .ready = true, .touched = @splat(false), .since_start_ms = 20_000 } });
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
    try expectNothing(step(&state, laneSaid(.left, .{ .loading = .{ .request = 1 } })));
    const ready = trackOf(.left, 1, 7, 441_000);
    try expectCommand(.left, .{ .load = .{ .of = ready.loaded, .frames = 441_000 } }, step(&state, laneSaid(.left, .{ .ready = ready })));
    try testing.expectEqual(@as(?u32, 1), state.holds[0]);
    try expectNothing(step(&state, laneSaid(.left, .{ .ready = ready })));
    try expectNothing(step(&state, laneSaid(.left, .{ .ready = ready })));
    try testing.expectEqual(@as(?u32, null), state.holds[1]);
}

test "a lane that is ready for a load this function did not last ask sends nothing" {
    var state: State = .{};
    try expectNothing(step(&state, laneSaid(.left, .{ .ready = trackOf(.left, 9, 1, 1000) })));
    _ = step(&state, changed(.{ .load = .left }, 1));
    _ = step(&state, changed(.{ .load = .left }, 0));
    _ = step(&state, changed(.{ .load = .left }, 1));
    try expectNothing(step(&state, laneSaid(.left, .{ .ready = trackOf(.left, 1, 2, 1000) })));
    const second = trackOf(.left, 2, 3, 2000);
    try expectCommand(.left, .{ .load = .{ .of = second.loaded, .frames = 2000 } }, step(&state, laneSaid(.left, .{ .ready = second })));
}

test "a deck that was sent a load is told to let it go when its lane holds nothing to play, once" {
    var state: State = .{};
    _ = step(&state, changed(.{ .load = .right }, 1));
    _ = step(&state, laneSaid(.right, .{ .ready = trackOf(.right, 1, 4, 5000) }));
    _ = step(&state, changed(.{ .load = .right }, 0));
    try expectDisk(.{ .load = .{ .deck = .right, .request = 2 } }, step(&state, changed(.{ .load = .right }, 1)));
    try expectCommand(.right, .unload, step(&state, laneSaid(.right, .{ .loading = .{ .request = 2 } })));
    try expectNothing(step(&state, laneSaid(.right, .{ .loading = .{ .request = 2 } })));
    const next = trackOf(.right, 2, 5, 6000);
    try expectCommand(.right, .{ .load = .{ .of = next.loaded, .frames = 6000 } }, step(&state, laneSaid(.right, .{ .ready = next })));
    try expectCommand(.right, .unload, step(&state, laneSaid(.right, .empty)));
    try expectNothing(step(&state, laneSaid(.right, .empty)));
    try expectNothing(step(&state, laneSaid(.left, .empty)));
}

test "a drive that left and a load refused send a deck nothing" {
    var state: State = .{};
    _ = step(&state, changed(.{ .load = .left }, 1));
    const held = trackOf(.left, 1, 2, 3000);
    _ = step(&state, laneSaid(.left, .{ .ready = held }));
    try expectNothing(step(&state, laneSaid(.left, .{ .gone = held })));
    try testing.expectEqual(@as(?u32, 1), state.holds[0]);
    _ = step(&state, changed(.{ .load = .right }, 1));
    try expectNothing(step(&state, laneSaid(.right, .{ .refused = .{ .request = 2, .why = .unsupported_rate } })));
    try testing.expectEqual(@as(?u32, null), state.holds[1]);
}

/// A finger at the middle of a deck's part of its overlay, at `ns`.
fn touchOn(deck: board.Deck, part: targets.Part, ns: u64) Input {
    const b = targets.box(deck, part);
    return .{ .touch = .{ .at = .{ .x = b.x + @as(i32, b.w / 2), .y = b.y + @as(i32, b.h / 2) }, .t_ns = ns } };
}

fn touchAt(x: i32, y: i32, ns: u64) Input {
    return .{ .touch = .{ .at = .{ .x = x, .y = y }, .t_ns = ns } };
}

fn lifted(ns: u64) Input {
    return .{ .touch = .{ .at = null, .t_ns = ns } };
}

/// The knob's reading that sets `ms` or more, the least.
fn readingOf(ms: u16) u16 {
    var r: u16 = 0;
    while (settings.knobMs(r) < ms) r += 1;
    return r;
}

test "VINYL SPEED ADJUST sets the brake, given the deck; with SHIFT held or in its cool-down the start; with the jog's top held the lift; each once caught up" {
    var state: State = .{};
    // power-on: the knob on the brake's 0, a level: caught, nothing given
    try expectNothing(step(&state, level(.{ .vinyl_speed = .left }, 0)));
    try testing.expect(state.surface[0].settings.caught);
    try expectSurface(.left, step(&state, knobAt(.left, 200, 1_000)));
    const brake = settings.knobMs(200);
    try testing.expectEqual(brake, surfaceOf(&state, .left).brake_ms);
    // SHIFT held: the start, at 0, which the knob at 200 must come back to
    _ = step(&state, changedAt(.{ .shift = .left }, 1, 1_100));
    try expectNothing(step(&state, knobAt(.left, 300, 1_200)));
    // on the start's 0: caught, and nothing moved
    try expectNothing(step(&state, knobAt(.left, 0, 1_300)));
    try testing.expect(state.surface[0].settings.caught);
    try expectSurface(.left, step(&state, knobAt(.left, 100, 1_400)));
    try testing.expectEqual(settings.knobMs(100), surfaceOf(&state, .left).start_ms);
    try testing.expectEqual(brake, surfaceOf(&state, .left).brake_ms);
    // SHIFT let go: still the start through its cool-down
    _ = step(&state, changedAt(.{ .shift = .left }, 0, 1_500));
    try expectSurface(.left, step(&state, knobAt(.left, 120, 1_600)));
    try testing.expectEqual(settings.knobMs(120), surfaceOf(&state, .left).start_ms);
    // the cool-down over at the tick: the brake again, which the knob must reach
    _ = step(&state, tickAt(1_500 + config.control.shift_cool_down_ms, @splat(false)));
    try expectNothing(step(&state, knobAt(.left, 150, 2_100)));
    try expectSurface(.left, step(&state, knobAt(.left, 220, 2_200)));
    try testing.expectEqual(settings.knobMs(220), surfaceOf(&state, .left).brake_ms);
    // the jog's top held, as the deck reports it: the lift, caught when the knob reaches it
    _ = step(&state, tickAt(2_300, .{ true, false }));
    const lift = readingOf(config.control.lift_default_ms);
    try expectNothing(step(&state, knobAt(.left, lift + 20, 2_400)));
    try expectSurface(.left, step(&state, knobAt(.left, lift - 10, 2_500)));
    try testing.expectEqual(settings.knobMs(lift - 10), surfaceOf(&state, .left).lift_ms);
    try testing.expectEqual(settings.knobMs(220), surfaceOf(&state, .left).brake_ms);
    // let go: the brake again, not caught
    _ = step(&state, tickAt(2_600, @splat(false)));
    try testing.expectEqual(settings.Knob.brake, state.surface[0].settings.sets);
    try testing.expect(!state.surface[0].settings.caught);
}

test "a knob's wobble within its dead band is nothing: no value moves and the overlay is not kept up" {
    var state: State = .{};
    _ = step(&state, level(.{ .vinyl_speed = .right }, 0));
    try expectSurface(.right, step(&state, knobAt(.right, 400, 5_000)));
    const overlay = state.surface[1].settings.overlay;
    for ([_]u16{ 401, 399, 400 + config.control.knob_dead_band, 400 - config.control.knob_dead_band }) |r| {
        try expectNothing(step(&state, knobAt(.right, r, 6_000)));
    }
    try testing.expectEqual(overlay, state.surface[1].settings.overlay);
    try testing.expectEqual(@as(u32, 1), state.changed);
}

test "a turn of VINYL SPEED ADJUST shows its deck's overlay; the knob's first reading, a level, does not" {
    var state: State = .{};
    _ = step(&state, level(.{ .vinyl_speed = .left }, 300));
    try testing.expectEqual(targets.Times{}, state.surface[0].settings.overlay);
    const t: u64 = 5 * std.time.ns_per_s;
    _ = step(&state, .{ .control = .{ .control = .{ .vinyl_speed = .left }, .value = 310, .t_ns = t, .level = false } });
    try testing.expectEqual(targets.Times{ .shown_ns = t, .adjusted_ns = t }, state.surface[0].settings.overlay);
    _ = step(&state, .{ .control = .{ .control = .{ .vinyl_speed = .left }, .value = 320, .t_ns = t + 1_000, .level = false } });
    try testing.expectEqual(targets.Times{ .shown_ns = t, .adjusted_ns = t + 1_000 }, state.surface[0].settings.overlay);
    try testing.expectEqual(targets.Times{}, state.surface[1].settings.overlay);
}

test "the overlay's lock: touched on the whole panel it locks; the knob then sets and gives nothing but still shows the panel; unlocked, the knob catches up" {
    var state: State = .{};
    const t: u64 = 5 * std.time.ns_per_s;
    _ = step(&state, level(.{ .vinyl_speed = .left }, 0));
    _ = step(&state, .{ .control = .{ .control = .{ .vinyl_speed = .left }, .value = 20, .t_ns = t, .level = false } });
    const whole = t + targets.pop_ns;
    try expectNothing(step(&state, touchOn(.left, .lock, whole - 1)));
    _ = step(&state, lifted(whole - 1));
    try testing.expect(!state.surface[0].settings.locked);
    try expectNothing(step(&state, touchOn(.left, .lock, whole)));
    try testing.expect(state.surface[0].settings.locked);
    try expectNothing(step(&state, touchOn(.left, .lock, whole + 10)));
    try testing.expect(state.surface[0].settings.locked);
    try testing.expectEqual(whole + 10, state.surface[0].settings.overlay.adjusted_ns);
    _ = step(&state, lifted(whole + 20));
    const held = surfaceOf(&state, .left);
    try expectNothing(step(&state, touchOn(.left, .power, whole + 25)));
    _ = step(&state, lifted(whole + 25));
    try expectNothing(step(&state, .{ .control = .{ .control = .{ .vinyl_speed = .left }, .value = config.control.vinyl_top, .t_ns = whole + 30, .level = false } }));
    try testing.expectEqual(held, surfaceOf(&state, .left));
    try testing.expectEqual(whole + 30, state.surface[0].settings.overlay.adjusted_ns);
    // unlocked: the knob stands at the top and the brake low, so it catches up first
    _ = step(&state, touchOn(.left, .lock, whole + 40));
    _ = step(&state, lifted(whole + 50));
    try testing.expect(!state.surface[0].settings.locked);
    try testing.expect(!state.surface[0].settings.caught);
    try expectNothing(step(&state, .{ .control = .{ .control = .{ .vinyl_speed = .left }, .value = 900, .t_ns = whole + 60, .level = false } }));
    try expectSurface(.left, step(&state, .{ .control = .{ .control = .{ .vinyl_speed = .left }, .value = 0, .t_ns = whole + 70, .level = false } }));
    try testing.expectEqual(@as(u16, 0), surfaceOf(&state, .left).brake_ms);
}

test "a time preset touched sets brake and start and is given the deck; the knob catches up with it" {
    var state: State = .{};
    const t: u64 = 5 * std.time.ns_per_s;
    _ = step(&state, level(.{ .vinyl_speed = .right }, 0));
    _ = step(&state, .{ .control = .{ .control = .{ .vinyl_speed = .right }, .value = 20, .t_ns = t, .level = false } });
    const whole = t + targets.pop_ns;
    try expectSurface(.right, step(&state, touchOn(.right, .turntable, whole)));
    _ = step(&state, lifted(whole));
    try testing.expectEqual(@as(u16, 700), surfaceOf(&state, .right).brake_ms);
    try testing.expectEqual(@as(u16, 700), surfaceOf(&state, .right).start_ms);
    try testing.expect(!state.surface[1].settings.caught);
    try expectNothing(step(&state, .{ .control = .{ .control = .{ .vinyl_speed = .right }, .value = 140, .t_ns = whole + 1, .level = false } }));
    try expectSurface(.right, step(&state, .{ .control = .{ .control = .{ .vinyl_speed = .right }, .value = 150, .t_ns = whole + 2, .level = false } }));
    try testing.expectEqual(settings.knobMs(150), surfaceOf(&state, .right).brake_ms);
    try expectSurface(.right, step(&state, touchOn(.right, .power, whole + 3)));
    _ = step(&state, lifted(whole + 3));
    try testing.expect(settings.Preset.power.holds(state.surface[1].settings));
}

test "BEAT and the fractions are refused with no beat grid; a touch off the panel, on the other deck's, or after the panel has begun to go is nothing to it" {
    var state: State = .{};
    const t: u64 = 5 * std.time.ns_per_s;
    _ = step(&state, level(.{ .vinyl_speed = .right }, 0));
    _ = step(&state, .{ .control = .{ .control = .{ .vinyl_speed = .right }, .value = 20, .t_ns = t, .level = false } });
    const whole = t + targets.pop_ns;
    for ([_]targets.Part{ .beat, .eighth, .quarter, .half, .one }) |part| {
        try expectNothing(step(&state, touchOn(.right, part, whole)));
        _ = step(&state, lifted(whole));
    }
    try testing.expect(!state.surface[1].settings.beat);
    try testing.expectEqual(whole, state.surface[1].settings.overlay.adjusted_ns);
    _ = step(&state, touchAt(400, 470, whole + 5));
    _ = step(&state, lifted(whole + 5));
    try testing.expectEqual(whole, state.surface[1].settings.overlay.adjusted_ns);
    _ = step(&state, touchOn(.left, .lock, whole + 6));
    _ = step(&state, lifted(whole + 6));
    try testing.expect(!state.surface[0].settings.locked);
    try testing.expectEqual(targets.Times{}, state.surface[0].settings.overlay);
    _ = step(&state, touchOn(.right, .lock, whole + targets.hide_ns + 1));
    try testing.expect(!state.surface[1].settings.locked);
}

test "a touch on a deck's block on its flank opens its overlay at any time, locked or not, and does nothing else" {
    var state: State = .{};
    const opener = targets.opener(.left);
    const t: u64 = 5 * std.time.ns_per_s;
    try expectNothing(step(&state, touchAt(opener.x + 1, opener.y + 1, t)));
    _ = step(&state, lifted(t));
    try testing.expectEqual(targets.Times{ .shown_ns = t, .adjusted_ns = t }, state.surface[0].settings.overlay);
    try testing.expectEqual(targets.Times{}, state.surface[1].settings.overlay);
    _ = step(&state, touchOn(.left, .lock, t + targets.pop_ns));
    _ = step(&state, lifted(t + targets.pop_ns));
    try testing.expect(state.surface[0].settings.locked);
    const later = t + 60 * std.time.ns_per_s;
    _ = step(&state, touchAt(opener.x + 1, opener.y + 1, later));
    try testing.expectEqual(targets.Times{ .shown_ns = later, .adjusted_ns = later }, state.surface[0].settings.overlay);
    try testing.expect(state.surface[0].settings.locked);
}

test "the knob's place at power-on sets nothing: the held value stands, and the knob catches up to it" {
    var state: State = .{};
    try expectNothing(step(&state, level(.{ .vinyl_speed = .left }, 511)));
    try testing.expectEqual(@as(u16, 0), surfaceOf(&state, .left).brake_ms);
    try testing.expect(!state.surface[0].settings.caught);
    // turned down through 0: caught at once, and the brake set where it stands
    try expectNothing(step(&state, knobAt(.left, 0, 5_000)));
    try expectSurface(.left, step(&state, knobAt(.left, 100, 6_000)));
    try testing.expectEqual(settings.knobMs(100), surfaceOf(&state, .left).brake_ms);
}

test "a hand's change is counted: a knob's turn that sets a value, a preset, the lock; not a turn that sets nothing" {
    var state: State = .{};
    _ = step(&state, level(.{ .vinyl_speed = .right }, 0));
    try testing.expectEqual(@as(u32, 0), state.changed);
    const t: u64 = 5 * std.time.ns_per_s;
    _ = step(&state, .{ .control = .{ .control = .{ .vinyl_speed = .right }, .value = 100, .t_ns = t, .level = false } });
    try testing.expectEqual(@as(u32, 1), state.changed);
    const whole = t + targets.pop_ns;
    _ = step(&state, touchOn(.right, .lock, whole));
    _ = step(&state, lifted(whole));
    try testing.expectEqual(@as(u32, 2), state.changed);
    _ = step(&state, .{ .control = .{ .control = .{ .vinyl_speed = .right }, .value = 300, .t_ns = whole + 1, .level = false } });
    try testing.expectEqual(@as(u32, 2), state.changed);
    _ = step(&state, touchOn(.right, .lock, whole + 2));
    _ = step(&state, lifted(whole + 2));
    _ = step(&state, touchOn(.right, .power, whole + 3));
    _ = step(&state, lifted(whole + 3));
    try testing.expectEqual(@as(u32, 4), state.changed);
    try testing.expectEqual(disk.preferences.Preferences.Deck{ .brake_ms = 4_000, .start_ms = 2_000, .locked = false }, preferences(&state).deck[1]);
}

test "a drive's settings are applied while no hand has changed anything: each deck's times given, its lock set, the knob to catch up; after a hand's change, not" {
    var state: State = .{};
    _ = step(&state, level(.{ .vinyl_speed = .left }, 0));
    var read: disk.preferences.Preferences = .{};
    read.deck[0] = .{ .brake_ms = 1_000, .start_ms = 500, .lift_ms = 300, .locked = true };
    read.deck[1] = .{};
    read.jog_display = .artwork;
    // the right deck's are its own already: only the left is given
    try expectSurface(.left, step(&state, .{ .preferences = read }));
    try testing.expectEqual(engine.command.Surface{ .brake_ms = 1_000, .start_ms = 500, .lift_ms = 300 }, surfaceOf(&state, .left));
    try testing.expect(state.surface[0].settings.locked);
    try testing.expect(!state.surface[0].settings.caught);
    try testing.expectEqual(@as(u32, 0), state.changed);
    try testing.expectEqual(jog_display.Mode.artwork, state.jog_display);
    try testing.expectEqual(read, preferences(&state));
    // a hand's change on the right deck; then another drive's file: not applied to either
    _ = step(&state, level(.{ .vinyl_speed = .right }, 0));
    _ = step(&state, knobAt(.right, 100, 5_000));
    try testing.expectEqual(@as(u32, 1), state.changed);
    read.deck[0].brake_ms = 3_000;
    read.jog_display = .info;
    try expectNothing(step(&state, .{ .preferences = read }));
    try testing.expectEqual(@as(u16, 1_000), surfaceOf(&state, .left).brake_ms);
    try testing.expectEqual(jog_display.Mode.artwork, state.jog_display);
}

test "the most an input does: a drive's settings moving both decks' surfaces" {
    var state: State = .{};
    var read: disk.preferences.Preferences = .{};
    read.deck[0].brake_ms = 700;
    read.deck[1].start_ms = 700;
    const effects = step(&state, .{ .preferences = read });
    try testing.expectEqual(@as(usize, Effects.max), effects.slice().len);
    try testing.expectEqual(Effect{ .surface = .left }, effects.slice()[0]);
    try testing.expectEqual(Effect{ .surface = .right }, effects.slice()[1]);
}

test "no input leaves more to be done than an input may" {
    var read: disk.preferences.Preferences = .{};
    read.deck[0].brake_ms = 700;
    read.deck[1].lift_ms = 700;
    const inputs = [_]Input{
        level(.{ .tempo = .left }, 0),                           changed(.{ .tempo = .right }, 16383),
        changed(.{ .play = .left }, 1),                          level(.{ .jog = .right }, 1),
        changed(.browse, 1),                                     .{ .decks = .{ .ready = true, .touched = .{ true, false }, .since_start_ms = 1 << 40 } },
        .stopped,                                                changed(.{ .load = .left }, 1),
        laneSaid(.left, .{ .ready = trackOf(.left, 1, 1, 10) }), laneSaid(.left, .empty),
        changed(.{ .shift = .left }, 1),                         changedAt(.{ .shift = .right }, 0, 1),
        changed(.{ .jog_touch = .left }, 1),                     changed(.{ .jog_mode = .right }, 1),
        changed(.{ .tempo_reset = .left }, 1),                   changed(.{ .vinyl_speed = .right }, 700),
        tickAt(1 << 40, @splat(true)),                           touchOn(.left, .lock, 1 << 40),
        lifted(1 << 40),                                         .{ .preferences = read },
    };
    for (inputs) |first| {
        var state: State = .{};
        try testing.expect(step(&state, first).len <= Effects.max);
        for (inputs) |second| try testing.expect(step(&state, second).len <= Effects.max);
    }
}
