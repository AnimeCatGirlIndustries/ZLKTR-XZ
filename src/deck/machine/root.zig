//! The owner of the machine's state (docs/components/deck/spec/machine.md): one pure state
//! machine, events in and effects out, no call of the kernel in it. The controls thread runs
//! it on its tick and carries out what it says, since that thread holds the links, which
//! carry the outputs, the mixer and the panel; it learns of the streams from the decks'
//! reports and of the screen from the draw thread's.
//!
//! Built against today's driver (machine.md, "The order it is built in"): the power
//! controller is written nothing and its frame is the driver's, and a frame "gone out" is a
//! write the driver took, which each step's line says.
//!
//! What the outputs call does, by the power controller's firmware (the kernel's project):
//! "open" asks the controller to release its mute, and the driver says when the mute is open
//! (`OUTPUTS_STATE` bit 2); when it opens is the controller's and the driver's, not this
//! owner's, which waits on that word and on no time.
//! "muted" is the wound-down frame, which darkens lights and closes nothing. Once released the mute closes only at
//! the controller's power-down. So on a warm path (a restart of the program or the machine,
//! a kexec) the mute is open, and silence is the audio path's: the mixer's frame and the
//! streams, which this owner orders.
const std = @import("std");
const config = @import("../config.zig");

/// The machine's state. Standby is not built: whether the outputs can be closed again once
/// opened is not established (machine.md, "Open").
pub const State = enum(u8) { starting, running, stopping, off };

/// The steps of "To running", in their order (machine.md, "The transitions").
pub const Step = enum(u8) {
    /// 1: the power controller's frame, muted: the driver's, today
    power,
    /// 2: the mixer's start frame, then its settled frame
    mixer,
    /// 3: the panel's frame (the jogs' displays are written from the start: they carry no sound)
    panel,
    /// 4: the streams running silent, the sound processor's clock taking their frames
    streams,
    /// 5: the screen's first frame
    screen,
    /// 6: the outputs open: asked at the first tick on which every condition above holds,
    /// with no wait of a fixed time (the owner's rule: the program unmutes as soon as its
    /// audio is running and silent)
    outputs,
};

/// The steps of "To stopping, then off", in their order, once the decks are done (the
/// controls thread waits for them before it tells the owner). Where the mixer's standby is
/// to go, by the firmware's reading and untested (machine.md, "Open"): a step before
/// `lights`, done when the mixer's reply says standby is prepared, or at its limit.
pub const StopStep = enum(u8) {
    /// the outputs call with "muted": the wound-down frame, which darkens lights
    lights,
};

/// A frame the owner asks the thread to write.
pub const Frame = enum(u8) {
    /// the mixer's frame: its settings, the startup flag set (byte 0 bit 5), no standby
    /// asked. The flag only lets the mixer start its tasks, no sooner than 7 s of its own
    /// clock, and touches neither the DSP nor the converters (the mixer's firmware, as read)
    mixer_settled,
    panel,
};

/// What `/run/deck.machine` holds (the utility plan's alone): a state the machine is held
/// at, and parts held at a setting whatever the state says.
pub const Selection = struct {
    /// Held at `starting`: the transition goes no further than asking the outputs.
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
    /// `outputs=open`, `mixer=settled`, `mixer=none`. A line
    /// it does not know is passed over; a later line wins over an earlier.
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

/// What the thread saw at its tick, or after a link's records.
pub const Seen = struct {
    now_ms: u64,
    /// The power controller's frame carried by a transfer, as the driver says
    /// (`OUTPUTS_STATE` bit 1): the driver's own, the release not asked, from its binding.
    power_carried: bool = false,
    /// The mixer's and the panel's frame written last gone out on the wire (each node
    /// writable again: the driver's `EPOLLOUT`).
    mixer_gone: bool = false,
    panel_gone: bool = false,
    /// The power controller's mute open, by the driver's word (`OUTPUTS_STATE` bit 2): by
    /// the controller's own rule once the release is carried, or already open at a warm start.
    mute_open: bool = false,
    /// Every deck's stream running and its last block silent.
    decks_ready: bool = false,
    /// The draw thread has shown a frame; true where no screen is watched.
    screen_shown: bool = false,
};

pub const Event = union(enum) {
    /// The thread's tick, or what it saw after a link's records.
    seen: Seen,
    /// A frame the owner asked for was taken by the driver, at this time.
    taken: struct { frame: Frame, now_ms: u64 },
    /// The outputs call returned: the outputs are as asked.
    outputs_done: struct { open: bool, now_ms: u64 },
    /// A link the owner writes to was opened again mid-run.
    reopened: enum { mixer, panel },
    /// The selection read from `/run/deck.machine`.
    selected: Selection,
    /// The program is stopping and its decks are done, or the wait for them is over.
    stopping: u64,
};

/// One line of the log: what was done, and how long its step took.
pub const Line = struct {
    what: What,
    ms: u64,

    pub const What = enum(u8) {
        starting,
        power_answered,
        power_unanswered,
        mixer_settled,
        mixer_held,
        mixer_unanswered,
        panel,
        panel_unanswered,
        streams,
        streams_waiting,
        screen,
        screen_unseen,
        held_starting,
        held_muted,
        release_asked,
        running,
        stopping,
        off,
        off_unanswered,
    };

    /// The words said, after `machine: `. The runner waits on `running` and `stopping` by
    /// the console.
    pub fn words(what: What) []const u8 {
        return switch (what) {
            .starting => "starting",
            .power_answered => "power controller: the driver's frame carried, the release not asked; nothing written by the program",
            .power_unanswered => "power controller: no frame carried in the limit; going on",
            .mixer_settled => "mixer: its frame gone out",
            .mixer_held => "mixer: held by the selection",
            .mixer_unanswered => "mixer: its frame not gone out in the limit; going on",
            .panel => "panel: its frame gone out",
            .panel_unanswered => "panel: its frame not gone out in the limit; going on",
            .streams => "streams: every deck running silent, the sound processor's clock taking its frames",
            .streams_waiting => "streams: not yet running silent; waiting",
            .screen => "screen: its first frame shown",
            .screen_unseen => "screen: no frame in the limit; going on",
            .held_starting => "held at starting by the selection: the mute's release not asked",
            .held_muted => "the outputs held: the mute's release not asked, by the selection",
            .release_asked => "outputs: the release asked: every deck running silent, the mixer's frame gone out",
            .running => "running: the mute open, by the driver's word",
            .stopping => "stopping",
            .off => "off: the wound-down frame taken: the lights; the mute is not closed by it",
            .off_unanswered => "off: the wound-down frame not taken in the limit; going on",
        };
    }
};

pub const Effect = union(enum) {
    write: Frame,
    /// Ask the outputs open or muted.
    outputs: bool,
    say: Line,
};

/// What one event leaves to be done.
pub const Effects = struct {
    list: [max]Effect = undefined,
    len: u8 = 0,

    pub const max = 4;

    pub fn slice(self: *const Effects) []const Effect {
        return self.list[0..self.len];
    }

    fn add(self: *Effects, effect: Effect) void {
        self.list[self.len] = effect;
        self.len += 1;
    }
};

pub const Machine = struct {
    state: State = .starting,
    step: Step = .power,
    selection: Selection = .{},
    /// When the program's start began, and when the step under way began.
    began_ms: ?u64 = null,
    step_ms: u64 = 0,
    /// Whether the mixer's frame, and the panel's, were taken by the driver.
    mixer_settled: bool = false,
    panel_taken: bool = false,
    /// A waiting line said once.
    waiting_said: bool = false,
    /// The outputs as last confirmed open.
    open: bool = false,
    /// Asked open or muted and not yet confirmed.
    asked: ?bool = null,
    /// The step of the stop under way.
    stop_step: StopStep = .lights,

    /// Whether the outputs are open, as last confirmed.
    pub fn outputsOpen(self: *const Machine) bool {
        return self.open;
    }

    pub fn next(self: *Machine, event: Event) Effects {
        var effects: Effects = .{};
        switch (event) {
            .selected => |s| self.selection = s,
            .seen => |seen| self.advance(seen, &effects),
            .taken => |t| switch (t.frame) {
                .mixer_settled => self.mixer_settled = true,
                .panel => self.panel_taken = true,
            },
            .outputs_done => |d| {
                self.open = d.open;
                self.asked = null;
                switch (self.state) {
                    // the call returns at once; `running` is said once the driver says the
                    // mute is open (the tick's `mute_open`)
                    .starting => {},
                    .stopping => if (!d.open) {
                        self.state = .off;
                        effects.add(.{ .say = .{ .what = .off, .ms = d.now_ms -| self.step_ms } });
                    },
                    .running, .off => {},
                }
            },
            // a node that went and came back is given its part's setting for the state the
            // machine is in, not the start's frame
            .reopened => |which| switch (which) {
                .mixer => if (self.mixer_settled) effects.add(.{ .write = .mixer_settled }),
                .panel => if (self.panel_taken) effects.add(.{ .write = .panel }),
            },
            .stopping => |now_ms| {
                if (self.state == .stopping or self.state == .off) return effects;
                self.state = .stopping;
                self.stop_step = .lights;
                self.step_ms = now_ms;
                effects.add(.{ .say = .{ .what = .stopping, .ms = 0 } });
                self.stopStep(now_ms, &effects);
            },
        }
        return effects;
    }

    /// One step's done: said, and the next begun.
    fn done(self: *Machine, effects: *Effects, what: Line.What, now_ms: u64, then: Step) void {
        effects.add(.{ .say = .{ .what = what, .ms = now_ms -| self.step_ms } });
        self.step = then;
        self.step_ms = now_ms;
        self.waiting_said = false;
    }

    fn waited(self: *const Machine, now_ms: u64) u64 {
        return now_ms -| self.step_ms;
    }

    /// The stop's step under way: begun, or looked at again on a tick. A step whose part
    /// does not answer is said and passed at its limit, so the stop always ends.
    fn stopStep(self: *Machine, now_ms: u64, effects: *Effects) void {
        switch (self.stop_step) {
            .lights => {
                if (!self.open and self.asked != true) {
                    self.state = .off;
                    effects.add(.{ .say = .{ .what = .off, .ms = now_ms -| self.step_ms } });
                    return;
                }
                if (self.asked != false) {
                    self.asked = false;
                    effects.add(.{ .outputs = false });
                    return;
                }
                if (now_ms -| self.step_ms >= config.machine.step_limit_ms) {
                    self.state = .off;
                    effects.add(.{ .say = .{ .what = .off_unanswered, .ms = now_ms -| self.step_ms } });
                }
            },
        }
    }

    fn advance(self: *Machine, seen: Seen, effects: *Effects) void {
        if (self.state == .stopping) return self.stopStep(seen.now_ms, effects);
        if (self.state != .starting) return;
        const now = seen.now_ms;
        if (self.began_ms == null) {
            self.began_ms = now;
            self.step_ms = now;
            effects.add(.{ .say = .{ .what = .starting, .ms = 0 } });
        }
        const limit = config.machine.step_limit_ms;
        switch (self.step) {
            .power => {
                if (seen.power_carried) {
                    self.done(effects, .power_answered, now, .mixer);
                } else if (self.waited(now) >= limit) self.done(effects, .power_unanswered, now, .mixer);
            },
            .mixer => switch (self.selection.mixer) {
                .none => {
                    self.done(effects, .mixer_held, now, .panel);
                },
                // done when the frame the driver took has gone out on the wire (its node
                // writable again): a reply comes only when it changes, and the mixer's
                // follows its inputs, not our frame. Passed at the limit otherwise
                .settled => if (self.mixer_settled and seen.mixer_gone) {
                    self.done(effects, .mixer_settled, now, .panel);
                } else if (self.waited(now) >= limit) {
                    self.done(effects, .mixer_unanswered, now, .panel);
                } else if (!self.mixer_settled) effects.add(.{ .write = .mixer_settled }),
            },
            // the same: the panel echoes the frame it holds, so a frame it already had moves
            // no reply
            .panel => if (self.panel_taken and seen.panel_gone) {
                self.done(effects, .panel, now, .streams);
            } else if (self.waited(now) >= limit) {
                self.done(effects, .panel_unanswered, now, .streams);
            } else if (!self.panel_taken) effects.add(.{ .write = .panel }),
            .streams => {
                if (seen.decks_ready) {
                    self.done(effects, .streams, now, .screen);
                } else if (!self.waiting_said and self.waited(now) >= limit) {
                    self.waiting_said = true;
                    effects.add(.{ .say = .{ .what = .streams_waiting, .ms = self.waited(now) } });
                }
            },
            .screen => {
                if (seen.screen_shown) {
                    self.done(effects, .screen, now, .outputs);
                } else if (self.waited(now) >= limit) self.done(effects, .screen_unseen, now, .outputs);
            },
            // asked at the first tick on which the conditions hold: every deck still running
            // silent (one no longer ready sends the machine back to waiting for the streams),
            // nothing held by the selection. The call is the thread's, and returns at once;
            // one the driver refused is asked again by the thread at each tick. Running once the
            // driver says the mute is open, waited for with no limit: when is the driver's
            .outputs => if (self.asked == null and !self.open) {
                if (!seen.decks_ready) {
                    self.step = .streams;
                    self.step_ms = now;
                    self.waiting_said = false;
                    return;
                }
                if (self.selection.hold_starting) {
                    if (!self.waiting_said) {
                        self.waiting_said = true;
                        effects.add(.{ .say = .{ .what = .held_starting, .ms = self.waited(now) } });
                    }
                    return;
                }
                if (self.selection.outputs_muted) {
                    if (!self.waiting_said) {
                        self.waiting_said = true;
                        effects.add(.{ .say = .{ .what = .held_muted, .ms = self.waited(now) } });
                    }
                    return;
                }
                effects.add(.{ .say = .{ .what = .release_asked, .ms = now -| (self.began_ms orelse now) } });
                self.step_ms = now;
                self.waiting_said = false;
                self.asked = true;
                effects.add(.{ .outputs = true });
            } else if (self.open and seen.mute_open) {
                self.state = .running;
                effects.add(.{ .say = .{ .what = .running, .ms = now -| (self.began_ms orelse now) } });
            },
        }
    }
};

const testing = std.testing;

fn seenAt(ms: u64) Seen {
    return .{ .now_ms = ms, .power_carried = true, .mixer_gone = true, .panel_gone = true, .mute_open = true, .decks_ready = false, .screen_shown = false };
}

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

/// Feed a run of ticks from `from` to `to` every 10 ms with the seen state `base` (its time
/// replaced), carrying out each write as taken at once; returns the effects of the last.
fn run(m: *Machine, base: Seen, from: u64, to: u64) Effects {
    var t = from;
    var last: Effects = .{};
    while (t <= to) : (t += 10) {
        var s = base;
        s.now_ms = t;
        last = m.next(.{ .seen = s });
        for (last.slice()) |e| switch (e) {
            .write => |f| _ = m.next(.{ .taken = .{ .frame = f, .now_ms = t } }),
            else => {},
        };
    }
    return last;
}

test "to running: the steps in their order, the outputs asked at the first tick every condition holds, and running said when the driver says the mute is open" {
    var m: Machine = .{};
    // the first tick: starting said, the power controller answered
    const first = m.next(.{ .seen = seenAt(1_000) });
    try testing.expect(said(first, .starting) and said(first, .power_answered));
    try testing.expectEqual(Step.mixer, m.step);
    // the mixer's frame asked; done at the tick after the driver took it, with no reply
    // waited for: a frame the mixer already holds moves no reply
    try testing.expect(has(m.next(.{ .seen = seenAt(1_010) }), .{ .write = .mixer_settled }));
    _ = m.next(.{ .taken = .{ .frame = .mixer_settled, .now_ms = 1_010 } });
    var s = seenAt(1_210);
    try testing.expect(said(m.next(.{ .seen = s }), .mixer_settled));
    try testing.expectEqual(Step.panel, m.step);
    s.now_ms = 1_220;
    try testing.expect(has(m.next(.{ .seen = s }), .{ .write = .panel }));
    _ = m.next(.{ .taken = .{ .frame = .panel, .now_ms = 1_220 } });
    s.now_ms = 1_230;
    const panel = m.next(.{ .seen = s });
    try testing.expect(said(panel, .panel));
    // the streams not yet running silent: no outputs, however long
    s.now_ms = 1_400;
    try testing.expect(!has(m.next(.{ .seen = s }), .{ .outputs = true }));
    // the streams ready at 1,500, the screen at 1,600
    s.now_ms = 1_500;
    s.decks_ready = true;
    try testing.expect(said(m.next(.{ .seen = s }), .streams));
    s.now_ms = 1_600;
    s.screen_shown = true;
    try testing.expect(said(m.next(.{ .seen = s }), .screen));
    // the next tick, with every condition holding: the outputs asked, no time waited
    s.now_ms = 1_610;
    const open = m.next(.{ .seen = s });
    try testing.expect(has(open, .{ .outputs = true }));
    try testing.expectEqual(State.starting, m.state);
    // the call returns at once: not yet running, the mute not open
    try testing.expect(!said(m.next(.{ .outputs_done = .{ .open = true, .now_ms = s.now_ms + 5 } }), .running));
    try testing.expectEqual(State.starting, m.state);
    s.now_ms += 10;
    s.mute_open = false;
    try testing.expect(!said(m.next(.{ .seen = s }), .running));
    // the driver says the mute is open: running
    s.now_ms += 10;
    s.mute_open = true;
    try testing.expect(said(m.next(.{ .seen = s }), .running));
    try testing.expectEqual(State.running, m.state);
    try testing.expect(m.outputsOpen());
}

test "the mute not yet open: the machine waits for the driver's word, with nothing said and no limit, then runs" {
    var m: Machine = .{};
    var t: u64 = 0;
    var asked: u32 = 0;
    var seen: Seen = .{ .now_ms = 0, .power_carried = true, .mixer_gone = true, .panel_gone = true, .mute_open = false, .decks_ready = true, .screen_shown = true };
    while (t < 60_000) : (t += 10) {
        seen.now_ms = t;
        const e = m.next(.{ .seen = seen });
        for (e.slice()) |x| switch (x) {
            .write => |f| _ = m.next(.{ .taken = .{ .frame = f, .now_ms = t } }),
            .outputs => |o| {
                asked += 1;
                _ = m.next(.{ .outputs_done = .{ .open = o, .now_ms = t } });
            },
            .say => |l| try testing.expect(l.what != .running),
        };
    }
    try testing.expectEqual(@as(u32, 1), asked);
    try testing.expectEqual(State.starting, m.state);
    seen.now_ms = t;
    seen.mute_open = true;
    try testing.expect(said(m.next(.{ .seen = seen }), .running));
}

test "a warm start with the mute already open: the release still asked once the streams run silent, and running at the tick after" {
    var m: Machine = .{};
    var t: u64 = 0;
    var ran_at: ?u64 = null;
    var asked_at: ?u64 = null;
    while (t < 5_000 and ran_at == null) : (t += 10) {
        const e = m.next(.{ .seen = .{ .now_ms = t, .power_carried = true, .mixer_gone = true, .panel_gone = true, .mute_open = true, .decks_ready = t >= 2_000, .screen_shown = true } });
        for (e.slice()) |x| switch (x) {
            .write => |f| _ = m.next(.{ .taken = .{ .frame = f, .now_ms = t } }),
            .outputs => |o| {
                asked_at = t;
                _ = m.next(.{ .outputs_done = .{ .open = o, .now_ms = t } });
            },
            .say => |l| if (l.what == .running) {
                ran_at = t;
            },
        };
    }
    // an open mute moves nothing ahead of the streams: the release follows them, as cold
    try testing.expect(asked_at.? >= 2_000);
    try testing.expectEqual(asked_at.? + 10, ran_at.?);
}

test "a restart of the program with the kernel long up takes the whole start: the outputs asked only once its own streams run silent, never on the kernel's clock" {
    var m: Machine = .{};
    const t0: u64 = 181_000;
    var base = seenAt(t0);
    base.screen_shown = true;
    // its streams not yet running silent for a second: nothing asked
    var t = t0;
    while (t < t0 + 1_000) : (t += 10) {
        var s = base;
        s.now_ms = t;
        const e = m.next(.{ .seen = s });
        for (e.slice()) |x| switch (x) {
            .write => |f| _ = m.next(.{ .taken = .{ .frame = f, .now_ms = t } }),
            .outputs => return error.TestUnexpectedResult,
            else => {},
        };
    }
    // then ready: asked at once
    base.decks_ready = true;
    var asked_at: ?u64 = null;
    while (t < t0 + 1_100) : (t += 10) {
        var s = base;
        s.now_ms = t;
        const e = m.next(.{ .seen = s });
        for (e.slice()) |x| switch (x) {
            .outputs => |o| if (o and asked_at == null) {
                asked_at = t;
            },
            else => {},
        };
    }
    try testing.expect(asked_at.? <= t0 + 1_020);
}

/// Feed ticks from `from` to `to`, every 10 ms, the power controller answering, the decks
/// ready as `ready` says, the screen shown; each write taken at once.
/// Returns the time the outputs were first asked open, if they were.
fn runMoving(m: *Machine, ready: bool, from: u64, to: u64) ?u64 {
    var t = from;
    var asked: ?u64 = null;
    while (t <= to) : (t += 10) {
        const e = m.next(.{ .seen = .{ .now_ms = t, .power_carried = true, .mixer_gone = true, .panel_gone = true, .mute_open = true, .decks_ready = ready, .screen_shown = true } });
        for (e.slice()) |x| switch (x) {
            .write => |f| _ = m.next(.{ .taken = .{ .frame = f, .now_ms = t } }),
            .outputs => |o| if (o and asked == null) {
                asked = t;
            },
            else => {},
        };
    }
    return asked;
}

test "a deck no longer ready before the outputs are asked sends the machine back to waiting for the streams, and they are asked once it is ready again" {
    var m: Machine = .{};
    // held at starting by the selection: every step done, the outputs not asked
    _ = m.next(.{ .selected = .{ .hold_starting = true } });
    try testing.expectEqual(@as(?u64, null), runMoving(&m, true, 0, 4_000));
    try testing.expectEqual(Step.outputs, m.step);
    // a deck's device lost at 4,010
    try testing.expectEqual(@as(?u64, null), runMoving(&m, false, 4_010, 4_500));
    try testing.expectEqual(Step.streams, m.step);
    // the hold let go, and the deck ready again at 4,510: asked within two ticks
    _ = m.next(.{ .selected = .{} });
    const asked = runMoving(&m, true, 4_510, 5_000).?;
    try testing.expect(asked <= 4_530);
}

test "the selection: held at starting, the outputs held muted, the mixer's frame held" {
    try testing.expectEqual(Selection{ .hold_starting = true, .outputs_muted = true, .mixer = .none }, Selection.parse("starting\noutputs=muted\nmixer=none\nnonsense\n"));
    try testing.expectEqual(Selection{}, Selection.parse("starting\nrunning\noutputs=muted\noutputs=open\nmixer=bogus\n"));

    var m: Machine = .{};
    _ = m.next(.{ .selected = .{ .outputs_muted = true, .mixer = .none } });
    var base = seenAt(0);
    base.decks_ready = true;
    base.screen_shown = true;
    var t: u64 = 0;
    var muted_said = false;
    var mixer_written = false;
    var opened = false;
    while (t < 20_000) : (t += 10) {
        var s = base;
        s.now_ms = t;
        const e = m.next(.{ .seen = s });
        for (e.slice()) |x| switch (x) {
            .write => |f| {
                if (f == .mixer_settled) mixer_written = true;
                _ = m.next(.{ .taken = .{ .frame = f, .now_ms = t } });
            },
            .outputs => |o| if (o) {
                opened = true;
            },
            .say => |l| if (l.what == .held_muted) {
                muted_said = true;
            },
        };
    }
    try testing.expect(muted_said and !mixer_written and !opened);
    try testing.expectEqual(State.starting, m.state);
}

test "a stop: the wound-down frame asked if the outputs were open or asked, then off said when the call returns; with them never asked, off at once" {
    var m: Machine = .{ .state = .running, .open = true };
    const e = m.next(.{ .stopping = 10_000 });
    try testing.expect(said(e, .stopping) and has(e, .{ .outputs = false }));
    try testing.expect(said(m.next(.{ .outputs_done = .{ .open = false, .now_ms = 10_002 } }), .off));
    try testing.expectEqual(State.off, m.state);

    // a call the driver refused: asked once, the tick does not ask again (the thread owes
    // it), and the stop ends at its limit
    var refused: Machine = .{ .state = .running, .open = true };
    _ = refused.next(.{ .stopping = 20_000 });
    try testing.expectEqual(@as(usize, 0), refused.next(.{ .seen = .{ .now_ms = 20_010 } }).slice().len);
    try testing.expect(said(refused.next(.{ .seen = .{ .now_ms = 20_000 + config.machine.step_limit_ms } }), .off_unanswered));
    try testing.expectEqual(State.off, refused.state);

    var early: Machine = .{};
    const at_once = early.next(.{ .stopping = 500 });
    try testing.expect(said(at_once, .off) and !has(at_once, .{ .outputs = false }));
    // and a second stop asks nothing more
    try testing.expectEqual(@as(usize, 0), early.next(.{ .stopping = 600 }).slice().len);
}

test "a node that comes back mid-run is given its part's setting, not the start's frame" {
    var m: Machine = .{ .state = .running, .mixer_settled = true, .panel_taken = true };
    try testing.expect(has(m.next(.{ .reopened = .mixer }), .{ .write = .mixer_settled }));
    try testing.expect(has(m.next(.{ .reopened = .panel }), .{ .write = .panel }));
    // before either was written, nothing
    var early: Machine = .{};
    try testing.expectEqual(@as(usize, 0), early.next(.{ .reopened = .mixer }).slice().len);
}

test "a mixer and a panel that never take their frames are passed at the limit; the outputs then come" {
    var m: Machine = .{};
    var t: u64 = 0;
    var asked: ?u64 = null;
    while (t < 20_000) : (t += 10) {
        // the power controller answers; the mixer and the panel never take a frame
        const e = m.next(.{ .seen = .{ .now_ms = t, .power_carried = true, .mixer_gone = true, .panel_gone = true, .mute_open = true, .decks_ready = true, .screen_shown = true } });
        for (e.slice()) |x| switch (x) {
            .outputs => |o| if (o and asked == null) {
                asked = t;
            },
            else => {},
        };
    }
    try testing.expect(asked.? <= 3 * config.machine.step_limit_ms + 100);
}

test "a step whose part never answers is said and passed after its limit; the streams are waited for, said once" {
    var m: Machine = .{};
    var s: Seen = .{ .now_ms = 0 };
    _ = m.next(.{ .seen = s });
    s.now_ms = config.machine.step_limit_ms;
    try testing.expect(said(m.next(.{ .seen = s }), .power_unanswered));
    try testing.expectEqual(Step.mixer, m.step);
    // no stream ever ready: waiting said once, the outputs never asked
    var base: Seen = .{ .now_ms = 0, .power_carried = true, .mixer_gone = true, .panel_gone = true, .mute_open = true };
    var t: u64 = s.now_ms;
    var waits: u32 = 0;
    while (t < s.now_ms + 30_000) : (t += 10) {
        base.now_ms = t;
        const e = m.next(.{ .seen = base });
        for (e.slice()) |x| switch (x) {
            .write => |f| _ = m.next(.{ .taken = .{ .frame = f, .now_ms = t } }),
            .outputs => return error.TestUnexpectedResult,
            .say => |l| if (l.what == .streams_waiting) {
                waits += 1;
            },
        };
    }
    try testing.expectEqual(@as(u32, 1), waits);
    try testing.expectEqual(Step.streams, m.step);
}
