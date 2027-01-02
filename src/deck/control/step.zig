//! What every input means to the controls: one function, `step`, which is the only writer of
//! the controls' state but for `owed_range`, and says what is to be done as effects. That one
//! says what became of an event: a drive's tempo range a ring refused (`unsent`), then sent
//! (`levelsSent`).
//! Pure: it reads no link, pushes no ring and makes no call. The controls thread feeds it
//! each input and carries out each effect, and nothing else decides what a control does.
//!
//! It is what is not the platter (spec/controls.md, "The controls thread's state"): SHIFT and
//! its cool-down, the brake, start and lift settings with the knob, the TEMPO slider's reading
//! and TEMPO RESET's press, the loop keys, the pads with their mode and QUANTIZE
//! (spec/controls.md, "The pads and the rest of the cue and loop keys"), LOAD and a drive's
//! settings. The menu, the browser, each deck's panel, the pairing box and the selection are
//! Core's `ui.Model`, which Core's `ui.step` alone writes, called from here: this function
//! makes a control, a touch, a key or what a pointing device did its input and carries out
//! what it leaves. The outputs are the machine's (`machine/`). The jog, PLAY and the platter's
//! state are the deck's, read from its own link; the tempo and its lock are the deck's too,
//! and its SLIP and QUANTIZE. What the deck is given goes one way: events on its ring, in the
//! order they happened (a key's or a pad's press, SHIFT down and up, the slider moved, a vinyl
//! time changed).
//!
//! LOAD pressed asks the disk thread for a load into that deck's lane, and that is all this
//! function has to do with a deck's track: the deck takes the one its lane holds itself
//! (`threads/deck.zig`, `Track.follow`).
const std = @import("std");
const board = @import("board");
const engine = @import("../engine/root.zig");
const devices = @import("devices");
const control_map = devices.links.control_map;
const disk = @import("../disk/root.zig");
const core = @import("zlktr_core");
const MonoNs = core.units.MonoNs;
const Loaded = @import("../arena/root.zig").Loaded;
const config = @import("config");
const deck_controls = @import("deck_controls.zig");
const touch = devices.links.touch;
const menus = @import("menu.zig");
const scene = @import("../screen.zig").scene;
const targets = scene.targets;
const overlay_times = scene.overlay_times;
const ui = core.ui;
const jog_display = devices.links.jog_display;
const mixer_frame = devices.links.mixer_frame;
const net = @import("../net/root.zig");

pub const State = struct {
    /// A drive's kept tempo range a deck was sent whose event was dropped (`unsent`): sent
    /// again with the deck's levels, unless its key is pressed first. Null, nothing.
    owed_range: [board.decks]?u8 = @splat(null),
    /// Each deck's controls: SHIFT, the jog's top as reported, the settings, the slider, SLIP.
    controls: [board.decks]deck_controls.Deck = @splat(.{}),
    /// A finger on the touch screen, as its last report said.
    touching: bool = false,
    /// The touch's first reports, toward the place of its press: the press is made once
    /// (`Press`).
    press: Press = .{},
    /// Changes a hand has made to what is kept on a drive (brake, start, lift, the lock): a
    /// knob's turn that set a value, a preset, the lock touched, QUANTIZE's or TEMPO RANGE's
    /// key, and from the first of them what the decks then report of those two. Not what a
    /// drive's file brought. While it is 0 nothing was changed since the start, and a
    /// drive's file is applied.
    changed: u32 = 0,
    /// What the jogs' displays show, one for the machine: a setting of the menu's, kept on a
    /// drive, SIMPLE by default (the owner's; spec/jog-display.md, "The display mode").
    jog_display: jog_display.Mode = .simple,
    /// A jog's ring blinks while its deck's track runs out: a setting of the menu's, one for the
    /// machine.
    end_warning: bool = true,
    /// The mixer's settings, one for the machine: MIXER's rows, written in the mixer's frame.
    mixer: mixer_frame.Settings = .{},
    /// Where the master attenuator stands is a program's before this one, and not known here:
    /// until a drive's settings or a hand says it.
    attenuator_left: bool = false,
    /// The interface's model, Core's: the panel over the decks, the menu's tab and how far it
    /// is scrolled, the browser's choice on the page last heard of, each deck's panel's times
    /// and the pairing box. Core's step is its only writer, called from here.
    model: ui.Model = start,
    browse_count: ?u16 = null,
    /// Whether the network thread serves, so that PAIR asks for a code.
    serving: bool = false,
    /// Whether each deck's channel is on air, as the mixer last said; null before it has.
    on_air: [board.decks]?bool = @splat(null),
    /// Whether the mixer answers, as its link's driver last said, and its node is there. While
    /// it does not, what it last said of a channel is nothing anyone knows.
    mixer_answers: bool = true,
    /// What the decks hold that a drive keeps, as their reports last said.
    kept: Kept = .{},
    /// How long each deck's load has been heard, and whether it is a play yet.
    plays: [board.decks]core.plays.Meter = @splat(.{}),
};

/// A deck as its last report said: the load it holds, and whether its track is being played.
pub const Playing = struct { of: ?Loaded = null, playing: bool = false };

/// The decks whose on-air byte is known well enough to keep a play from counting. The right
/// channel's has not been seen alone at the unit: its deck counts whatever it says
/// (spec/controls.md, "The play meter").
const on_air_sure: [board.decks]bool = .{ true, false };

/// Where a touch presses: the median, axis by axis, of its first
/// `config.control.touch_settle` held reports, given once at the last of them. A resistive
/// panel's first reports are its least sure: the driver reads the two axes one after the
/// other, so a report can hold one axis of the new place and the other of the old, and a
/// finger spreads over tens of pixels while it settles, where a row is 40. A finger held still
/// may give one report only (the input layer leaves out unchanged values), so a press not made
/// by its reports is made `config.control.touch_settle_ms` after its first, at its last
/// report; and a touch lifted before then presses at its last report.
pub const Press = struct {
    xs: [config.control.touch_settle]i32 = undefined,
    ys: [config.control.touch_settle]i32 = undefined,
    /// Reports kept of this touch; the press is made when they are all kept.
    kept: u8 = 0,
    made: bool = false,
    /// When its first report came.
    first_ns: u64 = 0,

    /// The next report, `at` a place or null for a lift, the finger having been down before
    /// it or not; the press's place when it is made by this report.
    pub fn next(self: *Press, at: ?touch.Point, was_down: bool, now_ns: u64) ?touch.Point {
        const p = at orelse {
            defer self.* = .{};
            if (!was_down or self.made or self.kept == 0) return null;
            return .{ .x = self.xs[self.kept - 1], .y = self.ys[self.kept - 1] };
        };
        if (!was_down) self.* = .{};
        if (self.made) return null;
        if (self.kept == 0) self.first_ns = now_ns;
        self.xs[self.kept] = p.x;
        self.ys[self.kept] = p.y;
        self.kept += 1;
        if (self.kept < self.xs.len) return null;
        self.made = true;
        return .{ .x = median(self.xs), .y = median(self.ys) };
    }

    /// The press's place when it is made by the time alone: a finger down, its press not
    /// made, `touch_settle_ms` since its first report. At its last report.
    pub fn due(self: *Press, now_ns: u64) ?touch.Point {
        if (self.made or self.kept == 0) return null;
        if (now_ns -| self.first_ns < config.control.touch_settle_ms * std.time.ns_per_ms) return null;
        self.made = true;
        return .{ .x = self.xs[self.kept - 1], .y = self.ys[self.kept - 1] };
    }

    fn median(of: [config.control.touch_settle]i32) i32 {
        var sorted = of;
        std.mem.sort(i32, &sorted, {}, std.sort.asc(i32));
        return sorted[sorted.len / 2];
    }
};

pub const Input = union(enum) {
    /// One change the control map's decoder told: which control, its value, and whether it
    /// is the control as it stands and not a change seen.
    control: control_map.Change,
    /// The thread's tick: how long it is since the kernel's start (the monotonic clock, the
    /// one a reply's time is on), each deck as it plays, and what the decks hold that a
    /// drive keeps.
    decks: struct { since_start_ms: u64, playing: [board.decks]Playing = @splat(.{}), kept: Kept },
    /// A link's device answers, or does not, or its node is gone.
    link: struct { id: board.links.Id, answers: bool },
    /// The program started with the mute open: the mixer holds what a program before set, which
    /// is what its frame says; null when that is not known.
    warm_start: ?mixer_frame.Held,
    /// The disk thread's ring took the play asked for this deck's load.
    play_asked: board.Deck,
    /// The touch screen: a finger at a pixel of the panel, or lifted, and when, by the
    /// kernel's stamp on the monotonic clock.
    touch: struct { at: ?touch.Point, t_ns: u64 },
    /// The touch screen's device has gone: a finger that was down is there no more, and a
    /// press of it not yet made is not made.
    touch_gone,
    /// A keyboard has gone: what a key of it kept down was to do by itself is given up.
    keyboard_gone,
    /// The settings read from a drive's `deck.conf`, as the disk thread published them.
    preferences: disk.preferences.Preferences,
    /// The file list, as published by the disk thread; the page generation scopes selection.
    listing: *const disk.browser.View,
    /// The network thread's current pairing dialog, null when not serving.
    pairing: ?net.pairing.Pairing,
    /// A navigation request found the disk ring full; keep the last page usable.
    browse_refused,
    /// A pointing device: what it did, and when (the monotonic clock), the kernel's stamp of
    /// its report.
    pointer: struct { what: Pointer, t_ns: u64 },
    /// A keyboard's key gone down or up, or told again by its repeat, with the modifiers held,
    /// and the kernel's stamp of it on the monotonic clock.
    key: struct { pressed: ui.Input.Pressed, t_ns: u64 },
};

/// What a pointing device's input is, each one of the interface's own (`ui.Input`).
pub const Pointer = union(enum) {
    /// Its motion in the device's counts, summed since the last: right and down positive.
    motion: struct { dx: i32, dy: i32 },
    /// A button gone down or come up.
    button: struct { button: ui.Input.Button, down: bool },
    /// The wheel's notches, positive towards a list's end.
    wheel: i32,
    /// A pointing device is there, or one has gone.
    device: bool,
};

pub const Effect = union(enum) {
    /// Put this event on this deck's ring.
    deck: struct { deck: board.Deck, command: engine.Command },
    /// Ask this of the disk thread.
    disk: disk.Request,
    net: net.Request,
};

comptime {
    // the pads the erp controller's reply has are the deck's
    std.debug.assert(control_map.pads == core.deck.sent.pads);
}

/// What one input leaves to be done: mostly one effect. The most is a drive's settings read,
/// which send every deck its three times, and QUANTIZE and its tempo range as kept.
pub const Effects = struct {
    list: [max]Effect = undefined,
    len: u8 = 0,

    pub const max = 5 * board.decks;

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
            const now: MonoNs = .from(change.t_ns);
            switch (change.control) {
                // A slider is where it stands: its place goes to the deck, which makes it a
                // tempo over its range and decides whether it moves the tempo (locked, or
                // not yet caught).
                .tempo => |deck| {
                    const d = &state.controls[@backingInt(deck)];
                    const place = core.control.tempo.place(config.control.sliders[@backingInt(deck)], config.control.tempo_hold, change.value);
                    if (d.slide(place, change.level)) effects.add(.{ .deck = .{ .deck = deck, .command = .{ .slide = place } } });
                },
                // TEMPO RANGE pressed: the deck takes its next range. A hand's change, kept on
                // a drive from what the deck reports.
                .tempo_range => |deck| if (!change.level and change.value != 0) {
                    state.changed +%= 1;
                    // the key's is the later word: a drive's range not yet sent is not owed
                    state.owed_range[@backingInt(deck)] = null;
                    effects.add(.{ .deck = .{ .deck = deck, .command = .tempo_range } });
                },
                // LOAD pressed with the browser open asks the disk thread to load the file
                // chosen on the page shown into the deck's lane; on a
                // folder, or on the first page (the sources), nothing. With the browser closed
                // it opens the browser on the source last used and asks nothing. Pressed again
                // before the first is ready, it asks again, and the disk thread lets the first
                // go. A key found down at a link's first reply, or the first after a gap, is a
                // level, not a press.
                .load => |deck| if (!change.level and change.value != 0) {
                    asked(state, if (deck == .left) .load_first else .load_second, 1, now, &effects);
                },
                .menu => if (!change.level and change.value != 0) asked(state, .menu, 1, now, &effects),
                .browse_push => if (!change.level and change.value != 0) asked(state, .activate, 1, now, &effects),
                // the machine's owner's: the controls thread hands it there, never here
                .standby => {},
                .browse_open => if (!change.level and change.value != 0) asked(state, .browser, 1, now, &effects),
                // USB1 and USB2: the browser on that socket's drive, at its first level.
                .usb_source => |socket| if (!change.level and change.value != 0) asked(state, switch (socket) {
                    .usb_1 => .source_first,
                    .usb_2 => .source_second,
                }, 1, now, &effects),
                // BACK, going down and coming up: one step back, and kept down in the browser
                // its first page, which the interface's step times. With a deck's SHIFT down it
                // is the decks, from anywhere. Found as it stands after a gap it is no press, and
                // ends a hold that was begun.
                .back => if (change.level) {
                    ui.unheld(&state.model, .back);
                } else if (change.value != 0 and shifted(state)) {
                    asked(state, .home, 1, now, &effects);
                } else asked(state, .back, @intFromBool(change.value != 0), now, &effects),
                // A socket's STOP key, going down and coming up: the interface's step times it,
                // and kept down its time it lets that socket's drive go. Found as it stands after
                // a gap it is no press, and ends one that was begun.
                .usb_stop => |socket| {
                    const action = ejectOf(socket);
                    if (change.level) ui.unheld(&state.model, action) else asked(state, action, @intFromBool(change.value != 0), now, &effects);
                },
                // the encoder's count, turned: the selection along the list it is in
                .browse => {
                    const last = state.browse_count;
                    state.browse_count = change.value;
                    if (change.level or last == null) return effects;
                    const delta: i16 = @bitCast(change.value -% last.?);
                    // with a deck's SHIFT down and the browser up, as many rows a step as are in
                    // sight
                    const rows: i16 = if (state.model.over == .browser and shifted(state)) targets.browser_rows_fit else 1;
                    asked(state, .next, delta *| rows, now, &effects);
                },
                // SHIFT: held, or let go into its cool-down, which is the knob's alone.
                // The deck is given only whether it is down.
                .shift => |deck| {
                    const d = &state.controls[@backingInt(deck)];
                    const was = d.down();
                    d.shift = d.shift.next(change.value != 0, now, deck_controls.cool_down_ns);
                    d.follow(now);
                    if (d.down() != was) effects.add(.{ .deck = .{ .deck = deck, .command = .{ .shift = d.down() } } });
                },
                // JOG MODE, the button printed "VINYL": held, the brake knob sets the lift;
                // let go, it cools down as SHIFT does. The deck is given nothing of it.
                .jog_mode => |deck| {
                    const d = &state.controls[@backingInt(deck)];
                    d.jog_mode = d.jog_mode.next(change.value != 0, now, deck_controls.cool_down_ns);
                    d.follow(now);
                },
                // TEMPO RESET pressed: the deck's rule, by SHIFT as the deck was sent it.
                .tempo_reset => |deck| {
                    if (!change.level and change.value != 0) effects.add(.{ .deck = .{ .deck = deck, .command = .tempo_reset } });
                },
                // The loop keys: each going down and coming up is an event on its deck's ring.
                // What a press does, whether it is refused, what a key held its time makes
                // and which end of a loop the jog moves while one is down are the deck's,
                // which alone knows its loop and holds its keys and SHIFT. A key found down
                // is no press.
                .loop_in => |deck| {
                    if (change.value == 0) {
                        effects.add(.{ .deck = .{ .deck = deck, .command = .loop_in_up } });
                    } else if (!change.level) effects.add(.{ .deck = .{ .deck = deck, .command = .loop_in } });
                },
                .loop_out => |deck| {
                    if (change.value == 0) {
                        effects.add(.{ .deck = .{ .deck = deck, .command = .loop_out_up } });
                    } else if (!change.level) effects.add(.{ .deck = .{ .deck = deck, .command = .loop_out } });
                },
                .reloop => |deck| if (!change.level and change.value != 0) {
                    effects.add(.{ .deck = .{ .deck = deck, .command = .reloop } });
                },
                // SLIP pressed: the deck's own level, which it turns over; with its SHIFT
                // down the deck turns its instant start.
                .slip => |deck| if (!change.level and change.value != 0) {
                    effects.add(.{ .deck = .{ .deck = deck, .command = .slip } });
                },
                // REV pressed and let go: the deck's own to read, by its SHIFT, its SLIP and
                // its direction as the press finds them. The press turns its direction over, or
                // begins a rev slip that the let-go ends (Core's deck spec, "Rev slip"). Found
                // up after a gap is its let-go too, as a pad's: a rev slip whose let-go the gap
                // lost ends, and a deck with none passes over it.
                .reverse => |deck| if (change.value == 0) {
                    effects.add(.{ .deck = .{ .deck = deck, .command = .reverse_up } });
                } else if (!change.level) {
                    effects.add(.{ .deck = .{ .deck = deck, .command = .reverse } });
                },
                // SEARCH forward and back, going down and coming up: the deck holds the key and
                // times it, a tap or a hold by when it comes up. Found down is no press; found
                // up is its let-go, which a deck that does not hold it passes over.
                inline .search_forward, .search_back => |deck, key| {
                    const way: core.deck.sent.Search = if (key == .search_forward) .forward else .back;
                    if (change.value == 0) {
                        effects.add(.{ .deck = .{ .deck = deck, .command = .{ .search_up = way } } });
                    } else if (!change.level) effects.add(.{ .deck = .{ .deck = deck, .command = .{ .search = way } } });
                },
                // A pad mode key pressed, a pad going down and a pad coming up are each the
                // deck's event: what a pad does is the deck's mode's, and which pads it
                // holds the deck's to know. A key or a pad found down is no press; a pad
                // found up is its let-go, which a deck that does not hold it passes over.
                .pad_mode => |key| if (!change.level and change.value != 0) {
                    effects.add(.{ .deck = .{ .deck = key.deck, .command = .{ .pad_mode = switch (key.key) {
                        .hot_cue => .hot_cue,
                        .beat_loop => .beat_loop,
                        .slip_loop => .slip_loop,
                        .beat_jump => .beat_jump,
                    } } } });
                },
                .pad => |pad| {
                    if (change.value == 0) {
                        effects.add(.{ .deck = .{ .deck = pad.deck, .command = .{ .pad_up = pad.n } } });
                    } else if (!change.level) effects.add(.{ .deck = .{ .deck = pad.deck, .command = .{ .pad = pad.n } } });
                },
                // 4 BEAT going down and coming up: what it does to a loop, with SHIFT or
                // without, and what it makes held its time, are the deck's.
                .four_beat => |deck| {
                    if (change.value == 0) {
                        effects.add(.{ .deck = .{ .deck = deck, .command = .four_beat_up } });
                    } else if (!change.level) effects.add(.{ .deck = .{ .deck = deck, .command = .four_beat } });
                },
                // CALL, MEMORY and DELETE: each press its event, the stored loops the deck's.
                .call_next => |deck| if (!change.level and change.value != 0) {
                    effects.add(.{ .deck = .{ .deck = deck, .command = .{ .loop_call = .next } } });
                },
                .call_previous => |deck| if (!change.level and change.value != 0) {
                    effects.add(.{ .deck = .{ .deck = deck, .command = .{ .loop_call = .previous } } });
                },
                .memory => |deck| if (!change.level and change.value != 0) {
                    effects.add(.{ .deck = .{ .deck = deck, .command = .loop_store } });
                },
                .delete => |deck| if (!change.level and change.value != 0) {
                    effects.add(.{ .deck = .{ .deck = deck, .command = .loop_delete } });
                },
                // QUANTIZE pressed, one key for every deck: both are sent the other of what the
                // decks have, so none is left apart by an event it lost. A hand's change, kept
                // on a drive from what the decks report.
                .quantize => if (!change.level and change.value != 0) {
                    state.changed +%= 1;
                    for (std.enums.values(board.Deck)) |deck| effects.add(.{ .deck = .{ .deck = deck, .command = .{ .quantize = !state.kept.quantize } } });
                },
                .on_air => |deck| state.on_air[@backingInt(deck)] = change.value != 0,
                // VINYL SPEED ADJUST: the brake, the start or the lift, whichever it sets now,
                // once it has caught the value; a turn past its dead band shows the overlay.
                .vinyl_speed => |deck| {
                    const d = &state.controls[@backingInt(deck)];
                    const was = d.vinyl.times;
                    const turn = d.turned(change.value, change.level, now);
                    if (turn.seen) ui.adjusted(scene, &state.model, @backingInt(deck), now);
                    if (turn.moved) {
                        state.changed +%= 1;
                        timesSent(&effects, deck, was, d.vinyl.times);
                    }
                },
            }
        },
        .decks => |decks| {
            // What each knob sets, again: a cool-down of SHIFT or JOG MODE ended. It moves
            // no level the deck is given.
            const now_ns = decks.since_start_ms * std.time.ns_per_ms;
            const now: MonoNs = .from(now_ns);
            for (&state.controls) |*d| d.follow(now);
            // a hold of the interface's whose time is up
            given(state, &.tick(now), &effects);
            // a finger held still past the settling time: its press made where it rests
            if (state.press.due(now_ns)) |at| touched(state, at, .press, now, &effects);
            // what the decks hold that a drive keeps: once a hand has changed anything, a deck's
            // answer to its key is a hand's change too
            if (!std.meta.eql(state.kept, decks.kept)) {
                state.kept = decks.kept;
                if (state.changed != 0) state.changed +%= 1;
            }
            // a load heard long enough is a play: asked at every tick until the ring takes it
            for (&state.plays, decks.playing, state.on_air, on_air_sure, std.enums.values(board.Deck)) |*meter, seen, on_air, sure, deck| {
                meter.tick(if (seen.of) |of| @bitCast(of) else null, .from(now_ns), seen.playing, if (sure and state.mixer_answers) on_air else null);
                if (meter.due()) |of| effects.add(.{ .disk = .{ .played = .{ .deck = deck, .loaded = @bitCast(of) } } });
            }
        },
        // A link's device answers, or has stopped: what the mixer says is heard stands only while
        // it does, and a key that was down may have come up since, so its hold ends.
        .link => |link| {
            if (link.id == .mixer) state.mixer_answers = link.answers;
            if (!link.answers) switch (link.id) {
                .erp => for (std.enums.values(board.usb.Socket)) |socket| ui.unheld(&state.model, ejectOf(socket)),
                .mixer => ui.unheld(&state.model, .back),
                else => {},
            };
        },
        .warm_start => |from| {
            const held = from orelse mixer_frame.Held{};
            state.mixer = held.settings;
            state.attenuator_left = held.attenuator_left;
        },
        .play_asked => |deck| state.plays[@backingInt(deck)].taken(),
        // A touch's report. Settled here into a press, it is the interface's input: what it
        // lands on and what that shows is Core's step, and what a part of a deck's panel or
        // a row of the menu does to this program is `pressedPart` and `pressedRow`.
        .touch => |t| {
            const now: MonoNs = .from(t.t_ns);
            const pressed = state.press.next(t.at, state.touching, t.t_ns);
            state.touching = t.at != null;
            // a press acts at its settled place; any other report only keeps up what it covers
            if (pressed) |at| touched(state, at, .press, now, &effects) else if (t.at) |at| touched(state, at, .move, now, &effects);
        },
        // the kernel's own release of a key is not read once its node has gone
        .keyboard_gone => ui.unheld(&state.model, .back),
        .touch_gone => {
            state.press = .{};
            state.touching = false;
        },
        .listing => |page| ui.listed(&state.model, summary(page)),
        .pairing => |p| {
            state.serving = p != null;
            const box: ui.Pairing = if (p) |of| .{ .standing = of.code != null, .ended = of.ended != null, .ended_at = .from(of.ended_ns) } else .{};
            ui.paired(&state.model, box);
        },
        .browse_refused => ui.refused(&state.model),
        // A pointing device's input is the interface's as it is: where a motion or a notch
        // puts the selection and what a button does are Core's step, and what a press leaves
        // is carried out as a touch's is.
        .pointer => |p| {
            const now: MonoNs = .from(p.t_ns);
            const happened: ui.Input = switch (p.what) {
                .motion => |by| .happened(now, .motion, .{ .dx = by.dx, .dy = by.dy }),
                .button => |b| .happened(now, .button, .{ .button = b.button, .down = b.down }),
                .wheel => |notches| .happened(now, .wheel, .{ .notches = notches }),
                .device => |present| .happened(now, .device, .{ .kind = .pointer, .present = present }),
            };
            given(state, &happened, &effects);
        },
        // A key is the interface's as it is: what it asks is Core's table, and what that
        // leaves is carried out as a touch's press is.
        .key => |k| {
            const happened: ui.Input = .happened(.from(k.t_ns), .key, k.pressed);
            given(state, &happened, &effects);
        },
        // A drive's settings, applied only if no hand has changed anything since the start
        // (else what is held stands, and the disk thread writes it over the file): each
        // deck's times and lock, the knob catching up to them; the jogs' display and rings,
        // the mixer's settings, QUANTIZE and each deck's tempo range. Not a hand's change.
        .preferences => |read| {
            if (state.changed != 0) {
                // no hand has said where the attenuator stands: the drive's word is the first
                if (state.attenuator_left) {
                    state.attenuator_left = false;
                    state.mixer.master_attenuator = read.mixer.master_attenuator;
                    state.changed +%= 1;
                }
                return effects;
            }
            state.jog_display = read.jog_display;
            state.end_warning = read.end_warning;
            state.mixer = read.mixer;
            state.attenuator_left = false;
            for (&state.controls, read.deck, std.enums.values(board.Deck)) |*d, kept, deck| {
                const was = d.vinyl.times;
                d.vinyl.apply(kept);
                timesSent(&effects, deck, was, d.vinyl.times);
                effects.add(.{ .deck = .{ .deck = deck, .command = .{ .quantize = read.quantize } } });
                effects.add(.{ .deck = .{ .deck = deck, .command = .{ .tempo_range_kept = read.tempo_range[@backingInt(deck)] } } });
            }
        },
    }
    return effects;
}

/// The model at the program's start: the menu opens on INFO, and each tab has its rows.
const start: ui.Model = made: {
    var model: ui.Model = .{ .tab = @backingInt(menus.Tab.info) };
    for (std.enums.values(menus.Tab)) |tab| model.tab_rows[@backingInt(tab)] = menus.rows(tab);
    break :made model;
};

/// The settings menu while it is shown, under the browser or not: what the screen draws.
pub fn menuShown(state: *const State) ?menus.Menu {
    const model = &state.model;
    if (model.over != .menu and !model.beneath) return null;
    return .{ .tab = @fromBackingInt(model.tab), .scroll = model.scroll };
}

/// The browser while it is shown: what the screen draws its choice from.
pub fn browserShown(state: *const State) ?targets.Browser {
    const browser = &state.model.browser;
    if (state.model.over != .browser) return null;
    return .{ .generation = browser.listing.generation, .selected = browser.selected, .scroll = browser.scroll, .pending = browser.pending };
}

/// Whether what LOAD would load is a track: the chosen row of the browser, while it is shown.
pub fn trackChosen(state: *const State) bool {
    return state.model.over == .browser and state.model.browser.file() != null;
}

/// When a deck's panel last began to show and was last adjusted: the screen's.
pub fn panelTimes(state: *const State, deck: board.Deck) overlay_times.Times {
    return state.model.panels[@backingInt(deck)].times(scene);
}

/// The target the selection's mark is on at a time, null while none shows: the screen's.
pub fn focused(state: *const State, now: MonoNs) ?ui.Target {
    return ui.focused(scene, &state.model, now);
}

/// The interface's action of a socket's STOP key.
fn ejectOf(socket: board.usb.Socket) ui.Action {
    return switch (socket) {
        .usb_1 => .eject_first,
        .usb_2 => .eject_second,
    };
}

/// Whether either deck's SHIFT is down: what a control that is no deck's goes by.
pub fn shifted(state: *const State) bool {
    return for (&state.controls) |*deck| {
        if (deck.down()) break true;
    } else false;
}

/// An action a control asks of the interface, at a time.
fn asked(state: *State, action: ui.Action, value: i16, now: MonoNs, effects: *Effects) void {
    given(state, &.happened(now, .action, .{ .action = action, .value = value }), effects);
}

/// A touch's report at `at`: its press, or a finger that only keeps up what it covers.
fn touched(state: *State, at: touch.Point, phase: ui.Input.Phase, now: MonoNs, effects: *Effects) void {
    const most = std.math.maxInt(i16);
    const place: ui.Input.Place = .{ .x = @intCast(std.math.clamp(at.x, -most, most)), .y = @intCast(std.math.clamp(at.y, -most, most)) };
    given(state, &.happened(now, .touch, .{ .place = place, .phase = phase }), effects);
}

/// One input of the interface's: Core's step on the model, and what it leaves carried out.
fn given(state: *State, input: *const ui.Input, effects: *Effects) void {
    var left: ui.Effects = .{};
    ui.step(scene, &state.model, input, &left);
    for (left.slice()) |effect| carry(state, effect, effects);
}

/// What the interface's step left, as this program does it: a page or a load asked of the
/// disk thread, a stick ejected, the pairing code ended, and what a part of a deck's panel
/// or a row of the menu does here.
fn carry(state: *State, effect: ui.Effect, effects: *Effects) void {
    const of = effect.of;
    const choice: disk.browser.Selection = .{ .generation = of.generation, .row = of.row };
    switch (effect.what) {
        .up => effects.add(.{ .disk = .{ .browse = .{ .up = of.generation } } }),
        .previous => effects.add(.{ .disk = .{ .browse = .{ .previous = of.generation } } }),
        .next => effects.add(.{ .disk = .{ .browse = .{ .next = of.generation } } }),
        .refresh => effects.add(.{ .disk = .{ .browse = .{ .refresh = of.generation } } }),
        .enter => effects.add(.{ .disk = .{ .browse = .{ .enter = choice } } }),
        .source => effects.add(.{ .disk = .{ .browse = .{ .source = .{ .generation = of.generation, .of = .{ .drive = @fromBackingInt(@intCast(of.row)) } } } } }),
        .sources => effects.add(.{ .disk = .{ .browse = .{ .sources = of.generation } } }),
        // the first page's rows are the sources in their order: the row is a stick's socket
        .eject => switch (disk.browser.Source.all[of.row]) {
            .drive => |socket| effects.add(.{ .disk = .{ .eject = .{ .socket = socket } } }),
            .peer => {},
        },
        // a source with a key of its own is a socket, by its number
        .eject_source => effects.add(.{ .disk = .{ .eject = .{ .socket = @fromBackingInt(@intCast(of.row)) } } }),
        .load => effects.add(.{ .disk = .{ .load = .{ .deck = @fromBackingInt(@intCast(of.deck)), .choice = choice } } }),
        .cancel => effects.add(.{ .net = .cancel }),
        .part => pressedPart(state, @fromBackingInt(@intCast(of.deck)), @fromBackingInt(@intCast(of.row)), effects),
        .row => pressedRow(state, @fromBackingInt(of.tab), of.row, effects),
        // this program asks no question and has no tool at work
        .answered, .stop, .read => unreachable,
    }
}

/// A part of a deck's panel pressed while the panel is whole: a preset sets brake and start,
/// and the knob catches up with it; the lock toggles, and unlocked the knob catches up. While
/// locked the lock is the only part; BEAT and the fractions are refused until a deck has a
/// beat grid.
fn pressedPart(state: *State, deck: board.Deck, part: targets.Part, effects: *Effects) void {
    const s = &state.controls[@backingInt(deck)].vinyl;
    if (s.locked and part != .lock) return;
    const preset: core.control.vinyl.Preset = switch (part) {
        .lock => {
            s.toggleLock();
            state.changed +%= 1;
            return;
        },
        .immediate => .immediate,
        .turntable => .turntable,
        .power => .power,
        .beat, .eighth, .quarter, .half, .one => return,
        // the knob's rows: a touch does nothing to them, and no target is one of them
        .brake, .start, .lift => return,
    };
    const was = s.times;
    s.choose(preset);
    state.changed +%= 1;
    timesSent(effects, deck, was, s.times);
}

/// A row of the menu's tab pressed: PAIR asks for a code while the network thread serves,
/// DECK's and MIXER's rows step their setting, and FILES puts up the browser.
fn pressedRow(state: *State, tab: menus.Tab, row: u8, effects: *Effects) void {
    switch (menus.partOf(tab, row) orelse return) {
        .pair => if (state.serving) effects.add(.{ .net = .pair }),
        .jog_display => {
            state.jog_display = nextOf(state.jog_display);
            state.changed +%= 1;
        },
        .end_warning => {
            state.end_warning = !state.end_warning;
            state.changed +%= 1;
        },
        .files => ui.browsed(&state.model),
        .mixer => |setting| {
            stepMixer(state, setting);
            state.changed +%= 1;
        },
    }
}

/// A page as the interface's model takes it, without its rows: which of them OPEN enters,
/// and on the first page which are a present stick's, whose right end ejects it.
fn summary(page: *const disk.browser.View) ui.Listing {
    var listing: ui.Listing = .{ .generation = page.generation, .count = page.count, .ready = page.state == .ready, .inside = page.place != null, .up = page.up, .before = page.before, .after = page.after };
    for (page.rows[0..page.count], 0..) |row, i| {
        if (!row.opens()) continue;
        const bit = @as(u32, 1) << @intCast(i);
        listing.opens |= bit;
        if (page.place == null and disk.browser.Source.all[i] == .drive) listing.ejects |= bit;
    }
    return listing;
}

/// A touch on MIXER's row: its setting to its next value, round to its first. The master
/// attenuator's, while where it stands is not known, to its first.
fn stepMixer(state: *State, row: menus.MixerRow) void {
    if (row == .master_attenuator and state.attenuator_left) {
        state.attenuator_left = false;
        state.mixer.master_attenuator = .db0;
        return;
    }
    switch (row) {
        inline else => |setting| {
            const held = &@field(state.mixer, @tagName(setting));
            held.* = nextOf(held.*);
        },
    }
}

/// The value after `v` among its enum's, round to the first; the other of on and off.
fn nextOf(v: anytype) @TypeOf(v) {
    if (@TypeOf(v) == bool) return !v;
    const values = comptime std.enums.values(@TypeOf(v));
    for (values, 0..) |each, i| if (each == v) return values[(i + 1) % values.len];
    unreachable;
}

/// What the decks hold that a drive keeps, as their reports last said it: QUANTIZE, the
/// left deck's for both, and each deck's tempo range. Before a deck reports it is as the
/// settings have it, which a deck begins with.
pub const Kept = struct {
    quantize: bool = (disk.preferences.Preferences{}).quantize,
    tempo_range: [board.decks]u8 = (disk.preferences.Preferences{}).tempo_range,
};

/// A deck's levels as the controls hold them, each as the event that sets it: what a deck
/// that lost an event is sent afresh, so that none it lost stays wrong. QUANTIZE is the
/// decks' own as the left deck last reported it, one key's for both. A tempo range is each
/// deck's own, and no deck is sent its own back: only a drive's kept range whose event was
/// dropped (`State.owed_range`). The slider is among them once it has been read. A key's
/// press that was lost stays lost.
pub const Levels = struct {
    list: [most]engine.Command = undefined,
    len: u8 = 0,

    pub const most = 7;

    pub fn slice(self: *const Levels) []const engine.Command {
        return self.list[0..self.len];
    }
};

pub fn levels(state: *const State, deck: board.Deck) Levels {
    const d = state.controls[@backingInt(deck)];
    const t = d.vinyl.times;
    var out: Levels = .{};
    for ([_]engine.Command{
        .{ .shift = d.down() },
        .{ .brake_ms = t.brake_ms },
        .{ .start_ms = t.start_ms },
        .{ .lift_ms = t.lift_ms },
        .{ .quantize = state.kept.quantize },
    }) |command| {
        out.list[out.len] = command;
        out.len += 1;
    }
    if (state.owed_range[@backingInt(deck)]) |range| {
        out.list[out.len] = .{ .tempo_range_kept = range };
        out.len += 1;
    }
    if (d.slider) |place| {
        out.list[out.len] = .{ .slide = place };
        out.len += 1;
    }
    return out;
}

/// An event its deck's ring had no room for, dropped. A drive's kept tempo range is owed the
/// deck, and sent with its levels.
pub fn unsent(state: *State, deck: board.Deck, command: engine.Command) void {
    switch (command) {
        .tempo_range_kept => |range| state.owed_range[@backingInt(deck)] = range,
        else => {},
    }
}

/// A deck's levels (`levels`) are on its ring: no drive's range is owed it.
pub fn levelsSent(state: *State, deck: board.Deck) void {
    state.owed_range[@backingInt(deck)] = null;
}

/// Each of a deck's vinyl times that moved, sent it as its event.
fn timesSent(effects: *Effects, deck: board.Deck, was: core.control.vinyl.Times, now: core.control.vinyl.Times) void {
    if (now.brake_ms != was.brake_ms) effects.add(.{ .deck = .{ .deck = deck, .command = .{ .brake_ms = now.brake_ms } } });
    if (now.start_ms != was.start_ms) effects.add(.{ .deck = .{ .deck = deck, .command = .{ .start_ms = now.start_ms } } });
    if (now.lift_ms != was.lift_ms) effects.add(.{ .deck = .{ .deck = deck, .command = .{ .lift_ms = now.lift_ms } } });
}

/// The settings kept on a drive, as the disk thread is given them: what the controls hold,
/// and the decks' own as their reports say it.
pub fn preferences(state: *const State) disk.preferences.Preferences {
    var out: disk.preferences.Preferences = .{ .jog_display = state.jog_display, .end_warning = state.end_warning, .mixer = state.mixer, .attenuator_left = state.attenuator_left, .quantize = state.kept.quantize, .tempo_range = state.kept.tempo_range };
    for (&out.deck, state.controls) |*vinyl, d| vinyl.* = d.vinyl.kept();
    return out;
}

const testing = std.testing;
const Knob = core.control.vinyl.Knob;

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

/// The thread's tick at `ms`.
fn tickAt(ms: u64) Input {
    return heldAt(ms, .{});
}

/// The thread's tick at `ms`, the decks holding `kept`.
fn heldAt(ms: u64, kept: Kept) Input {
    return .{ .decks = .{ .since_start_ms = ms, .kept = kept } };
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

/// A deck's events and nothing else, in their order.
fn expectCommands(deck: board.Deck, commands: []const engine.Command, effects: Effects) !void {
    try testing.expectEqual(commands.len, effects.slice().len);
    for (commands, effects.slice()) |command, effect| try testing.expectEqual(Effect{ .deck = .{ .deck = deck, .command = command } }, effect);
}

test "a TEMPO slider moved gives its deck where it stands, and the other deck nothing" {
    var state: State = .{};
    // the left slider at its top stop: the whole of its travel, slower
    try expectCommand(.left, .{ .slide = -1_000_000 }, step(&state, changed(.{ .tempo = .left }, 16354)));
    // the right slider at its bottom stop: the whole of its travel, faster
    try expectCommand(.right, .{ .slide = 1_000_000 }, step(&state, changed(.{ .tempo = .right }, 15)));
}

test "TEMPO RANGE is sent its deck at a press, a hand's change kept as the decks report their ranges; found down after a gap, and let go, are nothing" {
    var state: State = .{};
    try expectCommand(.left, .tempo_range, step(&state, changedAt(.{ .tempo_range = .left }, 1, 10)));
    try testing.expectEqual(@as(u32, 1), state.changed);
    // the decks' answer is a change too, once
    for (0..2) |_| try expectNothing(step(&state, heldAt(0, .{ .tempo_range = .{ 3, 0 } })));
    try testing.expectEqual(@as(u32, 2), state.changed);
    try testing.expectEqual([2]u8{ 3, 0 }, preferences(&state).tempo_range);
    // a drive's file after the press is not applied
    try expectNothing(step(&state, .{ .preferences = .{ .tempo_range = .{ 0, 0 } } }));
    try expectNothing(step(&state, changedAt(.{ .tempo_range = .left }, 0, 20)));
    try expectCommand(.right, .tempo_range, step(&state, changedAt(.{ .tempo_range = .right }, 1, 30)));
    try expectNothing(step(&state, level(.{ .tempo_range = .left }, 1)));
    try expectNothing(step(&state, changed(.{ .tempo_range = .left }, 0)));
    try expectCommand(.left, .tempo_range, step(&state, changed(.{ .tempo_range = .left }, 1)));
}

test "a slider at rest in its centre is at 0, the track's own speed, once: its wandering there gives nothing more; a level is given again" {
    var state: State = .{};
    try expectCommand(.left, .{ .slide = 0 }, step(&state, level(.{ .tempo = .left }, 8130)));
    for ([_]u16{ 8131, 8128, 8140, 8100, 8130 }) |reading| try expectNothing(step(&state, changed(.{ .tempo = .left }, reading)));
    // the link's replies were lost and it answers again: the slider has not moved, and is
    // where it stands
    try expectCommand(.left, .{ .slide = 0 }, step(&state, level(.{ .tempo = .left }, 8130)));
    // out of the hold it is another place
    try expectCommand(.left, .{ .slide = -123 }, step(&state, changed(.{ .tempo = .left }, 8130 + 97)));
}

test "JOG MODE pressed gives the deck nothing: held it only turns the brake knob to the lift" {
    var state: State = .{};
    try expectNothing(step(&state, changed(.{ .jog_mode = .left }, 1)));
    try testing.expectEqual(Knob.lift, state.controls[0].vinyl.sets);
    try expectNothing(step(&state, changed(.{ .jog_mode = .left }, 0)));
}

test "SHIFT is given the deck down at once and up at once: its cool-down is the knob's alone" {
    var state: State = .{};
    try expectCommand(.right, .{ .shift = true }, step(&state, changedAt(.{ .shift = .right }, 1, 100)));
    try expectCommand(.right, .{ .shift = false }, step(&state, changedAt(.{ .shift = .right }, 0, 200)));
    // up told again as a level: nothing
    try expectNothing(step(&state, level(.{ .shift = .right }, 0)));
    // nor the tick that ends the cool-down
    try expectNothing(step(&state, tickAt(200 + config.control.shift_cool_down_ms)));
}

test "the browse count is kept while no view is open, without another action" {
    var state: State = .{};
    try expectNothing(step(&state, changed(.browse, 0x8001)));
    try expectNothing(step(&state, level(.browse, 0x8000)));
    try testing.expectEqual(@as(u16, 0x8000), state.browse_count.?);
    try testing.expect(browserShown(&state) == null and menuShown(&state) == null);
}

fn listedPage(generation: u32) disk.browser.View {
    var page: disk.browser.View = .{ .generation = generation, .state = .ready, .place = .{ .drive = .usb_1 }, .count = core.constants.browser.rows_most };
    for (&page.rows) |*row| row.* = .{ .name = .cut("track.wav"), .what = .file };
    return page;
}

/// The browser's first page, the sources standing so.
fn firstPage(generation: u32, now: disk.browser.Sources) disk.browser.View {
    var page: disk.browser.View = .{ .generation = generation };
    page.offer(now);
    return page;
}

test "the navigator highlights by encoder and touch, and LOAD names that page and row for either deck" {
    var state: State = .{};
    const page = listedPage(73);
    _ = step(&state, .{ .listing = &page });
    _ = step(&state, level(.browse, 0xfffe));
    try expectNothing(step(&state, level(.browse_open, 1)));
    try testing.expect(browserShown(&state) == null);
    _ = step(&state, changed(.browse_open, 1));
    _ = step(&state, changed(.browse, 0xffff));
    _ = step(&state, changed(.browse, 0));
    try testing.expectEqual(@as(u8, 2), browserShown(&state).?.selected);
    _ = step(&state, changed(.browse, 10));
    try testing.expectEqual(@as(u8, 12), browserShown(&state).?.selected);
    try testing.expectEqual(@as(u8, 5), browserShown(&state).?.scroll);
    const row = targets.browserRow(1);
    _ = tap(&state, touchAt(row.x + 10, row.y + 10, 1));
    try testing.expectEqual(@as(u8, 6), browserShown(&state).?.selected);
    try expectDisk(.{ .load = .{ .deck = .left, .choice = .{ .generation = 73, .row = 6 } } }, step(&state, changed(.{ .load = .left }, 1)));
    try expectDisk(.{ .load = .{ .deck = .right, .choice = .{ .generation = 73, .row = 6 } } }, step(&state, changed(.{ .load = .right }, 1)));
    // Reopening a link reports its count as a level; it must not jump the highlight.
    _ = step(&state, level(.browse, 0x8000));
    try testing.expectEqual(@as(u8, 6), browserShown(&state).?.selected);
    _ = step(&state, changed(.browse, 0x7ff0));
    try testing.expectEqual(@as(u8, 0), browserShown(&state).?.selected);
    try testing.expectEqual(@as(u8, 0), browserShown(&state).?.scroll);
}

test "each of the navigator's page buttons names the page it was touched on" {
    var state: State = .{};
    var page = listedPage(41);
    page.up = true;
    page.before = true;
    page.after = true;
    var ns: u64 = 1;
    inline for (.{ .up, .previous, .next, .refresh }) |button| {
        _ = step(&state, .{ .listing = &page });
        _ = step(&state, changed(.browse_open, 1));
        const b = targets.browserButton(button);
        try expectDisk(.{ .browse = @unionInit(disk.browser.Action, @tagName(button), 41) }, tap(&state, touchAt(b.x + 5, b.y + 5, ns)));
        _ = step(&state, lifted(ns + 1));
        // closed: put up again, it may ask again of the page that never came
        _ = step(&state, changed(.browse_open, 1));
        ns += 2;
    }
}

test "the navigator enters directories, blocks loads while navigation waits, and discards a stale highlight" {
    var state: State = .{};
    var page = listedPage(5);
    page.rows[0].what = .folder;
    _ = step(&state, .{ .listing = &page });
    _ = step(&state, changed(.browse_open, 1));
    try expectNothing(step(&state, changed(.{ .load = .left }, 1)));
    try expectDisk(.{ .browse = .{ .enter = .{ .generation = 5, .row = 0 } } }, step(&state, changed(.browse_push, 1)));
    try testing.expect(browserShown(&state).?.pending);
    try expectNothing(step(&state, changed(.browse_push, 1)));
    try expectNothing(step(&state, changed(.{ .load = .left }, 1)));
    // A ring refusal restores the old page; the next press may try again.
    _ = step(&state, .browse_refused);
    try testing.expect(!browserShown(&state).?.pending);
    _ = step(&state, changed(.browse_push, 1));
    _ = step(&state, .{ .listing = &page });
    try testing.expect(browserShown(&state).?.pending);
    page.generation += 1;
    page.rows[0].what = .file;
    _ = step(&state, .{ .listing = &page });
    try testing.expect(!browserShown(&state).?.pending);
    try expectDisk(.{ .load = .{ .deck = .left, .choice = .{ .generation = 6, .row = 0 } } }, step(&state, changed(.{ .load = .left }, 1)));
    page = firstPage(page.generation + 1, .{});
    _ = step(&state, .{ .listing = &page });
    try expectNothing(step(&state, changed(.{ .load = .right }, 1)));
}

test "MENU opens settings, tabs and encoder scroll them, NETWORK opens files, and MENU returns from files" {
    var state: State = .{};
    try expectNothing(step(&state, level(.menu, 1)));
    try testing.expect(menuShown(&state) == null);
    _ = step(&state, changed(.menu, 1));
    try testing.expectEqual(menus.Tab.info, menuShown(&state).?.tab);
    // the first step shows the mark, the rest move the selection to the tab's last row
    _ = step(&state, level(.browse, 500));
    _ = step(&state, changed(.browse, 501));
    _ = step(&state, changed(.browse, 521));
    try testing.expectEqual(targets.scrollMost(menus.rows(.info)), menuShown(&state).?.scroll);
    const tab = targets.tabBox(@backingInt(menus.Tab.network));
    _ = tap(&state, touchAt(tab.x + 5, tab.y + 5, 1));
    try testing.expectEqual(menus.Menu{ .tab = .network }, menuShown(&state).?);
    _ = step(&state, lifted(2));
    const files = targets.rowBox(@backingInt(menus.NetworkRow.files));
    _ = tap(&state, touchAt(files.x + 5, files.y + 5, 3));
    try testing.expect(browserShown(&state) != null);
    _ = step(&state, changed(.menu, 1));
    try testing.expect(browserShown(&state) == null);
    try testing.expectEqual(menus.Tab.network, menuShown(&state).?.tab);
    _ = step(&state, changed(.menu, 1));
    try testing.expect(menuShown(&state) == null);
    _ = step(&state, changed(.menu, 1));
    try testing.expectEqual(menus.Tab.network, menuShown(&state).?.tab);
}

test "the browser put up from NETWORK's FILES row stands over the menu, which CLOSE shows again; put up by BROWSE it takes the menu's place" {
    var state: State = .{};
    menuOn(&state, .network);
    const files = targets.rowBox(@backingInt(menus.NetworkRow.files));
    _ = tap(&state, touchAt(files.x + 5, files.y + 5, 3));
    _ = step(&state, lifted(4));
    try testing.expect(browserShown(&state) != null);
    try testing.expectEqual(menus.Menu{ .tab = .network }, menuShown(&state).?);
    const close = targets.browserButton(.close);
    _ = tap(&state, touchAt(close.x + 5, close.y + 5, 5));
    _ = step(&state, lifted(6));
    try testing.expect(browserShown(&state) == null);
    try testing.expectEqual(menus.Menu{ .tab = .network }, menuShown(&state).?);
    _ = step(&state, changed(.browse_open, 1));
    try testing.expect(browserShown(&state) != null);
    try testing.expect(menuShown(&state) == null);
}

test "SYSTEM asks for pairing, CANCEL ends it, and an overlay takes touches before the menu" {
    var state: State = .{};
    _ = step(&state, .{ .pairing = .{} });
    menuOn(&state, .system);
    const pair = targets.rowBox(@backingInt(menus.SystemRow.pair));
    const asked_pair = tap(&state, touchAt(pair.x + 5, pair.y + 5, 1));
    try testing.expectEqual(@as(usize, 1), asked_pair.slice().len);
    try testing.expectEqual(net.Request.pair, asked_pair.list[0].net);
    _ = step(&state, lifted(2));
    _ = step(&state, .{ .pairing = .{ .code = .{ 1, 2, 3, 4, 5, 6 }, .until_ns = 100 * std.time.ns_per_s } });
    const cancel = targets.pairingBox(.cancel);
    const cancelled = tap(&state, touchAt(cancel.x + 5, cancel.y + 5, 3));
    try testing.expectEqual(net.Request.cancel, cancelled.list[0].net);
    _ = step(&state, lifted(4));
    _ = step(&state, .{ .pairing = .{} });
    const t = 100 * std.time.ns_per_s;
    _ = step(&state, level(.{ .vinyl_speed = .left }, 0));
    _ = step(&state, .{ .control = .{ .control = .{ .vinyl_speed = .left }, .value = 20, .t_ns = t, .level = false } });
    // The overlay covers the left of NETWORK's pair row. It must not start pairing.
    const taken = tap(&state, touchAt(pair.x + 5, pair.y + 5, t + overlay_times.pop_ns));
    for (taken.slice()) |effect| try testing.expect(effect != .net);
}

/// The menu put up on a tab: MENU, then a touch on the tab.
fn menuOn(state: *State, tab: menus.Tab) void {
    _ = step(state, changed(.menu, 1));
    const box = targets.tabBox(@backingInt(tab));
    _ = tap(state, touchAt(box.x + 5, box.y + 5, 1));
    _ = step(state, lifted(1));
}

fn expectDisk(request: disk.Request, effects: Effects) !void {
    try testing.expectEqual(@as(usize, 1), effects.slice().len);
    try testing.expectEqual(Effect{ .disk = request }, effects.slice()[0]);
}

const chosen_row: disk.browser.Selection = .{ .generation = 41, .row = 0 };

test "a track is chosen, which LOAD's lights say, on just the rows LOAD loads: a file of a folder, in the browser shown, with no page awaited" {
    var state: State = .{};
    const expectSame = struct {
        fn f(s: *const State, want: bool) !void {
            try testing.expectEqual(want, trackChosen(s));
            var tried = s.*;
            try testing.expectEqual(want, step(&tried, changed(.{ .load = .left }, 1)).slice().len != 0);
        }
    }.f;
    var page = listedPage(41);
    page.rows[1].what = .folder;
    _ = step(&state, .{ .listing = &page });
    try expectSame(&state, false);
    _ = step(&state, changed(.browse_open, 1));
    try expectSame(&state, true);
    _ = step(&state, level(.browse, 0));
    _ = step(&state, changed(.browse, 1));
    try expectSame(&state, false);
    _ = step(&state, changed(.browse, 0));
    try expectSame(&state, true);
    // the next page asked for and not come
    page.after = true;
    _ = step(&state, .{ .listing = &page });
    const next = targets.browserButton(.next);
    _ = tap(&state, touchAt(next.x + 5, next.y + 5, 1));
    try testing.expect(browserShown(&state).?.pending);
    try expectSame(&state, false);
    // the sources: a drive is not a track
    const first = firstPage(42, .{ .drives = @splat(.present) });
    _ = step(&state, .{ .listing = &first });
    try expectSame(&state, false);
}

test "LOAD pressed with the browser closed opens it on the source last used and asks nothing; with it open, a load of the chosen file" {
    var state: State = .{};
    const page = listedPage(41);
    _ = step(&state, .{ .listing = &page });
    _ = step(&state, changed(.menu, 1));
    try expectNothing(step(&state, changed(.{ .load = .left }, 1)));
    try testing.expect(browserShown(&state) != null and menuShown(&state) == null);
    try expectNothing(step(&state, changed(.{ .load = .left }, 0)));
    try expectDisk(.{ .load = .{ .deck = .left, .choice = chosen_row } }, step(&state, changed(.{ .load = .left }, 1)));
    try expectDisk(.{ .load = .{ .deck = .right, .choice = chosen_row } }, step(&state, changed(.{ .load = .right }, 1)));
    try expectNothing(step(&state, level(.{ .load = .right }, 1)));
}

test "USB1 and USB2 put the browser up on their socket's drive; let go, and found down after a gap, they do nothing" {
    for (std.enums.values(board.usb.Socket)) |socket| {
        var state: State = .{};
        var page: disk.browser.View = .{ .generation = 7 };
        page.offer(.{});
        _ = step(&state, .{ .listing = &page });
        const key: control_map.Control = .{ .usb_source = socket };
        try expectNothing(step(&state, level(key, 1)));
        try expectNothing(step(&state, changed(key, 0)));
        try testing.expect(browserShown(&state) == null);
        try expectDisk(.{ .browse = .{ .source = .{ .generation = 7, .of = .{ .drive = socket } } } }, step(&state, changed(key, 1)));
        try testing.expect(browserShown(&state) != null);
    }
}

test "BACK is the folder above, and kept down the first page; with a deck's SHIFT it is the decks, from a folder and from the menu; found down after a gap it is nothing, and ends its hold, as a silent link does" {
    const hold_ms = core.constants.ui.back_hold_ms;
    var page = listedPage(4);
    page.up = true;
    var state: State = .{};
    _ = step(&state, .{ .listing = &page });
    _ = step(&state, changed(.browse_open, 1));
    try expectNothing(step(&state, level(.back, 1)));
    try expectDisk(.{ .browse = .{ .up = 4 } }, step(&state, changedAt(.back, 1, 10)));
    page.generation = 5;
    _ = step(&state, .{ .listing = &page });
    try expectNothing(step(&state, tickAt(9 + hold_ms)));
    try expectDisk(.{ .browse = .{ .sources = 5 } }, step(&state, tickAt(10 + hold_ms)));
    try expectNothing(step(&state, changedAt(.back, 0, 20 + hold_ms)));

    page.generation = 6;
    _ = step(&state, .{ .listing = &page });
    try expectDisk(.{ .browse = .{ .up = 6 } }, step(&state, changedAt(.back, 1, 5_000)));
    page.generation = 7;
    _ = step(&state, .{ .listing = &page });
    try expectNothing(step(&state, level(.back, 1)));
    try expectNothing(step(&state, tickAt(9_000)));
    // and so is it with its link silent
    try expectDisk(.{ .browse = .{ .up = 7 } }, step(&state, changedAt(.back, 1, 10_000)));
    page.generation = 8;
    _ = step(&state, .{ .listing = &page });
    try expectNothing(step(&state, .{ .link = .{ .id = .mixer, .answers = false } }));
    try expectNothing(step(&state, tickAt(19_000)));

    // SHIFT let go counts no more, though its cool-down still stands for the knob
    page.generation = 9;
    _ = step(&state, .{ .listing = &page });
    _ = step(&state, changedAt(.{ .shift = .left }, 1, 20_000));
    _ = step(&state, changedAt(.{ .shift = .left }, 0, 20_100));
    try expectDisk(.{ .browse = .{ .up = 9 } }, step(&state, changedAt(.back, 1, 20_101)));

    for (std.enums.values(board.Deck)) |deck| for ([_]control_map.Control{ .browse_open, .menu }) |view| {
        var held: State = .{};
        _ = step(&held, .{ .listing = &page });
        _ = step(&held, changedAt(view, 1, 10));
        _ = step(&held, changedAt(.{ .shift = deck }, 1, 11));
        try expectNothing(step(&held, changedAt(.back, 1, 12)));
        try testing.expectEqual(.none, held.model.over);
        try expectNothing(step(&held, tickAt(9_000)));
    };
}

test "the selector turned with a deck's SHIFT down goes by as many rows as are in sight in the browser, and by one in the menu" {
    var page = listedPage(4);
    for ([_]bool{ false, true }) |shift| {
        var state: State = .{};
        _ = step(&state, .{ .listing = &page });
        _ = step(&state, changed(.browse_open, 1));
        _ = step(&state, level(.browse, 0x8000));
        if (shift) _ = step(&state, changedAt(.{ .shift = .right }, 1, 10));
        _ = step(&state, changedAt(.browse, 0x8001, 11));
        try testing.expectEqual(if (shift) targets.browser_rows_fit else 1, browserShown(&state).?.selected);
        _ = step(&state, changedAt(.browse, 0x8000, 12));
        try testing.expectEqual(0, browserShown(&state).?.selected);
        // let go, and its cool-down running: a row
        if (shift) _ = step(&state, changedAt(.{ .shift = .right }, 0, 12));
        _ = step(&state, changedAt(.browse, 0x8001, 13));
        try testing.expectEqual(1, browserShown(&state).?.selected);
        _ = step(&state, changedAt(.browse, 0x8000, 13));
        if (shift) _ = step(&state, changedAt(.{ .shift = .right }, 1, 13));
        _ = step(&state, changedAt(.menu, 1, 13));
        // the mark is shown already: one turn is one row
        _ = step(&state, changedAt(.browse, 0x8001, 14));
        try testing.expectEqual(1, focused(&state, .from(0)).?.index);
    }
}

test "a socket's STOP key kept down two seconds ejects that socket's drive, once; let go sooner, found down after a gap, and with its link silent before its time, it ejects nothing" {
    const hold_ms = core.constants.ui.eject_hold_ms;
    for (std.enums.values(board.usb.Socket)) |socket| {
        var state: State = .{};
        const key: control_map.Control = .{ .usb_stop = socket };
        try expectNothing(step(&state, changedAt(key, 1, 100)));
        try expectNothing(step(&state, tickAt(99 + hold_ms)));
        try expectDisk(.{ .eject = .{ .socket = socket } }, step(&state, tickAt(100 + hold_ms)));
        try expectNothing(step(&state, tickAt(200 + hold_ms)));
        try expectNothing(step(&state, changedAt(key, 0, 300 + hold_ms)));

        try expectNothing(step(&state, changedAt(key, 1, 10_000)));
        try expectNothing(step(&state, changedAt(key, 0, 9_999 + hold_ms)));
        try expectNothing(step(&state, tickAt(20_000)));

        // found down at a link's first reply; and a hold a gap broke off
        var found = changedAt(key, 1, 20_500);
        found.control.level = true;
        try expectNothing(step(&state, found));
        try expectNothing(step(&state, tickAt(30_000)));
        try expectNothing(step(&state, changedAt(key, 1, 40_000)));
        found.control.t_ns = 40_500 * std.time.ns_per_ms;
        try expectNothing(step(&state, found));
        try expectNothing(step(&state, tickAt(50_000)));
        // the gap read only after the hold's time
        try expectNothing(step(&state, changedAt(key, 1, 51_000)));
        found.control.t_ns = 59_000 * std.time.ns_per_ms;
        try expectNothing(step(&state, found));

        // its link silent, the key may have come up; the mixer's silence says nothing of it
        try expectNothing(step(&state, changedAt(key, 1, 60_000)));
        try expectNothing(step(&state, .{ .link = .{ .id = .erp, .answers = false } }));
        try expectNothing(step(&state, tickAt(70_000)));
        try expectNothing(step(&state, changedAt(key, 1, 80_000)));
        try expectNothing(step(&state, .{ .link = .{ .id = .mixer, .answers = false } }));
        try expectNothing(step(&state, .{ .link = .{ .id = .erp, .answers = true } }));
        try expectDisk(.{ .eject = .{ .socket = socket } }, step(&state, tickAt(80_000 + hold_ms)));
    }
}

test "on the browser's first page a touch on a present stick's row end ejects it; on an absent one, the desktop's, or a folder's row, it chooses the row" {
    var state: State = .{};
    var page = firstPage(12, .{ .drives = .{ .present, .absent }, .peer = true });
    _ = step(&state, .{ .listing = &page });
    _ = step(&state, changed(.browse_open, 1));
    const end_0 = targets.browserRowEnd(0);
    try expectDisk(.{ .eject = .{ .socket = .usb_1 } }, tap(&state, touchAt(end_0.x + 5, end_0.y + 5, 1)));
    _ = step(&state, touchAt(-1, -1, 2));
    _ = step(&state, .{ .touch = .{ .at = null, .t_ns = 2 } });
    const end_1 = targets.browserRowEnd(1);
    try expectNothing(tap(&state, touchAt(end_1.x + 5, end_1.y + 5, 3)));
    try testing.expectEqual(@as(u8, 1), browserShown(&state).?.selected);
    _ = step(&state, .{ .touch = .{ .at = null, .t_ns = 4 } });
    const end_2 = targets.browserRowEnd(2);
    try expectNothing(tap(&state, touchAt(end_2.x + 5, end_2.y + 5, 5)));
    try testing.expectEqual(@as(u8, 2), browserShown(&state).?.selected);
    // in a stick's folder a row's end is the row
    _ = step(&state, .{ .touch = .{ .at = null, .t_ns = 6 } });
    const files = listedPage(13);
    _ = step(&state, .{ .listing = &files });
    try expectNothing(tap(&state, touchAt(end_0.x + 5, end_0.y + 5, 7)));
}

test "LOAD on the browser's first page, the sources, asks nothing" {
    var state: State = .{};
    var page = firstPage(9, .{});
    _ = step(&state, .{ .listing = &page });
    _ = step(&state, changed(.browse_open, 1));
    try expectNothing(step(&state, changed(.{ .load = .left }, 1)));
    // a source to enter is no file either: the knob's push asks for it
    page = firstPage(9, .{ .drives = .{ .present, .absent } });
    _ = step(&state, .{ .listing = &page });
    try expectDisk(.{ .browse = .{ .enter = .{ .generation = 9, .row = 0 } } }, step(&state, changed(.browse_push, 1)));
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

/// A finger held still at a touch's place for the reports its press takes: what the last of
/// them gives.
fn tap(state: *State, input: Input) Effects {
    for (1..config.control.touch_settle) |_| _ = step(state, input);
    return step(state, input);
}

/// The time VINYL SPEED ADJUST sets as `knob` at `reading`.
fn knobMs(reading: u16, knob: Knob) u16 {
    return @intCast(core.control.catchup.value(deck_controls.knob_line, core.control.Vinyl.curve(knob), reading));
}

/// The knob's reading that sets `ms` or more as the lift, the least.
fn liftReadingOf(ms: u32) u16 {
    var r: u16 = 0;
    while (knobMs(r, .lift) < ms) r += 1;
    return r;
}

test "VINYL SPEED ADJUST sets the brake, given the deck; with SHIFT held or in its cool-down the start; with JOG MODE held the lift; each once caught up" {
    var state: State = .{};
    // power-on: the knob on the brake's 0, a level: caught, nothing given
    try expectNothing(step(&state, level(.{ .vinyl_speed = .left }, 0)));
    try testing.expect(state.controls[0].vinyl.knob.caught);
    try expectCommand(.left, .{ .brake_ms = knobMs(200, .brake) }, step(&state, knobAt(.left, 200, 1_000)));
    // SHIFT held: the start, at 0, which the knob at 200 must come back to
    _ = step(&state, changedAt(.{ .shift = .left }, 1, 1_100));
    try expectNothing(step(&state, knobAt(.left, 300, 1_200)));
    // on the start's 0: caught, and nothing moved
    try expectNothing(step(&state, knobAt(.left, 0, 1_300)));
    try testing.expect(state.controls[0].vinyl.knob.caught);
    try expectCommand(.left, .{ .start_ms = knobMs(100, .start) }, step(&state, knobAt(.left, 100, 1_400)));
    // SHIFT let go: still the start through its cool-down
    _ = step(&state, changedAt(.{ .shift = .left }, 0, 1_500));
    try expectCommand(.left, .{ .start_ms = knobMs(120, .start) }, step(&state, knobAt(.left, 120, 1_600)));
    // the cool-down over at the tick: the brake again, which the knob must reach
    _ = step(&state, tickAt(1_500 + config.control.shift_cool_down_ms));
    try expectNothing(step(&state, knobAt(.left, 150, 2_100)));
    try expectCommand(.left, .{ .brake_ms = knobMs(220, .brake) }, step(&state, knobAt(.left, 220, 2_200)));
    // JOG MODE held: the lift, caught when the knob reaches it
    _ = step(&state, changedAt(.{ .jog_mode = .left }, 1, 2_300));
    const lift = liftReadingOf((core.control.vinyl.Times{}).lift_ms);
    try expectNothing(step(&state, knobAt(.left, lift + 20, 2_400)));
    try expectCommand(.left, .{ .lift_ms = knobMs(lift - 10, .lift) }, step(&state, knobAt(.left, lift - 10, 2_500)));
    // let go, and its cool-down over: the brake again, not caught
    _ = step(&state, changedAt(.{ .jog_mode = .left }, 0, 2_600));
    _ = step(&state, tickAt(2_600 + config.control.shift_cool_down_ms));
    try testing.expectEqual(Knob.brake, state.controls[0].vinyl.sets);
    try testing.expect(!state.controls[0].vinyl.knob.caught);
}

test "a knob's wobble within its dead band is nothing: no value moves and the overlay is not kept up" {
    var state: State = .{};
    _ = step(&state, level(.{ .vinyl_speed = .right }, 0));
    try expectCommand(.right, .{ .brake_ms = knobMs(400, .brake) }, step(&state, knobAt(.right, 400, 5_000)));
    const overlay = panelTimes(&state, .right);
    for ([_]u16{ 401, 399, 400 + config.control.knob_dead_band, 400 - config.control.knob_dead_band }) |r| {
        try expectNothing(step(&state, knobAt(.right, r, 6_000)));
    }
    try testing.expectEqual(overlay, panelTimes(&state, .right));
    try testing.expectEqual(@as(u32, 1), state.changed);
}

test "a turn of VINYL SPEED ADJUST shows its deck's overlay; the knob's first reading, a level, does not" {
    var state: State = .{};
    _ = step(&state, level(.{ .vinyl_speed = .left }, 300));
    try testing.expectEqual(overlay_times.Times{}, panelTimes(&state, .left));
    const t: u64 = 5 * std.time.ns_per_s;
    _ = step(&state, .{ .control = .{ .control = .{ .vinyl_speed = .left }, .value = 310, .t_ns = t, .level = false } });
    try testing.expectEqual(overlay_times.Times{ .shown_ns = t, .adjusted_ns = t }, panelTimes(&state, .left));
    _ = step(&state, .{ .control = .{ .control = .{ .vinyl_speed = .left }, .value = 320, .t_ns = t + 1_000, .level = false } });
    try testing.expectEqual(overlay_times.Times{ .shown_ns = t, .adjusted_ns = t + 1_000 }, panelTimes(&state, .left));
    try testing.expectEqual(overlay_times.Times{}, panelTimes(&state, .right));
}

test "the overlay's lock: touched on the whole panel it locks; the knob then sets and gives nothing but still shows the panel; unlocked, the knob catches up" {
    var state: State = .{};
    const t: u64 = 5 * std.time.ns_per_s;
    _ = step(&state, level(.{ .vinyl_speed = .left }, 0));
    _ = step(&state, .{ .control = .{ .control = .{ .vinyl_speed = .left }, .value = 20, .t_ns = t, .level = false } });
    const whole = t + overlay_times.pop_ns;
    try expectNothing(tap(&state, touchOn(.left, .lock, whole - 1)));
    _ = step(&state, lifted(whole - 1));
    try testing.expect(!state.controls[0].vinyl.locked);
    try expectNothing(tap(&state, touchOn(.left, .lock, whole)));
    try testing.expect(state.controls[0].vinyl.locked);
    try expectNothing(tap(&state, touchOn(.left, .lock, whole + 10)));
    try testing.expect(state.controls[0].vinyl.locked);
    try testing.expectEqual(whole + 10, panelTimes(&state, .left).adjusted_ns);
    _ = step(&state, lifted(whole + 20));
    const held = state.controls[0].vinyl.times;
    try expectNothing(tap(&state, touchOn(.left, .power, whole + 25)));
    _ = step(&state, lifted(whole + 25));
    try expectNothing(step(&state, .{ .control = .{ .control = .{ .vinyl_speed = .left }, .value = config.control.vinyl_top, .t_ns = whole + 30, .level = false } }));
    try testing.expectEqual(held, state.controls[0].vinyl.times);
    try testing.expectEqual(whole + 30, panelTimes(&state, .left).adjusted_ns);
    // unlocked: the knob stands at the top and the brake low, so it catches up first
    _ = tap(&state, touchOn(.left, .lock, whole + 40));
    _ = step(&state, lifted(whole + 50));
    try testing.expect(!state.controls[0].vinyl.locked);
    try testing.expect(!state.controls[0].vinyl.knob.caught);
    try expectNothing(step(&state, .{ .control = .{ .control = .{ .vinyl_speed = .left }, .value = 900, .t_ns = whole + 60, .level = false } }));
    try expectCommand(.left, .{ .brake_ms = 0 }, step(&state, .{ .control = .{ .control = .{ .vinyl_speed = .left }, .value = 0, .t_ns = whole + 70, .level = false } }));
}

test "a time preset touched sets brake and start and is given the deck; the knob catches up with it" {
    var state: State = .{};
    const t: u64 = 5 * std.time.ns_per_s;
    _ = step(&state, level(.{ .vinyl_speed = .right }, 0));
    _ = step(&state, .{ .control = .{ .control = .{ .vinyl_speed = .right }, .value = 20, .t_ns = t, .level = false } });
    const whole = t + overlay_times.pop_ns;
    try expectCommands(.right, &.{ .{ .brake_ms = 700 }, .{ .start_ms = 700 } }, tap(&state, touchOn(.right, .turntable, whole)));
    _ = step(&state, lifted(whole));
    try testing.expect(!state.controls[1].vinyl.knob.caught);
    try expectNothing(step(&state, .{ .control = .{ .control = .{ .vinyl_speed = .right }, .value = 140, .t_ns = whole + 1, .level = false } }));
    try expectCommand(.right, .{ .brake_ms = knobMs(150, .brake) }, step(&state, .{ .control = .{ .control = .{ .vinyl_speed = .right }, .value = 150, .t_ns = whole + 2, .level = false } }));
    const power = core.control.vinyl.Preset.power.times();
    try expectCommands(.right, &.{ .{ .brake_ms = power.brake_ms }, .{ .start_ms = power.start_ms } }, tap(&state, touchOn(.right, .power, whole + 3)));
    _ = step(&state, lifted(whole + 3));
    try testing.expect(core.control.vinyl.Preset.power.holds(state.controls[1].vinyl));
}

test "BEAT and the fractions are refused with no beat grid; a touch off the panel, on the other deck's, or after the panel has begun to go is nothing to it" {
    var state: State = .{};
    const t: u64 = 5 * std.time.ns_per_s;
    _ = step(&state, level(.{ .vinyl_speed = .right }, 0));
    _ = step(&state, .{ .control = .{ .control = .{ .vinyl_speed = .right }, .value = 20, .t_ns = t, .level = false } });
    const whole = t + overlay_times.pop_ns;
    for ([_]targets.Part{ .beat, .eighth, .quarter, .half, .one }) |part| {
        try expectNothing(tap(&state, touchOn(.right, part, whole)));
        _ = step(&state, lifted(whole));
    }
    try testing.expectEqual(whole, panelTimes(&state, .right).adjusted_ns);
    _ = tap(&state, touchAt(400, 470, whole + 5));
    _ = step(&state, lifted(whole + 5));
    try testing.expectEqual(whole, panelTimes(&state, .right).adjusted_ns);
    _ = tap(&state, touchOn(.left, .lock, whole + 6));
    _ = step(&state, lifted(whole + 6));
    try testing.expect(!state.controls[0].vinyl.locked);
    try testing.expectEqual(overlay_times.Times{}, panelTimes(&state, .left));
    _ = tap(&state, touchOn(.right, .lock, whole + overlay_times.hide_ns + 1));
    try testing.expect(!state.controls[1].vinyl.locked);
}

test "a touch on a deck's block on its flank opens its overlay at any time, locked or not, and does nothing else" {
    var state: State = .{};
    const opener = targets.opener(.left);
    const t: u64 = 5 * std.time.ns_per_s;
    try expectNothing(tap(&state, touchAt(opener.x + 1, opener.y + 1, t)));
    _ = step(&state, lifted(t));
    try testing.expectEqual(overlay_times.Times{ .shown_ns = t, .adjusted_ns = t }, panelTimes(&state, .left));
    try testing.expectEqual(overlay_times.Times{}, panelTimes(&state, .right));
    _ = tap(&state, touchOn(.left, .lock, t + overlay_times.pop_ns));
    _ = step(&state, lifted(t + overlay_times.pop_ns));
    try testing.expect(state.controls[0].vinyl.locked);
    const later = t + 60 * std.time.ns_per_s;
    _ = tap(&state, touchAt(opener.x + 1, opener.y + 1, later));
    try testing.expectEqual(overlay_times.Times{ .shown_ns = later, .adjusted_ns = later }, panelTimes(&state, .left));
    try testing.expect(state.controls[0].vinyl.locked);
}

test "the knob's place at power-on sets nothing: the held value stands, and the knob catches up to it" {
    var state: State = .{};
    try expectNothing(step(&state, level(.{ .vinyl_speed = .left }, 511)));
    try testing.expectEqual(@as(u32, 0), state.controls[0].vinyl.times.brake_ms);
    try testing.expect(!state.controls[0].vinyl.knob.caught);
    // turned down through 0: caught at once, and the brake set where it stands
    try expectNothing(step(&state, knobAt(.left, 0, 5_000)));
    try expectCommand(.left, .{ .brake_ms = knobMs(100, .brake) }, step(&state, knobAt(.left, 100, 6_000)));
}

test "a hand's change is counted: a knob's turn that sets a value, a preset, the lock; not a turn that sets nothing" {
    var state: State = .{};
    _ = step(&state, level(.{ .vinyl_speed = .right }, 0));
    try testing.expectEqual(@as(u32, 0), state.changed);
    const t: u64 = 5 * std.time.ns_per_s;
    _ = step(&state, .{ .control = .{ .control = .{ .vinyl_speed = .right }, .value = 100, .t_ns = t, .level = false } });
    try testing.expectEqual(@as(u32, 1), state.changed);
    const whole = t + overlay_times.pop_ns;
    _ = tap(&state, touchOn(.right, .lock, whole));
    _ = step(&state, lifted(whole));
    try testing.expectEqual(@as(u32, 2), state.changed);
    _ = step(&state, .{ .control = .{ .control = .{ .vinyl_speed = .right }, .value = 300, .t_ns = whole + 1, .level = false } });
    try testing.expectEqual(@as(u32, 2), state.changed);
    _ = tap(&state, touchOn(.right, .lock, whole + 2));
    _ = step(&state, lifted(whole + 2));
    _ = tap(&state, touchOn(.right, .power, whole + 3));
    _ = step(&state, lifted(whole + 3));
    try testing.expectEqual(@as(u32, 4), state.changed);
    try testing.expectEqual(core.control.vinyl.Kept{ .times = .{ .brake_ms = 4_000, .start_ms = 2_000, .lift_ms = (core.control.vinyl.Times{}).lift_ms }, .locked = false }, preferences(&state).deck[1]);
}

test "started with the mute open, the master attenuator is as it was left until a drive's settings or a touch on its own row says it; the first touch is its first value" {
    var read: State = .{};
    _ = step(&read, .{ .warm_start = null });
    try testing.expect(read.attenuator_left);
    var kept: disk.preferences.Preferences = .{};
    kept.mixer.master_attenuator = .minus12db;
    _ = step(&read, .{ .preferences = kept });
    try testing.expect(!read.attenuator_left);
    try testing.expectEqual(mixer_frame.Attenuation.minus12db, read.mixer.master_attenuator);

    var state: State = .{};
    _ = step(&state, .{ .warm_start = null });
    stepMixer(&state, .eq_curve);
    try testing.expect(state.attenuator_left);
    for ([_]mixer_frame.Attenuation{ .db0, .minus6db }) |want| {
        stepMixer(&state, .master_attenuator);
        try testing.expect(!state.attenuator_left);
        try testing.expectEqual(want, state.mixer.master_attenuator);
    }
}

test "started with the mute open, the mixer's settings are those its frame held before, and no hand's change; a drive's settings stand over them" {
    var state: State = .{};
    const before: mixer_frame.Settings = .{ .eq_curve = .isolator, .booth_attenuator = .minus6db, .master_attenuator = .minus12db, .peak_limiter = false };
    _ = step(&state, .{ .warm_start = .{ .settings = before, .attenuator_left = false } });
    try testing.expectEqual(before, state.mixer);
    try testing.expect(!state.attenuator_left);
    try testing.expectEqual(@as(u32, 0), state.changed);
    _ = step(&state, .{ .preferences = .{} });
    try testing.expectEqual(mixer_frame.Settings{}, state.mixer);
}

test "a hand's change before the drive is read: the drive's settings are passed over, but where the master attenuator stands is still the drive's to say while it is not known, and is then held as the rest" {
    var state: State = .{};
    _ = step(&state, .{ .warm_start = null });
    stepMixer(&state, .eq_curve);
    state.changed = 1;
    var kept: disk.preferences.Preferences = .{};
    kept.mixer.master_attenuator = .minus12db;
    _ = step(&state, .{ .preferences = kept });
    try testing.expect(!state.attenuator_left);
    try testing.expectEqual(mixer_frame.Attenuation.minus12db, state.mixer.master_attenuator);
    try testing.expectEqual(mixer_frame.EqCurve.isolator, state.mixer.eq_curve);
    // what is held is to be said anew
    try testing.expectEqual(@as(u32, 2), state.changed);
    // known, it is passed over with the rest
    kept.mixer.master_attenuator = .minus6db;
    _ = step(&state, .{ .preferences = kept });
    try testing.expectEqual(mixer_frame.Attenuation.minus12db, state.mixer.master_attenuator);
    try testing.expectEqual(@as(u32, 2), state.changed);
}

test "a touch on MIXER's row steps that setting to its next value, round to its first, and is a hand's change kept on a drive; a drive's mixer settings are applied as the rest" {
    var state: State = .{};
    menuOn(&state, .mixer);
    const row = struct {
        fn at(r: menus.MixerRow) targets.Box {
            return targets.rowBox(@backingInt(r));
        }
    }.at;
    // the crossfader's curve: CURVE 2, 3, 1, 2
    for ([_]mixer_frame.Curve{ .curve3, .curve1, .curve2 }) |want| {
        const box = row(.crossfader_curve);
        _ = tap(&state, touchAt(box.x + 2, box.y + 2, 5 * std.time.ns_per_s));
        _ = step(&state, lifted(5 * std.time.ns_per_s));
        try testing.expectEqual(want, state.mixer.crossfader_curve);
    }
    try testing.expectEqual(@as(u32, 3), state.changed);
    // the limiter off, the booth's attenuation to -6 dB; nothing else moved
    for ([_]menus.MixerRow{ .peak_limiter, .booth_attenuator }) |r| {
        const box = row(r);
        _ = tap(&state, touchAt(box.x + 2, box.y + 2, 6 * std.time.ns_per_s));
        _ = step(&state, lifted(6 * std.time.ns_per_s));
    }
    try testing.expectEqual(mixer_frame.Settings{ .peak_limiter = false, .booth_attenuator = .minus6db }, state.mixer);
    try testing.expectEqual(state.mixer, preferences(&state).mixer);
    // a drive's, before any hand's change, applied
    var fresh: State = .{};
    var read: disk.preferences.Preferences = .{};
    read.mixer = .{ .eq_curve = .isolator };
    _ = step(&fresh, .{ .preferences = read });
    try testing.expectEqual(read.mixer, fresh.mixer);
}

test "a drive's settings are applied while no hand has changed anything: each deck's times given, its lock set, the knob to catch up; after a hand's change, not" {
    var state: State = .{};
    _ = step(&state, level(.{ .vinyl_speed = .left }, 0));
    var read: disk.preferences.Preferences = .{};
    read.deck[0] = .{ .times = .{ .brake_ms = 1_000, .start_ms = 500, .lift_ms = 300 }, .locked = true };
    read.deck[1] = (core.control.Vinyl{}).kept();
    read.jog_display = .artwork;
    read.end_warning = false;
    read.tempo_range = .{ 0, 3 };
    // the right deck's times are its own already: only the left is sent its three; each is
    // sent QUANTIZE and its own tempo range as they were kept
    const applied = step(&state, .{ .preferences = read });
    const want = [_]Effect{
        .{ .deck = .{ .deck = .left, .command = .{ .brake_ms = 1_000 } } },
        .{ .deck = .{ .deck = .left, .command = .{ .start_ms = 500 } } },
        .{ .deck = .{ .deck = .left, .command = .{ .lift_ms = 300 } } },
        .{ .deck = .{ .deck = .left, .command = .{ .quantize = true } } },
        .{ .deck = .{ .deck = .left, .command = .{ .tempo_range_kept = 0 } } },
        .{ .deck = .{ .deck = .right, .command = .{ .quantize = true } } },
        .{ .deck = .{ .deck = .right, .command = .{ .tempo_range_kept = 3 } } },
    };
    try testing.expectEqualSlices(Effect, &want, applied.slice());
    try testing.expect(state.controls[0].vinyl.locked);
    try testing.expect(!state.controls[0].vinyl.knob.caught);
    try testing.expectEqual(@as(u32, 0), state.changed);
    try testing.expectEqual(jog_display.Mode.artwork, state.jog_display);
    try expectNothing(step(&state, heldAt(0, .{ .quantize = read.quantize, .tempo_range = read.tempo_range })));
    try testing.expectEqual(read, preferences(&state));
    // a hand's change on the right deck; then another drive's file: not applied to either
    _ = step(&state, level(.{ .vinyl_speed = .right }, 0));
    _ = step(&state, knobAt(.right, 100, 5_000));
    try testing.expectEqual(@as(u32, 1), state.changed);
    read.deck[0].times.brake_ms = 3_000;
    read.jog_display = .info;
    try expectNothing(step(&state, .{ .preferences = read }));
    try testing.expectEqual(@as(u32, 1_000), state.controls[0].vinyl.times.brake_ms);
    try testing.expectEqual(jog_display.Mode.artwork, state.jog_display);
}

test "a drive's settings that move every time of both decks are the most one input leaves: every effect has its place" {
    var state: State = .{};
    var read: disk.preferences.Preferences = .{};
    for (&read.deck) |*kept| kept.* = .{ .times = .{ .brake_ms = 700, .start_ms = 900, .lift_ms = 300 }, .locked = false };
    read.tempo_range = .{ 3, 0 };
    const effects = step(&state, .{ .preferences = read });
    try testing.expectEqual(@as(usize, Effects.max), effects.slice().len);
    for (std.enums.values(board.Deck), [_]u8{ 3, 0 }, 0..) |deck, range, d| {
        const want = [_]engine.Command{ .{ .brake_ms = 700 }, .{ .start_ms = 900 }, .{ .lift_ms = 300 }, .{ .quantize = true }, .{ .tempo_range_kept = range } };
        for (want, effects.slice()[d * want.len ..][0..want.len]) |command, effect| try testing.expectEqual(Effect{ .deck = .{ .deck = deck, .command = command } }, effect);
    }
}

test "a drive's settings that move both decks' times send each its own" {
    var state: State = .{};
    var read: disk.preferences.Preferences = .{};
    read.deck[0].times.brake_ms = 700;
    read.deck[1].times.start_ms = 700;
    const effects = step(&state, .{ .preferences = read });
    const want = [_]Effect{
        .{ .deck = .{ .deck = .left, .command = .{ .brake_ms = 700 } } },
        .{ .deck = .{ .deck = .left, .command = .{ .quantize = true } } },
        .{ .deck = .{ .deck = .left, .command = .{ .tempo_range_kept = 1 } } },
        .{ .deck = .{ .deck = .right, .command = .{ .start_ms = 700 } } },
        .{ .deck = .{ .deck = .right, .command = .{ .quantize = true } } },
        .{ .deck = .{ .deck = .right, .command = .{ .tempo_range_kept = 1 } } },
    };
    try testing.expectEqualSlices(Effect, &want, effects.slice());
}

test "no input leaves more to be done than an input may" {
    var read: disk.preferences.Preferences = .{};
    read.deck[0].times.brake_ms = 700;
    read.deck[1].times.lift_ms = 700;
    const inputs = [_]Input{
        level(.{ .tempo = .left }, 0),                                      changed(.{ .tempo = .right }, 16383),
        changed(.browse, 1),                                                tickAt(1 << 40),
        changed(.{ .load = .left }, 1),                                     changed(.{ .shift = .left }, 1),
        changedAt(.{ .shift = .right }, 0, 1),                              changed(.{ .jog_mode = .right }, 1),
        changed(.{ .tempo_reset = .left }, 1),                              changed(.{ .vinyl_speed = .right }, 700),
        tickAt(1 << 40),                                                    touchOn(.left, .lock, 1 << 40),
        lifted(1 << 40),                                                    .{ .preferences = read },
        changed(.{ .loop_in = .left }, 1),                                  changed(.{ .loop_in = .right }, 1),
        changed(.{ .four_beat = .left }, 1),                                changed(.{ .four_beat = .right }, 1),
        changed(.quantize, 1),                                              changed(.{ .memory = .left }, 1),
        changed(.{ .pad = .{ .deck = .left, .n = 0 } }, 1),                 changed(.{ .pad = .{ .deck = .left, .n = 7 } }, 1),
        changed(.{ .pad_mode = .{ .deck = .left, .key = .beat_loop } }, 1), changed(.{ .pad_mode = .{ .deck = .left, .key = .hot_cue } }, 1),
        changed(.{ .pad_mode = .{ .deck = .left, .key = .slip_loop } }, 1), changed(.{ .slip = .left }, 1),
        movedBy(400, 240, 1 << 40),                                         buttonAt(.primary, true, 1 << 40),
        pointerAt(.{ .wheel = 1 }, 1 << 40),                                pointerAt(.{ .device = false }, 1 << 40),
        buttonAt(.secondary, true, 1 << 40),                                changed(.menu, 1),
        keyOf(.enter, .{}, 1 << 40),                                        keyOf(.f5, .{}, 1 << 40),
    };
    for (inputs) |first| {
        var state: State = .{};
        try testing.expect(step(&state, first).len <= Effects.max);
        for (inputs) |second| try testing.expect(step(&state, second).len <= Effects.max);
    }
}

test "a touch presses at the median of its first reports, once: a half-read first report is outvoted, a held finger's wandering after it presses nothing" {
    var p: Press = .{};
    // the first report has the new X and the old Y; the next two agree
    try testing.expectEqual(@as(?touch.Point, null), p.next(.{ .x = 300, .y = 40 }, false, 0));
    try testing.expectEqual(@as(?touch.Point, null), p.next(.{ .x = 302, .y = 220 }, true, 0));
    try testing.expectEqual(@as(?touch.Point, .{ .x = 302, .y = 220 }), p.next(.{ .x = 305, .y = 221 }, true, 0));
    // held on and moved: no second press, nor at the lift
    try testing.expectEqual(@as(?touch.Point, null), p.next(.{ .x = 330, .y = 260 }, true, 0));
    try testing.expectEqual(@as(?touch.Point, null), p.next(null, true, 0));
    // the next touch starts afresh
    try testing.expectEqual(@as(?touch.Point, null), p.next(.{ .x = 10, .y = 10 }, false, 0));
}

test "a touch lifted before its press is settled presses at its last report; a lift with no touch presses nothing" {
    var p: Press = .{};
    try testing.expectEqual(@as(?touch.Point, null), p.next(null, false, 0));
    _ = p.next(.{ .x = 100, .y = 100 }, false, 0);
    _ = p.next(.{ .x = 104, .y = 120 }, true, 0);
    try testing.expectEqual(@as(?touch.Point, .{ .x = 104, .y = 120 }), p.next(null, true, 0));
    try testing.expectEqual(@as(?touch.Point, null), p.next(null, false, 0));
}

test "a menu row is chosen by where the finger settles, not its first report on the row above" {
    var state: State = .{};
    _ = step(&state, changed(.menu, 1));
    const deck_tab = targets.tabBox(@backingInt(menus.Tab.deck));
    try testing.expectEqual(menus.Tab.info, menuShown(&state).?.tab);
    // the first report lands on the INFO tab it opened on, the next two on DECK
    const info_tab = targets.tabBox(@backingInt(menus.Tab.info));
    _ = step(&state, touchAt(info_tab.x + 5, info_tab.y + 5, 1));
    try testing.expectEqual(menus.Tab.info, menuShown(&state).?.tab);
    _ = step(&state, touchAt(deck_tab.x + 5, deck_tab.y + 5, 2));
    _ = step(&state, touchAt(deck_tab.x + 6, deck_tab.y + 5, 3));
    try testing.expectEqual(menus.Tab.deck, menuShown(&state).?.tab);
}

test "a finger held still gives one report: its press is made on the tick once the settling time has passed since it, at that report" {
    var state: State = .{};
    menuOn(&state, .deck);
    const info_tab = targets.tabBox(@backingInt(menus.Tab.info));
    const t0: u64 = 1_000 * std.time.ns_per_ms;
    try expectNothing(step(&state, touchAt(info_tab.x + 5, info_tab.y + 5, t0)));
    // a tick before the time: nothing yet
    _ = step(&state, tickAt(1_000 + config.control.touch_settle_ms - 1));
    try testing.expectEqual(menus.Tab.deck, menuShown(&state).?.tab);
    // the tick at it: pressed where the finger rests, once
    _ = step(&state, tickAt(1_000 + config.control.touch_settle_ms));
    try testing.expectEqual(menus.Menu{ .tab = .info }, menuShown(&state).?);
    // the tab scrolled under the resting finger: a second press of the tab would put it back
    // at its top
    _ = step(&state, level(.browse, 500));
    _ = step(&state, changed(.browse, 501));
    _ = step(&state, changed(.browse, 521));
    const scrolled = menuShown(&state).?;
    try testing.expect(scrolled.scroll != 0);
    _ = step(&state, tickAt(1_000 + 10 * config.control.touch_settle_ms));
    _ = step(&state, lifted(t0 + 20 * config.control.touch_settle_ms * std.time.ns_per_ms));
    try testing.expectEqual(scrolled, menuShown(&state).?);
}

test "a finger down as the touch screen's device goes presses nothing, by the time or by the next touch, which starts afresh" {
    var state: State = .{};
    menuOn(&state, .deck);
    const info_tab = targets.tabBox(@backingInt(menus.Tab.info));
    const t0: u64 = 1_000 * std.time.ns_per_ms;
    try expectNothing(step(&state, touchAt(info_tab.x + 5, info_tab.y + 5, t0)));
    try expectNothing(step(&state, .touch_gone));
    _ = step(&state, tickAt(1_000 + config.control.touch_settle_ms));
    try testing.expectEqual(menus.Tab.deck, menuShown(&state).?.tab);
    // the device back: a lift is of no touch, and a touch is settled by its own reports
    _ = step(&state, lifted(2 * t0));
    for (0..config.control.touch_settle) |n| {
        try testing.expectEqual(menus.Tab.deck, menuShown(&state).?.tab);
        _ = step(&state, touchAt(info_tab.x + 5, info_tab.y + 5, 3 * t0 + n));
    }
    try testing.expectEqual(menus.Tab.info, menuShown(&state).?.tab);
}

/// A pointing device's input at `ns`.
fn pointerAt(what: Pointer, ns: u64) Input {
    return .{ .pointer = .{ .what = what, .t_ns = ns } };
}

/// A device's counts at `ns`.
fn movedBy(dx: i32, dy: i32, ns: u64) Input {
    return pointerAt(.{ .motion = .{ .dx = dx, .dy = dy } }, ns);
}

/// A button of the pointing device going down, or coming up, at `ns`.
fn buttonAt(button: ui.Input.Button, down: bool, ns: u64) Input {
    return pointerAt(.{ .button = .{ .button = button, .down = down } }, ns);
}

/// The counts that move the selection one place.
const stride: i32 = core.constants.ui.motion_step;

/// The secondary button clicked at `ns`: the next section of what is shown.
fn nextSection(state: *State, ns: u64) !void {
    try expectNothing(step(state, buttonAt(.secondary, true, ns)));
    try expectNothing(step(state, buttonAt(.secondary, false, ns)));
}

fn expectMarked(want: ?ui.Target, state: *const State, ns: u64) !void {
    try testing.expectEqual(want, focused(state, .from(ns)));
}

test "a pointing device's motion marks the selection and then moves it, and leaves nothing to do; none is marked before a motion, a device there or not; its going leaves the mark" {
    var state: State = .{};
    try expectMarked(null, &state, 1);
    try expectNothing(step(&state, pointerAt(.{ .device = true }, 1)));
    try expectMarked(null, &state, 1);
    // the first motion shows the mark where the selection stands: the left deck's block
    try expectNothing(step(&state, movedBy(stride, 0, 2)));
    try expectMarked(.{ .kind = .opener, .deck = 0 }, &state, 2);
    // a place on: the right deck's, in two motions of which neither is a step alone
    try expectNothing(step(&state, movedBy(stride - 1, 0, 3)));
    try expectMarked(.{ .kind = .opener, .deck = 0 }, &state, 3);
    try expectNothing(step(&state, movedBy(1, 0, 4)));
    try expectMarked(.{ .kind = .opener, .deck = 1 }, &state, 4);
    // no panel and no menu came of it
    try testing.expect(menuShown(&state) == null and browserShown(&state) == null);
    for (std.enums.values(board.Deck)) |deck| try testing.expectEqual(overlay_times.Times{}, panelTimes(&state, deck));
    try expectNothing(step(&state, pointerAt(.{ .device = false }, 5)));
    try expectMarked(.{ .kind = .opener, .deck = 1 }, &state, 5);
    // the deck's half is as it was: nothing of a pointing device is a deck's
    var untouched: State = .{};
    untouched.model = state.model;
    try testing.expectEqual(untouched, state);
}

test "the primary button on a row of the menu does what a touch's press there does, the same effect: SYSTEM's PAIR asked of the network thread; the middle button, and a button let go, do nothing" {
    var by_touch: State = .{};
    var by_click: State = .{};
    for ([_]*State{ &by_touch, &by_click }) |state| {
        _ = step(state, .{ .pairing = .{} });
        menuOn(state, .system);
    }
    const pair = targets.rowBox(@backingInt(menus.SystemRow.pair));
    const touched_pair = tap(&by_touch, touchAt(pair.x + 5, pair.y + 5, 10));
    try testing.expectEqual(@as(usize, 1), touched_pair.slice().len);
    try testing.expectEqual(net.Request.pair, touched_pair.list[0].net);

    // the tab's one row; with no mark showing the first click only shows it
    try expectNothing(step(&by_click, buttonAt(.primary, true, 10)));
    try expectNothing(step(&by_click, buttonAt(.primary, false, 11)));
    try expectMarked(.{ .kind = .menu_row, .index = @backingInt(menus.SystemRow.pair) }, &by_click, 11);
    try expectNothing(step(&by_click, buttonAt(.middle, true, 13)));
    const clicked_pair = step(&by_click, buttonAt(.primary, true, 14));
    try testing.expectEqualSlices(Effect, touched_pair.slice(), clicked_pair.slice());
    try expectNothing(step(&by_click, buttonAt(.primary, false, 15)));
}

fn keyOf(key: ui.Key, with: ui.With, ns: u64) Input {
    return .{ .key = .{ .pressed = .{ .key = key, .with = with }, .t_ns = ns } };
}

fn rowTarget(row: menus.MixerRow) ui.Target {
    return .{ .kind = .menu_row, .index = @backingInt(row) };
}

test "a keyboard's keys: F1 opens the menu as its key does, an arrow moves the selection and its repeat again, ENTER on a row does what a touch there does, a release nothing" {
    var state: State = .{};
    try expectNothing(step(&state, keyOf(.f1, .{}, 1)));
    try testing.expectEqual(menus.Menu{ .tab = .info }, menuShown(&state).?);
    // the same key held: no second asking, which would close it
    try expectNothing(step(&state, .{ .key = .{ .pressed = .{ .key = .f1, .repeat = true }, .t_ns = 2 } }));
    try expectNothing(step(&state, .{ .key = .{ .pressed = .{ .key = .f1, .down = false }, .t_ns = 2 } }));
    try testing.expect(menuShown(&state) != null);
    // the sections as the secondary button has them, each with its first row marked; an arrow
    // moves from it, and its repeat again
    var tabs: u8 = 0;
    while (menuShown(&state).?.tab != .mixer) : (tabs += 1) {
        try testing.expect(tabs < std.enums.values(menus.Tab).len);
        _ = step(&state, keyOf(.page_down, .{ .control = true }, 3));
    }
    try expectMarked(rowTarget(.channel_fader_curve), &state, 4);
    _ = step(&state, keyOf(.down, .{}, 4));
    try expectMarked(rowTarget(.crossfader_curve), &state, 4);
    _ = step(&state, .{ .key = .{ .pressed = .{ .key = .down, .repeat = true }, .t_ns = 5 } });
    try expectMarked(rowTarget(.master_attenuator), &state, 5);
    const was = state.mixer;
    _ = step(&state, keyOf(.enter, .{}, 6));
    try testing.expect(state.mixer.master_attenuator != was.master_attenuator);
}

test "DECK's END WARNING row turns the rings' warning off and on again, each a hand's change that is kept" {
    var state: State = .{};
    menuOn(&state, .deck);
    const row = targets.rowBox(@backingInt(menus.DeckRow.end_warning));
    for ([_]bool{ false, true }, 1..) |on, n| {
        try expectNothing(tap(&state, touchAt(row.x + 5, row.y + 5, 10 * n)));
        _ = step(&state, lifted(10 * n + 1));
        try testing.expectEqual(on, state.end_warning);
        try testing.expectEqual(on, preferences(&state).end_warning);
        try testing.expectEqual(@as(u32, @intCast(n)), state.changed);
    }
}

test "the secondary button goes through the menu's tabs, and the primary on MIXER's row steps its setting as a touch there does, a hand's change" {
    var by_touch: State = .{};
    var by_click: State = .{};
    _ = step(&by_touch, changed(.menu, 1));
    _ = step(&by_click, changed(.menu, 1));
    const tab = targets.tabBox(@backingInt(menus.Tab.mixer));
    _ = tap(&by_touch, touchAt(tab.x + 5, tab.y + 5, 1));
    _ = step(&by_touch, lifted(1));
    // the menu opens on INFO: the first click goes on from it, with no mark shown before
    try testing.expectEqual(menus.Tab.info, menuShown(&by_click).?.tab);
    for ([_]menus.Tab{ .network, .deck, .mixer }) |to| {
        try nextSection(&by_click, 1);
        try testing.expectEqual(menus.Menu{ .tab = to }, menuShown(&by_click).?);
    }
    try testing.expectEqual(menuShown(&by_touch).?, menuShown(&by_click).?);

    const n: u8 = @backingInt(menus.MixerRow.booth_attenuator);
    const row = targets.rowBox(n);
    try expectNothing(tap(&by_touch, touchAt(row.x + 2, row.y + 2, 2)));
    // down from the tab's first row
    try expectNothing(step(&by_click, movedBy(0, n * stride, 2)));
    try expectMarked(.{ .kind = .menu_row, .index = n }, &by_click, 2);
    try expectNothing(step(&by_click, buttonAt(.primary, true, 2)));
    try testing.expect(by_click.mixer.booth_attenuator != (mixer_frame.Settings{}).booth_attenuator);
    try testing.expectEqual(by_touch.mixer, by_click.mixer);
    try testing.expectEqual(by_touch.changed, by_click.changed);
    try testing.expectEqual(@as(u32, 1), by_click.changed);
}

test "a wheel's notches and the browse encoder's steps move the selection along the menu's rows alike, which scroll to keep it in sight, held at each end; with the decks alone they do nothing" {
    var by_wheel: State = .{};
    var by_encoder: State = .{};
    var at: u16 = 1_000;
    _ = step(&by_encoder, level(.browse, at));
    for ([_]*State{ &by_wheel, &by_encoder }) |state| _ = step(state, changed(.menu, 1));
    const fit: u8 = @intCast(targets.rows_fit);
    const rows = menus.rows(.info);
    // what each turn is, and then the row marked on INFO, from the top of those shown, and
    // the rows scrolled off
    for ([_]struct { i8, u8, u8 }{
        // the first only shows the mark
        .{ 2, 0, 0 },
        .{ 3, 3, 0 },
        .{ 40, fit - 1, rows - fit },
        .{ -1, fit - 2, rows - fit },
        .{ -40, 0, 0 },
    }) |turn| {
        at = @intCast(@as(i32, at) + turn[0]);
        try expectNothing(step(&by_wheel, pointerAt(.{ .wheel = turn[0] }, 2)));
        try expectNothing(step(&by_encoder, changed(.browse, at)));
        for ([_]*State{ &by_wheel, &by_encoder }) |state| {
            try expectMarked(.{ .kind = .menu_row, .index = turn[1] }, state, 2);
            try testing.expectEqual(menus.Menu{ .tab = .info, .scroll = turn[2] }, menuShown(state).?);
        }
    }
    var closed: State = .{};
    _ = step(&closed, level(.browse, 1));
    for ([_]Input{ pointerAt(.{ .wheel = 1 }, 1), pointerAt(.{ .wheel = 1 }, 1), changed(.browse, 2), changed(.browse, 3) }) |turn| {
        const before = closed.model;
        try expectNothing(step(&closed, turn));
        try testing.expectEqual(before, closed.model);
    }
}

/// A key of one deck that is the deck's own to read: what its press sends, and its let-go
/// for a key that has one.
const DeckKey = struct { key: control_map.Control, down: engine.Command, up: ?engine.Command = null };

/// Every such key of a deck.
fn deckKeys(deck: board.Deck) [17 + 8]DeckKey {
    const others = [17]DeckKey{
        .{ .key = .{ .tempo_reset = deck }, .down = .tempo_reset },
        .{ .key = .{ .loop_in = deck }, .down = .loop_in, .up = .loop_in_up },
        .{ .key = .{ .loop_out = deck }, .down = .loop_out, .up = .loop_out_up },
        .{ .key = .{ .reloop = deck }, .down = .reloop },
        .{ .key = .{ .four_beat = deck }, .down = .four_beat, .up = .four_beat_up },
        .{ .key = .{ .slip = deck }, .down = .slip },
        .{ .key = .{ .reverse = deck }, .down = .reverse, .up = .reverse_up },
        .{ .key = .{ .search_forward = deck }, .down = .{ .search = .forward }, .up = .{ .search_up = .forward } },
        .{ .key = .{ .search_back = deck }, .down = .{ .search = .back }, .up = .{ .search_up = .back } },
        .{ .key = .{ .call_next = deck }, .down = .{ .loop_call = .next } },
        .{ .key = .{ .call_previous = deck }, .down = .{ .loop_call = .previous } },
        .{ .key = .{ .memory = deck }, .down = .loop_store },
        .{ .key = .{ .delete = deck }, .down = .loop_delete },
        .{ .key = .{ .pad_mode = .{ .deck = deck, .key = .hot_cue } }, .down = .{ .pad_mode = .hot_cue } },
        .{ .key = .{ .pad_mode = .{ .deck = deck, .key = .beat_loop } }, .down = .{ .pad_mode = .beat_loop } },
        .{ .key = .{ .pad_mode = .{ .deck = deck, .key = .slip_loop } }, .down = .{ .pad_mode = .slip_loop } },
        .{ .key = .{ .pad_mode = .{ .deck = deck, .key = .beat_jump } }, .down = .{ .pad_mode = .beat_jump } },
    };
    var pads: [8]DeckKey = undefined;
    for (&pads, 0..) |*pad, n| pad.* = .{
        .key = .{ .pad = .{ .deck = deck, .n = @intCast(n) } },
        .down = .{ .pad = @intCast(n) },
        .up = .{ .pad_up = @intCast(n) },
    };
    return others ++ pads;
}

fn expectLetGo(deck: board.Deck, key: DeckKey, effects: Effects) !void {
    if (key.up) |up| try expectCommand(deck, up, effects) else try expectNothing(effects);
}

test "each key that is its deck's own to read: a press is its event on that deck's ring, SHIFT or not, and a let-go its own or nothing; found down, no press; found up, its let-go; held, no tick makes anything of it; nothing of it is kept" {
    for (std.enums.values(board.Deck)) |deck| for (deckKeys(deck)) |key| {
        errdefer std.debug.print("{t} deck, {}\n", .{ deck, key.key });
        var state: State = .{};
        // what the same SHIFT and ticks leave with no key touched
        var untouched: State = .{};
        // found down at a link's first reply or after lost replies, then found up: a deck
        // that does not hold the key passes over its let-go
        try expectNothing(step(&state, level(key.key, 1)));
        try expectLetGo(deck, key, step(&state, level(key.key, 0)));
        // SHIFT not touched, then down, then just let go, in its cool-down
        for ([_]?u16{ null, 1, 0 }) |shift| {
            if (shift) |value| for ([_]*State{ &state, &untouched }) |s| {
                try expectCommand(deck, .{ .shift = value != 0 }, step(s, changedAt(.{ .shift = deck }, value, 10)));
            };
            try expectCommand(deck, key.down, step(&state, changedAt(key.key, 1, 20)));
            // the hold is the deck's to time
            for ([_]*State{ &state, &untouched }) |s| try expectNothing(step(s, tickAt(1 << 30)));
            try testing.expectEqual(untouched, state);
            try expectLetGo(deck, key, step(&state, changedAt(key.key, 0, 30)));
        }
    };
}

test "QUANTIZE pressed sends both decks the other of what they last reported, a hand's change; let go, or found down, nothing; what is kept is as the decks report" {
    var state: State = .{};
    try expectNothing(step(&state, level(.quantize, 1)));
    try expectNothing(step(&state, changed(.quantize, 0)));
    try testing.expectEqual(@as(u32, 0), state.changed);
    for ([_]bool{ false, true }) |on| {
        // as the decks report before any press it is no hand's change
        try expectNothing(step(&state, heldAt(0, .{ .quantize = on })));
        if (!on) try testing.expectEqual(@as(u32, 0), state.changed);
        const before = state.changed;
        const pressed = step(&state, changed(.quantize, 1));
        try testing.expectEqualSlices(Effect, &.{ .{ .deck = .{ .deck = .left, .command = .{ .quantize = !on } } }, .{ .deck = .{ .deck = .right, .command = .{ .quantize = !on } } } }, pressed.slice());
        try testing.expectEqual(before + 1, state.changed);
        try expectNothing(step(&state, changed(.quantize, 0)));
        try testing.expectEqual(on, preferences(&state).quantize);
    }
}

test "a drive's QUANTIZE is sent both decks as kept while no hand has changed anything; after the key's press, not" {
    var state: State = .{};
    var read: disk.preferences.Preferences = .{};
    read.quantize = false;
    const want = [_]Effect{
        .{ .deck = .{ .deck = .left, .command = .{ .quantize = false } } },
        .{ .deck = .{ .deck = .left, .command = .{ .tempo_range_kept = 1 } } },
        .{ .deck = .{ .deck = .right, .command = .{ .quantize = false } } },
        .{ .deck = .{ .deck = .right, .command = .{ .tempo_range_kept = 1 } } },
    };
    try testing.expectEqualSlices(Effect, &want, step(&state, .{ .preferences = read }).slice());
    // the key pressed: a hand's change; a drive's file after it is not applied
    _ = step(&state, changed(.quantize, 1));
    try expectNothing(step(&state, .{ .preferences = read }));
}

/// Ticks of `config.control.tick_ms` from `from` for `for_ms`, the decks as given at each:
/// when the last was, and the plays asked.
fn playFor(state: *State, from: u64, for_ms: u32, playing: [board.decks]Playing) struct { now: u64, asked: [board.decks]u32 } {
    var now = from;
    var plays_asked: [board.decks]u32 = @splat(0);
    for (0..for_ms / config.control.tick_ms) |_| {
        now += config.control.tick_ms;
        const effects = step(state, .{ .decks = .{ .since_start_ms = now, .playing = playing, .kept = state.kept } });
        for (effects.slice()) |effect| {
            const play = effect.disk.played;
            std.debug.assert(play.loaded == playing[@backingInt(play.deck)].of.?);
            plays_asked[@backingInt(play.deck)] += 1;
        }
    }
    return .{ .now = now, .asked = plays_asked };
}

const heard_ms = core.constants.play.counted_heard_ms;

test "a deck's load heard long enough is asked of the disk thread as a play by the deck's own name for it, at every tick until the ring takes it, then never" {
    var state: State = .{};
    _ = step(&state, level(.{ .on_air = .left }, 1));
    const left: Loaded = .{ .lane = 0, .load = 7 };
    const both: [board.decks]Playing = .{ .{ .of = left, .playing = true }, .{} };
    var ran = playFor(&state, 1000, heard_ms, both);
    // the tick that found the load credits nothing
    try testing.expectEqual([board.decks]u32{ 0, 0 }, ran.asked);
    ran = playFor(&state, ran.now, 3 * config.control.tick_ms, both);
    try testing.expectEqual([board.decks]u32{ 3, 0 }, ran.asked);
    try expectNothing(step(&state, .{ .play_asked = .left }));
    ran = playFor(&state, ran.now, 2 * heard_ms, both);
    try testing.expectEqual([board.decks]u32{ 0, 0 }, ran.asked);
    // the next load is another play
    ran = playFor(&state, ran.now, heard_ms + config.control.tick_ms, .{ .{ .of = .{ .lane = 0, .load = 8 }, .playing = true }, .{} });
    try testing.expectEqual([board.decks]u32{ 1, 0 }, ran.asked);
}

test "the left deck off the air or not playing is not heard; before the mixer has said, it is; the right deck counts whatever its channel's byte says" {
    const loads: [board.decks]Loaded = .{ .{ .lane = 0, .load = 1 }, .{ .lane = 1, .load = 1 } };
    const on: [board.decks]Playing = .{ .{ .of = loads[0], .playing = true }, .{ .of = loads[1], .playing = true } };
    const still: [board.decks]Playing = .{ .{ .of = loads[0] }, .{ .of = loads[1] } };
    const long = heard_ms + config.control.tick_ms;
    {
        var state: State = .{};
        try testing.expectEqual([board.decks]u32{ 1, 1 }, playFor(&state, 1000, long, on).asked);
    }
    {
        var state: State = .{};
        for (std.enums.values(board.Deck)) |deck| _ = step(&state, level(.{ .on_air = deck }, 0));
        const ran = playFor(&state, 1000, long, on);
        try testing.expectEqual([board.decks]u32{ 0, 1 }, ran.asked);
        // its channel up again, it is heard from there
        _ = step(&state, changed(.{ .on_air = .left }, 1));
        try testing.expectEqual(@as(u32, 1), playFor(&state, ran.now, heard_ms, on).asked[0]);
    }
    // a mixer that has stopped answering says nothing, whatever it said last; its last word
    // stands again once it answers, as a reply that repeats is told as no change
    {
        var state: State = .{};
        _ = step(&state, level(.{ .on_air = .left }, 0));
        try expectNothing(step(&state, .{ .link = .{ .id = .mixer, .answers = false } }));
        var ran = playFor(&state, 1000, heard_ms, on);
        try testing.expectEqual(@as(u32, 0), ran.asked[0]);
        try expectNothing(step(&state, .{ .link = .{ .id = .mixer, .answers = true } }));
        ran = playFor(&state, ran.now, long, on);
        try testing.expectEqual(@as(u32, 0), ran.asked[0]);
        try expectNothing(step(&state, .{ .link = .{ .id = .mixer, .answers = false } }));
        try testing.expect(playFor(&state, ran.now, 2 * config.control.tick_ms, on).asked[0] > 0);
    }
    {
        var state: State = .{};
        try testing.expectEqual([board.decks]u32{ 0, 0 }, playFor(&state, 1000, 2 * long, still).asked);
    }
}
