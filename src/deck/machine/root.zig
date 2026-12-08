//! The owner of the machine's state (docs/components/deck/spec/machine.md): one pure state
//! machine, events in and effects out, no call of the kernel in it. Every decision of the
//! start and the stop is made here: when the outputs are asked open, when the decks fade,
//! when the lights go dark, when the machine is off. The controls thread runs it on its tick
//! and carries out what it says, since that thread holds the links, which carry the outputs
//! and the mixer, and the decks' command rings; it hands in what it reads of each part (the
//! power controller's state, the mixer's node, each deck's report, the draw thread's frames)
//! as it is, and decides nothing itself.
//!
//! Nothing here waits for a time. Each decision follows a state a part says: the outputs are
//! asked once every deck runs silent with its clock taking frames and the mixer's frame has
//! gone out; `running` follows the driver's word that the mute is open; the lights go dark
//! once every deck says its fade is done; `off` follows the wound-down frame taken. A part
//! still not ready after `config.machine.say_waiting_after_ms` is said once, and waited for.
//!
//! What the outputs call does, by the power controller's firmware (the kernel's project):
//! "open" asks the controller to release its mute, and the driver says when the mute is open
//! (`OUTPUTS_STATE` bit 2); when it opens is the controller's and the driver's. "muted" is
//! the wound-down frame, which darkens lights and closes nothing: once released the mute
//! closes only at the controller's power-down. So on a warm path (a restart of the program
//! or the machine, a kexec) the mute is open, and silence is the audio path's: the decks'
//! streams silent from their first block, and the mixer written the frame it holds.
const std = @import("std");
const board = @import("board");
const config = @import("../config.zig");
const Phase = @import("../engine/report.zig").Phase;

/// The machine's state.
pub const State = enum(u8) { starting, running, standby, stopping, off };

/// The steps of the stop, in their order.
pub const StopStep = enum(u8) {
    /// every deck told to fade, and waited for until each says it is done
    fade,
    /// the screen and the jogs' displays dark, waited for until each says it is: what the
    /// program last gave them is what they show after it, the driver repeating a jog's last
    /// frame and the backlight keeping its level
    dark,
    /// the outputs call with "muted": the wound-down frame, which darkens lights
    lights,
};

/// What `/run/deck.machine` holds (the utility plan's alone): a state the machine is held
/// at, and parts held at a setting whatever the state says.
pub const Selection = struct {
    /// Held at `starting`: the outputs are not asked open.
    hold_starting: bool = false,
    /// The outputs held muted.
    outputs_muted: bool = false,
    mixer: Mixer = .settled,

    pub const Mixer = enum(u8) {
        /// its frame written
        settled,
        /// nothing written
        none,
    };

    /// The file's text: one word a line, `starting`, `running`, `outputs=muted`,
    /// `outputs=open`, `mixer=settled`, `mixer=none`. A line it does not know is passed
    /// over; a later line wins over an earlier.
    pub fn parse(text: []const u8) Selection {
        var out: Selection = .{};
        var lines = std.mem.tokenizeAny(u8, text, "\n\r");
        while (lines.next()) |raw| {
            const line = std.mem.trim(u8, raw, " \t");
            if (std.mem.eql(u8, line, "starting")) out.hold_starting = true;
            if (std.mem.eql(u8, line, "running")) out.hold_starting = false;
            if (std.mem.eql(u8, line, "outputs=muted")) out.outputs_muted = true;
            if (std.mem.eql(u8, line, "outputs=open")) out.outputs_muted = false;
            if (std.mem.startsWith(u8, line, "mixer=")) {
                if (std.meta.stringToEnum(Mixer, line["mixer=".len..])) |m| out.mixer = m;
            }
        }
        return out;
    }
};

/// What a deck's last report said: null until it has published one.
pub const DeckSeen = struct {
    phase: ?Phase = null,
    /// Its last block silent.
    silent: bool = false,
    /// The sound processor's clock has taken its stream's frames.
    clocked: bool = false,
    /// Its transport is playing.
    playing: bool = false,
    /// Its jog's top is touched.
    touched: bool = false,

    fn ready(self: DeckSeen) bool {
        return self.phase == .running and self.silent and self.clocked;
    }

    /// Still to be told to fade: heard, or getting its clock back.
    fn unfaded(self: DeckSeen) bool {
        const at = self.phase orelse return false;
        return at == .running or at == .suspended or at == .trying or at == .opened;
    }

    /// Its device open and its stream not begun: to be told to start.
    fn waiting(self: DeckSeen) bool {
        return self.phase == .opened;
    }

    /// Said its last, or never ran: nothing is waited for from a deck that never published.
    fn done(self: DeckSeen) bool {
        const at = self.phase orelse return true;
        return at == .done or at == .failed;
    }
};

/// What the thread saw at its tick, or after a link's records, each part as it is.
pub const Seen = struct {
    now_ms: u64,
    /// The power controller's node is open: the outputs call can be made.
    power_open: bool = false,
    /// The power controller's frame carried by a transfer, as the driver says
    /// (`OUTPUTS_STATE` bit 1): the driver's own, the release not asked, from its binding.
    power_carried: bool = false,
    /// The power controller's mute open, by the driver's word (`OUTPUTS_STATE` bit 2): by
    /// the controller's own rule once the release is carried, or already open at a warm start.
    mute_open: bool = false,
    /// The mixer's frame written last gone out on the wire (its node writable again: the
    /// driver's `EPOLLOUT`).
    mixer_gone: bool = false,
    decks: [board.decks]DeckSeen = @splat(.{}),
    /// The draw thread has shown a frame.
    screen_shown: bool = false,
    /// The draw thread has put the backlight out, as the owner's `dark` asked.
    screen_dark: bool = false,
    /// Every jog whose node is open has been written a dark frame since the owner's `dark`.
    jogs_dark: bool = false,
};

pub const Event = union(enum) {
    /// The thread's tick, or what it saw after a link's records.
    seen: Seen,
    /// A frame the owner asked for was taken by the driver.
    taken: Frame,
    /// The outputs call returned: the outputs are as asked.
    outputs_done: struct { open: bool, now_ms: u64 },
    /// The outputs call could not be made: the node not open, or the driver refused.
    outputs_refused,
    /// The mixer's link, which the owner writes to, was opened again mid-run.
    mixer_reopened,
    /// The selection read from `/run/deck.machine`.
    selected: Selection,
    /// The program is to stop.
    stop_asked: u64,
    /// The standby key (REC) pressed.
    standby_key: u64,
    /// Any other key pressed while in standby: it wakes the machine and does nothing else.
    woken: u64,
};

/// A frame the owner asks the thread to write.
pub const Frame = enum(u8) {
    /// the mixer's frame: its settings, the startup flag set (byte 0 bit 5), no standby
    /// asked. The flag only lets the mixer start its tasks, no sooner than 7 s of its own
    /// clock, and touches neither the DSP nor the converters (the mixer's firmware, as read)
    mixer_settled,
};

/// One line of the log: what was done, and how long after the start or the stop began.
pub const Line = struct {
    what: What,
    ms: u64,

    pub const What = enum(u8) {
        starting,
        power_answered,
        power_waiting,
        mixer_settled,
        mixer_held,
        mixer_waiting,
        streams,
        streams_waiting,
        screen,
        screen_waiting,
        held_starting,
        held_muted,
        release_asked,
        release_refused,
        running,
        stopping,
        decks_faded,
        decks_waiting,
        dark,
        dark_waiting,
        off,
        standby,
        standby_refused,
        woken,
    };

    /// The words said, after `machine: `.
    pub fn words(what: What) []const u8 {
        return switch (what) {
            .starting => "starting",
            .power_answered => "power controller: the driver's frame carried, the release not asked; nothing written by the program",
            .power_waiting => "power controller: no frame carried yet; waiting",
            .mixer_settled => "mixer: its frame gone out",
            .mixer_held => "mixer: held by the selection",
            .mixer_waiting => "mixer: its frame not gone out yet; waiting, the outputs with it",
            .streams => "streams: every deck running silent, the sound processor's clock taking its frames",
            .streams_waiting => "streams: not yet running silent; waiting, the outputs with them",
            .screen => "screen: its first frame shown",
            .screen_waiting => "screen: no frame shown yet",
            .held_starting => "held at starting by the selection: the mute's release not asked",
            .held_muted => "the outputs held: the mute's release not asked, by the selection",
            .release_asked => "outputs: the release asked: every deck running silent, the mixer's frame gone out",
            .release_refused => "outputs: the call could not be made; asked again at each tick",
            .running => "running: the mute open, by the driver's word",
            .stopping => "stopping: every deck told to fade",
            .decks_faded => "stopping: every deck's fade done",
            .dark => "stopping: the screen and the jogs' displays dark",
            .dark_waiting => "stopping: the screen or a jog's display not yet dark; waiting",
            .decks_waiting => "stopping: a deck has not said its fade is done; waiting",
            .off => "off: the wound-down frame taken: the lights; the mute is not closed by it",
            .standby => "standby: the screen, the jogs' displays and the lights dark",
            .standby_refused => "standby refused: a deck is playing",
            .woken => "woken: the screen, the jogs' displays and the lights back",
        };
    }
};

pub const Effect = union(enum) {
    write: Frame,
    /// Ask the outputs open or muted.
    outputs: bool,
    /// Tell every deck to fade: its last blocks, each quieter, then silence, then done.
    fade,
    /// Tell every deck to begin its stream: its thread, opened, writes from then.
    start,
    /// The screen and the jogs' displays dark, or back.
    dark: bool,
    say: Line,
};

/// What one event leaves to be done.
pub const Effects = struct {
    list: [max]Effect = undefined,
    len: u8 = 0,

    pub const max = 8;

    pub fn slice(self: *const Effects) []const Effect {
        return self.list[0..self.len];
    }

    fn add(self: *Effects, effect: Effect) void {
        self.list[self.len] = effect;
        self.len += 1;
    }
};

/// The start's parts, each said once when it is ready, or once as waited for.
const Part = enum { power, mixer, streams, screen };

pub const Machine = struct {
    state: State = .starting,
    selection: Selection = .{},
    /// When the start began, and when the stop began.
    began_ms: ?u64 = null,
    stop_ms: u64 = 0,
    /// Each part of the start: said ready, said waited for.
    ready_said: std.EnumSet(Part) = .empty,
    waiting_said: std.EnumSet(Part) = .empty,
    /// Whether the mixer's frame was taken by the driver.
    mixer_settled: bool = false,
    /// The outputs as last confirmed open.
    open: bool = false,
    /// The outputs asked open or muted and not yet confirmed: asked again at each tick.
    asked: ?bool = null,
    release_said: bool = false,
    refused_said: bool = false,
    held_said: bool = false,
    stop_step: StopStep = .fade,
    fade_waiting_said: bool = false,
    dark_waiting_said: bool = false,
    /// A deck was playing at the last tick: standby is refused while one is.
    playing: bool = false,

    fn notePlaying(self: *Machine, seen: Seen) void {
        self.playing = false;
        for (seen.decks) |deck| self.playing = self.playing or deck.playing;
    }

    /// Whether the outputs are open, as last confirmed.
    pub fn outputsOpen(self: *const Machine) bool {
        return self.open;
    }

    pub fn next(self: *Machine, event: Event) Effects {
        var effects: Effects = .{};
        switch (event) {
            .selected => |s| self.selection = s,
            .seen => |seen| switch (self.state) {
                .starting => self.start(seen, &effects),
                .standby => self.inStandby(seen, &effects),
                .stopping => self.stop(seen, &effects),
                .running => self.notePlaying(seen),
                .off => {},
            },
            .standby_key => |now_ms| switch (self.state) {
                .running => self.toStandby(now_ms, &effects),
                .standby => self.wake(now_ms, &effects),
                .starting, .stopping, .off => {},
            },
            .woken => |now_ms| if (self.state == .standby) self.wake(now_ms, &effects),
            .taken => |frame| switch (frame) {
                .mixer_settled => self.mixer_settled = true,
            },
            .outputs_done => |d| {
                self.open = d.open;
                self.asked = null;
                self.refused_said = false;
                if (self.state == .stopping and !d.open) self.off(d.now_ms, &effects);
            },
            .outputs_refused => if (!self.refused_said) {
                self.refused_said = true;
                effects.add(.{ .say = .{ .what = .release_refused, .ms = 0 } });
            },
            // a node that went and came back is given its part's setting for the state the
            // machine is in, not the start's frame
            .mixer_reopened => if (self.mixer_settled) effects.add(.{ .write = .mixer_settled }),
            .stop_asked => |now_ms| if (self.state == .starting or self.state == .running or self.state == .standby) {
                self.state = .stopping;
                self.stop_ms = now_ms;
                self.stop_step = .fade;
                self.asked = null;
                effects.add(.{ .say = .{ .what = .stopping, .ms = 0 } });
                effects.add(.fade);
            },
        }
        return effects;
    }

    /// Standby: refused while a deck plays; else the screen and the jogs' displays dark and
    /// the power controller's lights by the wound-down frame (it closes no mute: none can be
    /// closed once released, so the silence is the decks', none of them playing).
    fn toStandby(self: *Machine, now_ms: u64, effects: *Effects) void {
        if (self.playing) {
            effects.add(.{ .say = .{ .what = .standby_refused, .ms = 0 } });
            return;
        }
        self.state = .standby;
        effects.add(.{ .dark = true });
        effects.add(.{ .say = .{ .what = .standby, .ms = self.since(now_ms) } });
    }

    /// In standby: the lights asked dark at each tick until the call is made; a deck that
    /// plays or is touched wakes the machine, as a key does.
    fn inStandby(self: *Machine, seen: Seen, effects: *Effects) void {
        for (seen.decks) |deck| if (deck.playing or deck.touched) return self.wake(seen.now_ms, effects);
        if (self.open and seen.power_open) {
            self.asked = false;
            effects.add(.{ .outputs = false });
        }
    }

    /// Back to running by the start's own path: the screen and the jogs back, the outputs
    /// asked again once the decks run silent, `running` on the mute open.
    fn wake(self: *Machine, now_ms: u64, effects: *Effects) void {
        self.state = .starting;
        self.asked = null;
        effects.add(.{ .dark = false });
        effects.add(.{ .say = .{ .what = .woken, .ms = self.since(now_ms) } });
    }

    fn since(self: *const Machine, now_ms: u64) u64 {
        return now_ms -| (self.began_ms orelse now_ms);
    }

    /// A part said ready once, or, not ready after the waiting time, said waited for once.
    fn part(self: *Machine, which: Part, ready: bool, ready_what: Line.What, waiting_what: Line.What, now_ms: u64, effects: *Effects) void {
        if (ready) {
            if (!self.ready_said.contains(which)) {
                self.ready_said.insert(which);
                effects.add(.{ .say = .{ .what = ready_what, .ms = self.since(now_ms) } });
            }
        } else if (!self.waiting_said.contains(which) and self.since(now_ms) >= config.machine.say_waiting_after_ms) {
            self.waiting_said.insert(which);
            effects.add(.{ .say = .{ .what = waiting_what, .ms = self.since(now_ms) } });
        }
    }

    fn start(self: *Machine, seen: Seen, effects: *Effects) void {
        const now = seen.now_ms;
        self.notePlaying(seen);
        if (self.began_ms == null) {
            self.began_ms = now;
            effects.add(.{ .say = .{ .what = .starting, .ms = 0 } });
        }
        // the mixer's frame, written until the driver takes it; ready once it has gone out
        const mixer_ready = switch (self.selection.mixer) {
            .none => true,
            .settled => self.mixer_settled and seen.mixer_gone,
        };
        if (self.selection.mixer == .settled and !self.mixer_settled) effects.add(.{ .write = .mixer_settled });
        var streams_ready = true;
        for (seen.decks) |deck| streams_ready = streams_ready and deck.ready();
        // the streams begun once the mixer holds its frame: told at each tick while a deck has
        // not left `opened`, so a command its ring had no room for is not lost
        var waiting = false;
        for (seen.decks) |deck| waiting = waiting or deck.waiting();
        if (mixer_ready and waiting) effects.add(.start);

        self.part(.power, seen.power_carried, .power_answered, .power_waiting, now, effects);
        if (self.selection.mixer == .none) {
            if (!self.ready_said.contains(.mixer)) {
                self.ready_said.insert(.mixer);
                effects.add(.{ .say = .{ .what = .mixer_held, .ms = self.since(now) } });
            }
        } else self.part(.mixer, mixer_ready, .mixer_settled, .mixer_waiting, now, effects);
        self.part(.streams, streams_ready, .streams, .streams_waiting, now, effects);
        self.part(.screen, seen.screen_shown, .screen, .screen_waiting, now, effects);

        if (self.open) {
            // running once the driver says the mute is open, waited for with no limit
            if (seen.mute_open) {
                self.state = .running;
                effects.add(.{ .say = .{ .what = .running, .ms = self.since(now) } });
            }
            return;
        }
        // the outputs asked at the first tick on which the audio is running and silent and
        // the mixer holds its frame, and asked again at each tick until the call is made
        if (!streams_ready or !mixer_ready) return;
        if (self.selection.hold_starting or self.selection.outputs_muted) {
            if (!self.held_said) {
                self.held_said = true;
                effects.add(.{ .say = .{ .what = if (self.selection.hold_starting) .held_starting else .held_muted, .ms = self.since(now) } });
            }
            return;
        }
        self.held_said = false;
        if (!self.release_said) {
            self.release_said = true;
            effects.add(.{ .say = .{ .what = .release_asked, .ms = self.since(now) } });
        }
        self.asked = true;
        effects.add(.{ .outputs = true });
    }

    fn stop(self: *Machine, seen: Seen, effects: *Effects) void {
        const now = seen.now_ms;
        switch (self.stop_step) {
            .fade => {
                // told again at each tick while a deck has not begun its fade: a command its
                // ring had no room for is not lost
                var faded = true;
                var untold = false;
                for (seen.decks) |deck| {
                    faded = faded and deck.done();
                    untold = untold or deck.unfaded();
                }
                if (!faded) {
                    if (untold) effects.add(.fade);
                    if (!self.fade_waiting_said and now -| self.stop_ms >= config.machine.say_waiting_after_ms) {
                        self.fade_waiting_said = true;
                        effects.add(.{ .say = .{ .what = .decks_waiting, .ms = now -| self.stop_ms } });
                    }
                    return;
                }
                effects.add(.{ .say = .{ .what = .decks_faded, .ms = now -| self.stop_ms } });
                self.stop_step = .dark;
                effects.add(.{ .dark = true });
                self.darkened(seen, effects);
            },
            .dark => self.darkened(seen, effects),
            .lights => self.lights(seen, effects),
        }
    }

    /// The stop's dark step done when the screen is dark, or never showed a frame (no draw
    /// thread to darken it), and every open jog has had its dark frame; then the lights.
    fn darkened(self: *Machine, seen: Seen, effects: *Effects) void {
        if ((seen.screen_dark or !seen.screen_shown) and seen.jogs_dark) {
            effects.add(.{ .say = .{ .what = .dark, .ms = seen.now_ms -| self.stop_ms } });
            self.stop_step = .lights;
            return self.lights(seen, effects);
        }
        if (!self.dark_waiting_said and seen.now_ms -| self.stop_ms >= config.machine.say_waiting_after_ms) {
            self.dark_waiting_said = true;
            effects.add(.{ .say = .{ .what = .dark_waiting, .ms = seen.now_ms -| self.stop_ms } });
        }
    }

    /// The wound-down frame, asked at each tick until it is taken; with the outputs never
    /// opened, or no power controller's node to call, there is nothing to darken.
    fn lights(self: *Machine, seen: Seen, effects: *Effects) void {
        if (!self.open or !seen.power_open) return self.off(seen.now_ms, effects);
        self.asked = false;
        effects.add(.{ .outputs = false });
    }

    fn off(self: *Machine, now_ms: u64, effects: *Effects) void {
        if (self.state == .off) return;
        self.state = .off;
        effects.add(.{ .say = .{ .what = .off, .ms = now_ms -| self.stop_ms } });
    }
};

const testing = std.testing;

const running_silent: DeckSeen = .{ .phase = .running, .silent = true, .clocked = true };
const all_ready: [board.decks]DeckSeen = @splat(running_silent);
const all_done: [board.decks]DeckSeen = @splat(.{ .phase = .done });

fn has(effects: Effects, effect: Effect) bool {
    for (effects.slice()) |e| if (std.meta.eql(e, effect)) return true;
    return false;
}

fn said(effects: Effects, what: Line.What) bool {
    for (effects.slice()) |e| switch (e) {
        .say => |l| if (l.what == what) return true,
        else => {},
    };
    return false;
}

/// The machine run a tick at a time from `from` to `to`, the frames it asks taken at once.
fn runTo(m: *Machine, s: *Seen, from: u64, to: u64) void {
    var t = from;
    while (t < to) : (t += config.control.tick_ms) {
        s.now_ms = t;
        for (m.next(.{ .seen = s.* }).slice()) |e| switch (e) {
            .write => |f| _ = m.next(.{ .taken = f }),
            else => {},
        };
    }
}

test "the start: the mixer's frame written until taken, the outputs asked at the first tick the decks run silent and the mixer's frame has gone out, running on the driver's word" {
    var m: Machine = .{};
    var s: Seen = .{ .now_ms = 1_000, .power_open = true, .power_carried = true };
    const first = m.next(.{ .seen = s });
    try testing.expect(said(first, .starting) and said(first, .power_answered));
    try testing.expect(has(first, .{ .write = .mixer_settled }));
    // not taken: asked again at the next tick
    s.now_ms = 1_010;
    try testing.expect(has(m.next(.{ .seen = s }), .{ .write = .mixer_settled }));
    _ = m.next(.{ .taken = .mixer_settled });
    s.now_ms = 1_020;
    s.mixer_gone = true;
    try testing.expect(said(m.next(.{ .seen = s }), .mixer_settled));
    // the decks not yet ready: no outputs, however long
    runTo(&m, &s, 1_030, 20_000);
    try testing.expect(m.asked == null and !m.open);
    // ready: asked at once, and again at each tick until the call is made
    s.decks = all_ready;
    s.now_ms = 20_000;
    const asked = m.next(.{ .seen = s });
    try testing.expect(has(asked, .{ .outputs = true }) and said(asked, .streams) and said(asked, .release_asked));
    s.now_ms = 20_010;
    try testing.expect(has(m.next(.{ .seen = s }), .{ .outputs = true }));
    _ = m.next(.{ .outputs_done = .{ .open = true, .now_ms = 20_010 } });
    // the mute not yet open: starting, nothing asked
    s.now_ms = 20_020;
    const waiting = m.next(.{ .seen = s });
    try testing.expect(!has(waiting, .{ .outputs = true }));
    try testing.expectEqual(State.starting, m.state);
    s.mute_open = true;
    s.now_ms = 20_030;
    try testing.expect(said(m.next(.{ .seen = s }), .running));
    try testing.expectEqual(State.running, m.state);
}

test "the screen does not hold the outputs: they are asked with no frame ever shown, and the screen is said waited for once" {
    var m: Machine = .{};
    var s: Seen = .{ .now_ms = 0, .power_open = true, .power_carried = true, .mixer_gone = true, .decks = all_ready };
    var asked = false;
    var screen_waits: u32 = 0;
    var t: u64 = 0;
    while (t < 5_000) : (t += config.control.tick_ms) {
        s.now_ms = t;
        for (m.next(.{ .seen = s }).slice()) |e| switch (e) {
            .write => |f| _ = m.next(.{ .taken = f }),
            .outputs => |o| if (o) {
                asked = true;
            },
            .say => |l| if (l.what == .screen_waiting) {
                screen_waits += 1;
            },
            .fade, .start, .dark => {},
        };
    }
    try testing.expect(asked);
    try testing.expectEqual(@as(u32, 1), screen_waits);
}

test "a mixer whose frame never goes out holds the outputs, said once, never passed on a time" {
    var m: Machine = .{};
    var s: Seen = .{ .now_ms = 0, .power_open = true, .power_carried = true, .decks = all_ready };
    var asked = false;
    var waits: u32 = 0;
    var t: u64 = 0;
    while (t < 30_000) : (t += config.control.tick_ms) {
        s.now_ms = t;
        for (m.next(.{ .seen = s }).slice()) |e| switch (e) {
            .outputs => asked = true,
            .say => |l| if (l.what == .mixer_waiting) {
                waits += 1;
            },
            else => {},
        };
    }
    try testing.expect(!asked);
    try testing.expectEqual(@as(u32, 1), waits);
}

test "a deck no longer ready before the call is made stops the asking until it is ready again" {
    var m: Machine = .{};
    var s: Seen = .{ .now_ms = 0, .power_open = true, .power_carried = true, .mixer_gone = true, .decks = all_ready };
    runTo(&m, &s, 0, 30);
    try testing.expect(m.asked == true);
    s.decks[1] = .{ .phase = .trying };
    s.now_ms = 40;
    try testing.expect(!has(m.next(.{ .seen = s }), .{ .outputs = true }));
    s.decks = all_ready;
    s.now_ms = 50;
    try testing.expect(has(m.next(.{ .seen = s }), .{ .outputs = true }));
}

test "a refused call is said once and asked again at each tick" {
    var m: Machine = .{};
    var s: Seen = .{ .now_ms = 0, .power_carried = true, .mixer_gone = true, .decks = all_ready };
    runTo(&m, &s, 0, 30);
    try testing.expect(said(m.next(.outputs_refused), .release_refused));
    try testing.expect(!said(m.next(.outputs_refused), .release_refused));
    s.now_ms = 40;
    try testing.expect(has(m.next(.{ .seen = s }), .{ .outputs = true }));
}

test "the selection: held at starting, the outputs held muted, the mixer's frame held" {
    var m: Machine = .{};
    _ = m.next(.{ .selected = Selection.parse("starting\n") });
    var s: Seen = .{ .now_ms = 0, .power_open = true, .power_carried = true, .mixer_gone = true, .decks = all_ready };
    var held: u32 = 0;
    var t: u64 = 0;
    while (t < 2_000) : (t += config.control.tick_ms) {
        s.now_ms = t;
        for (m.next(.{ .seen = s }).slice()) |e| switch (e) {
            .write => |f| _ = m.next(.{ .taken = f }),
            .outputs => return error.TestUnexpectedResult,
            .say => |l| if (l.what == .held_starting) {
                held += 1;
            },
            .fade, .start, .dark => {},
        };
    }
    try testing.expectEqual(@as(u32, 1), held);
    _ = m.next(.{ .selected = Selection.parse("running\n") });
    s.now_ms = t;
    try testing.expect(has(m.next(.{ .seen = s }), .{ .outputs = true }));

    var muted: Machine = .{};
    _ = muted.next(.{ .selected = Selection.parse("outputs=muted\nmixer=none\n") });
    s.mixer_gone = false;
    s.now_ms = 0;
    const first = muted.next(.{ .seen = s });
    try testing.expect(!has(first, .{ .write = .mixer_settled }) and said(first, .mixer_held) and said(first, .held_muted));
    try testing.expect(!has(first, .{ .outputs = true }));
    try testing.expectEqualDeep(Selection{ .hold_starting = false, .outputs_muted = false, .mixer = .settled }, Selection.parse("starting\nrunning\noutputs=muted\noutputs=open\nmixer=bogus\n"));
}

test "the stop: every deck told to fade; once each says it is done, the screen and the jogs dark, waited for; then the lights, asked again until taken; then off" {
    var m: Machine = .{ .state = .running, .open = true };
    const asked = m.next(.{ .stop_asked = 10_000 });
    try testing.expect(has(asked, .fade) and said(asked, .stopping));
    try testing.expectEqual(State.stopping, m.state);
    // a second ask changes nothing
    try testing.expectEqual(@as(usize, 0), m.next(.{ .stop_asked = 10_005 }).slice().len);
    var s: Seen = .{ .now_ms = 10_010, .power_open = true, .decks = .{ .{ .phase = .fading }, .{ .phase = .done } } };
    try testing.expect(!has(m.next(.{ .seen = s }), .{ .outputs = false }));
    s.decks = all_done;
    s.now_ms = 10_120;
    s.screen_shown = true;
    const faded = m.next(.{ .seen = s });
    try testing.expect(said(faded, .decks_faded) and has(faded, .{ .dark = true }) and !has(faded, .{ .outputs = false }));
    // the screen dark, a jog not yet: still waiting
    s.screen_dark = true;
    s.now_ms = 10_125;
    try testing.expect(!has(m.next(.{ .seen = s }), .{ .outputs = false }));
    // every jog dark too: said, and the lights
    s.jogs_dark = true;
    s.now_ms = 10_127;
    const dark = m.next(.{ .seen = s });
    try testing.expect(said(dark, .dark) and has(dark, .{ .outputs = false }));
    s.now_ms = 10_130;
    try testing.expect(has(m.next(.{ .seen = s }), .{ .outputs = false }));
    try testing.expect(said(m.next(.{ .outputs_done = .{ .open = false, .now_ms = 10_140 } }), .off));
    try testing.expectEqual(State.off, m.state);
}

test "a stop with the outputs never opened, or no power controller's node, is off once the decks are done; a deck that never ran is not waited for" {
    var never: Machine = .{};
    _ = never.next(.{ .stop_asked = 0 });
    const off = never.next(.{ .seen = .{ .now_ms = 10, .power_open = true, .jogs_dark = true } });
    try testing.expect(said(off, .off) and !has(off, .{ .outputs = false }));

    var no_node: Machine = .{ .state = .running, .open = true };
    _ = no_node.next(.{ .stop_asked = 0 });
    try testing.expect(said(no_node.next(.{ .seen = .{ .now_ms = 10, .power_open = false, .decks = all_done, .jogs_dark = true } }), .off));
}

test "a deck whose fade never says done is said once and waited for: the stop is not passed on a time" {
    var m: Machine = .{ .state = .running, .open = true };
    _ = m.next(.{ .stop_asked = 0 });
    var s: Seen = .{ .now_ms = 0, .power_open = true, .decks = .{ .{ .phase = .fading }, .{ .phase = .done } } };
    var waits: u32 = 0;
    var t: u64 = 0;
    while (t < 20_000) : (t += config.control.tick_ms) {
        s.now_ms = t;
        for (m.next(.{ .seen = s }).slice()) |e| switch (e) {
            .outputs => return error.TestUnexpectedResult,
            .say => |l| if (l.what == .decks_waiting) {
                waits += 1;
            },
            else => {},
        };
    }
    try testing.expectEqual(@as(u32, 1), waits);
    try testing.expectEqual(State.stopping, m.state);
}

test "the mixer's node coming back mid-run is given its setting, not the start's frame" {
    var m: Machine = .{ .state = .running, .mixer_settled = true };
    try testing.expect(has(m.next(.mixer_reopened), .{ .write = .mixer_settled }));
    var early: Machine = .{};
    try testing.expectEqual(@as(usize, 0), early.next(.mixer_reopened).slice().len);
}

test "standby: refused while a deck plays; else dark and the lights asked down until taken; any key, a deck played or touched wakes it by the start's path" {
    var m: Machine = .{ .state = .running, .open = true, .mixer_settled = true };
    var s: Seen = .{ .now_ms = 0, .power_open = true, .mute_open = true, .mixer_gone = true, .decks = all_ready };
    s.decks[0].playing = true;
    _ = m.next(.{ .seen = s });
    try testing.expect(said(m.next(.{ .standby_key = 10 }), .standby_refused));
    try testing.expectEqual(State.running, m.state);
    s.decks[0].playing = false;
    s.now_ms = 20;
    _ = m.next(.{ .seen = s });
    const went = m.next(.{ .standby_key = 30 });
    try testing.expect(has(went, .{ .dark = true }) and said(went, .standby));
    try testing.expectEqual(State.standby, m.state);
    s.now_ms = 40;
    try testing.expect(has(m.next(.{ .seen = s }), .{ .outputs = false }));
    _ = m.next(.{ .outputs_done = .{ .open = false, .now_ms = 45 } });
    s.now_ms = 50;
    try testing.expect(!has(m.next(.{ .seen = s }), .{ .outputs = false }));
    // any key wakes: back by the start's path, the outputs asked again, running on the mute open
    const woke = m.next(.{ .woken = 60 });
    try testing.expect(has(woke, .{ .dark = false }) and said(woke, .woken));
    s.now_ms = 70;
    try testing.expect(has(m.next(.{ .seen = s }), .{ .outputs = true }));
    _ = m.next(.{ .outputs_done = .{ .open = true, .now_ms = 75 } });
    s.now_ms = 80;
    try testing.expect(said(m.next(.{ .seen = s }), .running));
    // the standby key again, and a deck touched in standby wakes it too
    _ = m.next(.{ .standby_key = 90 });
    try testing.expectEqual(State.standby, m.state);
    s.decks[1].touched = true;
    s.now_ms = 100;
    try testing.expect(said(m.next(.{ .seen = s }), .woken));
    try testing.expectEqual(State.starting, m.state);
}

test "a stop from standby fades the decks and ends as any stop" {
    var m: Machine = .{ .state = .standby };
    const asked = m.next(.{ .stop_asked = 0 });
    try testing.expect(has(asked, .fade));
    try testing.expect(said(m.next(.{ .seen = .{ .now_ms = 10, .power_open = true, .decks = all_done, .jogs_dark = true } }), .off));
}

test "at the stop a jog's display not yet dark is said once and waited for: the lights wait on it, not on a time" {
    var m: Machine = .{ .state = .running, .open = true };
    _ = m.next(.{ .stop_asked = 0 });
    var s: Seen = .{ .now_ms = 0, .power_open = true, .decks = all_done, .screen_shown = true, .screen_dark = true };
    var waits: u32 = 0;
    var t: u64 = 0;
    while (t < 20_000) : (t += config.control.tick_ms) {
        s.now_ms = t;
        for (m.next(.{ .seen = s }).slice()) |e| switch (e) {
            .outputs => return error.TestUnexpectedResult,
            .say => |l| if (l.what == .dark_waiting) {
                waits += 1;
            },
            else => {},
        };
    }
    try testing.expectEqual(@as(u32, 1), waits);
    s.jogs_dark = true;
    try testing.expect(has(m.next(.{ .seen = s }), .{ .outputs = false }));
}

test "the streams begun by the owner: no deck told to start before the mixer's frame has gone out; told at each tick while one is opened; not once each has begun" {
    var m: Machine = .{};
    const opened: [board.decks]DeckSeen = @splat(.{ .phase = .opened });
    var s: Seen = .{ .now_ms = 0, .power_carried = true, .decks = opened };
    // the mixer's frame written, not yet gone out: no start
    try testing.expect(!has(m.next(.{ .seen = s }), .start));
    _ = m.next(.{ .taken = .mixer_settled });
    s.now_ms = 10;
    try testing.expect(!has(m.next(.{ .seen = s }), .start));
    // gone out: every deck told, and told again while one is still opened
    s.mixer_gone = true;
    s.now_ms = 20;
    try testing.expect(has(m.next(.{ .seen = s }), .start));
    s.decks = .{ running_silent, .{ .phase = .opened } };
    s.now_ms = 30;
    try testing.expect(has(m.next(.{ .seen = s }), .start));
    // each begun: no more
    s.decks = all_ready;
    s.now_ms = 40;
    try testing.expect(!has(m.next(.{ .seen = s }), .start));
}

test "a stop while the decks are opened tells them to fade, which ends each unheard" {
    var m: Machine = .{};
    _ = m.next(.{ .stop_asked = 0 });
    const opened: [board.decks]DeckSeen = @splat(.{ .phase = .opened });
    try testing.expect(has(m.next(.{ .seen = .{ .now_ms = 10, .decks = opened } }), .fade));
}
