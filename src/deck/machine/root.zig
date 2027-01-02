//! The owner of the machine's state (docs/components/deck/spec/machine.md): one pure state
//! machine, events in and effects out, no call of the kernel in it. Every decision of the
//! start and the stop is made here: when the mixer has the decks' channels off the links,
//! when the lights come up, when the outputs are asked open, when the decks fade, when the
//! machine is off. The controls thread runs it on its tick
//! and carries out what it says, since that thread holds the links, which carry the outputs
//! and the mixer, and the decks' command rings; it hands in what it reads of each part (the
//! erp controller's state, the mixer's node, each deck's report, the draw thread's frames)
//! as it is, and decides nothing itself.
//!
//! Nothing here waits for a time. Each decision follows a state a part says: the outputs are
//! asked once every deck runs silent with its clock taking frames and the mixer's frame has
//! gone out; `running` follows the driver's word that the mute is open; `off` follows the
//! decks' fades and their channels off the links. A part still not ready after
//! `config.machine.say_waiting_after_ms` is said once, and waited for. Of a mixer that takes no
//! frame its module says so (`links/Mixer.zig`, `unanswered`): the lights and the stop then go on
//! without it.
//!
//! What asking the outputs does, by the erp controller's firmware (the kernel's project). The
//! controls thread asks by the driver's state call, which carries the lights too: the
//! controller releases its mute, and the driver says when it is open (`MUTE_STATE` bit 2).
//! Once released the mute closes only at the controller's power-down. So on a warm path (a
//! restart of the program or the machine, a kexec) the mute is open, and whatever moves is
//! heard. What the program does about it there (spec/machine.md, "With the mute open"): the
//! mixer has both decks' channels off the SoC's links from the stop's fade until, in the next
//! program, each deck's stream runs; the lights come up after that, apart from it; the mixer's
//! settings stay as they were, the master attenuator among them; and the stop leaves every
//! light as it is.
const std = @import("std");
const board = @import("board");
const config = @import("config");
const Phase = @import("../engine/report.zig").Phase;
const Channel = @import("../links/Mixer.zig").Channel;

/// The machine's state. The values are published (the controls thread's `Said`); 2 is no
/// state's.
pub const State = enum(u8) { starting = 0, running = 1, stopping = 3, off = 4 };

/// What a deck's last report said: null until it has published one.
pub const DeckSeen = struct {
    phase: ?Phase = null,
    /// Its last block silent.
    silent: bool = false,
    /// The sound processor's clock has taken its stream's frames.
    clocked: bool = false,
    /// Its transport is playing.
    playing: bool = false,

    /// Its stream runs: what it writes is taken.
    fn runs(self: DeckSeen) bool {
        return self.phase == .running and self.clocked;
    }

    fn ready(self: DeckSeen) bool {
        return self.runs() and self.silent;
    }

    /// Its link has no clock: when its stream will run is not known.
    fn stalled(self: DeckSeen) bool {
        return self.phase == .suspended or self.phase == .trying;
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
    /// The erp controller's node is open: the outputs can be asked.
    erp_open: bool = false,
    /// The erp controller's frame carried by a transfer, as the driver says (`MUTE_STATE`
    /// bit 1): the driver's own from its binding, the release not asked, or the state the
    /// program gave last, which a transfer has carried since.
    erp_carried: bool = false,
    /// The erp controller's mute open, by the driver's word (`MUTE_STATE` bit 2): by
    /// the controller's own rule once the release is carried, or already open at a warm start.
    mute_open: bool = false,
    /// The mixer's frame written last gone out on the wire (its node writable again: the
    /// driver's `EPOLLOUT`).
    mixer_gone: bool = false,
    /// The mixer's node is open: what it is asked goes out to it.
    mixer_here: bool = false,
    /// Where the mixer has each deck's channel.
    channels: [board.decks]Channel = @splat(.moving),
    decks: [board.decks]DeckSeen = @splat(.{}),
    /// The draw thread has shown a frame.
    screen_shown: bool = false,
};

pub const Event = union(enum) {
    /// The thread's tick, or what it saw after a link's records.
    seen: Seen,
    /// The mixer's frame, which the owner asked written, was taken by the driver.
    mixer_taken,
    /// The driver took the state: the outputs are asked open.
    outputs_done,
    /// The state could not be given: the node not open, or the driver refused.
    outputs_refused,
    /// The program is to stop.
    stop_asked: u64,
    /// Standby asked: the standby key (REC) pressed with a deck's SHIFT held.
    standby_key: u64,
};

/// One line of the log: what was done, and how long after the start or the stop began.
pub const Line = struct {
    what: What,
    ms: u64,

    pub const What = enum(u8) {
        starting,
        erp_answered,
        erp_waiting,
        mixer_settled,
        mixer_waiting,
        streams,
        streams_waiting,
        screen,
        screen_waiting,
        release_asked,
        release_refused,
        running,
        stopping,
        decks_faded,
        left_back,
        right_back,
        channels_away,
        channels_unanswered,
        decks_waiting,
        off,
        standby_asked,
        standby_refused,
    };

    /// The words said, after `machine: `.
    pub fn words(what: What) []const u8 {
        return switch (what) {
            .starting => "starting",
            .erp_answered => "erp controller: a frame carried to it: the driver's own, or the state the program gave",
            .erp_waiting => "erp controller: no frame carried yet; waiting",
            .mixer_settled => "mixer: its frame gone out",
            .mixer_waiting => "mixer: its frame not gone out yet; waiting, the outputs with it",
            .streams => "streams: every deck running silent, the sound processor's clock taking its frames",
            .streams_waiting => "streams: not yet running silent; waiting, the outputs with them",
            .screen => "screen: its first frame shown",
            .screen_waiting => "screen: no frame shown yet",
            .release_asked => "outputs: the release asked: every deck running silent, the mixer's frame gone out",
            .release_refused => "outputs: the call could not be made; asked again at each tick",
            .running => "running: the mute open, by the driver's word",
            .stopping => "stopping: every deck told to fade",
            .decks_waiting => "stopping: a deck's fade not yet done; waiting",
            .decks_faded => "stopping: every deck's fade done",
            .left_back => "mixer: the left deck's channel to go back on its link: its stream runs",
            .right_back => "mixer: the right deck's channel to go back on its link: its stream runs",
            .channels_away => "stopping: the decks' channels off the links",
            .channels_unanswered => "stopping: the mixer does not take the frame that has the decks' channels off the links: left as they are",
            .off => "off: the decks faded, the lights as they stand; the mute is not closed by it",
            .standby_asked => "standby: the supervisor asked for the power-off, which ends in the erp controller's standby",
            .standby_refused => "standby refused: a deck is playing",
        };
    }
};

pub const Effect = union(enum) {
    /// Write the mixer's frame: its settings, the startup flag set (byte 0 bit 5), no
    /// standby asked. The flag only lets the mixer start its tasks, no sooner than 7 s of its
    /// own clock, and touches neither the DSP nor the converters (the mixer's firmware, as
    /// read).
    write_mixer,
    /// Started with the mute open: what the mixer holds is a program's before this one.
    warm,
    /// Ask the outputs open.
    outputs,
    /// Tell every deck to fade: its last blocks, each quieter, then silence, then done.
    fade,
    /// Tell every deck to begin its stream: its thread, opened, writes from then.
    start,
    /// Ask the supervisor for the machine's power-off. Its stop tells this program to stop
    /// as at any end, and the kernel's power-off leaves the erp controller in its standby:
    /// the main supply off, until its key is pressed or the switch cycled.
    power_off,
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
const Part = enum { erp, mixer, streams, screen };

pub const Machine = struct {
    state: State = .starting,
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
    release_said: bool = false,
    refused_said: bool = false,
    /// The mute was open when the program started, or nothing says it was not: whatever moves
    /// from here on is heard.
    warm: bool = false,
    /// Each deck's channel is to be off the SoC's link, as the mixer's frame says. At a warm
    /// start until its stream runs, and from the stop's fade on.
    away: [board.decks]bool = @splat(false),
    /// The lights may come up: at once while the mute is closed; at a warm start once each
    /// channel is back, apart from it, or nothing says when it will be.
    lit: bool = false,
    /// The stop's fades are done, and the decks' channels are waited for.
    faded: bool = false,
    fade_waiting_said: bool = false,
    /// A deck was playing at the last tick: standby is refused while one is.
    playing: bool = false,
    /// The supervisor was asked for the power-off: not asked twice.
    standby_asked: bool = false,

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
            .seen => |seen| switch (self.state) {
                .starting => self.start(seen, &effects),
                .stopping => self.stop(seen, &effects),
                .running => self.notePlaying(seen),
                .off => {},
            },
            .standby_key => |now_ms| switch (self.state) {
                .starting, .running => self.toStandby(now_ms, &effects),
                .stopping, .off => {},
            },
            .mixer_taken => self.mixer_settled = true,
            .outputs_done => {
                self.open = true;
                self.refused_said = false;
            },
            .outputs_refused => if (!self.refused_said) {
                self.refused_said = true;
                effects.add(.{ .say = .{ .what = .release_refused, .ms = 0 } });
            },
            .stop_asked => |now_ms| if (self.state == .starting or self.state == .running) {
                self.state = .stopping;
                self.stop_ms = now_ms;
                effects.add(.{ .say = .{ .what = .stopping, .ms = 0 } });
                effects.add(.fade);
            },
        }
        return effects;
    }

    /// Standby is the erp controller's, reached by the machine's power-off: refused while
    /// a deck plays; else the supervisor is asked, once. The state does not change here: the
    /// supervisor's stop arrives as `stop_asked`, as at any end.
    fn toStandby(self: *Machine, now_ms: u64, effects: *Effects) void {
        if (self.playing) {
            effects.add(.{ .say = .{ .what = .standby_refused, .ms = 0 } });
            return;
        }
        if (self.standby_asked) return;
        self.standby_asked = true;
        effects.add(.power_off);
        effects.add(.{ .say = .{ .what = .standby_asked, .ms = self.since(now_ms) } });
    }

    /// Whether what moves is heard: the mute open, or nothing to say it is not.
    fn heard(seen: Seen) bool {
        return seen.mute_open or !seen.erp_open;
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
            self.warm = heard(seen);
            self.away = @splat(self.warm);
            if (self.warm) effects.add(.warm);
        }
        // the mixer's frame, written until the driver takes it; ready once it has gone out,
        // and, where it takes a deck off its link, once that is off
        var mixer_ready = self.mixer_settled and seen.mixer_gone;
        for (self.away, seen.channels) |away, at| mixer_ready = mixer_ready and (!away or at == .away);
        if (!self.mixer_settled) effects.add(.write_mixer);
        var streams_ready = true;
        for (seen.decks) |deck| streams_ready = streams_ready and deck.ready();
        // the streams begun once the mixer holds its frame: told at each tick while a deck has
        // not left `opened`. The owner keeps no word of having told it: what a deck's thread
        // is told stays told, and telling it again changes nothing
        var waiting = false;
        for (seen.decks) |deck| waiting = waiting or deck.waiting();
        if (mixer_ready and waiting) effects.add(.start);

        self.part(.erp, seen.erp_carried, .erp_answered, .erp_waiting, now, effects);
        self.part(.mixer, mixer_ready, .mixer_settled, .mixer_waiting, now, effects);
        self.part(.streams, streams_ready, .streams, .streams_waiting, now, effects);
        self.part(.screen, seen.screen_shown, .screen, .screen_waiting, now, effects);

        // at a warm start each deck's channel back on its link once its stream runs. The lights
        // after the channels: with no mixer, or one that takes no frame, there is nothing to keep
        // them from, and a deck whose link has no clock holds no light. Its channel can then go back
        // while they rise, and the mixer fades it in
        var back = true;
        var settled = true;
        if (self.warm) for (&self.away, seen.channels, seen.decks, [board.decks]Line.What{ .left_back, .right_back }) |*away, at, deck, what| {
            const was = away.*;
            if (was and at == .away and deck.runs()) {
                away.* = false;
                effects.add(.{ .say = .{ .what = what, .ms = self.since(now) } });
            }
            const there = !was and at == .link;
            back = back and there;
            settled = settled and (there or at == .unanswered or deck.stalled());
        };
        if (settled or !seen.mixer_here) self.lit = true;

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
        if (!streams_ready or !mixer_ready or !back) return;
        if (!self.release_said) {
            self.release_said = true;
            effects.add(.{ .say = .{ .what = .release_asked, .ms = self.since(now) } });
        }
        effects.add(.outputs);
    }

    fn stop(self: *Machine, seen: Seen, effects: *Effects) void {
        const now = seen.now_ms;
        if (!self.faded) {
            // told once, at the stop's asking: what a deck's thread is told stays told
            for (seen.decks) |deck| if (!deck.done()) {
                if (!self.fade_waiting_said and now -| self.stop_ms >= config.machine.say_waiting_after_ms) {
                    self.fade_waiting_said = true;
                    effects.add(.{ .say = .{ .what = .decks_waiting, .ms = now -| self.stop_ms } });
                }
                return;
            };
            self.faded = true;
            effects.add(.{ .say = .{ .what = .decks_faded, .ms = now -| self.stop_ms } });
        }
        self.takeAway(seen, effects);
    }

    /// The decks' channels off the links, then off. Passed over with the mute closed, and with no
    /// mixer that could do it; given up on a mixer that does not take the frame.
    fn takeAway(self: *Machine, seen: Seen, effects: *Effects) void {
        if (heard(seen) and seen.mixer_here and self.mixer_settled) {
            self.away = @splat(true);
            var what: Line.What = .channels_away;
            for (seen.channels) |at| switch (at) {
                .away => {},
                .unanswered => what = .channels_unanswered,
                .link, .moving => return,
            };
            effects.add(.{ .say = .{ .what = what, .ms = seen.now_ms -| self.stop_ms } });
        }
        self.state = .off;
        effects.add(.{ .say = .{ .what = .off, .ms = seen.now_ms -| self.stop_ms } });
    }
};

const testing = std.testing;

const running_silent: DeckSeen = .{ .phase = .running, .silent = true, .clocked = true };
const all_ready: [board.decks]DeckSeen = @splat(running_silent);
const all_done: [board.decks]DeckSeen = @splat(.{ .phase = .done });
const none_away: [board.decks]bool = @splat(false);
const both_away: [board.decks]bool = @splat(true);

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

/// The machine run a tick at a time from `from` to `to`, the mixer's frame taken as soon
/// as it is asked: whether the outputs were asked open in that time.
fn runTo(m: *Machine, s: *Seen, from: u64, to: u64) bool {
    var asked = false;
    var t = from;
    while (t < to) : (t += config.control.tick_ms) {
        s.now_ms = t;
        for (m.next(.{ .seen = s.* }).slice()) |e| switch (e) {
            .write_mixer => _ = m.next(.mixer_taken),
            .outputs => asked = true,
            else => {},
        };
    }
    return asked;
}

test "the start: the mixer's frame written until taken, the outputs asked at the first tick the decks run silent and the mixer's frame has gone out, running on the driver's word" {
    var m: Machine = .{};
    var s: Seen = .{ .now_ms = 1_000, .erp_open = true, .erp_carried = true };
    const first = m.next(.{ .seen = s });
    try testing.expect(said(first, .starting) and said(first, .erp_answered));
    try testing.expect(has(first, .write_mixer));
    // not taken: asked again at the next tick
    s.now_ms = 1_010;
    try testing.expect(has(m.next(.{ .seen = s }), .write_mixer));
    _ = m.next(.mixer_taken);
    s.now_ms = 1_020;
    s.mixer_gone = true;
    try testing.expect(said(m.next(.{ .seen = s }), .mixer_settled));
    // the decks not yet ready: no outputs, however long
    try testing.expect(!runTo(&m, &s, 1_030, 20_000) and !m.open);
    // ready: asked at once, and again at each tick until the call is made
    s.decks = all_ready;
    s.now_ms = 20_000;
    const asked = m.next(.{ .seen = s });
    try testing.expect(has(asked, .outputs) and said(asked, .streams) and said(asked, .release_asked));
    s.now_ms = 20_010;
    try testing.expect(has(m.next(.{ .seen = s }), .outputs));
    _ = m.next(.outputs_done);
    // the mute not yet open: starting, nothing asked
    s.now_ms = 20_020;
    const waiting = m.next(.{ .seen = s });
    try testing.expect(!has(waiting, .outputs));
    try testing.expectEqual(State.starting, m.state);
    s.mute_open = true;
    s.now_ms = 20_030;
    try testing.expect(said(m.next(.{ .seen = s }), .running));
    try testing.expectEqual(State.running, m.state);
}

test "the screen does not hold the outputs: they are asked with no frame ever shown, and the screen is said waited for once" {
    var m: Machine = .{};
    var s: Seen = .{ .now_ms = 0, .erp_open = true, .erp_carried = true, .mixer_gone = true, .decks = all_ready };
    var asked = false;
    var screen_waits: u32 = 0;
    var t: u64 = 0;
    while (t < 5_000) : (t += config.control.tick_ms) {
        s.now_ms = t;
        for (m.next(.{ .seen = s }).slice()) |e| switch (e) {
            .write_mixer => _ = m.next(.mixer_taken),
            .outputs => asked = true,
            .say => |l| if (l.what == .screen_waiting) {
                screen_waits += 1;
            },
            .fade, .start, .warm, .power_off => {},
        };
    }
    try testing.expect(asked);
    try testing.expectEqual(@as(u32, 1), screen_waits);
}

test "a mixer whose frame never goes out holds the outputs, said once, never passed on a time" {
    var m: Machine = .{};
    var s: Seen = .{ .now_ms = 0, .erp_open = true, .erp_carried = true, .decks = all_ready };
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
    var s: Seen = .{ .now_ms = 0, .erp_open = true, .erp_carried = true, .mixer_gone = true, .decks = all_ready };
    try testing.expect(runTo(&m, &s, 0, 30));
    s.decks[1] = .{ .phase = .trying };
    s.now_ms = 40;
    try testing.expect(!has(m.next(.{ .seen = s }), .outputs));
    s.decks = all_ready;
    s.now_ms = 50;
    try testing.expect(has(m.next(.{ .seen = s }), .outputs));
}

test "a refused call is said once and asked again at each tick" {
    var m: Machine = .{};
    var s: Seen = .{ .now_ms = 0, .erp_open = true, .erp_carried = true, .mixer_gone = true, .decks = all_ready };
    _ = runTo(&m, &s, 0, 30);
    try testing.expect(said(m.next(.outputs_refused), .release_refused));
    try testing.expect(!said(m.next(.outputs_refused), .release_refused));
    s.now_ms = 40;
    try testing.expect(has(m.next(.{ .seen = s }), .outputs));
}

test "the stop with the mute open: every deck told to fade; once each says it is done, both channels off the links, waited for, and then off; no light and no output is asked anything" {
    var m: Machine = .{ .state = .running, .open = true, .mixer_settled = true, .lit = true };
    const asked = m.next(.{ .stop_asked = 10_000 });
    try testing.expect(has(asked, .fade) and said(asked, .stopping));
    try testing.expectEqual(State.stopping, m.state);
    // a second ask changes nothing
    try testing.expectEqual(@as(usize, 0), m.next(.{ .stop_asked = 10_005 }).slice().len);
    var s: Seen = .{ .now_ms = 10_010, .erp_open = true, .mute_open = true, .mixer_here = true, .mixer_gone = true, .channels = @splat(.link), .decks = .{ .{ .phase = .fading }, .{ .phase = .done } } };
    _ = m.next(.{ .seen = s });
    try testing.expectEqual(none_away, m.away);
    s.decks = all_done;
    s.now_ms = 10_120;
    try testing.expect(said(m.next(.{ .seen = s }), .decks_faded));
    try testing.expectEqual(both_away, m.away);
    try testing.expectEqual(State.stopping, m.state);
    // the change asked and not done: waited for, the one channel and the other
    for ([_][board.decks]Channel{ .{ .moving, .moving }, .{ .away, .moving }, .{ .moving, .away } }) |channels| {
        s.channels = channels;
        s.now_ms += config.control.tick_ms;
        try testing.expectEqual(@as(usize, 0), m.next(.{ .seen = s }).slice().len);
    }
    s.channels = @splat(.away);
    const last = m.next(.{ .seen = s });
    try testing.expect(said(last, .channels_away) and said(last, .off));
    try testing.expectEqual(State.off, m.state);
    try testing.expectEqual(both_away, m.away);
}

test "a stop with a mixer that takes no frame: said, and off all the same" {
    var m: Machine = .{ .state = .running, .open = true, .mixer_settled = true };
    _ = m.next(.{ .stop_asked = 0 });
    var s: Seen = .{ .now_ms = 10, .erp_open = true, .mute_open = true, .mixer_here = true, .channels = @splat(.link), .decks = all_done };
    _ = m.next(.{ .seen = s });
    try testing.expectEqual(State.stopping, m.state);
    s.channels = @splat(.unanswered);
    const last = m.next(.{ .seen = s });
    try testing.expect(said(last, .channels_unanswered) and said(last, .off));
}

test "a stop with the mute closed, with no mixer, or before the mixer took a frame, is off once the decks are done; a deck that never ran is not waited for" {
    const seen: Seen = .{ .now_ms = 10, .erp_open = true, .mute_open = true, .mixer_here = true, .channels = @splat(.link), .decks = all_done };
    for ([_]enum { closed, no_mixer, never_taken, never_ran }{ .closed, .no_mixer, .never_taken, .never_ran }) |case| {
        var m: Machine = .{ .state = .running, .open = true, .mixer_settled = case != .never_taken };
        _ = m.next(.{ .stop_asked = 0 });
        var s = seen;
        switch (case) {
            .closed => s.mute_open = false,
            .no_mixer => s.mixer_here = false,
            .never_taken => {},
            .never_ran => {
                s.mute_open = false;
                s.decks = @splat(.{});
            },
        }
        try testing.expect(said(m.next(.{ .seen = s }), .off));
        try testing.expectEqual(none_away, m.away);
    }
}

test "a stop with no erp controller's node to say the mute is closed takes the channels off, as with it open" {
    var m: Machine = .{ .state = .running, .open = true, .mixer_settled = true };
    _ = m.next(.{ .stop_asked = 0 });
    _ = m.next(.{ .seen = .{ .now_ms = 10, .mixer_here = true, .channels = @splat(.link), .decks = all_done } });
    try testing.expectEqual(State.stopping, m.state);
    try testing.expectEqual(both_away, m.away);
}

test "started with the mute open: the mixer's first frame has the channels off the links; no stream begins until they are; they go back once the streams run; only then the lights, and the outputs asked" {
    var m: Machine = .{};
    var s: Seen = .{ .now_ms = 0, .erp_open = true, .erp_carried = true, .mute_open = true, .mixer_here = true, .decks = @splat(.{ .phase = .opened }) };
    const first = m.next(.{ .seen = s });
    try testing.expect(has(first, .warm) and has(first, .write_mixer));
    try testing.expectEqual(both_away, m.away);
    _ = m.next(.mixer_taken);
    // gone out, the change not done: no stream begun
    s.mixer_gone = true;
    s.now_ms = 10;
    try testing.expect(!has(m.next(.{ .seen = s }), .start));
    s.channels = @splat(.away);
    s.now_ms = 100;
    try testing.expect(has(m.next(.{ .seen = s }), .start));
    try testing.expectEqual(both_away, m.away);
    try testing.expect(!m.lit);
    // every deck runs silent: the channels to go back, and nothing with it
    s.decks = all_ready;
    s.now_ms = 120;
    const back = m.next(.{ .seen = s });
    try testing.expect(said(back, .left_back) and said(back, .right_back) and !has(back, .outputs) and !m.lit);
    try testing.expectEqual(none_away, m.away);
    s.channels = @splat(.moving);
    for (0..50) |tick| {
        s.now_ms = 130 + tick * config.control.tick_ms;
        try testing.expect(!has(m.next(.{ .seen = s }), .outputs) and !m.lit);
    }
    s.channels = @splat(.link);
    s.now_ms = 700;
    try testing.expect(has(m.next(.{ .seen = s }), .outputs) and m.lit);
    _ = m.next(.outputs_done);
    try testing.expect(said(m.next(.{ .seen = s }), .running));
}

/// A machine started with the mute open and told its mixer's frame was taken, its channels off.
fn startedWarm(m: *Machine, s: *Seen) void {
    s.* = .{ .now_ms = 0, .erp_open = true, .erp_carried = true, .mute_open = true, .mixer_here = true, .decks = @splat(.{ .phase = .opened }) };
    _ = m.next(.{ .seen = s.* });
    _ = m.next(.mixer_taken);
    s.mixer_gone = true;
    s.channels = @splat(.away);
}

test "started with the mute open and one deck's link with no clock: the other's channel goes back alone and the lights come up; the one goes back whenever its stream runs, the other playing" {
    var m: Machine = .{};
    var s: Seen = undefined;
    startedWarm(&m, &s);
    s.decks = .{ running_silent, .{ .phase = .suspended } };
    s.now_ms = 20;
    const left = m.next(.{ .seen = s });
    try testing.expect(said(left, .left_back) and !said(left, .right_back));
    try testing.expectEqual([_]bool{ false, true }, m.away);
    try testing.expect(!m.lit);
    s.channels = .{ .moving, .away };
    _ = m.next(.{ .seen = s });
    try testing.expect(!m.lit);
    s.channels = .{ .link, .away };
    s.decks[1].phase = .trying;
    try testing.expect(!has(m.next(.{ .seen = s }), .outputs) and m.lit);
    // the left plays before the right's clock is back
    s.decks = .{ .{ .phase = .running, .clocked = true, .playing = true }, running_silent };
    try testing.expect(said(m.next(.{ .seen = s }), .right_back));
    try testing.expectEqual(none_away, m.away);
}

test "started with the mute open and a mixer that takes no frame: the lights come up, and no stream begins until it does" {
    for ([_]bool{ false, true }) |taken| {
        var m: Machine = .{};
        var s: Seen = undefined;
        startedWarm(&m, &s);
        m.mixer_settled = taken;
        s.mixer_gone = false;
        s.channels = @splat(.moving);
        try testing.expect(!has(m.next(.{ .seen = s }), .start) and !m.lit);
        s.channels = @splat(.unanswered);
        try testing.expect(!has(m.next(.{ .seen = s }), .start) and m.lit);
    }
}

test "started with the mute closed: the channels stay on the links, the lights come up at once" {
    var m: Machine = .{};
    const first = m.next(.{ .seen = .{ .now_ms = 0, .erp_open = true, .mixer_here = true } });
    try testing.expect(!has(first, .warm) and m.lit);
    try testing.expectEqual(none_away, m.away);
}

test "started with no word of the mute, it is taken as open; with no mixer the lights are not kept waiting" {
    var m: Machine = .{};
    try testing.expect(has(m.next(.{ .seen = .{ .now_ms = 0, .mixer_here = true } }), .warm) and !m.lit);
    try testing.expectEqual(both_away, m.away);
    _ = m.next(.{ .seen = .{ .now_ms = 10, .mixer_here = false } });
    try testing.expect(m.lit);
}

test "a deck whose fade never says done is said once and waited for: the stop is not passed on a time" {
    var m: Machine = .{ .state = .running, .open = true };
    _ = m.next(.{ .stop_asked = 0 });
    var s: Seen = .{ .now_ms = 0, .erp_open = true, .decks = .{ .{ .phase = .fading }, .{ .phase = .done } } };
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

test "standby: refused while a deck plays; else the supervisor asked for the power-off, once; the state is the stop's to change" {
    var m: Machine = .{ .state = .running, .open = true, .mixer_settled = true };
    var s: Seen = .{ .now_ms = 0, .erp_open = true, .mute_open = true, .mixer_gone = true, .decks = all_ready };
    s.decks[0].playing = true;
    _ = m.next(.{ .seen = s });
    const refused = m.next(.{ .standby_key = 10 });
    try testing.expect(said(refused, .standby_refused) and !has(refused, .power_off));
    s.decks[0].playing = false;
    s.now_ms = 20;
    _ = m.next(.{ .seen = s });
    const asked = m.next(.{ .standby_key = 30 });
    try testing.expect(has(asked, .power_off) and said(asked, .standby_asked));
    try testing.expectEqual(State.running, m.state);
    // pressed again before the supervisor's stop: nothing more
    try testing.expectEqual(@as(usize, 0), m.next(.{ .standby_key = 40 }).slice().len);
    // the supervisor's stop is any stop
    try testing.expect(has(m.next(.{ .stop_asked = 50 }), .fade));
    try testing.expectEqual(State.stopping, m.state);
    try testing.expectEqual(@as(usize, 0), m.next(.{ .standby_key = 60 }).slice().len);
}

test "standby asked while starting, the mute not yet open, is taken as when running" {
    var m: Machine = .{};
    _ = m.next(.{ .seen = .{ .now_ms = 0 } });
    try testing.expect(has(m.next(.{ .standby_key = 10 }), .power_off));
}

test "the streams begun by the owner: no deck told to start before the mixer's frame has gone out; told at each tick while one is opened; not once each has begun" {
    var m: Machine = .{};
    const opened: [board.decks]DeckSeen = @splat(.{ .phase = .opened });
    var s: Seen = .{ .now_ms = 0, .erp_open = true, .erp_carried = true, .decks = opened };
    // the mixer's frame written, not yet gone out: no start
    try testing.expect(!has(m.next(.{ .seen = s }), .start));
    _ = m.next(.mixer_taken);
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
    try testing.expect(has(m.next(.{ .stop_asked = 0 }), .fade));
    // told once: an opened deck seen after it is not told again
    const opened: [board.decks]DeckSeen = @splat(.{ .phase = .opened });
    try testing.expect(!has(m.next(.{ .seen = .{ .now_ms = 10, .decks = opened } }), .fade));
}
