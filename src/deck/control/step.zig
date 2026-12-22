//! What every input means to the controls: one function, `step`, which is the only writer of
//! the controls' state and says what is to be done as effects.
//! Pure: it reads no link, pushes no ring and makes no call. The controls thread feeds it
//! each input and carries out each effect, and nothing else decides what a control does.
//!
//! It is what is not the platter (spec/controls.md, "The controls thread's state"): SHIFT and
//! its cool-down, the brake, start and lift settings with the knob and the overlay, the TEMPO
//! slider's reading and TEMPO RESET's press, the loop keys, the pads with their mode and
//! QUANTIZE (spec/controls.md, "The pads and the rest of the cue and loop keys"), LOAD and a
//! drive's settings. The outputs are the machine's (`machine/`). The
//! jog, PLAY and the platter's state are the deck's, read from its own link; the
//! tempo and its lock are the deck's too, and its SLIP and QUANTIZE. What the deck is given
//! goes one way: events on its ring, in the order they happened (load, unload, a key's or a
//! pad's press, SHIFT down and up, the slider moved, a vinyl time changed).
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
const core = @import("zlktr_core");
const MonoNs = core.units.MonoNs;
const config = @import("config");
const deck_controls = @import("deck_controls.zig");
const touch = @import("../links/touch.zig");
const targets = @import("../screen.zig").scene.targets;
const menus = @import("menu.zig");
const overlay_times = @import("../screen.zig").scene.overlay_times;
const jog_display = @import("../links/jog_display.zig");
const mixer_frame = @import("../links/mixer_frame.zig");
const net = @import("../net/root.zig");

pub const State = struct {
    /// The number given to the load last asked of the disk thread, by any deck: the next
    /// is one more.
    request: u32 = 0,
    /// Each deck's load as last asked of the disk thread: its number. Null until LOAD has
    /// been pressed for it.
    asked: [board.decks]?u32 = @splat(null),
    /// The load each deck was last sent, by its number; null while the deck holds none;
    /// `no_load` when a load or an unload sent it was dropped (`unsent`).
    holds: [board.decks]?u32 = @splat(null),
    /// Each deck's controls: SHIFT, the jog's top as reported, the settings, the slider, SLIP.
    controls: [board.decks]deck_controls.Deck = @splat(.{}),
    /// A finger on the touch screen, as its last report said.
    touching: bool = false,
    /// The touch's first reports, toward the place of its press: the press is made once
    /// (`Press`).
    press: Press = .{},
    /// Changes a hand has made to what is kept on a drive (brake, start, lift, the lock): a
    /// knob's turn that set a value, a preset, the lock touched. Not what a drive's file
    /// brought. While it is 0 nothing was changed since the start, and a drive's file is
    /// applied.
    changed: u32 = 0,
    /// What the jogs' displays show, one for the machine: a setting of the menu's, kept on a
    /// drive, SIMPLE by default (the owner's; spec/jog-display.md, "The display mode").
    jog_display: jog_display.Mode = .simple,
    /// The mixer's settings, one for the machine: MIXER's rows, written in the mixer's frame.
    mixer: mixer_frame.Settings = .{},
    /// Each deck's pads, their mode, and its keys that are held for a second meaning.
    keys: [board.decks]Keys = @splat(.{}),
    /// Whether each deck is looping, as its report said at the last tick: what 4 BEAT's hold
    /// goes by, at its press.
    looping: [board.decks]bool = @splat(false),
    menu: ?menus.Menu = null,
    last_tab: menus.Tab = .info,
    browser: ?targets.Browser = null,
    listing: disk.browser.View = .{},
    browse_count: ?u16 = null,
    pairing: ?net.pairing.Pairing = null,
};

/// What a deck's pads send, chosen by its pad mode keys.
pub const PadMode = enum { hot_cue, beat_loop, slip_loop, beat_jump };

/// A deck's pads, and its two keys whose hold has a meaning of its own.
pub const Keys = struct {
    /// HOT CUE at a start.
    mode: PadMode = .hot_cue,
    /// The pads that are down and whose press was sent as a hot cue's, a bit a pad from the
    /// first: each is owed its let-go.
    hot: u8 = 0,
    /// The pads that are down and whose press was sent as a slip loop's: each is owed its
    /// let-go.
    slip: u8 = 0,
    /// 4 BEAT, held since its press on a deck that was not looping: eight beats.
    four_beat: Held = .idle,
    /// LOOP IN, held since its press: a loop of four beats from the start it set.
    loop_in: Held = .idle,
};

/// A key's hold: what it is held for is sent once, when the tick finds it down
/// `config.control.loop_hold_ms` after its press.
pub const Held = union(enum) {
    /// Nothing to come: the key up, found down, or its hold sent.
    idle,
    /// Pressed at this time, on the monotonic clock, and down since.
    since: u64,

    /// Whether the hold is made at `now_ns`: once, and nothing more comes of this press.
    fn due(self: *Held, now_ns: u64) bool {
        const since = switch (self.*) {
            .idle => return false,
            .since => |t| t,
        };
        if (now_ns -| since < config.control.loop_hold_ms * std.time.ns_per_ms) return false;
        self.* = .idle;
        return true;
    }
};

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
    /// A deck's lane as the disk thread last published it, read on the thread's tick. The
    /// same state told again changes nothing.
    lane: struct { deck: board.Deck, said: disk.lane.Said },
    /// The thread's tick: how long it is since the kernel's start (the monotonic clock, the
    /// one a reply's time is on), and whether each deck is looping, as its report last said.
    decks: struct { since_start_ms: u64, looping: [board.decks]bool },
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
};

pub const Effect = union(enum) {
    /// Put this event on this deck's ring.
    deck: struct { deck: board.Deck, command: engine.Command },
    /// Ask this of the disk thread.
    disk: disk.Request,
    net: net.Request,
};

/// What one input leaves to be done: mostly one effect. The most is a pad mode key's, which
/// lets go every pad of its deck that is down in the mode it leaves.
pub const Effects = struct {
    list: [max]Effect = undefined,
    len: u8 = 0,

    pub const max = control_map.pads;

    comptime {
        // the tick's most: each deck's two holds made, and a touch's press, which sends a
        // deck its brake and start or asks one thing; a drive's settings send every deck its
        // three times and QUANTIZE as kept
        std.debug.assert(max >= 2 * board.decks + 2);
        std.debug.assert(max >= 4 * board.decks);
    }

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
                // A slider is where it stands: the tempo it asks goes to the deck, which
                // decides whether it moves the tempo (locked, or not yet caught).
                .tempo => |deck| {
                    const d = &state.controls[@backingInt(deck)];
                    const ppm = core.control.tempo.ppm(config.control.sliders[@backingInt(deck)], deck_controls.tempo_line, change.value);
                    if (d.slide(ppm, change.level)) effects.add(.{ .deck = .{ .deck = deck, .command = .{ .slider = ppm } } });
                },
                // LOAD pressed with the browser open asks the disk thread to load the file
                // chosen on the page shown into the deck's lane, under the next number; on a
                // folder, or on the first page (the sources), nothing. With the browser closed
                // it opens the browser on the source last used and asks nothing. Pressed again
                // before the first is ready, it asks again: the first's answer is then an
                // older number's, and is passed over. A key found down at a link's first
                // reply, or the first after a gap, is a level, not a press.
                .load => |deck| {
                    if (!change.level and change.value != 0) {
                        const b = state.browser orelse {
                            state.menu = null;
                            openBrowser(state);
                            return effects;
                        };
                        const choice = selection(state, b) orelse return effects;
                        if (state.listing.place == null or state.listing.rows[b.selected].directory) return effects;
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
                // the machine's owner's: the controls thread hands it there, never here
                .standby => {},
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
                        m.scroll = @intCast(std.math.clamp(@as(i32, m.scroll) + delta, 0, menus.scrollMost(m.tab)));
                    }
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
                // The loop keys: each press an event on its deck's ring. What it does, and whether it
                // is refused, is the deck's, which alone knows its loop and holds SHIFT as
                // it was sent. IN and OUT going down and coming up are events too: on a looping
                // deck the jog moves that end while one is held (IN and OUT ADJUST).
                // LOOP IN held on past `loop_hold_ms` is one event more, sent on the tick.
                .loop_in => |deck| {
                    const held = &state.keys[@backingInt(deck)].loop_in;
                    if (change.value == 0) {
                        held.* = .idle;
                    } else if (!change.level) {
                        effects.add(.{ .deck = .{ .deck = deck, .command = .loop_in } });
                        held.* = .{ .since = change.t_ns };
                    }
                    const d = &state.controls[@backingInt(deck)];
                    const was = d.adjust();
                    d.loop_in = change.value != 0;
                    if (d.adjust() != was) effects.add(.{ .deck = .{ .deck = deck, .command = .{ .adjust = d.adjust() } } });
                },
                .loop_out => |deck| {
                    if (!change.level and change.value != 0) effects.add(.{ .deck = .{ .deck = deck, .command = .loop_out } });
                    const d = &state.controls[@backingInt(deck)];
                    const was = d.adjust();
                    d.loop_out = change.value != 0;
                    if (d.adjust() != was) effects.add(.{ .deck = .{ .deck = deck, .command = .{ .adjust = d.adjust() } } });
                },
                .reloop => |deck| if (!change.level and change.value != 0) {
                    effects.add(.{ .deck = .{ .deck = deck, .command = .reloop } });
                },
                // SLIP pressed: the deck's own level, which it turns over.
                .slip => |deck| if (!change.level and change.value != 0) {
                    effects.add(.{ .deck = .{ .deck = deck, .command = .slip } });
                },
                // A pad mode key pressed chooses what the deck's pads send. A pad that is
                // down in the mode left is let go first: its hot cue's or its slip loop's
                // let-go is sent, and its own let-go then sends nothing. The deck is sent
                // nothing of the mode.
                .pad_mode => |key| if (!change.level and change.value != 0) {
                    const k = &state.keys[@backingInt(key.deck)];
                    const mode: PadMode = switch (key.key) {
                        .hot_cue => .hot_cue,
                        .beat_loop => .beat_loop,
                        .slip_loop => .slip_loop,
                        .beat_jump => .beat_jump,
                    };
                    if (mode == k.mode) return effects;
                    for (0..control_map.pads) |n| {
                        if (k.hot >> @intCast(n) & 1 != 0) effects.add(.{ .deck = .{ .deck = key.deck, .command = .{ .hot_cue_up = @intCast(n) } } });
                        if (k.slip >> @intCast(n) & 1 != 0) effects.add(.{ .deck = .{ .deck = key.deck, .command = .{ .slip_loop_up = beats(@intCast(n)) } } });
                    }
                    k.hot = 0;
                    k.slip = 0;
                    k.mode = mode;
                },
                // A pad pressed is its mode's event: a hot cue (the deck holds SHIFT), a loop
                // of beats (the pads 1/4, 1/2, 1, 2, 4, 8, 16 and 32), a slip loop of the same
                // beats, or a jump of beats (the pads 1 back, 1 on, 2 back, 2 on, 4 back, 4 on,
                // 8 back, 8 on). Let go, it is the hot cue's or the slip loop's let-go when its
                // press was sent as one, and else nothing: a pad found down sent no press.
                .pad => |pad| {
                    const k = &state.keys[@backingInt(pad.deck)];
                    const bit = @as(u8, 1) << pad.n;
                    if (change.value == 0) {
                        if (k.hot & bit != 0) {
                            k.hot &= ~bit;
                            effects.add(.{ .deck = .{ .deck = pad.deck, .command = .{ .hot_cue_up = pad.n } } });
                        }
                        if (k.slip & bit != 0) {
                            k.slip &= ~bit;
                            effects.add(.{ .deck = .{ .deck = pad.deck, .command = .{ .slip_loop_up = beats(pad.n) } } });
                        }
                    } else if (!change.level) {
                        const command: engine.Command = switch (k.mode) {
                            .hot_cue => .{ .hot_cue = pad.n },
                            .beat_loop => .{ .beat_loop = beats(pad.n) },
                            .slip_loop => .{ .slip_loop = beats(pad.n) },
                            .beat_jump => .{ .beat_jump = .{ .exp = pad.n / 2, .back = pad.n % 2 == 0 } },
                        };
                        if (k.mode == .hot_cue) k.hot |= bit;
                        if (k.mode == .slip_loop) k.slip |= bit;
                        effects.add(.{ .deck = .{ .deck = pad.deck, .command = command } });
                    }
                },
                // 4 BEAT pressed: what it does to a loop, with SHIFT or without, is the
                // deck's. Held on past `loop_hold_ms` from a press on a deck that was not
                // looping, it is the loop doubled, sent on the tick: eight beats.
                .four_beat => |deck| {
                    const d = @backingInt(deck);
                    const held = &state.keys[d].four_beat;
                    if (change.value == 0) {
                        held.* = .idle;
                    } else if (!change.level) {
                        effects.add(.{ .deck = .{ .deck = deck, .command = .four_beat } });
                        held.* = if (state.looping[d]) .idle else .{ .since = change.t_ns };
                    }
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
                // QUANTIZE pressed, one key for every deck: each deck turns its own over. A
                // hand's change, kept on a drive from what the decks report.
                .quantize => if (!change.level and change.value != 0) {
                    state.changed +%= 1;
                    for (std.enums.values(board.Deck)) |deck| effects.add(.{ .deck = .{ .deck = deck, .command = .quantize } });
                },
                // VINYL SPEED ADJUST: the brake, the start or the lift, whichever it sets now,
                // once it has caught the value; a turn past its dead band shows the overlay.
                .vinyl_speed => |deck| {
                    const d = &state.controls[@backingInt(deck)];
                    const was = d.vinyl.times;
                    if (d.turned(change.value, change.level, change.t_ns)) {
                        state.changed +%= 1;
                        timesSent(&effects, deck, was, d.vinyl.times);
                    }
                },
            }
        },
        .lane => |lane| {
            const d = @backingInt(lane.deck);
            // Only what the lane holds moves a deck; a load under way or refused leaves the
            // deck playing what it has, and what to say of it is the screen's.
            switch (lane.said.held) {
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
                .none => {
                    if (state.holds[d] != null) {
                        state.holds[d] = null;
                        effects.add(.{ .deck = .{ .deck = lane.deck, .command = .unload } });
                    }
                },
                // Nothing more of it is read: the deck plays on what is resident.
                .gone => {},
            }
        },
        .decks => |decks| {
            // What each knob sets, again: a cool-down of SHIFT or JOG MODE ended. It moves
            // no level the deck is given.
            const now_ns = decks.since_start_ms * std.time.ns_per_ms;
            for (&state.controls) |*d| d.follow(.from(now_ns));
            state.looping = decks.looping;
            // a key held its time: what it is held for, once
            for (&state.keys, std.enums.values(board.Deck)) |*k, deck| {
                if (k.four_beat.due(now_ns)) effects.add(.{ .deck = .{ .deck = deck, .command = .loop_double } });
                if (k.loop_in.due(now_ns)) effects.add(.{ .deck = .{ .deck = deck, .command = .loop_in_held } });
            }
            // a finger held still past the settling time: its press made where it rests
            if (state.press.due(now_ns)) |at| touched(state, at, true, now_ns, &effects);
        },
        // A finger on a deck's block on its flank opens its overlay or keeps it up, at any
        // time, locked or not. On the overlay while it is whole it keeps it up, and put down
        // on a target it is that target's action: a preset sets brake and start, and the knob
        // catches up with it; the lock toggles, and unlocked the knob catches up. While locked
        // the lock is the only target; BEAT and the fractions are refused until a deck has a
        // beat grid. Anywhere else, or while the panel grows or shrinks, a touch is nothing to
        // the overlay.
        .touch => |t| {
            const pressed = state.press.next(t.at, state.touching, t.t_ns);
            state.touching = t.at != null;
            // a press acts at its settled place; any other report only shows what it covers
            const down = pressed != null;
            const at = pressed orelse t.at orelse return effects;
            touched(state, at, down, t.t_ns, &effects);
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
        // deck's times and lock, the knob catching up to them; the jogs' display, the mixer's
        // settings and QUANTIZE. Not a hand's change.
        .preferences => |read| {
            if (state.changed != 0) return effects;
            state.jog_display = read.jog_display;
            state.mixer = read.mixer;
            for (&state.controls, read.deck, std.enums.values(board.Deck)) |*d, kept, deck| {
                const was = d.vinyl.times;
                d.vinyl.apply(kept);
                timesSent(&effects, deck, was, d.vinyl.times);
                effects.add(.{ .deck = .{ .deck = deck, .command = .{ .quantize_kept = read.quantize } } });
            }
        },
    }
    return effects;
}

/// What a touch report does at `at`: the overlay it covers shown, and when it is a press
/// (`down`) what it hits.
fn touched(state: *State, at: touch.Point, down: bool, t_ns: u64, effects: *Effects) void {
    var covered = false;
    for (&state.controls, std.enums.values(board.Deck)) |*d, deck| {
        const s = &d.vinyl;
        if (targets.opener(deck).holds(at.x, at.y)) {
            d.shown(t_ns);
            covered = true;
            continue;
        }
        if (!d.overlay.whole(t_ns) or !targets.panel(deck).holds(at.x, at.y)) continue;
        d.shown(t_ns);
        covered = true;
        if (!down) continue;
        const part = targets.hit(deck, at.x, at.y) orelse continue;
        if (s.locked and part != .lock) continue;
        const preset: core.control.vinyl.Preset = switch (part) {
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
        const was = s.times;
        s.choose(preset);
        state.changed +%= 1;
        timesSent(effects, deck, was, s.times);
    }
    if (covered or !down) return;
    if (state.pairing) |p| {
        if (targets.pairingUp(p.code != null, if (p.ended != null) p.ended_ns else null, t_ns)) {
            if (targets.pairingHit(at.x, at.y)) |part| {
                if (part == .cancel and p.code != null) effects.add(.{ .net = .cancel });
                return;
            }
        }
    }
    if (state.browser) |*b| {
        const hit = targets.browserHit(at.x, at.y) orelse return;
        switch (hit) {
            // On the first page a present stick's row's right end ejects it; any
            // other row's end is the row.
            .row_end => |row| {
                if (ejected(state, b.*, row)) |socket| {
                    effects.add(.{ .disk = .{ .eject = .{ .socket = socket } } });
                    return;
                }
                if (!b.pending and state.listing.state == .ready and b.generation == state.listing.generation and b.scroll + row < state.listing.count) b.selected = b.scroll + row;
            },
            .row => |row| {
                if (!b.pending and state.listing.state == .ready and b.generation == state.listing.generation and b.scroll + row < state.listing.count) b.selected = b.scroll + row;
            },
            .button => |button| switch (button) {
                .close => state.browser = null,
                .open => enter(state, effects),
                .up => if (state.listing.up) askBrowse(state, effects, .up),
                .previous => if (state.listing.before) askBrowse(state, effects, .previous),
                .next => if (state.listing.after) askBrowse(state, effects, .next),
                .refresh => if (state.listing.place != null) askBrowse(state, effects, .refresh),
            },
        }
        return;
    }
    if (state.menu) |*m| {
        if (menus.tabAt(at.x, at.y)) |tab| {
            m.* = .{ .tab = tab };
            state.last_tab = tab;
        } else if (menus.menuHit(m.tab, at.x, at.y)) |part| switch (part) {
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
            .mixer => |row| {
                stepMixer(&state.mixer, row);
                state.changed +%= 1;
            },
        };
    }
}

/// A touch on MIXER's row: its setting to its next value, round to its first.
fn stepMixer(m: *mixer_frame.Settings, row: menus.MixerRow) void {
    switch (row) {
        .channel_fader_curve => m.channel_fader_curve = nextOf(m.channel_fader_curve),
        .crossfader_curve => m.crossfader_curve = nextOf(m.crossfader_curve),
        .master_attenuator => m.master_attenuator = nextOf(m.master_attenuator),
        .booth_attenuator => m.booth_attenuator = nextOf(m.booth_attenuator),
        .eq_curve => m.eq_curve = nextOf(m.eq_curve),
        .master_eq => m.master_eq = nextOf(m.master_eq),
        .peak_limiter => m.peak_limiter = !m.peak_limiter,
    }
}

/// The value after `v` among its enum's, round to the first.
fn nextOf(v: anytype) @TypeOf(v) {
    const values = comptime std.enums.values(@TypeOf(v));
    for (values, 0..) |each, i| if (each == v) return values[(i + 1) % values.len];
    unreachable;
}

fn openBrowser(state: *State) void {
    state.browser = .{ .generation = state.listing.generation };
}

/// The stick a touch on a row's right end ejects: a present drive's row of the first page
/// shown; none for any other.
fn ejected(state: *const State, b: targets.Browser, row: u8) ?board.usb.Socket {
    const page = &state.listing;
    if (page.place != null or b.pending or b.generation != page.generation) return null;
    const index = b.scroll + row;
    if (index >= disk.browser.Source.all.len) return null;
    return switch (disk.browser.Source.all[index]) {
        .drive => |socket| if (page.present.drives[@backingInt(socket)]) socket else null,
        .peer => null,
    };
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

/// A deck's levels as the controls hold them, each as the event that sets it: what a deck
/// that lost an event is sent afresh, so that none it lost stays wrong. `quantize` is the
/// decks' own as last reported, set on a deck that may have missed its key. The slider is
/// among them once it has been read. A key's press that was lost stays lost.
pub const Levels = struct {
    list: [most]engine.Command = undefined,
    len: u8 = 0,

    pub const most = 7;

    pub fn slice(self: *const Levels) []const engine.Command {
        return self.list[0..self.len];
    }
};

pub fn levels(state: *const State, deck: board.Deck, quantize: bool) Levels {
    const d = state.controls[@backingInt(deck)];
    const t = d.vinyl.times;
    var out: Levels = .{};
    for ([_]engine.Command{
        .{ .shift = d.down() },
        .{ .adjust = d.adjust() },
        .{ .brake_ms = @intCast(t.brake_ms) },
        .{ .start_ms = @intCast(t.start_ms) },
        .{ .lift_ms = @intCast(t.lift_ms) },
        .{ .quantize_kept = quantize },
    }) |command| {
        out.list[out.len] = command;
        out.len += 1;
    }
    if (d.slider) |ppm| {
        out.list[out.len] = .{ .slider = ppm };
        out.len += 1;
    }
    return out;
}

/// No load's number: the first asked is 1.
pub const no_load: u32 = 0;

/// An event its deck's ring had no room for, dropped. A load or an unload is sent again at
/// the lane's next word: the deck is taken to hold a load that is no lane's, so a lane that
/// is ready sends its load and a lane that holds nothing an unload.
pub fn unsent(state: *State, deck: board.Deck, command: engine.Command) void {
    switch (command) {
        .load, .unload => state.holds[@backingInt(deck)] = no_load,
        else => {},
    }
}

/// Each of a deck's vinyl times that moved, sent it as its event.
fn timesSent(effects: *Effects, deck: board.Deck, was: core.control.vinyl.Times, now: core.control.vinyl.Times) void {
    if (now.brake_ms != was.brake_ms) effects.add(.{ .deck = .{ .deck = deck, .command = .{ .brake_ms = @intCast(now.brake_ms) } } });
    if (now.start_ms != was.start_ms) effects.add(.{ .deck = .{ .deck = deck, .command = .{ .start_ms = @intCast(now.start_ms) } } });
    if (now.lift_ms != was.lift_ms) effects.add(.{ .deck = .{ .deck = deck, .command = .{ .lift_ms = @intCast(now.lift_ms) } } });
}

/// The beats a pad's loop is long, as a power of two: the pads 1/4, 1/2, 1, 2, 4, 8, 16, 32.
fn beats(pad: u3) i8 {
    return @as(i8, pad) - 2;
}

/// The settings kept on a drive, as the disk thread is given them: what the controls hold,
/// and `quantize`, the decks' own as their report says it.
pub fn preferences(state: *const State, quantize: bool) disk.preferences.Preferences {
    var out: disk.preferences.Preferences = .{ .jog_display = state.jog_display, .mixer = state.mixer, .quantize = quantize };
    for (&out.deck, state.controls) |*kept, d| kept.* = d.vinyl.kept();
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

/// The thread's tick at `ms`, neither deck looping.
fn tickAt(ms: u64) Input {
    return .{ .decks = .{ .since_start_ms = ms, .looping = @splat(false) } };
}

/// The thread's tick at `ms`, each deck looping or not as its report says.
fn tickLooping(ms: u64, looping: [board.decks]bool) Input {
    return .{ .decks = .{ .since_start_ms = ms, .looping = looping } };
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

test "a TEMPO slider moved gives its deck the tempo its reading asks, and the other deck nothing" {
    var state: State = .{};
    // the left slider at its top stop: a tenth slower
    try expectCommand(.left, .{ .slider = -100_000 }, step(&state, changed(.{ .tempo = .left }, 16354)));
    // the right slider at its bottom stop: a tenth faster
    try expectCommand(.right, .{ .slider = 100_000 }, step(&state, changed(.{ .tempo = .right }, 15)));
}

test "a slider at rest in its centre asks the track's own speed, once: its wandering there gives nothing more; a level is given again" {
    var state: State = .{};
    try expectCommand(.left, .{ .slider = 0 }, step(&state, level(.{ .tempo = .left }, 8130)));
    for ([_]u16{ 8131, 8128, 8140, 8100, 8130 }) |reading| try expectNothing(step(&state, changed(.{ .tempo = .left }, reading)));
    // the link's replies were lost and it answers again: the slider has not moved, and is
    // where it stands
    try expectCommand(.left, .{ .slider = 0 }, step(&state, level(.{ .tempo = .left }, 8130)));
    // out of the hold it is another tempo
    try expectCommand(.left, .{ .slider = core.control.tempo.ppm(config.control.sliders[0], deck_controls.tempo_line, 8130 + 97) }, step(&state, changed(.{ .tempo = .left }, 8130 + 97)));
}

test "JOG MODE pressed gives the deck nothing: held it only turns the brake knob to the lift" {
    var state: State = .{};
    try expectNothing(step(&state, changed(.{ .jog_mode = .left }, 1)));
    try testing.expectEqual(Knob.lift, state.controls[0].vinyl.sets);
    try expectNothing(step(&state, changed(.{ .jog_mode = .left }, 0)));
}

test "TEMPO RESET is sent at a press, after SHIFT's own events in the order they happened; a press found down after a gap is nothing; let go is nothing" {
    var state: State = .{};
    try expectCommand(.left, .tempo_reset, step(&state, changedAt(.{ .tempo_reset = .left }, 1, 10)));
    try expectNothing(step(&state, changedAt(.{ .tempo_reset = .left }, 0, 20)));
    // SHIFT held: the deck is sent it before the press
    try expectCommand(.left, .{ .shift = true }, step(&state, changedAt(.{ .shift = .left }, 1, 30)));
    try expectCommand(.left, .tempo_reset, step(&state, changedAt(.{ .tempo_reset = .left }, 1, 40)));
    _ = step(&state, changedAt(.{ .tempo_reset = .left }, 0, 50));
    // SHIFT let go: the deck is sent it up at once, cool-down or not
    try expectCommand(.left, .{ .shift = false }, step(&state, changedAt(.{ .shift = .left }, 0, 60)));
    try expectCommand(.left, .tempo_reset, step(&state, changedAt(.{ .tempo_reset = .left }, 1, 70)));
    // found down after a gap: no press; let go and pressed, one
    try expectNothing(step(&state, level(.{ .tempo_reset = .right }, 1)));
    try expectNothing(step(&state, changed(.{ .tempo_reset = .right }, 0)));
    try expectCommand(.right, .tempo_reset, step(&state, changed(.{ .tempo_reset = .right }, 1)));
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
    try testing.expect(state.browser == null and state.menu == null);
}

fn listedPage(generation: u32) disk.browser.View {
    var page: disk.browser.View = .{ .generation = generation, .state = .ready, .place = .{ .drive = .usb_1 }, .count = config.browser.entries };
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
    _ = tap(&state, touchAt(row.x + 10, row.y + 10, 1));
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
    page.place = null;
    page.count = 3;
    _ = step(&state, .{ .listing = &page });
    try expectNothing(step(&state, changed(.{ .load = .right }, 1)));
}

test "MENU opens settings, tabs and encoder scroll them, NETWORK opens files, and MENU returns from files" {
    var state: State = .{};
    try expectNothing(step(&state, level(.menu, 1)));
    try testing.expect(state.menu == null);
    _ = step(&state, changed(.menu, 1));
    try testing.expectEqual(menus.Tab.info, state.menu.?.tab);
    _ = step(&state, level(.browse, 500));
    _ = step(&state, changed(.browse, 520));
    try testing.expectEqual(menus.scrollMost(.info), state.menu.?.scroll);
    const tab = menus.tabBox(.network);
    _ = tap(&state, touchAt(tab.x + 5, tab.y + 5, 1));
    try testing.expectEqual(menus.Menu{ .tab = .network }, state.menu.?);
    _ = step(&state, lifted(2));
    const files = targets.rowBox(@backingInt(menus.NetworkRow.files));
    _ = tap(&state, touchAt(files.x + 5, files.y + 5, 3));
    try testing.expect(state.browser != null);
    _ = step(&state, changed(.menu, 1));
    try testing.expect(state.browser == null);
    try testing.expectEqual(menus.Tab.network, state.menu.?.tab);
    _ = step(&state, changed(.menu, 1));
    try testing.expect(state.menu == null);
    _ = step(&state, changed(.menu, 1));
    try testing.expectEqual(menus.Tab.network, state.menu.?.tab);
}

test "SYSTEM asks for pairing, CANCEL ends it, and an overlay takes touches before the menu" {
    var state: State = .{ .menu = .{ .tab = .system }, .pairing = .{} };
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
    state.controls[0].shown(t);
    // The overlay covers the left of NETWORK's pair row. It must not start pairing.
    const taken = tap(&state, touchAt(pair.x + 5, pair.y + 5, t + overlay_times.pop_ns));
    for (taken.slice()) |effect| try testing.expect(effect != .net);
}

/// A deck's lane as the disk thread publishes it.
fn laneSaid(deck: board.Deck, said: disk.lane.Said) Input {
    return .{ .lane = .{ .deck = deck, .said = said } };
}

/// A track a lane holds, answering the request numbered `request`: the load numbered
/// `load` of the deck's lane, `frames` long.
fn trackOf(deck: board.Deck, request: u32, load: u24, frames: u32) disk.lane.Track {
    return .{ .request = request, .loaded = .{ .lane = disk.lane.of(deck), .load = load }, .frames = frames, .name = .of("a track.wav") };
}

fn expectDisk(request: disk.Request, effects: Effects) !void {
    try testing.expectEqual(@as(usize, 1), effects.slice().len);
    try testing.expectEqual(Effect{ .disk = request }, effects.slice()[0]);
}

/// The browser open on a page of files in USB 1, its first row chosen: LOAD then loads it.
fn browsing(state: *State) void {
    const page = listedPage(41);
    _ = step(state, .{ .listing = &page });
    _ = step(state, changed(.browse_open, 1));
}

const chosen_row: disk.browser.Selection = .{ .generation = 41, .row = 0 };

test "LOAD pressed with the browser closed opens it on the source last used and asks nothing; with it open, a load of the chosen file under the next number" {
    var state: State = .{};
    const page = listedPage(41);
    _ = step(&state, .{ .listing = &page });
    state.menu = .{ .tab = .info };
    try expectNothing(step(&state, changed(.{ .load = .left }, 1)));
    try testing.expect(state.browser != null and state.menu == null);
    try testing.expectEqual(@as(u32, 0), state.request);
    try expectNothing(step(&state, changed(.{ .load = .left }, 0)));
    try expectDisk(.{ .load = .{ .deck = .left, .request = 1, .choice = chosen_row } }, step(&state, changed(.{ .load = .left }, 1)));
    try expectDisk(.{ .load = .{ .deck = .right, .request = 2, .choice = chosen_row } }, step(&state, changed(.{ .load = .right }, 1)));
    try expectNothing(step(&state, level(.{ .load = .right }, 1)));
    try testing.expectEqual([board.decks]?u32{ 1, 2 }, state.asked);
}

test "on the browser's first page a touch on a present stick's row end ejects it; on an absent one, the desktop's, or a folder's row, it chooses the row" {
    var state: State = .{};
    var page = listedPage(12);
    page.place = null;
    page.count = 3;
    page.present = .{ .drives = .{ true, false }, .peer = true };
    _ = step(&state, .{ .listing = &page });
    _ = step(&state, changed(.browse_open, 1));
    const end_0 = targets.browserRowEnd(0);
    try expectDisk(.{ .eject = .{ .socket = .usb_1 } }, tap(&state, touchAt(end_0.x + 5, end_0.y + 5, 1)));
    _ = step(&state, touchAt(-1, -1, 2));
    _ = step(&state, .{ .touch = .{ .at = null, .t_ns = 2 } });
    const end_1 = targets.browserRowEnd(1);
    try expectNothing(tap(&state, touchAt(end_1.x + 5, end_1.y + 5, 3)));
    try testing.expectEqual(@as(u8, 1), state.browser.?.selected);
    _ = step(&state, .{ .touch = .{ .at = null, .t_ns = 4 } });
    const end_2 = targets.browserRowEnd(2);
    try expectNothing(tap(&state, touchAt(end_2.x + 5, end_2.y + 5, 5)));
    try testing.expectEqual(@as(u8, 2), state.browser.?.selected);
    // in a stick's folder a row's end is the row
    _ = step(&state, .{ .touch = .{ .at = null, .t_ns = 6 } });
    const files = listedPage(13);
    _ = step(&state, .{ .listing = &files });
    try expectNothing(tap(&state, touchAt(end_0.x + 5, end_0.y + 5, 7)));
}

test "LOAD on the browser's first page, the sources, asks nothing" {
    var state: State = .{};
    var page = listedPage(9);
    page.place = null;
    page.count = 3;
    _ = step(&state, .{ .listing = &page });
    _ = step(&state, changed(.browse_open, 1));
    try expectNothing(step(&state, changed(.{ .load = .left }, 1)));
    // its row is a source to enter: the knob's push asks for it
    page.rows[0].directory = true;
    _ = step(&state, .{ .listing = &page });
    try expectDisk(.{ .browse = .{ .enter = .{ .generation = 9, .row = 0 } } }, step(&state, changed(.browse_push, 1)));
}

test "a lane that says ready with the number asked sends its deck the load, once, with the lane's handle and length" {
    var state: State = .{};
    browsing(&state);
    _ = step(&state, changed(.{ .load = .left }, 1));
    try expectNothing(step(&state, laneSaid(.left, .{ .asked = .{ .loading = .{ .request = 1, .name = .of("a track.wav") } } })));
    const ready = trackOf(.left, 1, 7, 441_000);
    try expectCommand(.left, .{ .load = .{ .of = ready.loaded, .frames = 441_000 } }, step(&state, laneSaid(.left, .{ .held = .{ .ready = ready } })));
    try testing.expectEqual(@as(?u32, 1), state.holds[0]);
    try expectNothing(step(&state, laneSaid(.left, .{ .held = .{ .ready = ready } })));
    try expectNothing(step(&state, laneSaid(.left, .{ .held = .{ .ready = ready } })));
    try testing.expectEqual(@as(?u32, null), state.holds[1]);
}

test "a load or an unload its deck's ring had no room for is sent again at the lane's next word; any other event dropped changes nothing" {
    var state: State = .{};
    browsing(&state);
    _ = step(&state, changed(.{ .load = .left }, 1));
    const ready = trackOf(.left, 1, 7, 441_000);
    const load: engine.Command = .{ .load = .{ .of = ready.loaded, .frames = 441_000 } };
    try expectCommand(.left, load, step(&state, laneSaid(.left, .{ .held = .{ .ready = ready } })));
    // a key's event dropped: the load is not sent again
    unsent(&state, .left, .reloop);
    try expectNothing(step(&state, laneSaid(.left, .{ .held = .{ .ready = ready } })));
    // the load dropped: sent again, once
    unsent(&state, .left, load);
    try expectCommand(.left, load, step(&state, laneSaid(.left, .{ .held = .{ .ready = ready } })));
    try expectNothing(step(&state, laneSaid(.left, .{ .held = .{ .ready = ready } })));
    // the lane lets go and the unload is dropped: sent again, once; the other deck nothing
    try expectCommand(.left, .unload, step(&state, laneSaid(.left, .{})));
    unsent(&state, .left, .unload);
    try expectCommand(.left, .unload, step(&state, laneSaid(.left, .{})));
    try expectNothing(step(&state, laneSaid(.left, .{})));
    try testing.expectEqual(@as(?u32, null), state.holds[1]);
    // an unload dropped and the lane ready with the next load by then: the load is sent
    _ = step(&state, changed(.{ .load = .left }, 0));
    _ = step(&state, changed(.{ .load = .left }, 1));
    unsent(&state, .left, .unload);
    const next = trackOf(.left, 2, 8, 1000);
    try expectCommand(.left, .{ .load = .{ .of = next.loaded, .frames = 1000 } }, step(&state, laneSaid(.left, .{ .held = .{ .ready = next } })));
}

test "a lane that is ready for a load this function did not last ask sends nothing" {
    var state: State = .{};
    try expectNothing(step(&state, laneSaid(.left, .{ .held = .{ .ready = trackOf(.left, 9, 1, 1000) } })));
    browsing(&state);
    _ = step(&state, changed(.{ .load = .left }, 1));
    _ = step(&state, changed(.{ .load = .left }, 0));
    _ = step(&state, changed(.{ .load = .left }, 1));
    try expectNothing(step(&state, laneSaid(.left, .{ .held = .{ .ready = trackOf(.left, 1, 2, 1000) } })));
    const second = trackOf(.left, 2, 3, 2000);
    try expectCommand(.left, .{ .load = .{ .of = second.loaded, .frames = 2000 } }, step(&state, laneSaid(.left, .{ .held = .{ .ready = second } })));
}

test "a deck that was sent a load is told to let it go when its lane holds nothing to play, once" {
    var state: State = .{};
    browsing(&state);
    _ = step(&state, changed(.{ .load = .right }, 1));
    _ = step(&state, laneSaid(.right, .{ .held = .{ .ready = trackOf(.right, 1, 4, 5000) } }));
    _ = step(&state, changed(.{ .load = .right }, 0));
    try expectDisk(.{ .load = .{ .deck = .right, .request = 2, .choice = chosen_row } }, step(&state, changed(.{ .load = .right }, 1)));
    // the next load under way, the lane still holding the first: the deck plays on
    const first = trackOf(.right, 1, 4, 5000);
    try expectNothing(step(&state, laneSaid(.right, .{ .held = .{ .ready = first }, .asked = .{ .loading = .{ .request = 2, .name = .of("next.wav") } } })));
    // committed, the first let go and the next not yet ready: the deck lets go, once
    try expectCommand(.right, .unload, step(&state, laneSaid(.right, .{ .asked = .{ .loading = .{ .request = 2, .name = .of("next.wav") } } })));
    try expectNothing(step(&state, laneSaid(.right, .{ .asked = .{ .loading = .{ .request = 2, .name = .of("next.wav") } } })));
    const next = trackOf(.right, 2, 5, 6000);
    try expectCommand(.right, .{ .load = .{ .of = next.loaded, .frames = 6000 } }, step(&state, laneSaid(.right, .{ .held = .{ .ready = next } })));
    try expectCommand(.right, .unload, step(&state, laneSaid(.right, .{})));
    try expectNothing(step(&state, laneSaid(.right, .{})));
    try expectNothing(step(&state, laneSaid(.left, .{})));
}

test "a drive that left and a load refused send a deck nothing; the track held through a refused load stays the deck's" {
    var state: State = .{};
    browsing(&state);
    _ = step(&state, changed(.{ .load = .left }, 1));
    const held = trackOf(.left, 1, 2, 3000);
    _ = step(&state, laneSaid(.left, .{ .held = .{ .ready = held } }));
    try expectNothing(step(&state, laneSaid(.left, .{ .held = .{ .gone = held } })));
    try testing.expectEqual(@as(?u32, 1), state.holds[0]);
    // a load refused over it: the deck keeps it
    _ = step(&state, changed(.{ .load = .left }, 0));
    _ = step(&state, changed(.{ .load = .left }, 1));
    try expectNothing(step(&state, laneSaid(.left, .{ .held = .{ .gone = held }, .asked = .{ .refused = .{ .request = 2, .why = .unknown_format } } })));
    try testing.expectEqual(@as(?u32, 1), state.holds[0]);
    _ = step(&state, changed(.{ .load = .right }, 1));
    try expectNothing(step(&state, laneSaid(.right, .{ .asked = .{ .refused = .{ .request = 2, .why = .unsupported_rate } } })));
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
    const overlay = state.controls[1].overlay;
    for ([_]u16{ 401, 399, 400 + config.control.knob_dead_band, 400 - config.control.knob_dead_band }) |r| {
        try expectNothing(step(&state, knobAt(.right, r, 6_000)));
    }
    try testing.expectEqual(overlay, state.controls[1].overlay);
    try testing.expectEqual(@as(u32, 1), state.changed);
}

test "a turn of VINYL SPEED ADJUST shows its deck's overlay; the knob's first reading, a level, does not" {
    var state: State = .{};
    _ = step(&state, level(.{ .vinyl_speed = .left }, 300));
    try testing.expectEqual(overlay_times.Times{}, state.controls[0].overlay);
    const t: u64 = 5 * std.time.ns_per_s;
    _ = step(&state, .{ .control = .{ .control = .{ .vinyl_speed = .left }, .value = 310, .t_ns = t, .level = false } });
    try testing.expectEqual(overlay_times.Times{ .shown_ns = t, .adjusted_ns = t }, state.controls[0].overlay);
    _ = step(&state, .{ .control = .{ .control = .{ .vinyl_speed = .left }, .value = 320, .t_ns = t + 1_000, .level = false } });
    try testing.expectEqual(overlay_times.Times{ .shown_ns = t, .adjusted_ns = t + 1_000 }, state.controls[0].overlay);
    try testing.expectEqual(overlay_times.Times{}, state.controls[1].overlay);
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
    try testing.expectEqual(whole + 10, state.controls[0].overlay.adjusted_ns);
    _ = step(&state, lifted(whole + 20));
    const held = state.controls[0].vinyl.times;
    try expectNothing(tap(&state, touchOn(.left, .power, whole + 25)));
    _ = step(&state, lifted(whole + 25));
    try expectNothing(step(&state, .{ .control = .{ .control = .{ .vinyl_speed = .left }, .value = config.control.vinyl_top, .t_ns = whole + 30, .level = false } }));
    try testing.expectEqual(held, state.controls[0].vinyl.times);
    try testing.expectEqual(whole + 30, state.controls[0].overlay.adjusted_ns);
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
    try expectCommands(.right, &.{ .{ .brake_ms = @intCast(power.brake_ms) }, .{ .start_ms = @intCast(power.start_ms) } }, tap(&state, touchOn(.right, .power, whole + 3)));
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
    try testing.expectEqual(whole, state.controls[1].overlay.adjusted_ns);
    _ = tap(&state, touchAt(400, 470, whole + 5));
    _ = step(&state, lifted(whole + 5));
    try testing.expectEqual(whole, state.controls[1].overlay.adjusted_ns);
    _ = tap(&state, touchOn(.left, .lock, whole + 6));
    _ = step(&state, lifted(whole + 6));
    try testing.expect(!state.controls[0].vinyl.locked);
    try testing.expectEqual(overlay_times.Times{}, state.controls[0].overlay);
    _ = tap(&state, touchOn(.right, .lock, whole + overlay_times.hide_ns + 1));
    try testing.expect(!state.controls[1].vinyl.locked);
}

test "a touch on a deck's block on its flank opens its overlay at any time, locked or not, and does nothing else" {
    var state: State = .{};
    const opener = targets.opener(.left);
    const t: u64 = 5 * std.time.ns_per_s;
    try expectNothing(tap(&state, touchAt(opener.x + 1, opener.y + 1, t)));
    _ = step(&state, lifted(t));
    try testing.expectEqual(overlay_times.Times{ .shown_ns = t, .adjusted_ns = t }, state.controls[0].overlay);
    try testing.expectEqual(overlay_times.Times{}, state.controls[1].overlay);
    _ = tap(&state, touchOn(.left, .lock, t + overlay_times.pop_ns));
    _ = step(&state, lifted(t + overlay_times.pop_ns));
    try testing.expect(state.controls[0].vinyl.locked);
    const later = t + 60 * std.time.ns_per_s;
    _ = tap(&state, touchAt(opener.x + 1, opener.y + 1, later));
    try testing.expectEqual(overlay_times.Times{ .shown_ns = later, .adjusted_ns = later }, state.controls[0].overlay);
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
    try testing.expectEqual(core.control.vinyl.Kept{ .brake_ms = 4_000, .start_ms = 2_000, .lift_ms = (core.control.vinyl.Times{}).lift_ms, .locked = false }, preferences(&state, true).deck[1]);
}

test "a touch on MIXER's row steps that setting to its next value, round to its first, and is a hand's change kept on a drive; a drive's mixer settings are applied as the rest" {
    var state: State = .{ .menu = .{ .tab = .mixer } };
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
    try testing.expectEqual(state.mixer, preferences(&state, true).mixer);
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
    read.deck[0] = .{ .brake_ms = 1_000, .start_ms = 500, .lift_ms = 300, .locked = true };
    read.deck[1] = (core.control.Vinyl{}).kept();
    read.jog_display = .artwork;
    // the right deck's times are its own already: only the left is sent its three; each is
    // sent QUANTIZE as it was kept
    const applied = step(&state, .{ .preferences = read });
    const want = [_]Effect{
        .{ .deck = .{ .deck = .left, .command = .{ .brake_ms = 1_000 } } },
        .{ .deck = .{ .deck = .left, .command = .{ .start_ms = 500 } } },
        .{ .deck = .{ .deck = .left, .command = .{ .lift_ms = 300 } } },
        .{ .deck = .{ .deck = .left, .command = .{ .quantize_kept = true } } },
        .{ .deck = .{ .deck = .right, .command = .{ .quantize_kept = true } } },
    };
    try testing.expectEqualSlices(Effect, &want, applied.slice());
    try testing.expect(state.controls[0].vinyl.locked);
    try testing.expect(!state.controls[0].vinyl.knob.caught);
    try testing.expectEqual(@as(u32, 0), state.changed);
    try testing.expectEqual(jog_display.Mode.artwork, state.jog_display);
    try testing.expectEqual(read, preferences(&state, read.quantize));
    // a hand's change on the right deck; then another drive's file: not applied to either
    _ = step(&state, level(.{ .vinyl_speed = .right }, 0));
    _ = step(&state, knobAt(.right, 100, 5_000));
    try testing.expectEqual(@as(u32, 1), state.changed);
    read.deck[0].brake_ms = 3_000;
    read.jog_display = .info;
    try expectNothing(step(&state, .{ .preferences = read }));
    try testing.expectEqual(@as(u32, 1_000), state.controls[0].vinyl.times.brake_ms);
    try testing.expectEqual(jog_display.Mode.artwork, state.jog_display);
}

test "a drive's settings that move both decks' times send each its own" {
    var state: State = .{};
    var read: disk.preferences.Preferences = .{};
    read.deck[0].brake_ms = 700;
    read.deck[1].start_ms = 700;
    const effects = step(&state, .{ .preferences = read });
    const want = [_]Effect{
        .{ .deck = .{ .deck = .left, .command = .{ .brake_ms = 700 } } },
        .{ .deck = .{ .deck = .left, .command = .{ .quantize_kept = true } } },
        .{ .deck = .{ .deck = .right, .command = .{ .start_ms = 700 } } },
        .{ .deck = .{ .deck = .right, .command = .{ .quantize_kept = true } } },
    };
    try testing.expectEqualSlices(Effect, &want, effects.slice());
}

test "the most an input does: a pad mode key pressed with every pad of its deck down as a hot cue, each let go" {
    var state: State = .{};
    for (0..control_map.pads) |n| _ = step(&state, changed(.{ .pad = .{ .deck = .right, .n = @intCast(n) } }, 1));
    const effects = step(&state, changed(.{ .pad_mode = .{ .deck = .right, .key = .beat_jump } }, 1));
    try testing.expectEqual(@as(usize, Effects.max), effects.slice().len);
    for (effects.slice(), 0..) |effect, n| try testing.expectEqual(Effect{ .deck = .{ .deck = .right, .command = .{ .hot_cue_up = @intCast(n) } } }, effect);
}

test "no input leaves more to be done than an input may" {
    var read: disk.preferences.Preferences = .{};
    read.deck[0].brake_ms = 700;
    read.deck[1].lift_ms = 700;
    const inputs = [_]Input{
        level(.{ .tempo = .left }, 0),                                      changed(.{ .tempo = .right }, 16383),
        changed(.browse, 1),                                                tickLooping(1 << 40, .{ true, false }),
        changed(.{ .load = .left }, 1),                                     laneSaid(.left, .{ .held = .{ .ready = trackOf(.left, 1, 1, 10) } }),
        laneSaid(.left, .{}),                                               changed(.{ .shift = .left }, 1),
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
    };
    for (inputs) |first| {
        var state: State = .{};
        try testing.expect(step(&state, first).len <= Effects.max);
        for (inputs) |second| try testing.expect(step(&state, second).len <= Effects.max);
    }
}

test "LOOP IN, LOOP OUT and RELOOP/EXIT pressed are each its event on that deck's ring, SHIFT or not; let go, or found down after a gap, no event" {
    var state: State = .{};
    try expectCommands(.left, &.{ .loop_in, .{ .adjust = .in } }, step(&state, changed(.{ .loop_in = .left }, 1)));
    try expectCommand(.left, .{ .adjust = .none }, step(&state, changed(.{ .loop_in = .left }, 0)));
    try expectCommands(.left, &.{ .loop_out, .{ .adjust = .out } }, step(&state, changed(.{ .loop_out = .left }, 1)));
    try expectCommand(.left, .{ .adjust = .none }, step(&state, changed(.{ .loop_out = .left }, 0)));
    try expectCommand(.right, .reloop, step(&state, changed(.{ .reloop = .right }, 1)));
    // SHIFT with IN is the same event: the deck holds SHIFT, sent it before
    try expectCommand(.left, .{ .shift = true }, step(&state, changed(.{ .shift = .left }, 1)));
    try expectCommands(.left, &.{ .loop_in, .{ .adjust = .in } }, step(&state, changed(.{ .loop_in = .left }, 1)));
    // found down after a gap: no press, but the deck is sent the key is held
    try expectCommand(.right, .{ .adjust = .out }, step(&state, level(.{ .loop_out = .right }, 1)));
    try expectNothing(step(&state, level(.{ .loop_out = .right }, 1)));
    try expectNothing(step(&state, level(.{ .reloop = .left }, 1)));
}

test "LOOP IN or LOOP OUT held is the end the deck's jog moves: IN's while it is down, else OUT's" {
    var state: State = .{};
    try testing.expectEqual(engine.command.Adjust.none, state.controls[0].adjust());
    _ = step(&state, changed(.{ .loop_out = .left }, 1));
    try testing.expectEqual(engine.command.Adjust.out, state.controls[0].adjust());
    // IN down as well: IN's; IN let go, OUT's again
    _ = step(&state, changed(.{ .loop_in = .left }, 1));
    try testing.expectEqual(engine.command.Adjust.in, state.controls[0].adjust());
    _ = step(&state, changed(.{ .loop_in = .left }, 0));
    try testing.expectEqual(engine.command.Adjust.out, state.controls[0].adjust());
    _ = step(&state, changed(.{ .loop_out = .left }, 0));
    try testing.expectEqual(engine.command.Adjust.none, state.controls[0].adjust());
    // the other deck's keys are untouched
    try testing.expectEqual(engine.command.Adjust.none, state.controls[1].adjust());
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
    const deck_tab = menus.tabBox(.deck);
    try testing.expectEqual(menus.Tab.info, state.menu.?.tab);
    // the first report lands on the INFO tab it opened on, the next two on DECK
    const info_tab = menus.tabBox(.info);
    _ = step(&state, touchAt(info_tab.x + 5, info_tab.y + 5, 1));
    try testing.expectEqual(menus.Tab.info, state.menu.?.tab);
    _ = step(&state, touchAt(deck_tab.x + 5, deck_tab.y + 5, 2));
    _ = step(&state, touchAt(deck_tab.x + 6, deck_tab.y + 5, 3));
    try testing.expectEqual(menus.Tab.deck, state.menu.?.tab);
}

test "a finger held still gives one report: its press is made on the tick once the settling time has passed since it, at that report" {
    var state: State = .{};
    _ = step(&state, changed(.menu, 1));
    const deck_tab = menus.tabBox(.deck);
    const t0: u64 = 1_000 * std.time.ns_per_ms;
    try expectNothing(step(&state, touchAt(deck_tab.x + 5, deck_tab.y + 5, t0)));
    // a tick before the time: nothing yet
    _ = step(&state, tickAt(1_000 + config.control.touch_settle_ms - 1));
    try testing.expectEqual(menus.Tab.info, state.menu.?.tab);
    // the tick at it: pressed where the finger rests, once
    _ = step(&state, tickAt(1_000 + config.control.touch_settle_ms));
    try testing.expectEqual(menus.Tab.deck, state.menu.?.tab);
    state.menu.?.tab = .info;
    _ = step(&state, tickAt(1_000 + 10 * config.control.touch_settle_ms));
    _ = step(&state, lifted(t0 + 20 * config.control.touch_settle_ms * std.time.ns_per_ms));
    try testing.expectEqual(menus.Tab.info, state.menu.?.tab);
}

/// A deck's pad, by the number printed on it, from 1.
fn padOf(deck: board.Deck, printed: u8) control_map.Control {
    return .{ .pad = .{ .deck = deck, .n = @intCast(printed - 1) } };
}

/// A deck's pad mode key, by what is printed on it.
fn modeKey(deck: board.Deck, key: control_map.PadKey.Key) control_map.Control {
    return .{ .pad_mode = .{ .deck = deck, .key = key } };
}

test "a deck's pads are hot cues at a start: a pad pressed is its hot cue, by its number from 0, after SHIFT's own event when SHIFT went down first; let go, its let-go; each deck its own" {
    var state: State = .{};
    try testing.expectEqual(PadMode.hot_cue, state.keys[0].mode);
    try expectCommand(.left, .{ .hot_cue = 0 }, step(&state, changed(padOf(.left, 1), 1)));
    try expectCommand(.left, .{ .hot_cue_up = 0 }, step(&state, changed(padOf(.left, 1), 0)));
    // SHIFT down, the pad, SHIFT up, the pad let go: four events, in that order
    try expectCommand(.left, .{ .shift = true }, step(&state, changedAt(.{ .shift = .left }, 1, 10)));
    try expectCommand(.left, .{ .hot_cue = 7 }, step(&state, changedAt(padOf(.left, 8), 1, 20)));
    try expectCommand(.left, .{ .shift = false }, step(&state, changedAt(.{ .shift = .left }, 0, 30)));
    try expectCommand(.left, .{ .hot_cue_up = 7 }, step(&state, changedAt(padOf(.left, 8), 0, 40)));
    // the right deck's pad is the right deck's hot cue; the left's SHIFT is the left deck's
    try expectCommand(.left, .{ .shift = true }, step(&state, changedAt(.{ .shift = .left }, 1, 60)));
    try expectCommand(.right, .{ .hot_cue = 4 }, step(&state, changedAt(padOf(.right, 5), 1, 70)));
    try expectCommand(.right, .{ .hot_cue_up = 4 }, step(&state, changedAt(padOf(.right, 5), 0, 80)));
    // two pads down at once are each let go by its own number
    try expectCommand(.right, .{ .hot_cue = 0 }, step(&state, changed(padOf(.right, 1), 1)));
    try expectCommand(.right, .{ .hot_cue = 1 }, step(&state, changed(padOf(.right, 2), 1)));
    try expectCommand(.right, .{ .hot_cue_up = 0 }, step(&state, changed(padOf(.right, 1), 0)));
    try expectCommand(.right, .{ .hot_cue_up = 1 }, step(&state, changed(padOf(.right, 2), 0)));
}

test "a pad found down at a link's first reply is a level: nothing is sent, nor at its let-go; a pad whose press was sent, found up after lost replies, is let go" {
    var state: State = .{};
    try expectNothing(step(&state, level(padOf(.left, 2), 1)));
    try expectNothing(step(&state, changed(padOf(.left, 2), 0)));
    // up told as a level, never pressed: nothing
    try expectNothing(step(&state, level(padOf(.left, 2), 0)));
    // pressed and sent; replies lost; found still down: nothing, and its let-go is owed still
    try expectCommand(.left, .{ .hot_cue = 1 }, step(&state, changed(padOf(.left, 2), 1)));
    try expectNothing(step(&state, level(padOf(.left, 2), 1)));
    try expectCommand(.left, .{ .hot_cue_up = 1 }, step(&state, changed(padOf(.left, 2), 0)));
    // pressed and sent; replies lost, the let-go among them; found up: let go, once
    _ = step(&state, changed(padOf(.left, 2), 1));
    try expectCommand(.left, .{ .hot_cue_up = 1 }, step(&state, level(padOf(.left, 2), 0)));
    try expectNothing(step(&state, level(padOf(.left, 2), 0)));
}

test "BEAT LOOP pressed makes its deck's pads loops of beats, 1/4 to 32, and a let-go nothing; the other deck's pads are hot cues still" {
    var state: State = .{};
    try expectNothing(step(&state, changed(modeKey(.left, .beat_loop), 1)));
    try expectNothing(step(&state, changed(modeKey(.left, .beat_loop), 0)));
    try testing.expectEqual(PadMode.beat_loop, state.keys[0].mode);
    // pads 1 to 8: a quarter of a beat is two to the power -2, 32 beats two to the 5th
    for ([_]i8{ -2, -1, 0, 1, 2, 3, 4, 5 }, 1..) |exp, printed| {
        try expectCommand(.left, .{ .beat_loop = exp }, step(&state, changed(padOf(.left, @intCast(printed)), 1)));
        try expectNothing(step(&state, changed(padOf(.left, @intCast(printed)), 0)));
    }
    try testing.expectEqual(PadMode.hot_cue, state.keys[1].mode);
    try expectCommand(.right, .{ .hot_cue = 0 }, step(&state, changed(padOf(.right, 1), 1)));
    // found down after lost replies, a pad is no press in this mode either
    try expectNothing(step(&state, level(padOf(.left, 4), 1)));
}

test "BEAT JUMP pressed makes its deck's pads jumps of beats: 1 back, 1 on, 2 back, 2 on, 4 back, 4 on, 8 back, 8 on; a let-go nothing" {
    var state: State = .{};
    try expectNothing(step(&state, changed(modeKey(.right, .beat_jump), 1)));
    const want = [_]struct { exp: i8, back: bool }{
        .{ .exp = 0, .back = true }, .{ .exp = 0, .back = false },
        .{ .exp = 1, .back = true }, .{ .exp = 1, .back = false },
        .{ .exp = 2, .back = true }, .{ .exp = 2, .back = false },
        .{ .exp = 3, .back = true }, .{ .exp = 3, .back = false },
    };
    for (want, 1..) |jump, printed| {
        try expectCommand(.right, .{ .beat_jump = .{ .exp = jump.exp, .back = jump.back } }, step(&state, changed(padOf(.right, @intCast(printed)), 1)));
        try expectNothing(step(&state, changed(padOf(.right, @intCast(printed)), 0)));
    }
    // HOT CUE pressed: hot cues again
    try expectNothing(step(&state, changed(modeKey(.right, .hot_cue), 1)));
    try expectCommand(.right, .{ .hot_cue = 5 }, step(&state, changed(padOf(.right, 6), 1)));
}

test "SLIP LOOP pressed makes its deck's pads slip loops of beats, 1/4 to 32: a pad pressed is its loop and, let go, its let-go, by the same beats; a pad mode key found down is a level and chooses nothing" {
    var state: State = .{};
    try expectNothing(step(&state, changed(modeKey(.left, .slip_loop), 1)));
    try expectNothing(step(&state, changed(modeKey(.left, .slip_loop), 0)));
    try testing.expectEqual(PadMode.slip_loop, state.keys[0].mode);
    for ([_]i8{ -2, -1, 0, 1, 2, 3, 4, 5 }, 1..) |exp, printed| {
        try expectCommand(.left, .{ .slip_loop = exp }, step(&state, changed(padOf(.left, @intCast(printed)), 1)));
        try expectCommand(.left, .{ .slip_loop_up = exp }, step(&state, changed(padOf(.left, @intCast(printed)), 0)));
    }
    // two pads down at once are each let go by its own beats
    try expectCommand(.left, .{ .slip_loop = 0 }, step(&state, changed(padOf(.left, 3), 1)));
    try expectCommand(.left, .{ .slip_loop = -1 }, step(&state, changed(padOf(.left, 2), 1)));
    try expectCommand(.left, .{ .slip_loop_up = 0 }, step(&state, changed(padOf(.left, 3), 0)));
    try expectCommand(.left, .{ .slip_loop_up = -1 }, step(&state, changed(padOf(.left, 2), 0)));
    // found down after lost replies, a pad is no press, and owes no let-go; one whose press
    // was sent, found up after lost replies, is let go, once
    try expectNothing(step(&state, level(padOf(.left, 4), 1)));
    try expectNothing(step(&state, changed(padOf(.left, 4), 0)));
    _ = step(&state, changed(padOf(.left, 4), 1));
    try expectCommand(.left, .{ .slip_loop_up = 1 }, step(&state, level(padOf(.left, 4), 0)));
    try expectNothing(step(&state, level(padOf(.left, 4), 0)));
    // the other deck's pads are hot cues still
    try testing.expectEqual(PadMode.hot_cue, state.keys[1].mode);
    try expectNothing(step(&state, level(modeKey(.left, .beat_loop), 1)));
    try testing.expectEqual(PadMode.slip_loop, state.keys[0].mode);
}

test "SLIP pressed is its deck's event, the deck's own to turn over; found down, or let go, nothing; nothing to keep on a drive" {
    var state: State = .{};
    try expectNothing(step(&state, level(.{ .slip = .left }, 1)));
    try expectNothing(step(&state, changed(.{ .slip = .left }, 0)));
    try expectCommand(.left, .slip, step(&state, changed(.{ .slip = .left }, 1)));
    try expectNothing(step(&state, changed(.{ .slip = .left }, 0)));
    try testing.expectEqual(@as(u32, 0), state.changed);
    try expectCommand(.left, .slip, step(&state, changed(.{ .slip = .left }, 1)));
    try expectCommand(.right, .slip, step(&state, changed(.{ .slip = .right }, 1)));
}

test "a pad mode changed while pads are down lets them go first, in the pads' order, and their own let-go then sends nothing; the mode's own key lets none go" {
    var state: State = .{};
    _ = step(&state, changed(padOf(.left, 6), 1));
    _ = step(&state, changed(padOf(.left, 2), 1));
    // HOT CUE again: no mode changed, the pads stay down
    try expectNothing(step(&state, changed(modeKey(.left, .hot_cue), 1)));
    // the other deck's mode is nothing to them
    try expectNothing(step(&state, changed(modeKey(.right, .beat_loop), 1)));
    try expectCommands(.left, &.{ .{ .hot_cue_up = 1 }, .{ .hot_cue_up = 5 } }, step(&state, changed(modeKey(.left, .beat_loop), 1)));
    try expectNothing(step(&state, changed(padOf(.left, 2), 0)));
    try expectNothing(step(&state, changed(padOf(.left, 6), 0)));
    // a pad down as a loop of beats owes no let-go when the mode changes back
    try expectCommand(.left, .{ .beat_loop = 0 }, step(&state, changed(padOf(.left, 3), 1)));
    try expectNothing(step(&state, changed(modeKey(.left, .hot_cue), 1)));
    try expectNothing(step(&state, changed(padOf(.left, 3), 0)));
    // pads down as slip loops are let go by their beats when the mode changes, and their own
    // let-go then sends nothing
    _ = step(&state, changed(modeKey(.left, .slip_loop), 1));
    _ = step(&state, changed(padOf(.left, 5), 1));
    _ = step(&state, changed(padOf(.left, 1), 1));
    try expectNothing(step(&state, changed(modeKey(.left, .slip_loop), 1)));
    try expectCommands(.left, &.{ .{ .slip_loop_up = -2 }, .{ .slip_loop_up = 2 } }, step(&state, changed(modeKey(.left, .beat_jump), 1)));
    try expectNothing(step(&state, changed(padOf(.left, 1), 0)));
    try expectNothing(step(&state, changed(padOf(.left, 5), 0)));
}

test "4 BEAT pressed is its event, after SHIFT's own when SHIFT went down first; found down, or let go, nothing" {
    var state: State = .{};
    try expectCommand(.left, .four_beat, step(&state, changedAt(.{ .four_beat = .left }, 1, 10)));
    try expectNothing(step(&state, changedAt(.{ .four_beat = .left }, 0, 20)));
    try expectCommand(.right, .{ .shift = true }, step(&state, changedAt(.{ .shift = .right }, 1, 30)));
    try expectCommand(.right, .four_beat, step(&state, changedAt(.{ .four_beat = .right }, 1, 40)));
    try expectNothing(step(&state, level(.{ .four_beat = .left }, 1)));
    var found: State = .{};
    try expectNothing(step(&found, level(.{ .four_beat = .left }, 1)));
    // found down and held on: no press was sent, so no hold comes of it
    try expectNothing(step(&found, tickAt(10 * config.control.loop_hold_ms)));
}

test "4 BEAT held its time on a deck that was not looping at the press is the loop doubled, once, on the tick; let go before, or pressed on a looping deck, nothing more" {
    const hold = config.control.loop_hold_ms;
    var state: State = .{};
    _ = step(&state, tickAt(900));
    _ = step(&state, changedAt(.{ .four_beat = .left }, 1, 1_000));
    // the deck loops from the press: that is the press's own doing, not the deck at the press
    try expectNothing(step(&state, tickLooping(1_000 + hold - 1, .{ true, false })));
    try expectCommand(.left, .loop_double, step(&state, tickLooping(1_000 + hold, .{ true, false })));
    try expectNothing(step(&state, tickLooping(1_010 + hold, .{ true, false })));
    try expectNothing(step(&state, changedAt(.{ .four_beat = .left }, 0, 1_020 + hold)));
    try expectNothing(step(&state, tickLooping(1_030 + hold, .{ true, false })));

    // pressed on the deck now looping: the press alone, however long it is held
    _ = step(&state, changedAt(.{ .four_beat = .left }, 1, 5_000));
    try expectNothing(step(&state, tickLooping(5_000 + 2 * hold, .{ true, false })));
    _ = step(&state, changedAt(.{ .four_beat = .left }, 0, 5_000 + 2 * hold));

    // the right deck, not looping: let go a millisecond short of the time, nothing; pressed
    // again, the time runs from the new press
    _ = step(&state, changedAt(.{ .four_beat = .right }, 1, 8_000));
    _ = step(&state, changedAt(.{ .four_beat = .right }, 0, 8_000 + hold - 1));
    try expectNothing(step(&state, tickLooping(8_000 + hold, .{ true, false })));
    _ = step(&state, changedAt(.{ .four_beat = .right }, 1, 9_000));
    try expectNothing(step(&state, tickLooping(8_000 + 2 * hold - 1, .{ true, false })));
    // found still down after lost replies: the hold goes on from its press
    try expectNothing(step(&state, level(.{ .four_beat = .right }, 1)));
    try expectCommand(.right, .loop_double, step(&state, tickLooping(9_000 + hold, .{ true, true })));
    try expectNothing(step(&state, tickLooping(9_000 + 2 * hold, .{ true, true })));
}

test "LOOP IN held its time is one event more, once, on the tick, beside its press; let go before, or found down, it is not" {
    const hold = config.control.loop_hold_ms;
    var state: State = .{};
    try expectCommands(.right, &.{ .loop_in, .{ .adjust = .in } }, step(&state, changedAt(.{ .loop_in = .right }, 1, 2_000)));
    try expectNothing(step(&state, tickAt(2_000 + hold - 1)));
    try expectCommand(.right, .loop_in_held, step(&state, tickAt(2_000 + hold)));
    try expectNothing(step(&state, tickAt(2_000 + 2 * hold)));
    // let go: the jog's ADJUST ends
    try expectCommand(.right, .{ .adjust = .none }, step(&state, changedAt(.{ .loop_in = .right }, 0, 2_000 + 3 * hold)));
    // a press let go early
    _ = step(&state, changedAt(.{ .loop_in = .right }, 1, 6_000));
    _ = step(&state, changedAt(.{ .loop_in = .right }, 0, 6_000 + hold - 1));
    try expectNothing(step(&state, tickAt(6_000 + hold)));
    // found down at a link's first reply: held, for ADJUST alone, however long
    try expectCommand(.left, .{ .adjust = .in }, step(&state, level(.{ .loop_in = .left }, 1)));
    try expectNothing(step(&state, tickAt(60_000)));
}

test "both decks' 4 BEAT and LOOP IN held their time are each deck's two events on one tick" {
    var state: State = .{};
    for (std.enums.values(board.Deck)) |deck| {
        _ = step(&state, changedAt(.{ .four_beat = deck }, 1, 100));
        _ = step(&state, changedAt(.{ .loop_in = deck }, 1, 100));
    }
    const effects = step(&state, tickAt(100 + config.control.loop_hold_ms));
    try testing.expectEqual(@as(usize, 4), effects.slice().len);
    try testing.expectEqual(Effect{ .deck = .{ .deck = .left, .command = .loop_double } }, effects.slice()[0]);
    try testing.expectEqual(Effect{ .deck = .{ .deck = .left, .command = .loop_in_held } }, effects.slice()[1]);
    try testing.expectEqual(Effect{ .deck = .{ .deck = .right, .command = .loop_double } }, effects.slice()[2]);
    try testing.expectEqual(Effect{ .deck = .{ .deck = .right, .command = .loop_in_held } }, effects.slice()[3]);
}

test "CALL next and previous, MEMORY and DELETE pressed are each its event on that deck's ring; let go, or found down, nothing" {
    var state: State = .{};
    const keys = [_]struct { control_map.Control, engine.Command }{
        .{ .{ .call_next = .left }, .{ .loop_call = .next } },
        .{ .{ .call_previous = .left }, .{ .loop_call = .previous } },
        .{ .{ .memory = .left }, .loop_store },
        .{ .{ .delete = .left }, .loop_delete },
    };
    for (keys) |key| {
        try expectCommand(.left, key[1], step(&state, changed(key[0], 1)));
        try expectNothing(step(&state, changed(key[0], 0)));
        try expectNothing(step(&state, level(key[0], 1)));
    }
    try expectCommand(.right, .{ .loop_call = .previous }, step(&state, changed(.{ .call_previous = .right }, 1)));
    try expectCommand(.right, .loop_store, step(&state, changed(.{ .memory = .right }, 1)));
    try expectCommand(.right, .loop_delete, step(&state, changed(.{ .delete = .right }, 1)));
    try expectCommand(.right, .{ .loop_call = .next }, step(&state, changed(.{ .call_next = .right }, 1)));
}

test "QUANTIZE pressed is each deck's event, the decks' own to turn over, and a hand's change; let go, or found down, nothing; what is kept is as the decks report" {
    var state: State = .{};
    try expectNothing(step(&state, level(.quantize, 1)));
    try expectNothing(step(&state, changed(.quantize, 0)));
    try testing.expectEqual(@as(u32, 0), state.changed);
    const pressed = step(&state, changed(.quantize, 1));
    try testing.expectEqualSlices(Effect, &.{ .{ .deck = .{ .deck = .left, .command = .quantize } }, .{ .deck = .{ .deck = .right, .command = .quantize } } }, pressed.slice());
    try testing.expectEqual(@as(u32, 1), state.changed);
    try expectNothing(step(&state, changed(.quantize, 0)));
    try testing.expect(!preferences(&state, false).quantize);
    try testing.expect(preferences(&state, true).quantize);
}

test "a drive's QUANTIZE is sent both decks as kept while no hand has changed anything; after the key's press, not" {
    var state: State = .{};
    var read: disk.preferences.Preferences = .{};
    read.quantize = false;
    const want = [_]Effect{ .{ .deck = .{ .deck = .left, .command = .{ .quantize_kept = false } } }, .{ .deck = .{ .deck = .right, .command = .{ .quantize_kept = false } } } };
    try testing.expectEqualSlices(Effect, &want, step(&state, .{ .preferences = read }).slice());
    // the key pressed: a hand's change; a drive's file after it is not applied
    _ = step(&state, changed(.quantize, 1));
    try expectNothing(step(&state, .{ .preferences = read }));
}
