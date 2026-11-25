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
const jog = @import("jog.zig");
const brakes = @import("brakes.zig");
const touch = @import("../links/touch.zig");
const targets = @import("../scene/targets.zig");
const jog_display = @import("../links/jog_display.zig");
const net = @import("../net/root.zig");

pub const State = struct {
    /// Each deck's tempo: its slider's share and the jog's, which CDJ mode's turns add and
    /// TEMPO RESET clears. Its level is what a deck is sent, and sent again when a tempo
    /// found no room in its ring.
    tempo: [board.decks]tempo.Tempo = @splat(.{}),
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
    /// Each deck's surface around its jog: its mode, SHIFT, the touch, the jog last sent,
    /// the brake and start.
    surface: [board.decks]jog.Surface = @splat(.{}),
    /// A finger on the touch screen, as its last report said.
    touching: bool = false,
    /// Changes a hand has made to what is kept on a drive (brake, start, the lock): a knob's
    /// turn, a preset, the lock touched. Not a level, not what a drive's file brought. While
    /// it is 0 nothing was changed since the start, and a drive's file is applied.
    changed: u32 = 0,
    /// What the jogs' displays show, one for the machine: a setting of the menu's, kept on a
    /// drive, SIMPLE by default (Colin, the jog display plan's JDQ2).
    jog_display: jog_display.Mode = .simple,
    menu: ?targets.Menu = null,
    last_tab: targets.Tab = .info,
    browser: ?targets.Browser = null,
    listing: disk.browser.View = .{},
    browse_count: ?u16 = null,
    pairing: ?net.pairing.Pairing = null,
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
    /// running and its last block was silent (its report's phase `running` and its step 0),
    /// and how long it is since the kernel's start (the monotonic clock, the one a reply's
    /// time is on).
    decks: struct { ready: bool, since_start_ms: u64 },
    /// The touch screen: a finger at a pixel of the panel, or lifted, and when it was read
    /// (the monotonic clock).
    touch: struct { at: ?touch.Point, t_ns: u64 },
    /// The settings read from a drive's `deck.conf`, as the disk thread published them.
    preferences: disk.preferences.Preferences,
    /// The file list, as published by the disk thread; the page generation scopes selection.
    listing: *const disk.browser.View,
    /// The network thread's current pairing dialog, null when not serving.
    pairing: ?net.pairing.Pairing,
    /// A navigation request found the disk ring full; keep the last page usable.
    browse_refused,
    /// The program is stopping and the decks have said they are done.
    stopped,
};

pub const Effect = union(enum) {
    /// Send this deck this command.
    deck: struct { deck: board.Deck, command: engine.Command },
    /// Ask this of the disk thread.
    disk: disk.Request,
    net: net.Request,
    /// Bring the analogue outputs up, or take them down.
    outputs: Outputs,
};

/// What one input leaves to be done: one effect at most, but on a tick, which may bring the
/// outputs up and end each deck's scrub.
pub const Effects = struct {
    list: [max]Effect = undefined,
    len: u8 = 0,

    pub const max = 1 + board.decks;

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
            // A slider is where it stands. Unlocked and caught up, it writes the tempo,
            // which is sent when the slider is a level (the link's first reply, or the first
            // after replies were lost) and when it is not the tempo last given: a slider's
            // readings wander at rest, and most of that wandering is the same tempo.
            .tempo => |deck| {
                const t = &state.tempo[@backingInt(deck)];
                const was = t.value;
                t.slide(tempo.of(deck, change.value));
                sendTempo(t, was, &effects, deck, change.level and !t.locked and t.caught);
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
                    var choice: ?disk.browser.Selection = null;
                    if (state.browser) |b| {
                        choice = selection(state, b) orelse return effects;
                        if (state.listing.rows[b.selected].directory) return effects;
                    }
                    state.request +%= 1;
                    state.asked[@backingInt(deck)] = state.request;
                    effects.add(.{ .disk = .{ .load = .{ .deck = deck, .request = state.request, .choice = choice } } });
                }
            },
            .menu => if (!change.level and change.value != 0) {
                if (state.browser != null) {
                    state.browser = null;
                    state.menu = .{ .tab = state.last_tab };
                } else state.menu = if (state.menu == null) .{ .tab = state.last_tab } else null;
            },
            .browse_push => if (!change.level and change.value != 0) {
                enter(state, &effects);
            },
            .browse_open => if (!change.level and change.value != 0) {
                state.menu = null;
                if (state.browser != null) state.browser = null else openBrowser(state);
            },
            .browse => {
                const last = state.browse_count;
                state.browse_count = change.value;
                if (change.level or last == null) return effects;
                const delta: i16 = @bitCast(change.value -% last.?);
                if (state.browser) |*b| {
                    if (selection(state, b.*) == null) return effects;
                    b.selected = @intCast(std.math.clamp(@as(i32, b.selected) + delta, 0, state.listing.count -| 1));
                    if (b.selected < b.scroll) b.scroll = b.selected;
                    if (b.selected >= b.scroll + targets.browser_rows_fit) b.scroll = b.selected - targets.browser_rows_fit + 1;
                } else if (state.menu) |*m| {
                    m.scroll = @intCast(std.math.clamp(@as(i32, m.scroll) + delta, 0, targets.scrollMost(m.tab)));
                }
            },
            // The platter moved: the deck is sent its count and what the movement means.
            // As a level (the link's first reply, or the first after a gap) it is not a
            // movement seen: it means what a still jog means, so the deck notes the count.
            // In CDJ mode with the top touched the counts turned go into the deck's tempo at
            // once, clockwise faster, the tempo locked, and the deck only notes the count.
            .jog => |deck| {
                const d = @backingInt(deck);
                const surface = &state.surface[d];
                const now_ms = change.t_ns / std.time.ns_per_ms;
                if (!change.level and surface.adjusting(now_ms)) if (surface.sent) |last| {
                    const t = &state.tempo[d];
                    if (!t.locked) t.take();
                    const was = t.value;
                    t.turn(@as(i16, @bitCast(change.value -% last.count)));
                    sendTempo(t, was, &effects, deck, false);
                };
                sendJog(surface, &effects, deck, change.value, if (change.level) surface.still(now_ms) else surface.turned(now_ms));
            },
            // The top touched or let go: what the still jog means now, sent if it changed
            // (a hold begun or ended), and always as a level.
            // In CDJ mode a hand on the top locks the tempo (Colin: "tempo lock should engage
            // when a hand touches the top"); letting go leaves it locked.
            .jog_touch => |deck| {
                const surface = &state.surface[@backingInt(deck)];
                surface.touched = change.value != 0;
                if (surface.touched and surface.mode == .cdj) state.tempo[@backingInt(deck)].take();
                restate(surface, &effects, deck, change.t_ns / std.time.ns_per_ms, change.level);
            },
            // SHIFT: held, or let go into its cool-down. A scrub it leaves ends at the tick
            // after the cool-down, or at the platter's next movement. Held, the knob sets the
            // start, which it has to catch up with.
            .shift => |deck| {
                const surface = &state.surface[@backingInt(deck)];
                const now_ms = change.t_ns / std.time.ns_per_ms;
                surface.shift = surface.shiftTo(change.value != 0, now_ms);
                following(surface, now_ms);
            },
            // JOG MODE pressed toggles the mode; a hand on the top then means the other. The
            // mode means nothing to a jog nobody holds.
            .jog_mode => |deck| {
                if (!change.level and change.value != 0) {
                    const surface = &state.surface[@backingInt(deck)];
                    surface.mode = switch (surface.mode) {
                        .vinyl => .cdj,
                        .cdj => .vinyl,
                    };
                    if (surface.touched and surface.mode == .cdj) state.tempo[@backingInt(deck)].take();
                    if (surface.touched) restate(surface, &effects, deck, change.t_ns / std.time.ns_per_ms, false);
                }
            },
            // TEMPO RESET pressed: the tempo lock's toggle. Locked, it unlocks; with SHIFT
            // held (not its cool-down, which is the knobs' and the jog's: Colin, LQ5) it
            // locks; else it sets the tempo to 0.
            .tempo_reset => |deck| {
                if (!change.level and change.value != 0) {
                    const t = &state.tempo[@backingInt(deck)];
                    const was = t.value;
                    t.reset(state.surface[@backingInt(deck)].shift == .down);
                    sendTempo(t, was, &effects, deck, false);
                }
            },
            // VINYL SPEED ADJUST sets the brake; with SHIFT held, or in its cool-down, the
            // start. The knob is where it stands, so once what it sets has changed under it
            // (SHIFT, an unlock, a preset) it moves nothing until it reaches that value, then
            // follows it (Colin: "cool down, and then catch up"). A turn shows the overlay,
            // locked or not ("yes still display, just dark"); the link's first reply is not a
            // turn. Locked, the knob sets nothing and sends nothing.
            .vinyl_speed => |deck| {
                const surface = &state.surface[@backingInt(deck)];
                const b = &surface.brakes;
                if (!change.level) b.overlay = b.overlay.adjust(change.t_ns);
                following(surface, change.t_ns / std.time.ns_per_ms);
                const was = b.knob_ms;
                const at = brakes.vinylMs(change.value);
                b.knob_ms = at;
                if (!b.locked) {
                    if (!b.caught) b.caught = b.reaches(b.sets, was, at);
                    if (b.caught) {
                        var vinyl = b.vinyl;
                        switch (b.sets) {
                            .brake => vinyl.brake_ms = at,
                            .start => vinyl.start_ms = at,
                        }
                        const moved = !std.meta.eql(vinyl, b.vinyl);
                        if (change.level or moved) effects.add(.{ .deck = .{ .deck = deck, .command = .{ .vinyl = vinyl } } });
                        if (moved and !change.level) state.changed +%= 1;
                        b.vinyl = vinyl;
                    }
                }
            },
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
            // The outputs come up at the first tick the decks are ready, with no wait (D113).
            if (state.outputs == .down and decks.ready) {
                state.outputs = .up;
                effects.add(.{ .outputs = .up });
            }
            // A scrub whose SHIFT has cooled down ends with the jog still: the record held
            // again if the top is touched, else nobody on it.
            // And a knob whose SHIFT has cooled down sets the brake again, which it catches up
            // with.
            for (&state.surface, std.enums.values(board.Deck)) |*surface, deck| {
                following(surface, decks.since_start_ms);
                const sent = surface.sent orelse continue;
                if (sent.as == .scrub) restate(surface, &effects, deck, decks.since_start_ms, false);
            }
        },
        // A finger on a deck's block on its flank opens its overlay or keeps it up, at any
        // time, locked or not. On the overlay while it is whole it keeps it up, and put down
        // on a target it is that target's action: a preset sets brake and start and is
        // sent, and the knob catches up with it; the lock toggles, and unlocked the knob
        // catches up. While locked the lock is the only target; BEAT and the fractions are
        // refused until a deck has a beat grid. Anywhere else, or while the panel grows or
        // shrinks, a touch is nothing to the overlay.
        .touch => |t| {
            const down = t.at != null and !state.touching;
            state.touching = t.at != null;
            const at = t.at orelse return effects;
            var covered = false;
            for (&state.surface, std.enums.values(board.Deck)) |*surface, deck| {
                const b = &surface.brakes;
                if (targets.opener(deck).holds(at.x, at.y)) {
                    b.overlay = b.overlay.adjust(t.t_ns);
                    covered = true;
                    continue;
                }
                if (!b.overlay.whole(t.t_ns) or !targets.panel(deck).holds(at.x, at.y)) continue;
                b.overlay = b.overlay.adjust(t.t_ns);
                covered = true;
                if (!down) continue;
                const part = targets.hit(deck, at.x, at.y) orelse continue;
                if (b.locked and part != .lock) continue;
                const preset: brakes.Preset = switch (part) {
                    .lock => {
                        b.locked = !b.locked;
                        state.changed +%= 1;
                        if (!b.locked) uncatch(b);
                        continue;
                    },
                    .immediate => .immediate,
                    .turntable => .turntable,
                    .power => .power,
                    .beat, .eighth, .quarter, .half, .one => continue,
                    // the knob's rows: a touch does nothing to them, and `hit` gives neither
                    .brake, .start => continue,
                };
                b.vinyl = preset.vinyl();
                state.changed +%= 1;
                effects.add(.{ .deck = .{ .deck = deck, .command = .{ .vinyl = b.vinyl } } });
                uncatch(b);
            }
            if (covered or !down) return effects;
            if (state.pairing) |p| {
                if (targets.pairingUp(p.code != null, if (p.ended != null) p.ended_ns else null, t.t_ns)) {
                    if (targets.pairingHit(at.x, at.y)) |part| {
                        if (part == .cancel and p.code != null) effects.add(.{ .net = .cancel });
                        return effects;
                    }
                }
            }
            if (state.browser) |*b| {
                const hit = targets.browserHit(at.x, at.y) orelse return effects;
                switch (hit) {
                    .row => |row| {
                        if (!b.pending and state.listing.state == .ready and b.generation == state.listing.generation and b.scroll + row < state.listing.count) b.selected = b.scroll + row;
                    },
                    .button => |button| switch (button) {
                        .close => state.browser = null,
                        .open => enter(state, &effects),
                        .up => if (state.listing.up) askBrowse(state, &effects, .up),
                        .previous => if (state.listing.before) askBrowse(state, &effects, .previous),
                        .next => if (state.listing.after) askBrowse(state, &effects, .next),
                        .refresh => if (state.listing.state != .offline) askBrowse(state, &effects, .refresh),
                    },
                }
                return effects;
            }
            if (state.menu) |*m| {
                if (targets.tab(at.x, at.y)) |tab| {
                    m.* = .{ .tab = tab };
                    state.last_tab = tab;
                } else if (targets.menuHit(m.tab, at.x, at.y)) |part| switch (part) {
                    .pair => if (state.pairing != null) {
                        effects.add(.{ .net = .pair });
                    },
                    .jog_display => {
                        state.jog_display = switch (state.jog_display) {
                            .info => .simple,
                            .simple => .artwork,
                            .artwork => .info,
                        };
                        state.changed +%= 1;
                    },
                    .files => openBrowser(state),
                };
            }
        },
        .listing => |page| {
            state.listing = page.*;
            if (state.browser) |*b| {
                if (b.generation != page.generation) b.* = .{ .generation = page.generation };
                if (page.state != .ready) b.selected = 0;
            }
        },
        .pairing => |p| state.pairing = p,
        .browse_refused => if (state.browser) |*b| {
            b.pending = false;
        },
        // A drive's settings, applied only if no hand has changed anything since the start
        // (else what is held stands, and the disk thread writes it over the file): each
        // deck's brake and start sent, its lock as the file has it, and the knob catching up
        // to the values; the jogs' display as the file has it. Not a hand's change.
        .preferences => |read| {
            if (state.changed != 0) return effects;
            state.jog_display = read.jog_display;
            for (&state.surface, read.deck, std.enums.values(board.Deck)) |*surface, of, deck| {
                const b = &surface.brakes;
                const vinyl: engine.command.Vinyl = .{ .brake_ms = of.brake_ms, .start_ms = of.start_ms };
                if (!std.meta.eql(vinyl, b.vinyl)) effects.add(.{ .deck = .{ .deck = deck, .command = .{ .vinyl = vinyl } } });
                b.vinyl = vinyl;
                b.locked = of.locked;
                uncatch(b);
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

fn openBrowser(state: *State) void {
    state.browser = .{ .generation = state.listing.generation };
}

fn selection(state: *const State, b: targets.Browser) ?disk.browser.Selection {
    if (b.pending or state.listing.state != .ready or b.generation != state.listing.generation or b.selected >= state.listing.count) return null;
    return .{ .generation = b.generation, .row = b.selected };
}

fn enter(state: *State, effects: *Effects) void {
    const b = state.browser orelse return;
    const chosen = selection(state, b) orelse return;
    if (state.listing.rows[b.selected].directory) askBrowse(state, effects, .{ .enter = chosen });
}

fn askBrowse(state: *State, effects: *Effects, action: disk.browser.Action) void {
    const b = state.browser orelse return;
    if (b.pending) return;
    effects.add(.{ .disk = .{ .browse = action } });
    // No second touch or LOAD may act on the old page while the disk accepts navigation.
    state.browser.?.pending = true;
}

/// What the controller holds of the settings kept on a drive, as the disk thread is given it.
pub fn preferences(state: *const State) disk.preferences.Preferences {
    var out: disk.preferences.Preferences = .{ .jog_display = state.jog_display };
    for (&out.deck, state.surface) |*d, surface| d.* = .{
        .brake_ms = surface.brakes.vinyl.brake_ms,
        .start_ms = surface.brakes.vinyl.start_ms,
        .locked = surface.brakes.locked,
    };
    return out;
}

/// What the knob sets at `now_ms`, and whether it has caught it, worked out again when
/// that has changed under it: SHIFT held, or its cool-down ended.
fn following(surface: *jog.Surface, now_ms: u64) void {
    const knob = surface.knob(now_ms);
    if (knob == surface.brakes.sets) return;
    surface.brakes.sets = knob;
    uncatch(&surface.brakes);
}

/// The value the knob sets has changed under it: it is caught only if the knob is on it.
fn uncatch(b: *brakes.Brakes) void {
    b.caught = if (b.knob_ms) |at| at == b.of(b.sets) else false;
}

/// The deck's tempo, moved from `was`: sent when it changed, or always when `again`, once it
/// has one.
fn sendTempo(t: *const tempo.Tempo, was: ?i32, effects: *Effects, deck: board.Deck, again: bool) void {
    const ppm = t.value orelse return;
    if (again or was != ppm) effects.add(.{ .deck = .{ .deck = deck, .command = .{ .tempo = ppm } } });
}

/// The deck sent the platter's count and its meaning, and the surface told what was sent.
fn sendJog(surface: *jog.Surface, effects: *Effects, deck: board.Deck, count: u16, as: jog.Meaning) void {
    const sent: engine.command.Jog = .{ .count = count, .as = as };
    surface.sent = sent;
    effects.add(.{ .deck = .{ .deck = deck, .command = .{ .jog = sent } } });
}

/// What the still jog means at `now_ms`, sent at the count last sent when it is not what
/// was last sent, or always when `again`. Nothing before the platter's count is known.
fn restate(surface: *jog.Surface, effects: *Effects, deck: board.Deck, now_ms: u64, again: bool) void {
    const sent = surface.sent orelse return;
    const as = surface.still(now_ms);
    if (again or as != sent.as) sendJog(surface, effects, deck, sent.count, as);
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
    try testing.expectEqual(@as(?i32, -100_000), state.tempo[0].value);
    try testing.expectEqual(@as(?i32, null), state.tempo[1].value);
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

test "the browse count is kept while no view is open, without another action" {
    var state: State = .{};
    try expectNothing(step(&state, changed(.browse, 0x8001)));
    try expectNothing(step(&state, level(.browse, 0x8000)));
    try testing.expectEqual(@as(u32, 0), state.unruled);
    try testing.expectEqual(@as(u16, 0x8000), state.browse_count.?);
    try testing.expect(state.browser == null and state.menu == null);
}

fn listedPage(generation: u32) disk.browser.View {
    var page: disk.browser.View = .{ .generation = generation, .state = .ready, .count = config.browser.entries };
    for (&page.rows) |*row| row.* = .{ .name = .of("track.wav"), .directory = false, .bytes = 100 };
    return page;
}

test "the navigator highlights by encoder and touch, and LOAD names that page and row for either deck" {
    var state: State = .{};
    const page = listedPage(73);
    _ = step(&state, .{ .listing = &page });
    _ = step(&state, level(.browse, 0xfffe));
    try expectNothing(step(&state, level(.browse_open, 1)));
    try testing.expect(state.browser == null);
    _ = step(&state, changed(.browse_open, 1));
    _ = step(&state, changed(.browse, 0xffff));
    _ = step(&state, changed(.browse, 0));
    try testing.expectEqual(@as(u8, 2), state.browser.?.selected);
    _ = step(&state, changed(.browse, 10));
    try testing.expectEqual(@as(u8, 12), state.browser.?.selected);
    try testing.expectEqual(@as(u8, 5), state.browser.?.scroll);
    const row = targets.browserRow(1);
    _ = step(&state, touchAt(row.x + 10, row.y + 10, 1));
    try testing.expectEqual(@as(u8, 6), state.browser.?.selected);
    try expectDisk(.{ .load = .{ .deck = .left, .request = 1, .choice = .{ .generation = 73, .row = 6 } } }, step(&state, changed(.{ .load = .left }, 1)));
    try expectDisk(.{ .load = .{ .deck = .right, .request = 2, .choice = .{ .generation = 73, .row = 6 } } }, step(&state, changed(.{ .load = .right }, 1)));
    // Reopening a link reports its count as a level; it must not jump the highlight.
    _ = step(&state, level(.browse, 0x8000));
    try testing.expectEqual(@as(u8, 6), state.browser.?.selected);
    _ = step(&state, changed(.browse, 0x7ff0));
    try testing.expectEqual(@as(u8, 0), state.browser.?.selected);
    try testing.expectEqual(@as(u8, 0), state.browser.?.scroll);
}

test "the navigator enters directories, blocks loads while navigation waits, and discards a stale highlight" {
    var state: State = .{};
    var page = listedPage(5);
    page.rows[0].directory = true;
    _ = step(&state, .{ .listing = &page });
    _ = step(&state, changed(.browse_open, 1));
    try expectNothing(step(&state, changed(.{ .load = .left }, 1)));
    try expectDisk(.{ .browse = .{ .enter = .{ .generation = 5, .row = 0 } } }, step(&state, changed(.browse_push, 1)));
    try testing.expect(state.browser.?.pending);
    try expectNothing(step(&state, changed(.browse_push, 1)));
    try expectNothing(step(&state, changed(.{ .load = .left }, 1)));
    // A ring refusal restores the old page; the next press may try again.
    _ = step(&state, .browse_refused);
    try testing.expect(!state.browser.?.pending);
    _ = step(&state, changed(.browse_push, 1));
    _ = step(&state, .{ .listing = &page });
    try testing.expect(state.browser.?.pending);
    page.generation += 1;
    page.rows[0].directory = false;
    _ = step(&state, .{ .listing = &page });
    try testing.expect(!state.browser.?.pending);
    try expectDisk(.{ .load = .{ .deck = .left, .request = 1, .choice = .{ .generation = 6, .row = 0 } } }, step(&state, changed(.{ .load = .left }, 1)));
    page.generation += 1;
    page.state = .offline;
    page.count = 0;
    _ = step(&state, .{ .listing = &page });
    try expectNothing(step(&state, changed(.{ .load = .right }, 1)));
}

test "MENU opens settings, tabs and encoder scroll them, NETWORK opens files, and MENU returns from files" {
    var state: State = .{};
    try expectNothing(step(&state, level(.menu, 1)));
    try testing.expect(state.menu == null);
    _ = step(&state, changed(.menu, 1));
    try testing.expectEqual(targets.Tab.info, state.menu.?.tab);
    _ = step(&state, level(.browse, 500));
    _ = step(&state, changed(.browse, 520));
    try testing.expectEqual(targets.scrollMost(.info), state.menu.?.scroll);
    const tab = targets.tabBox(.network);
    _ = step(&state, touchAt(tab.x + 5, tab.y + 5, 1));
    try testing.expectEqual(targets.Menu{ .tab = .network }, state.menu.?);
    _ = step(&state, lifted(2));
    const files = targets.rowBox(@backingInt(targets.NetworkRow.files));
    _ = step(&state, touchAt(files.x + 5, files.y + 5, 3));
    try testing.expect(state.browser != null);
    _ = step(&state, changed(.menu, 1));
    try testing.expect(state.browser == null);
    try testing.expectEqual(targets.Tab.network, state.menu.?.tab);
    _ = step(&state, changed(.menu, 1));
    try testing.expect(state.menu == null);
    _ = step(&state, changed(.menu, 1));
    try testing.expectEqual(targets.Tab.network, state.menu.?.tab);
}

test "NETWORK asks for pairing, CANCEL ends it, and an overlay takes touches before the menu" {
    var state: State = .{ .menu = .{ .tab = .network }, .pairing = .{} };
    const pair = targets.rowBox(@backingInt(targets.NetworkRow.pair));
    const asked_pair = step(&state, touchAt(pair.x + 5, pair.y + 5, 1));
    try testing.expectEqual(@as(usize, 1), asked_pair.slice().len);
    try testing.expectEqual(net.Request.pair, asked_pair.list[0].net);
    _ = step(&state, lifted(2));
    _ = step(&state, .{ .pairing = .{ .code = .{ 1, 2, 3, 4, 5, 6 }, .until_ns = 100 * std.time.ns_per_s } });
    const cancel = targets.pairingBox(.cancel);
    const cancelled = step(&state, touchAt(cancel.x + 5, cancel.y + 5, 3));
    try testing.expectEqual(net.Request.cancel, cancelled.list[0].net);
    _ = step(&state, lifted(4));
    _ = step(&state, .{ .pairing = .{} });
    const t = 100 * std.time.ns_per_s;
    state.surface[0].brakes.overlay = (targets.Times{}).adjust(t);
    // The overlay covers the left of NETWORK's pair row. It must not start pairing.
    const taken = step(&state, touchAt(pair.x + 5, pair.y + 5, t + targets.pop_ns));
    for (taken.slice()) |effect| try testing.expect(effect != .net);
}

test "the outputs are brought up once: at the first tick the decks are running and silent, however soon after the kernel's start" {
    var state: State = .{};
    // a deck not yet running silent, at any time: nothing
    try expectNothing(step(&state, .{ .decks = .{ .ready = false, .since_start_ms = 60_000 } }));
    try testing.expectEqual(Outputs.down, state.outputs);
    // up at the first turn they are, with no wait
    const up = step(&state, .{ .decks = .{ .ready = true, .since_start_ms = 1 } });
    try testing.expectEqual(@as(usize, 1), up.slice().len);
    try testing.expectEqual(Effect{ .outputs = .up }, up.slice()[0]);
    // and not again, tick after tick, nor taken down by a deck no longer silent
    try expectNothing(step(&state, .{ .decks = .{ .ready = true, .since_start_ms = 11 } }));
    try expectNothing(step(&state, .{ .decks = .{ .ready = false, .since_start_ms = 21 } }));
    try testing.expectEqual(Outputs.up, state.outputs);
}

test "at a stop the outputs are taken down if they were up, once" {
    var state: State = .{};
    // stopped before they were ever up: nothing to take down
    try expectNothing(step(&state, .stopped));
    _ = step(&state, .{ .decks = .{ .ready = true, .since_start_ms = 20_000 } });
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

/// A control's change told at `ms` milliseconds of the monotonic clock.
fn changedAt(control: control_map.Control, value: u16, ms: u64) Input {
    return .{ .control = .{ .control = control, .value = value, .t_ns = ms * std.time.ns_per_ms, .level = false } };
}

/// The thread's tick at `ms`, the decks not yet running silent: it brings no outputs up.
fn tickAt(ms: u64) Input {
    return .{ .decks = .{ .ready = false, .since_start_ms = ms } };
}

fn expectJog(deck: board.Deck, count: u16, as: jog.Meaning, effects: Effects) !void {
    try expectCommand(deck, .{ .jog = .{ .count = count, .as = as } }, effects);
}

test "the jog's first reply notes the platter's count: nobody on it, or the record held if the top is touched" {
    var state: State = .{};
    // a touch told before any count: nothing to send it at
    try expectNothing(step(&state, level(.{ .jog_touch = .left }, 0)));
    try expectJog(.left, 0x1234, .free, step(&state, level(.{ .jog = .left }, 0x1234)));
    // the right jog's link answers with a hand already on its top
    _ = step(&state, level(.{ .jog_touch = .right }, 1));
    try expectJog(.right, 77, .hold, step(&state, level(.{ .jog = .right }, 77)));
}

test "VINYL mode: the top touched holds the record at the count last read; turned, each count is held; let go, nobody on it" {
    var state: State = .{};
    _ = step(&state, level(.{ .jog = .left }, 1000));
    try expectJog(.left, 1000, .hold, step(&state, changedAt(.{ .jog_touch = .left }, 1, 10)));
    // a slow move and a spin are the same to this side: each count as it reads, the wrap included
    try expectJog(.left, 1001, .hold, step(&state, changedAt(.{ .jog = .left }, 1001, 11)));
    try expectJog(.left, 0xfffe, .hold, step(&state, changedAt(.{ .jog = .left }, 0xfffe, 12)));
    try expectJog(.left, 3, .hold, step(&state, changedAt(.{ .jog = .left }, 3, 13)));
    try expectJog(.left, 3, .free, step(&state, changedAt(.{ .jog_touch = .left }, 0, 14)));
    // a touch told again as a level is sent again, though nothing changed
    try expectJog(.left, 3, .free, step(&state, level(.{ .jog_touch = .left }, 0)));
}

fn expectTempoAndJog(deck: board.Deck, ppm: i32, count: u16, as: jog.Meaning, effects: Effects) !void {
    try testing.expectEqual(@as(usize, 2), effects.slice().len);
    try testing.expectEqual(Effect{ .deck = .{ .deck = deck, .command = .{ .tempo = ppm } } }, effects.slice()[0]);
    try testing.expectEqual(Effect{ .deck = .{ .deck = deck, .command = .{ .jog = .{ .count = count, .as = as } } } }, effects.slice()[1]);
}

test "CDJ mode: a hand on the top locks the tempo and its turns go into the tempo at once; letting go leaves it locked; TEMPO RESET unlocks, and the slider catches up" {
    var state: State = .{};
    const turn = config.deck.jog.counts_a_turn;
    const a_turn = config.control.cdj_ppm_a_turn;
    const tenth: u16 = turn / 10;
    // the right slider at rest in its centre: the track's own speed
    try expectCommand(.right, .{ .tempo = 0 }, step(&state, level(.{ .tempo = .right }, 7678)));
    _ = step(&state, level(.{ .jog = .right }, 500));
    try expectJog(.right, 510, .nudge, step(&state, changedAt(.{ .jog = .right }, 510, 1)));
    // JOG MODE pressed: CDJ. Let go, and found down after a gap, it toggles nothing
    try expectNothing(step(&state, changedAt(.{ .jog_mode = .right }, 1, 2)));
    try expectNothing(step(&state, changedAt(.{ .jog_mode = .right }, 0, 3)));
    try expectNothing(step(&state, level(.{ .jog_mode = .right }, 1)));
    try testing.expectEqual(jog.Mode.cdj, state.surface[1].mode);
    // the rim in CDJ mode nudges, and the tempo is as it was, unlocked
    try expectJog(.right, 520, .nudge, step(&state, changedAt(.{ .jog = .right }, 520, 4)));
    try testing.expect(!state.tempo[1].locked);
    // the top touched: the lock on; to the deck nothing but the count
    try expectJog(.right, 520, .free, step(&state, changedAt(.{ .jog_touch = .right }, 1, 5)));
    try testing.expect(state.tempo[1].locked);
    // a tenth of a turn clockwise: a tenth of a turn's tempo faster, at once
    try expectTempoAndJog(.right, a_turn / 10, 520 + tenth, .free, step(&state, changedAt(.{ .jog = .right }, 520 + tenth, 6)));
    // back past where it began and across the count's wrap: as much slower
    try expectTempoAndJog(.right, -a_turn / 10, @as(u16, 520) -% tenth, .free, step(&state, changedAt(.{ .jog = .right }, @as(u16, 520) -% tenth, 7)));
    // let go: nothing, and still locked; the slider moves nothing under the lock
    try expectNothing(step(&state, changedAt(.{ .jog_touch = .right }, 0, 8)));
    try testing.expect(state.tempo[1].locked);
    try expectNothing(step(&state, changedAt(.{ .tempo = .right }, 15, 9)));
    // TEMPO RESET: unlocked, the tempo kept at a tenth of a turn's slower; the slider, at its
    // bottom stop (+10%), catches up to it only once it passes it, towards the top
    try expectNothing(step(&state, changedAt(.{ .tempo_reset = .right }, 1, 10)));
    try testing.expect(!state.tempo[1].locked);
    try testing.expectEqual(@as(?i32, -a_turn / 10), state.tempo[1].value);
    try expectNothing(step(&state, changedAt(.{ .tempo_reset = .right }, 0, 11)));
    try expectNothing(step(&state, changedAt(.{ .tempo = .right }, 7678, 12)));
    try expectCommand(.right, .{ .tempo = tempo.of(.right, 7678 + 600) }, step(&state, changedAt(.{ .tempo = .right }, 7678 + 600, 13)));
    try expectCommand(.right, .{ .tempo = tempo.of(.right, 7678 + 200) }, step(&state, changedAt(.{ .tempo = .right }, 7678 + 200, 14)));
    // the left deck's tempo was never touched
    try testing.expectEqual(@as(?i32, null), state.tempo[0].value);
}

test "TEMPO RESET: unlocked it sets the tempo to 0; SHIFT held and TEMPO RESET locks it, SHIFT's cool-down does not; a press found down after a gap does nothing" {
    var state: State = .{};
    const cool = config.control.shift_cool_down_ms;
    // the left slider at its bottom stop: a tenth faster
    try expectCommand(.left, .{ .tempo = 100_000 }, step(&state, level(.{ .tempo = .left }, 17)));
    try expectCommand(.left, .{ .tempo = 0 }, step(&state, changedAt(.{ .tempo_reset = .left }, 1, 1)));
    _ = step(&state, changedAt(.{ .tempo_reset = .left }, 0, 2));
    try expectNothing(step(&state, level(.{ .tempo_reset = .left }, 1)));
    // the slider moved on its side of 0 does not take it back yet
    try expectNothing(step(&state, changedAt(.{ .tempo = .left }, 1000, 3)));
    // SHIFT let go a moment ago: TEMPO RESET is a reset, not the lock
    _ = step(&state, changedAt(.{ .shift = .left }, 1, 4));
    _ = step(&state, changedAt(.{ .shift = .left }, 0, 5));
    _ = step(&state, changedAt(.{ .tempo_reset = .left }, 0, 5 + cool - 2));
    try expectNothing(step(&state, changedAt(.{ .tempo_reset = .left }, 1, 5 + cool - 1)));
    try testing.expect(!state.tempo[0].locked);
    _ = step(&state, changedAt(.{ .tempo_reset = .left }, 0, 5 + cool));
    // SHIFT held: locked, the tempo kept
    _ = step(&state, changedAt(.{ .shift = .left }, 1, 5 + cool + 1));
    try expectNothing(step(&state, changedAt(.{ .tempo_reset = .left }, 1, 5 + cool + 2)));
    try testing.expect(state.tempo[0].locked);
    try testing.expectEqual(@as(?i32, 0), state.tempo[0].value);
}

test "JOG MODE pressed with the top touched: the hand means the other mode at once" {
    var state: State = .{};
    _ = step(&state, level(.{ .jog = .left }, 40));
    try expectJog(.left, 40, .hold, step(&state, changedAt(.{ .jog_touch = .left }, 1, 1)));
    try expectJog(.left, 40, .free, step(&state, changedAt(.{ .jog_mode = .left }, 1, 2)));
    _ = step(&state, changedAt(.{ .jog_mode = .left }, 0, 3));
    try expectJog(.left, 40, .hold, step(&state, changedAt(.{ .jog_mode = .left }, 1, 4)));
    // untouched, the mode changes what nobody on the jog means not at all
    _ = step(&state, changedAt(.{ .jog_touch = .left }, 0, 5));
    _ = step(&state, changedAt(.{ .jog_mode = .left }, 0, 6));
    try expectNothing(step(&state, changedAt(.{ .jog_mode = .left }, 1, 7)));
}

test "SHIFT and the jog scrub, overriding the touch; SHIFT let go, the scrub lasts its cool-down, then the hand on the top holds the record again" {
    var state: State = .{};
    const cool = config.control.shift_cool_down_ms;
    _ = step(&state, level(.{ .jog = .left }, 100));
    _ = step(&state, changedAt(.{ .jog_touch = .left }, 1, 1_000));
    try expectNothing(step(&state, changedAt(.{ .shift = .left }, 1, 1_001)));
    try expectJog(.left, 150, .scrub, step(&state, changedAt(.{ .jog = .left }, 150, 1_002)));
    // the touch let go and taken again under SHIFT does not end the scrub
    try expectNothing(step(&state, changedAt(.{ .jog_touch = .left }, 0, 1_003)));
    try expectNothing(step(&state, changedAt(.{ .jog_touch = .left }, 1, 1_004)));
    try expectNothing(step(&state, changedAt(.{ .shift = .left }, 0, 1_010)));
    // in the cool-down a turn is still a scrub, and a tick ends nothing
    try expectJog(.left, 160, .scrub, step(&state, changedAt(.{ .jog = .left }, 160, 1_010 + cool - 1)));
    try expectNothing(step(&state, tickAt(1_010 + cool - 1)));
    // the tick at its end: the top still touched, the record held from where the deck is
    try expectJog(.left, 160, .hold, step(&state, tickAt(1_010 + cool)));
    try expectNothing(step(&state, tickAt(1_010 + cool + 10)));
    try expectJog(.left, 161, .hold, step(&state, changedAt(.{ .jog = .left }, 161, 1_010 + cool + 11)));
}

test "a scrub ended by the platter's next movement before any tick: what that movement means without SHIFT" {
    var state: State = .{};
    const cool = config.control.shift_cool_down_ms;
    _ = step(&state, level(.{ .jog = .right }, 0));
    _ = step(&state, changedAt(.{ .shift = .right }, 1, 0));
    try expectJog(.right, 0xffff, .scrub, step(&state, changedAt(.{ .jog = .right }, 0xffff, 5)));
    _ = step(&state, changedAt(.{ .shift = .right }, 0, 10));
    // nobody on the top: the rim
    try expectJog(.right, 0xfff0, .nudge, step(&state, changedAt(.{ .jog = .right }, 0xfff0, 10 + cool)));
    // and with the scrub ended a tick sends nothing
    try expectNothing(step(&state, tickAt(10 + cool + 5)));
}

test "a scrub ended with nobody on the top: nobody on it, at the tick" {
    var state: State = .{};
    const cool = config.control.shift_cool_down_ms;
    _ = step(&state, level(.{ .jog = .left }, 9));
    _ = step(&state, changedAt(.{ .shift = .left }, 1, 0));
    _ = step(&state, changedAt(.{ .jog = .left }, 90, 1));
    _ = step(&state, changedAt(.{ .shift = .left }, 0, 2));
    try expectJog(.left, 90, .free, step(&state, tickAt(2 + cool)));
}

test "VINYL SPEED ADJUST sets the brake; with SHIFT held, or in its cool-down, the start, once the knob has caught it up; the same time again sends nothing" {
    var state: State = .{};
    const cool = config.control.shift_cool_down_ms;
    const top = config.control.vinyl_most_ms;
    // the knob's first reading, at 0: a level, sent though it is the deck's own
    try expectCommand(.left, .{ .vinyl = .{ .brake_ms = 0, .start_ms = 0 } }, step(&state, level(.{ .vinyl_speed = .left }, 0)));
    try expectCommand(.left, .{ .vinyl = .{ .brake_ms = top, .start_ms = 0 } }, step(&state, changedAt(.{ .vinyl_speed = .left }, config.control.vinyl_top, 1)));
    // a reading past the top, the same time: nothing
    try expectNothing(step(&state, changedAt(.{ .vinyl_speed = .left }, config.control.vinyl_top + 1, 2)));
    // SHIFT: the knob sets the start, 0, and stands at the top: it has to catch up
    _ = step(&state, changedAt(.{ .shift = .left }, 1, 3));
    try testing.expect(!state.surface[0].brakes.caught);
    try expectNothing(step(&state, changedAt(.{ .vinyl_speed = .left }, 511, 4)));
    try testing.expectEqual(@as(?u16, 2_497), state.surface[0].brakes.knob_ms);
    // down to the start's 0: caught, and nothing to send, the start is 0
    try expectNothing(step(&state, changedAt(.{ .vinyl_speed = .left }, 0, 5)));
    try testing.expect(state.surface[0].brakes.caught);
    try expectCommand(.left, .{ .vinyl = .{ .brake_ms = top, .start_ms = 2_497 } }, step(&state, changedAt(.{ .vinyl_speed = .left }, 511, 6)));
    // the hand leaves SHIFT a moment before the knob: still the start
    _ = step(&state, changedAt(.{ .shift = .left }, 0, 7));
    try expectCommand(.left, .{ .vinyl = .{ .brake_ms = top, .start_ms = 2_932 } }, step(&state, changedAt(.{ .vinyl_speed = .left }, 600, 7 + cool - 1)));
    // the tick at the cool-down's end: the knob sets the brake, which it has to catch up
    _ = step(&state, tickAt(7 + cool));
    try testing.expectEqual(brakes.Knob.brake, state.surface[0].brakes.sets);
    try testing.expect(!state.surface[0].brakes.caught);
    try expectNothing(step(&state, changedAt(.{ .vinyl_speed = .left }, 610, 7 + cool + 1)));
    // passed over the brake on the way to the top: caught, the brake the knob's place
    try expectNothing(step(&state, changedAt(.{ .vinyl_speed = .left }, config.control.vinyl_top, 7 + cool + 2)));
    try expectCommand(.left, .{ .vinyl = .{ .brake_ms = 4_887, .start_ms = 2_932 } }, step(&state, changedAt(.{ .vinyl_speed = .left }, 1000, 7 + cool + 3)));
    // and the other deck's is its own
    try testing.expectEqual(engine.command.Vinyl{}, state.surface[1].brakes.vinyl);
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

/// A knob's change told at `ns` nanoseconds.
fn knobAt(deck: board.Deck, value: u16, ns: u64) Input {
    return .{ .control = .{ .control = .{ .vinyl_speed = deck }, .value = value, .t_ns = ns, .level = false } };
}

test "a turn of VINYL SPEED ADJUST shows its deck's overlay; the knob's first reading, a level, does not" {
    var state: State = .{};
    _ = step(&state, level(.{ .vinyl_speed = .left }, 300));
    try testing.expectEqual(targets.Times{}, state.surface[0].brakes.overlay);
    const t: u64 = 5 * std.time.ns_per_s;
    _ = step(&state, knobAt(.left, 310, t));
    try testing.expectEqual(targets.Times{ .shown_ns = t, .adjusted_ns = t }, state.surface[0].brakes.overlay);
    // turned on while it is up: the last adjustment moves, the grow does not start again
    _ = step(&state, knobAt(.left, 320, t + 1_000));
    try testing.expectEqual(targets.Times{ .shown_ns = t, .adjusted_ns = t + 1_000 }, state.surface[0].brakes.overlay);
    try testing.expectEqual(targets.Times{}, state.surface[1].brakes.overlay);
}

test "the overlay's lock: touched on the whole panel it locks; the knob then sets and sends nothing but still shows the panel; unlocked, the knob catches up" {
    var state: State = .{};
    const t: u64 = 5 * std.time.ns_per_s;
    _ = step(&state, knobAt(.left, 0, t));
    const whole = t + targets.pop_ns;
    // still growing: no target is live
    try expectNothing(step(&state, touchOn(.left, .lock, whole - 1)));
    _ = step(&state, lifted(whole - 1));
    try testing.expect(!state.surface[0].brakes.locked);
    try expectNothing(step(&state, touchOn(.left, .lock, whole)));
    try testing.expect(state.surface[0].brakes.locked);
    // a finger held there is no second press; it keeps the panel up
    try expectNothing(step(&state, touchOn(.left, .lock, whole + 10)));
    try testing.expect(state.surface[0].brakes.locked);
    try testing.expectEqual(whole + 10, state.surface[0].brakes.overlay.adjusted_ns);
    _ = step(&state, lifted(whole + 20));
    // locked: a preset touched is nothing; the knob turned to its top sends nothing and the
    // brake stays, but it is an adjustment of the overlay
    try expectNothing(step(&state, touchOn(.left, .power, whole + 25)));
    _ = step(&state, lifted(whole + 25));
    try expectNothing(step(&state, knobAt(.left, config.control.vinyl_top, whole + 30)));
    try testing.expectEqual(engine.command.Vinyl{}, state.surface[0].brakes.vinyl);
    try testing.expectEqual(whole + 30, state.surface[0].brakes.overlay.adjusted_ns);
    // unlocked: the knob stands at the top and the brake is 0, so it catches up first
    _ = step(&state, touchOn(.left, .lock, whole + 40));
    _ = step(&state, lifted(whole + 50));
    try testing.expect(!state.surface[0].brakes.locked);
    try testing.expect(!state.surface[0].brakes.caught);
    try expectNothing(step(&state, knobAt(.left, 900, whole + 60)));
    try expectNothing(step(&state, knobAt(.left, 0, whole + 70)));
    try expectCommand(.left, .{ .vinyl = .{ .brake_ms = 488, .start_ms = 0 } }, step(&state, knobAt(.left, 100, whole + 80)));
}

test "a time preset touched sets brake and start and is sent; the knob catches up with it" {
    var state: State = .{};
    const t: u64 = 5 * std.time.ns_per_s;
    _ = step(&state, knobAt(.right, 0, t));
    const whole = t + targets.pop_ns;
    try expectCommand(.right, .{ .vinyl = .{ .brake_ms = 700, .start_ms = 700 } }, step(&state, touchOn(.right, .turntable, whole)));
    _ = step(&state, lifted(whole));
    try testing.expect(!state.surface[1].brakes.caught);
    // short of 700 ms: nothing; over it: caught, and the brake follows the knob
    try expectNothing(step(&state, knobAt(.right, 140, whole + 1)));
    try expectCommand(.right, .{ .vinyl = .{ .brake_ms = 733, .start_ms = 700 } }, step(&state, knobAt(.right, 150, whole + 2)));
    try expectCommand(.right, .{ .vinyl = .{ .brake_ms = 4_000, .start_ms = 2_000 } }, step(&state, touchOn(.right, .power, whole + 3)));
    _ = step(&state, lifted(whole + 3));
    try expectCommand(.right, .{ .vinyl = .{ .brake_ms = 0, .start_ms = 0 } }, step(&state, touchOn(.right, .immediate, whole + 4)));
    _ = step(&state, lifted(whole + 4));
    try testing.expectEqual(engine.command.Vinyl{}, state.surface[0].brakes.vinyl);
}

test "BEAT and the fractions are refused with no beat grid; a touch off the panel, on the other deck's, or after the panel has begun to go is nothing to it" {
    var state: State = .{};
    const t: u64 = 5 * std.time.ns_per_s;
    _ = step(&state, knobAt(.right, 0, t));
    const whole = t + targets.pop_ns;
    for ([_]targets.Part{ .beat, .eighth, .quarter, .half, .one }) |part| {
        try expectNothing(step(&state, touchOn(.right, part, whole)));
        _ = step(&state, lifted(whole));
    }
    try testing.expect(!state.surface[1].brakes.beat);
    // on the right deck's panel, a press: an adjustment of it alone
    try testing.expectEqual(whole, state.surface[1].brakes.overlay.adjusted_ns);
    // off the panel and the flanks' blocks (the screen's middle, below the panels): nothing
    _ = step(&state, touchAt(400, 470, whole + 5));
    _ = step(&state, lifted(whole + 5));
    try testing.expectEqual(whole, state.surface[1].brakes.overlay.adjusted_ns);
    // where the left deck's lock would be: its panel is not up
    _ = step(&state, touchOn(.left, .lock, whole + 6));
    _ = step(&state, lifted(whole + 6));
    try testing.expect(!state.surface[0].brakes.locked);
    try testing.expectEqual(targets.Times{}, state.surface[0].brakes.overlay);
    // once the right's panel has begun to shrink its lock is not live
    _ = step(&state, touchOn(.right, .lock, whole + targets.hide_ns + 1));
    try testing.expect(!state.surface[1].brakes.locked);
}

test "a touch on a deck's block on its flank opens its overlay at any time, locked or not, and does nothing else" {
    var state: State = .{};
    const opener = targets.opener(.left);
    const t: u64 = 5 * std.time.ns_per_s;
    try expectNothing(step(&state, touchAt(opener.x + 1, opener.y + 1, t)));
    _ = step(&state, lifted(t));
    try testing.expectEqual(targets.Times{ .shown_ns = t, .adjusted_ns = t }, state.surface[0].brakes.overlay);
    try testing.expectEqual(targets.Times{}, state.surface[1].brakes.overlay);
    // locked, and long after the panel went: it opens it again
    _ = step(&state, touchOn(.left, .lock, t + targets.pop_ns));
    _ = step(&state, lifted(t + targets.pop_ns));
    try testing.expect(state.surface[0].brakes.locked);
    const later = t + 60 * std.time.ns_per_s;
    _ = step(&state, touchAt(opener.x + 1, opener.y + 1, later));
    try testing.expectEqual(targets.Times{ .shown_ns = later, .adjusted_ns = later }, state.surface[0].brakes.overlay);
    try testing.expect(state.surface[0].brakes.locked);
}

test "the knob's place at power-on sets nothing: the held value stands, and the knob catches up to it" {
    var state: State = .{};
    // the knob at about 2.5 s when the program starts: a level, and not the brake's 0
    try expectNothing(step(&state, level(.{ .vinyl_speed = .left }, 511)));
    try testing.expectEqual(engine.command.Vinyl{}, state.surface[0].brakes.vinyl);
    try testing.expect(!state.surface[0].brakes.caught);
    // turned down through 0: caught, then it sets the brake
    try expectNothing(step(&state, knobAt(.left, 0, 5 * std.time.ns_per_s)));
    try expectCommand(.left, .{ .vinyl = .{ .brake_ms = 488, .start_ms = 0 } }, step(&state, knobAt(.left, 100, 6 * std.time.ns_per_s)));
}

test "a hand's change is counted: a knob's turn that sets a value, a preset, the lock; not a level, not a turn that sets nothing" {
    var state: State = .{};
    _ = step(&state, level(.{ .vinyl_speed = .right }, 0));
    try testing.expectEqual(@as(u32, 0), state.changed);
    const t: u64 = 5 * std.time.ns_per_s;
    _ = step(&state, knobAt(.right, 100, t));
    try testing.expectEqual(@as(u32, 1), state.changed);
    // locked: a turn sets nothing and is not counted
    const whole = t + targets.pop_ns;
    _ = step(&state, touchOn(.right, .lock, whole));
    _ = step(&state, lifted(whole));
    try testing.expectEqual(@as(u32, 2), state.changed);
    _ = step(&state, knobAt(.right, 300, whole + 1));
    try testing.expectEqual(@as(u32, 2), state.changed);
    _ = step(&state, touchOn(.right, .lock, whole + 2));
    _ = step(&state, lifted(whole + 2));
    _ = step(&state, touchOn(.right, .power, whole + 3));
    _ = step(&state, lifted(whole + 3));
    try testing.expectEqual(@as(u32, 4), state.changed);
    try testing.expectEqual(disk.preferences.Preferences.Deck{ .brake_ms = 4_000, .start_ms = 2_000, .locked = false }, preferences(&state).deck[1]);
}

test "a drive's settings are applied while no hand has changed anything: each deck's brake and start sent, its lock set, the knob to catch up; after a hand's change, not" {
    var state: State = .{};
    _ = step(&state, level(.{ .vinyl_speed = .left }, 0));
    var read: disk.preferences.Preferences = .{};
    read.deck[0] = .{ .brake_ms = 1_000, .start_ms = 500, .locked = true };
    read.deck[1] = .{ .brake_ms = 0, .start_ms = 0, .locked = false };
    read.jog_display = .artwork;
    // the right deck's are its own already: only the left is sent
    try expectCommand(.left, .{ .vinyl = .{ .brake_ms = 1_000, .start_ms = 500 } }, step(&state, .{ .preferences = read }));
    try testing.expect(state.surface[0].brakes.locked);
    try testing.expect(!state.surface[0].brakes.caught);
    try testing.expectEqual(@as(u32, 0), state.changed);
    // the jogs' display as the file has it, and held as what is kept on a drive
    try testing.expectEqual(jog_display.Mode.artwork, state.jog_display);
    try testing.expectEqual(jog_display.Mode.artwork, preferences(&state).jog_display);
    // a hand's change on the right deck (its knob read on its 0 first); then another
    // drive's file: not applied to either
    _ = step(&state, level(.{ .vinyl_speed = .right }, 0));
    _ = step(&state, knobAt(.right, 100, 5 * std.time.ns_per_s));
    try testing.expectEqual(@as(u32, 1), state.changed);
    read.deck[0].brake_ms = 3_000;
    read.jog_display = .info;
    try expectNothing(step(&state, .{ .preferences = read }));
    try testing.expectEqual(@as(u16, 1_000), state.surface[0].brakes.vinyl.brake_ms);
    try testing.expectEqual(jog_display.Mode.artwork, state.jog_display);
}

test "the most a tick does: the outputs up and both decks' scrubs ended, in that order" {
    var state: State = .{};
    for (std.enums.values(board.Deck)) |deck| {
        _ = step(&state, level(.{ .jog = deck }, 1));
        _ = step(&state, changedAt(.{ .shift = deck }, 1, 0));
        _ = step(&state, changedAt(.{ .jog = deck }, 2, 1));
        _ = step(&state, changedAt(.{ .shift = deck }, 0, 2));
    }
    // the tick after SHIFT has cooled down, the decks running silent for the first time
    const effects = step(&state, .{ .decks = .{ .ready = true, .since_start_ms = 2 + config.control.shift_cool_down_ms } });
    try testing.expectEqual(@as(usize, Effects.max), effects.slice().len);
    try testing.expectEqual(Effect{ .outputs = .up }, effects.slice()[0]);
    try testing.expectEqual(Effect{ .deck = .{ .deck = .left, .command = .{ .jog = .{ .count = 2, .as = .free } } } }, effects.slice()[1]);
    try testing.expectEqual(Effect{ .deck = .{ .deck = .right, .command = .{ .jog = .{ .count = 2, .as = .free } } } }, effects.slice()[2]);
}

test "no input leaves more to be done than an input may" {
    // every input the function takes, on a state at its start and on one with the outputs up
    const inputs = [_]Input{
        level(.{ .tempo = .left }, 0),                           changed(.{ .tempo = .right }, 16383),
        changed(.{ .play = .left }, 1),                          level(.{ .play = .right }, 1),
        changed(.browse, 1),                                     .{ .decks = .{ .ready = true, .since_start_ms = 1 << 40 } },
        .stopped,                                                changed(.{ .load = .left }, 1),
        laneSaid(.left, .{ .ready = trackOf(.left, 1, 1, 10) }), laneSaid(.left, .empty),
        level(.{ .jog = .left }, 1),                             level(.{ .jog = .right }, 1),
        changed(.{ .shift = .left }, 1),                         changed(.{ .shift = .right }, 1),
        changed(.{ .jog = .left }, 2),                           changed(.{ .jog = .right }, 2),
        changedAt(.{ .shift = .left }, 0, 1),                    changedAt(.{ .shift = .right }, 0, 1),
        changed(.{ .jog_touch = .left }, 1),                     changed(.{ .jog_mode = .right }, 1),
        changed(.{ .tempo_reset = .left }, 1),                   changed(.{ .vinyl_speed = .right }, 700),
        tickAt(1 << 40),                                         touchOn(.left, .lock, 1 << 40),
        lifted(1 << 40),
    };
    for (inputs) |first| {
        var state: State = .{};
        try testing.expect(step(&state, first).len <= Effects.max);
        for (inputs) |second| try testing.expect(step(&state, second).len <= Effects.max);
    }
}
