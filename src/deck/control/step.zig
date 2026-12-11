//! What every input means to the controls: one function, `step`, which is the only writer of
//! the controls' state and says what is to be done as effects.
//! Pure: it reads no link, pushes no ring and makes no call. The controls thread feeds it
//! each input and carries out each effect, and nothing else decides what a control does.
//!
//! It is what is not the platter (spec/controls.md, "The controls thread's state"): SHIFT and
//! its cool-down, the brake, start and lift settings with the knob and the overlay, the TEMPO
//! slider's reading and TEMPO RESET's press, LOAD and a drive's settings. The outputs are the
//! machine's (`machine/`). The
//! jog, PLAY and the platter's state are the deck's, read from its own link; the
//! tempo and its lock are the deck's too. What the deck is given goes two ways: events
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
const core = @import("zlktr_core");
const MonoNs = core.units.MonoNs;
const config = @import("../config.zig");
const surface = @import("surface.zig");
const touch = @import("../links/touch.zig");
const targets = @import("../scene/targets.zig");
const overlay_times = @import("../scene/overlay_times.zig");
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
    /// The load each deck was last sent, by its number; null while the deck holds none.
    holds: [board.decks]?u32 = @splat(null),
    /// Each deck's controls: SHIFT, the jog's top as reported, the settings, the slider.
    surface: [board.decks]surface.Deck = @splat(.{}),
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
    menu: ?targets.Menu = null,
    last_tab: targets.Tab = .info,
    browser: ?targets.Browser = null,
    listing: disk.browser.View = .{},
    browse_count: ?u16 = null,
    pairing: ?net.pairing.Pairing = null,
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
    /// The decks as the thread found them on its tick: whether every deck's stream is
    /// running and its last block was silent (its report's phase `running` and its step 0);
    /// and how long it is since the kernel's start (the monotonic clock, the one a reply's
    /// time is on).
    decks: struct { since_start_ms: u64 },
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
    /// Publish this deck's surface, as `surfaceOf` makes it: its levels moved.
    surface: board.Deck,
    /// Ask this of the disk thread.
    disk: disk.Request,
    net: net.Request,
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
            const now: MonoNs = .from(change.t_ns);
            switch (change.control) {
                // A slider is where it stands: the tempo it asks goes to the deck, which
                // decides whether it moves the tempo (locked, or not yet caught).
                .tempo => |deck| {
                    const d = &state.surface[@backingInt(deck)];
                    const ppm = core.control.tempo.ppm(config.control.sliders[@backingInt(deck)], surface.tempo_line, change.value);
                    if (d.slide(ppm, change.level)) effects.add(.{ .surface = deck });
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
                        m.scroll = @intCast(std.math.clamp(@as(i32, m.scroll) + delta, 0, targets.scrollMost(m.tab)));
                    }
                },
                // SHIFT: held, or let go into its cool-down, which is the knob's alone.
                // The deck is given only whether it is down.
                .shift => |deck| {
                    const d = &state.surface[@backingInt(deck)];
                    const was = d.down();
                    d.shift = d.shift.next(change.value != 0, now, surface.cool_down_ns);
                    d.follow(now);
                    if (d.down() != was) effects.add(.{ .surface = deck });
                },
                // JOG MODE, the button printed "VINYL": held, the brake knob sets the lift;
                // let go, it cools down as SHIFT does. The deck is given nothing of it.
                .jog_mode => |deck| {
                    const d = &state.surface[@backingInt(deck)];
                    d.jog_mode = d.jog_mode.next(change.value != 0, now, surface.cool_down_ns);
                    d.follow(now);
                },
                // TEMPO RESET pressed: the deck's rule, sent with whether SHIFT is down, not
                // cooling.
                .tempo_reset => |deck| {
                    if (!change.level and change.value != 0) {
                        const shift = state.surface[@backingInt(deck)].down();
                        effects.add(.{ .deck = .{ .deck = deck, .command = .{ .tempo_reset = .{ .shift = shift } } } });
                    }
                },
                // The loop keys: each press an event on its deck's ring. What it does, and whether it
                // is refused, is the deck's, which alone knows its loop; SHIFT with IN it reads in
                // its surface. IN and OUT held are levels on the surface too: on a looping deck the
                // jog moves that end while one is (IN and OUT ADJUST).
                .loop_in => |deck| {
                    if (!change.level and change.value != 0) effects.add(.{ .deck = .{ .deck = deck, .command = .loop_in } });
                    const d = &state.surface[@backingInt(deck)];
                    const was = d.adjust();
                    d.loop_in = change.value != 0;
                    if (d.adjust() != was) effects.add(.{ .surface = deck });
                },
                .loop_out => |deck| {
                    if (!change.level and change.value != 0) effects.add(.{ .deck = .{ .deck = deck, .command = .loop_out } });
                    const d = &state.surface[@backingInt(deck)];
                    const was = d.adjust();
                    d.loop_out = change.value != 0;
                    if (d.adjust() != was) effects.add(.{ .surface = deck });
                },
                .reloop => |deck| if (!change.level and change.value != 0) {
                    effects.add(.{ .deck = .{ .deck = deck, .command = .reloop } });
                },
                // VINYL SPEED ADJUST: the brake, the start or the lift, whichever it sets now,
                // once it has caught the value; a turn past its dead band shows the overlay.
                .vinyl_speed => |deck| {
                    const d = &state.surface[@backingInt(deck)];
                    if (d.turned(change.value, change.level, change.t_ns)) {
                        state.changed +%= 1;
                        effects.add(.{ .surface = deck });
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
            for (&state.surface) |*d| d.follow(.from(now_ns));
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
        // deck's times and lock, the knob catching up to them; the jogs' display. Not a
        // hand's change.
        .preferences => |read| {
            if (state.changed != 0) return effects;
            state.jog_display = read.jog_display;
            state.mixer = read.mixer;
            for (&state.surface, read.deck, std.enums.values(board.Deck)) |*d, kept, deck| {
                const was = d.published();
                d.vinyl.apply(kept);
                if (!std.meta.eql(was, d.published())) effects.add(.{ .surface = deck });
            }
        },
    }
    return effects;
}

/// What a deck is given in its published surface.
/// What a touch report does at `at`: the overlay it covers shown, and when it is a press
/// (`down`) what it hits.
fn touched(state: *State, at: touch.Point, down: bool, t_ns: u64, effects: *Effects) void {
    var covered = false;
    for (&state.surface, std.enums.values(board.Deck)) |*d, deck| {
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
        s.choose(preset);
        state.changed +%= 1;
        effects.add(.{ .surface = deck });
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
            .mixer => |row| {
                stepMixer(&state.mixer, row);
                state.changed +%= 1;
            },
        };
    }
}

/// A touch on MIXER's row: its setting to its next value, round to its first.
fn stepMixer(m: *mixer_frame.Settings, row: targets.MixerRow) void {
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

pub fn surfaceOf(state: *const State, deck: board.Deck) engine.command.Surface {
    return state.surface[@backingInt(deck)].published();
}

/// What the controls hold of the settings kept on a drive, as the disk thread is given it.
pub fn preferences(state: *const State) disk.preferences.Preferences {
    var out: disk.preferences.Preferences = .{ .jog_display = state.jog_display, .mixer = state.mixer };
    for (&out.deck, state.surface) |*kept, d| kept.* = d.vinyl.kept();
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

/// The thread's tick at `ms`, the decks not yet running silent.
fn tickAt(ms: u64) Input {
    return .{ .decks = .{ .since_start_ms = ms } };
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
    try testing.expectEqual(engine.command.Slider{ .ppm = core.control.tempo.ppm(config.control.sliders[0], surface.tempo_line, 8130 + 97), .readings = 3 }, surfaceOf(&state, .left).slider.?);
}

test "JOG MODE pressed gives the deck nothing: held it only turns the brake knob to the lift" {
    var state: State = .{};
    try expectNothing(step(&state, changed(.{ .jog_mode = .left }, 1)));
    try testing.expectEqual(Knob.lift, state.surface[0].vinyl.sets);
    try expectNothing(step(&state, changed(.{ .jog_mode = .left }, 0)));
}

test "TEMPO RESET is sent with SHIFT down, and without in SHIFT's cool-down; a press found down after a gap is nothing; let go is nothing" {
    var state: State = .{};
    try expectCommand(.left, .{ .tempo_reset = .{ .shift = false } }, step(&state, changedAt(.{ .tempo_reset = .left }, 1, 10)));
    try expectNothing(step(&state, changedAt(.{ .tempo_reset = .left }, 0, 20)));
    // SHIFT held: SHIFT given the deck, and TEMPO RESET carries it
    try expectSurface(.left, step(&state, changedAt(.{ .shift = .left }, 1, 30)));
    try expectCommand(.left, .{ .tempo_reset = .{ .shift = true } }, step(&state, changedAt(.{ .tempo_reset = .left }, 1, 40)));
    _ = step(&state, changedAt(.{ .tempo_reset = .left }, 0, 50));
    // SHIFT let go: within its cool-down TEMPO RESET is not shifted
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
    try testing.expectEqual(targets.Tab.info, state.menu.?.tab);
    _ = step(&state, level(.browse, 500));
    _ = step(&state, changed(.browse, 520));
    try testing.expectEqual(targets.scrollMost(.info), state.menu.?.scroll);
    const tab = targets.tabBox(.network);
    _ = tap(&state, touchAt(tab.x + 5, tab.y + 5, 1));
    try testing.expectEqual(targets.Menu{ .tab = .network }, state.menu.?);
    _ = step(&state, lifted(2));
    const files = targets.rowBox(@backingInt(targets.NetworkRow.files));
    _ = tap(&state, touchAt(files.x + 5, files.y + 5, 3));
    try testing.expect(state.browser != null);
    _ = step(&state, changed(.menu, 1));
    try testing.expect(state.browser == null);
    try testing.expectEqual(targets.Tab.network, state.menu.?.tab);
    _ = step(&state, changed(.menu, 1));
    try testing.expect(state.menu == null);
    _ = step(&state, changed(.menu, 1));
    try testing.expectEqual(targets.Tab.network, state.menu.?.tab);
}

test "SYSTEM asks for pairing, CANCEL ends it, and an overlay takes touches before the menu" {
    var state: State = .{ .menu = .{ .tab = .system }, .pairing = .{} };
    const pair = targets.rowBox(@backingInt(targets.SystemRow.pair));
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
    state.surface[0].shown(t);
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
    return @intCast(core.control.catchup.value(surface.knob_line, core.control.Vinyl.curve(knob), reading));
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
    try testing.expect(state.surface[0].vinyl.knob.caught);
    try expectSurface(.left, step(&state, knobAt(.left, 200, 1_000)));
    const brake = knobMs(200, .brake);
    try testing.expectEqual(brake, surfaceOf(&state, .left).brake_ms);
    // SHIFT held: the start, at 0, which the knob at 200 must come back to
    _ = step(&state, changedAt(.{ .shift = .left }, 1, 1_100));
    try expectNothing(step(&state, knobAt(.left, 300, 1_200)));
    // on the start's 0: caught, and nothing moved
    try expectNothing(step(&state, knobAt(.left, 0, 1_300)));
    try testing.expect(state.surface[0].vinyl.knob.caught);
    try expectSurface(.left, step(&state, knobAt(.left, 100, 1_400)));
    try testing.expectEqual(knobMs(100, .start), surfaceOf(&state, .left).start_ms);
    try testing.expectEqual(brake, surfaceOf(&state, .left).brake_ms);
    // SHIFT let go: still the start through its cool-down
    _ = step(&state, changedAt(.{ .shift = .left }, 0, 1_500));
    try expectSurface(.left, step(&state, knobAt(.left, 120, 1_600)));
    try testing.expectEqual(knobMs(120, .start), surfaceOf(&state, .left).start_ms);
    // the cool-down over at the tick: the brake again, which the knob must reach
    _ = step(&state, tickAt(1_500 + config.control.shift_cool_down_ms));
    try expectNothing(step(&state, knobAt(.left, 150, 2_100)));
    try expectSurface(.left, step(&state, knobAt(.left, 220, 2_200)));
    try testing.expectEqual(knobMs(220, .brake), surfaceOf(&state, .left).brake_ms);
    // JOG MODE held: the lift, caught when the knob reaches it
    _ = step(&state, changedAt(.{ .jog_mode = .left }, 1, 2_300));
    const lift = liftReadingOf((core.control.vinyl.Times{}).lift_ms);
    try expectNothing(step(&state, knobAt(.left, lift + 20, 2_400)));
    try expectSurface(.left, step(&state, knobAt(.left, lift - 10, 2_500)));
    try testing.expectEqual(knobMs(lift - 10, .lift), surfaceOf(&state, .left).lift_ms);
    try testing.expectEqual(knobMs(220, .brake), surfaceOf(&state, .left).brake_ms);
    // let go, and its cool-down over: the brake again, not caught
    _ = step(&state, changedAt(.{ .jog_mode = .left }, 0, 2_600));
    _ = step(&state, tickAt(2_600 + config.control.shift_cool_down_ms));
    try testing.expectEqual(Knob.brake, state.surface[0].vinyl.sets);
    try testing.expect(!state.surface[0].vinyl.knob.caught);
}

test "a knob's wobble within its dead band is nothing: no value moves and the overlay is not kept up" {
    var state: State = .{};
    _ = step(&state, level(.{ .vinyl_speed = .right }, 0));
    try expectSurface(.right, step(&state, knobAt(.right, 400, 5_000)));
    const overlay = state.surface[1].overlay;
    for ([_]u16{ 401, 399, 400 + config.control.knob_dead_band, 400 - config.control.knob_dead_band }) |r| {
        try expectNothing(step(&state, knobAt(.right, r, 6_000)));
    }
    try testing.expectEqual(overlay, state.surface[1].overlay);
    try testing.expectEqual(@as(u32, 1), state.changed);
}

test "a turn of VINYL SPEED ADJUST shows its deck's overlay; the knob's first reading, a level, does not" {
    var state: State = .{};
    _ = step(&state, level(.{ .vinyl_speed = .left }, 300));
    try testing.expectEqual(overlay_times.Times{}, state.surface[0].overlay);
    const t: u64 = 5 * std.time.ns_per_s;
    _ = step(&state, .{ .control = .{ .control = .{ .vinyl_speed = .left }, .value = 310, .t_ns = t, .level = false } });
    try testing.expectEqual(overlay_times.Times{ .shown_ns = t, .adjusted_ns = t }, state.surface[0].overlay);
    _ = step(&state, .{ .control = .{ .control = .{ .vinyl_speed = .left }, .value = 320, .t_ns = t + 1_000, .level = false } });
    try testing.expectEqual(overlay_times.Times{ .shown_ns = t, .adjusted_ns = t + 1_000 }, state.surface[0].overlay);
    try testing.expectEqual(overlay_times.Times{}, state.surface[1].overlay);
}

test "the overlay's lock: touched on the whole panel it locks; the knob then sets and gives nothing but still shows the panel; unlocked, the knob catches up" {
    var state: State = .{};
    const t: u64 = 5 * std.time.ns_per_s;
    _ = step(&state, level(.{ .vinyl_speed = .left }, 0));
    _ = step(&state, .{ .control = .{ .control = .{ .vinyl_speed = .left }, .value = 20, .t_ns = t, .level = false } });
    const whole = t + overlay_times.pop_ns;
    try expectNothing(tap(&state, touchOn(.left, .lock, whole - 1)));
    _ = step(&state, lifted(whole - 1));
    try testing.expect(!state.surface[0].vinyl.locked);
    try expectNothing(tap(&state, touchOn(.left, .lock, whole)));
    try testing.expect(state.surface[0].vinyl.locked);
    try expectNothing(tap(&state, touchOn(.left, .lock, whole + 10)));
    try testing.expect(state.surface[0].vinyl.locked);
    try testing.expectEqual(whole + 10, state.surface[0].overlay.adjusted_ns);
    _ = step(&state, lifted(whole + 20));
    const held = surfaceOf(&state, .left);
    try expectNothing(tap(&state, touchOn(.left, .power, whole + 25)));
    _ = step(&state, lifted(whole + 25));
    try expectNothing(step(&state, .{ .control = .{ .control = .{ .vinyl_speed = .left }, .value = config.control.vinyl_top, .t_ns = whole + 30, .level = false } }));
    try testing.expectEqual(held, surfaceOf(&state, .left));
    try testing.expectEqual(whole + 30, state.surface[0].overlay.adjusted_ns);
    // unlocked: the knob stands at the top and the brake low, so it catches up first
    _ = tap(&state, touchOn(.left, .lock, whole + 40));
    _ = step(&state, lifted(whole + 50));
    try testing.expect(!state.surface[0].vinyl.locked);
    try testing.expect(!state.surface[0].vinyl.knob.caught);
    try expectNothing(step(&state, .{ .control = .{ .control = .{ .vinyl_speed = .left }, .value = 900, .t_ns = whole + 60, .level = false } }));
    try expectSurface(.left, step(&state, .{ .control = .{ .control = .{ .vinyl_speed = .left }, .value = 0, .t_ns = whole + 70, .level = false } }));
    try testing.expectEqual(@as(u16, 0), surfaceOf(&state, .left).brake_ms);
}

test "a time preset touched sets brake and start and is given the deck; the knob catches up with it" {
    var state: State = .{};
    const t: u64 = 5 * std.time.ns_per_s;
    _ = step(&state, level(.{ .vinyl_speed = .right }, 0));
    _ = step(&state, .{ .control = .{ .control = .{ .vinyl_speed = .right }, .value = 20, .t_ns = t, .level = false } });
    const whole = t + overlay_times.pop_ns;
    try expectSurface(.right, tap(&state, touchOn(.right, .turntable, whole)));
    _ = step(&state, lifted(whole));
    try testing.expectEqual(@as(u16, 700), surfaceOf(&state, .right).brake_ms);
    try testing.expectEqual(@as(u16, 700), surfaceOf(&state, .right).start_ms);
    try testing.expect(!state.surface[1].vinyl.knob.caught);
    try expectNothing(step(&state, .{ .control = .{ .control = .{ .vinyl_speed = .right }, .value = 140, .t_ns = whole + 1, .level = false } }));
    try expectSurface(.right, step(&state, .{ .control = .{ .control = .{ .vinyl_speed = .right }, .value = 150, .t_ns = whole + 2, .level = false } }));
    try testing.expectEqual(knobMs(150, .brake), surfaceOf(&state, .right).brake_ms);
    try expectSurface(.right, tap(&state, touchOn(.right, .power, whole + 3)));
    _ = step(&state, lifted(whole + 3));
    try testing.expect(core.control.vinyl.Preset.power.holds(state.surface[1].vinyl));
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
    try testing.expectEqual(whole, state.surface[1].overlay.adjusted_ns);
    _ = tap(&state, touchAt(400, 470, whole + 5));
    _ = step(&state, lifted(whole + 5));
    try testing.expectEqual(whole, state.surface[1].overlay.adjusted_ns);
    _ = tap(&state, touchOn(.left, .lock, whole + 6));
    _ = step(&state, lifted(whole + 6));
    try testing.expect(!state.surface[0].vinyl.locked);
    try testing.expectEqual(overlay_times.Times{}, state.surface[0].overlay);
    _ = tap(&state, touchOn(.right, .lock, whole + overlay_times.hide_ns + 1));
    try testing.expect(!state.surface[1].vinyl.locked);
}

test "a touch on a deck's block on its flank opens its overlay at any time, locked or not, and does nothing else" {
    var state: State = .{};
    const opener = targets.opener(.left);
    const t: u64 = 5 * std.time.ns_per_s;
    try expectNothing(tap(&state, touchAt(opener.x + 1, opener.y + 1, t)));
    _ = step(&state, lifted(t));
    try testing.expectEqual(overlay_times.Times{ .shown_ns = t, .adjusted_ns = t }, state.surface[0].overlay);
    try testing.expectEqual(overlay_times.Times{}, state.surface[1].overlay);
    _ = tap(&state, touchOn(.left, .lock, t + overlay_times.pop_ns));
    _ = step(&state, lifted(t + overlay_times.pop_ns));
    try testing.expect(state.surface[0].vinyl.locked);
    const later = t + 60 * std.time.ns_per_s;
    _ = tap(&state, touchAt(opener.x + 1, opener.y + 1, later));
    try testing.expectEqual(overlay_times.Times{ .shown_ns = later, .adjusted_ns = later }, state.surface[0].overlay);
    try testing.expect(state.surface[0].vinyl.locked);
}

test "the knob's place at power-on sets nothing: the held value stands, and the knob catches up to it" {
    var state: State = .{};
    try expectNothing(step(&state, level(.{ .vinyl_speed = .left }, 511)));
    try testing.expectEqual(@as(u16, 0), surfaceOf(&state, .left).brake_ms);
    try testing.expect(!state.surface[0].vinyl.knob.caught);
    // turned down through 0: caught at once, and the brake set where it stands
    try expectNothing(step(&state, knobAt(.left, 0, 5_000)));
    try expectSurface(.left, step(&state, knobAt(.left, 100, 6_000)));
    try testing.expectEqual(knobMs(100, .brake), surfaceOf(&state, .left).brake_ms);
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
    try testing.expectEqual(core.control.vinyl.Kept{ .brake_ms = 4_000, .start_ms = 2_000, .lift_ms = (core.control.vinyl.Times{}).lift_ms, .locked = false }, preferences(&state).deck[1]);
}

test "a touch on MIXER's row steps that setting to its next value, round to its first, and is a hand's change kept on a drive; a drive's mixer settings are applied as the rest" {
    var state: State = .{ .menu = .{ .tab = .mixer } };
    const row = struct {
        fn at(r: targets.MixerRow) targets.Box {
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
    for ([_]targets.MixerRow{ .peak_limiter, .booth_attenuator }) |r| {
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
    read.deck[0] = .{ .brake_ms = 1_000, .start_ms = 500, .lift_ms = 300, .locked = true };
    read.deck[1] = (core.control.Vinyl{}).kept();
    read.jog_display = .artwork;
    // the right deck's are its own already: only the left is given
    try expectSurface(.left, step(&state, .{ .preferences = read }));
    try testing.expectEqual(engine.command.Surface{ .brake_ms = 1_000, .start_ms = 500, .lift_ms = 300 }, surfaceOf(&state, .left));
    try testing.expect(state.surface[0].vinyl.locked);
    try testing.expect(!state.surface[0].vinyl.knob.caught);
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
        level(.{ .tempo = .left }, 0),         changed(.{ .tempo = .right }, 16383),
        changed(.browse, 1),                   .{ .decks = .{ .since_start_ms = 1 << 40 } },
        changed(.{ .load = .left }, 1),        laneSaid(.left, .{ .held = .{ .ready = trackOf(.left, 1, 1, 10) } }),
        laneSaid(.left, .{}),                  changed(.{ .shift = .left }, 1),
        changedAt(.{ .shift = .right }, 0, 1), changed(.{ .jog_mode = .right }, 1),
        changed(.{ .tempo_reset = .left }, 1), changed(.{ .vinyl_speed = .right }, 700),
        tickAt(1 << 40),                       touchOn(.left, .lock, 1 << 40),
        lifted(1 << 40),                       .{ .preferences = read },
    };
    for (inputs) |first| {
        var state: State = .{};
        try testing.expect(step(&state, first).len <= Effects.max);
        for (inputs) |second| try testing.expect(step(&state, second).len <= Effects.max);
    }
}

/// A press's event on the deck's ring, then the surface it changed.
fn expectCommandAndSurface(deck: board.Deck, command: engine.Command, effects: Effects) !void {
    try testing.expectEqual(@as(usize, 2), effects.slice().len);
    try testing.expectEqual(Effect{ .deck = .{ .deck = deck, .command = command } }, effects.slice()[0]);
    try testing.expectEqual(Effect{ .surface = deck }, effects.slice()[1]);
}

test "LOOP IN, LOOP OUT and RELOOP/EXIT pressed are each its event on that deck's ring, SHIFT or not; let go, or found down after a gap, no event" {
    var state: State = .{};
    try expectCommandAndSurface(.left, .loop_in, step(&state, changed(.{ .loop_in = .left }, 1)));
    try expectSurface(.left, step(&state, changed(.{ .loop_in = .left }, 0)));
    try expectCommandAndSurface(.left, .loop_out, step(&state, changed(.{ .loop_out = .left }, 1)));
    try expectSurface(.left, step(&state, changed(.{ .loop_out = .left }, 0)));
    try expectCommand(.right, .reloop, step(&state, changed(.{ .reloop = .right }, 1)));
    // SHIFT with IN is the same event: the deck reads SHIFT in its surface
    _ = step(&state, changed(.{ .shift = .left }, 1));
    try expectCommandAndSurface(.left, .loop_in, step(&state, changed(.{ .loop_in = .left }, 1)));
    // found down after a gap: no event, but the level is the surface's
    try expectSurface(.right, step(&state, level(.{ .loop_out = .right }, 1)));
    try expectNothing(step(&state, level(.{ .loop_out = .right }, 1)));
    try expectNothing(step(&state, level(.{ .reloop = .left }, 1)));
}

test "LOOP IN or LOOP OUT held is the end the deck's jog moves: IN's while it is down, else OUT's" {
    var state: State = .{};
    try testing.expectEqual(engine.command.Adjust.none, surfaceOf(&state, .left).adjust);
    _ = step(&state, changed(.{ .loop_out = .left }, 1));
    try testing.expectEqual(engine.command.Adjust.out, surfaceOf(&state, .left).adjust);
    // IN down as well: IN's; IN let go, OUT's again
    _ = step(&state, changed(.{ .loop_in = .left }, 1));
    try testing.expectEqual(engine.command.Adjust.in, surfaceOf(&state, .left).adjust);
    _ = step(&state, changed(.{ .loop_in = .left }, 0));
    try testing.expectEqual(engine.command.Adjust.out, surfaceOf(&state, .left).adjust);
    _ = step(&state, changed(.{ .loop_out = .left }, 0));
    try testing.expectEqual(engine.command.Adjust.none, surfaceOf(&state, .left).adjust);
    // the other deck's surface is untouched
    try testing.expectEqual(engine.command.Adjust.none, surfaceOf(&state, .right).adjust);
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
    const deck_tab = targets.tabBox(.deck);
    try testing.expectEqual(targets.Tab.info, state.menu.?.tab);
    // the first report lands on the INFO tab it opened on, the next two on DECK
    const info_tab = targets.tabBox(.info);
    _ = step(&state, touchAt(info_tab.x + 5, info_tab.y + 5, 1));
    try testing.expectEqual(targets.Tab.info, state.menu.?.tab);
    _ = step(&state, touchAt(deck_tab.x + 5, deck_tab.y + 5, 2));
    _ = step(&state, touchAt(deck_tab.x + 6, deck_tab.y + 5, 3));
    try testing.expectEqual(targets.Tab.deck, state.menu.?.tab);
}

test "a finger held still gives one report: its press is made on the tick once the settling time has passed since it, at that report" {
    var state: State = .{};
    _ = step(&state, changed(.menu, 1));
    const deck_tab = targets.tabBox(.deck);
    const t0: u64 = 1_000 * std.time.ns_per_ms;
    try expectNothing(step(&state, touchAt(deck_tab.x + 5, deck_tab.y + 5, t0)));
    // a tick before the time: nothing yet
    _ = step(&state, tickAt(1_000 + config.control.touch_settle_ms - 1));
    try testing.expectEqual(targets.Tab.info, state.menu.?.tab);
    // the tick at it: pressed where the finger rests, once
    _ = step(&state, tickAt(1_000 + config.control.touch_settle_ms));
    try testing.expectEqual(targets.Tab.deck, state.menu.?.tab);
    state.menu.?.tab = .info;
    _ = step(&state, tickAt(1_000 + 10 * config.control.touch_settle_ms));
    _ = step(&state, lifted(t0 + 20 * config.control.touch_settle_ms * std.time.ns_per_ms));
    try testing.expectEqual(targets.Tab.info, state.menu.?.tab);
}
