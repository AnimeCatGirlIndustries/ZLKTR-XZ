//! A deck's controls as the controls thread holds them (spec/controls.md, "The controls
//! thread's state"): SHIFT and JOG MODE held and their cool-downs, the brake, start and lift
//! with the knob that sets them, the overlay's times, and the TEMPO slider's reading. A deck
//! is sent each change of it as an event (spec/deck.md, "What a deck is sent"); none of it
//! is the deck's state. `step` alone changes it; this file says what it is and answers what
//! it says.
//!
//! What the controls mean is zlktr-core's `control` (its docs/spec/control.md): a key held
//! with its cool-down, the vinyl times with the knob's catch-up, the lock and the presets,
//! and a slider's reading as a tempo. The XDJ-XZ's numbers are given it from here, out of
//! `config.control`. JOG MODE (the button printed "VINYL") held turns the brake knob to the
//! lift.
const std = @import("std");
const core = @import("zlktr_core");
const board = @import("board");
const config = @import("config");
const command = @import("../engine/command.zig");
const overlay_times = @import("../screen.zig").scene.overlay_times;

const control = core.control;
const MonoNs = core.units.MonoNs;
const Hold = control.Hold;
const Vinyl = control.Vinyl;
const Knob = control.vinyl.Knob;

/// VINYL SPEED ADJUST as core's catch-up reads it: its top, its dead band, the longest time at
/// its top.
pub const knob_line: control.catchup.Line = .{
    .top = config.control.vinyl_top,
    .band = config.control.knob_dead_band,
    .most = config.control.vinyl_most_ms,
};

/// SHIFT's and JOG MODE's cool-down, as core's `Hold` takes it.
pub const cool_down_ns: u64 = config.control.shift_cool_down_ms * std.time.ns_per_ms;

/// The TEMPO sliders' line, as core's `tempo.ppm` takes it with a slider's calibration
/// (`config.control.sliders`).
pub const tempo_line: control.tempo.Line = .{
    .hold = config.control.tempo_hold,
    .range_ppm = config.control.tempo_range_ppm,
};

comptime {
    // a slider a deck, by the deck's number
    std.debug.assert(config.control.sliders.len == board.decks);
    // what a slider can ask is inside what a deck holds any tempo to
    std.debug.assert(config.control.tempo_range_ppm <= config.deck.tempo_limit_ppm);
    // each slider has room either side of its hold
    const hold: i32 = config.control.tempo_hold;
    for (config.control.sliders) |s| std.debug.assert(@as(i32, s.bottom) < @as(i32, s.centre) - hold and @as(i32, s.centre) + hold < @as(i32, s.top));
    // a time a deck is sent fits its event: the longest a row of core's keeps
    for (std.enums.values(Knob)) |k| std.debug.assert(control.vinyl.most(k) <= std.math.maxInt(u16));
}

/// One deck's controls.
pub const Deck = struct {
    shift: Hold = .up,
    /// JOG MODE, the button printed "VINYL": held, the brake knob sets the lift.
    jog_mode: Hold = .up,
    /// The brake, start and lift, the lock, and the knob's catch-up.
    vinyl: Vinyl = .{},
    /// When the deck's overlay last began to show and was last adjusted: the screen's.
    overlay: overlay_times.Times = .{},
    /// The TEMPO slider's reading as the tempo it asks, parts a million; null before it
    /// was read. Kept to send the deck a reading only when it asks another tempo.
    slider: ?i32 = null,
    /// LOOP IN and LOOP OUT down: the deck moves that end of a loop with the jog while it is.
    loop_in: bool = false,
    loop_out: bool = false,

    /// Whether SHIFT is down now: what the deck is sent. The cool-down is not down.
    pub fn down(self: Deck) bool {
        return self.shift == .down;
    }

    /// What VINYL SPEED ADJUST, the brake knob, sets at `now`: with JOG MODE held or
    /// cooling the lift; with SHIFT held or cooling the start; else the brake.
    pub fn knob(self: Deck, now: MonoNs) Knob {
        if (self.jog_mode.holding(now)) return .lift;
        if (self.shift.holding(now)) return .start;
        return .brake;
    }

    /// What the knob sets at `now`, told the vinyl: a key pressed or let go, or a cool-down
    /// ended.
    pub fn follow(self: *Deck, now: MonoNs) void {
        self.vinyl.follow(knob_line, self.knob(now));
    }

    /// The knob read at `reading`, at `t_ns`, as a change seen or, when `level`, as where it
    /// stands. Whether a value moved: a hand's change, for the drive and for the deck. A
    /// change past the knob's dead band shows the overlay, locked or not.
    pub fn turned(self: *Deck, reading: u16, level: bool, t_ns: u64) bool {
        const t = self.vinyl.turned(knob_line, reading, level, self.knob(.from(t_ns)));
        if (t.seen) self.shown(t_ns);
        return t.moved;
    }

    /// A touch on the deck's block on the flank, or on the panel while it is whole, or a
    /// turn of the knob: the overlay shown, or kept up.
    pub fn shown(self: *Deck, t_ns: u64) void {
        self.overlay = self.overlay.adjust(t_ns);
    }

    /// The slider read as asking `ppm`; a level is where it stands. Whether the deck is to
    /// be given it: when it asks another tempo, or as a level (a link's first reply, or the
    /// first after a gap). A slider's readings wander at rest, and most of that is the same
    /// tempo, which the deck has.
    pub fn slide(self: *Deck, ppm: i32, level: bool) bool {
        const last = self.slider;
        if (!level) if (last) |s| if (s == ppm) return false;
        self.slider = ppm;
        return true;
    }

    /// The loop's end the deck's jog moves: IN's while LOOP IN is down, else OUT's.
    pub fn adjust(self: Deck) command.Adjust {
        if (self.loop_in) return .in;
        if (self.loop_out) return .out;
        return .none;
    }
};

const testing = std.testing;
const ms = std.time.ns_per_ms;

fn at(t_ms: u64) MonoNs {
    return .from(t_ms * ms);
}

test "to the deck SHIFT is down while held and up at once when let go: its cool-down is the knob's alone" {
    var d: Deck = .{};
    d.shift = d.shift.next(true, at(1_000), cool_down_ns);
    try testing.expect(d.down());
    d.shift = d.shift.next(false, at(2_000), cool_down_ns);
    try testing.expect(d.shift.holding(at(2_000)));
    try testing.expect(!d.down());
}

test "the brake knob sets the brake; with SHIFT held or cooling the start; with JOG MODE held or cooling the lift" {
    const cool = config.control.shift_cool_down_ms;
    var d: Deck = .{};
    try testing.expectEqual(Knob.brake, d.knob(at(0)));
    d.shift = .down;
    try testing.expectEqual(Knob.start, d.knob(at(0)));
    d.shift = .{ .cooling = at(500) };
    try testing.expectEqual(Knob.start, d.knob(at(499)));
    try testing.expectEqual(Knob.brake, d.knob(at(500)));
    d.jog_mode = .down;
    try testing.expectEqual(Knob.lift, d.knob(at(0)));
    d.jog_mode = d.jog_mode.next(false, at(1_000), cool_down_ns);
    try testing.expectEqual(Knob.lift, d.knob(at(1_000 + cool - 1)));
    try testing.expectEqual(Knob.brake, d.knob(at(1_000 + cool)));
}

test "the overlay pops out at a turn past the knob's dead band, not at a level, and hides 1.5 s after the last" {
    var d: Deck = .{};
    _ = d.turned(0, true, 1);
    try testing.expectEqual(overlay_times.Times{}, d.overlay);
    const t0: u64 = 10 * std.time.ns_per_s;
    _ = d.turned(500, false, t0);
    try testing.expect(d.overlay.whole(t0 + overlay_times.pop_ns));
    // a wobble within the band keeps nothing up
    _ = d.turned(500 + config.control.knob_dead_band, false, t0 + 100 * ms);
    try testing.expectEqual(t0, d.overlay.adjusted_ns);
    // a second change keeps it up from then
    _ = d.turned(700, false, t0 + std.time.ns_per_s);
    try testing.expect(d.overlay.whole(t0 + std.time.ns_per_s + overlay_times.hide_ns));
    try testing.expectEqual(@as(u64, 0), d.overlay.grown(t0 + std.time.ns_per_s + overlay_times.hide_ns + overlay_times.pop_ns));
}

test "the slider is sent the deck when it asks another tempo, or as a level" {
    var d: Deck = .{};
    try testing.expect(d.slide(0, true));
    try testing.expectEqual(@as(?i32, 0), d.slider);
    // the same tempo again, a change: nothing
    try testing.expect(!d.slide(0, false));
    // as a level: where it stands, sent again
    try testing.expect(d.slide(0, true));
    try testing.expect(d.slide(-12, false));
    try testing.expectEqual(@as(?i32, -12), d.slider);
}
