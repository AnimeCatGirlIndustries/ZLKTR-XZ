//! A deck's controls as the controls thread holds them (spec/controls.md, "The controls
//! thread's state"): SHIFT and JOG MODE held and their cool-downs, the brake, start and lift
//! with the knob that sets them, the overlay's times, and the TEMPO slider's reading. What
//! the deck is given of it, with the machine's QUANTIZE, is one published
//! `engine.command.Surface`, levels it reads once a turn (spec/deck.md, "The surface"). `step`
//! alone changes it; this file says what it is and answers what it says.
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
    // a time a deck is given fits the surface's field: the longest a row of core's keeps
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
    /// The TEMPO slider's reading as the tempo it asks, and its readings counted; null
    /// before it was read.
    slider: ?command.Slider = null,
    /// LOOP IN and LOOP OUT down: the deck moves that end of a loop with the jog while it is.
    loop_in: bool = false,
    loop_out: bool = false,
    /// SLIP, turned over by its key: off at a start, kept nowhere.
    slip: bool = false,

    /// Whether SHIFT is down now: what the deck is given, and what TEMPO RESET carries
    /// The cool-down is not down.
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
        if (!level) if (last) |s| if (s.ppm == ppm) return false;
        self.slider = .{ .ppm = ppm, .readings = if (last) |s| s.readings +% 1 else 1 };
        return true;
    }

    /// The loop's end the deck's jog moves: IN's while LOOP IN is down, else OUT's.
    pub fn adjust(self: Deck) command.Adjust {
        if (self.loop_in) return .in;
        if (self.loop_out) return .out;
        return .none;
    }

    /// What the deck is given: its own levels, and `quantize`, the machine's QUANTIZE, which
    /// is one for every deck.
    pub fn published(self: Deck, quantize: bool) command.Surface {
        const t = self.vinyl.times;
        return .{
            .shift = self.down(),
            .brake_ms = @intCast(t.brake_ms),
            .start_ms = @intCast(t.start_ms),
            .lift_ms = @intCast(t.lift_ms),
            .adjust = self.adjust(),
            .slider = self.slider,
            .quantize = quantize,
            .slip = self.slip,
        };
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
    try testing.expect(d.published(false).shift);
    d.shift = d.shift.next(false, at(2_000), cool_down_ns);
    try testing.expect(d.shift.holding(at(2_000)));
    try testing.expect(!d.down());
    try testing.expect(!d.published(false).shift);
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

test "the slider is given the deck when it asks another tempo, or as a level, each reading counted" {
    var d: Deck = .{};
    try testing.expect(d.slide(0, true));
    try testing.expectEqual(command.Slider{ .ppm = 0, .readings = 1 }, d.slider.?);
    // the same tempo again, a change: nothing
    try testing.expect(!d.slide(0, false));
    try testing.expectEqual(@as(u32, 1), d.slider.?.readings);
    // as a level: where it stands, given again
    try testing.expect(d.slide(0, true));
    try testing.expect(d.slide(-12, false));
    try testing.expectEqual(command.Slider{ .ppm = -12, .readings = 3 }, d.published(false).slider.?);
}

test "the deck is given SHIFT down, its three times and the slider, its SLIP, and the machine's QUANTIZE as it is" {
    const d: Deck = .{ .shift = .down, .vinyl = .{ .times = .{ .brake_ms = 700, .start_ms = 2_000, .lift_ms = 250 } }, .slider = .{ .ppm = 5, .readings = 9 } };
    try testing.expectEqual(command.Surface{ .shift = true, .brake_ms = 700, .start_ms = 2_000, .lift_ms = 250, .slider = .{ .ppm = 5, .readings = 9 } }, d.published(false));
    try testing.expectEqual(command.Surface{ .shift = true, .brake_ms = 700, .start_ms = 2_000, .lift_ms = 250, .slider = .{ .ppm = 5, .readings = 9 }, .quantize = true }, d.published(true));
    var slipping = d;
    slipping.slip = true;
    try testing.expectEqual(command.Surface{ .shift = true, .brake_ms = 700, .start_ms = 2_000, .lift_ms = 250, .slider = .{ .ppm = 5, .readings = 9 }, .slip = true }, slipping.published(false));
}
