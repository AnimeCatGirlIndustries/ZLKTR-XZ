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

comptime {
    // a slider a deck, by the deck's number
    std.debug.assert(config.control.sliders.len == board.decks);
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
    /// Where the TEMPO slider stood when its deck was last sent it, parts a million of its
    /// travel; null before it was read. Kept to send the deck a reading only when the
    /// slider stands elsewhere.
    slider: ?i32 = null,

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
    /// be given it: when it stands elsewhere, or as a level (a link's first reply, or the
    /// first after a gap). A slider's readings wander at rest, and most of that is the same
    /// place, which the deck has.
    pub fn slide(self: *Deck, place: i32, level: bool) bool {
        const last = self.slider;
        if (!level) if (last) |s| if (s == place) return false;
        self.slider = place;
        return true;
    }
};

const testing = std.testing;

test "JOG MODE's lift is the knob's before SHIFT's start, with both held or cooling" {
    var d: Deck = .{ .jog_mode = .down, .shift = .down };
    try testing.expectEqual(Knob.lift, d.knob(.from(0)));
    d.jog_mode = .{ .cooling = .from(500) };
    try testing.expectEqual(Knob.lift, d.knob(.from(499)));
    try testing.expectEqual(Knob.start, d.knob(.from(500)));
}
