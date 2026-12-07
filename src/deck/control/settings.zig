//! A deck's brake, start and lift settings, the knob that sets them and the overlay that
//! shows them (docs/components/deck/spec/controls.md, "The brake, start and lift settings,
//! and the knob", "The overlay"). One value a deck, which `step` alone changes through the
//! calls here; the deck is given the times in its published surface, the screen the whole
//! value in the controls' `Said`.
//!
//! The knob is absolute. After anything changes what it sets under it (the program's start,
//! SHIFT over and back, the jog's top held and let go, a preset, an unlock, a drive's file)
//! it is not caught: it sets nothing until its reading reaches or passes the value, then
//! follows it (D54, D63). A reading within the knob's dead band of the last change's is not
//! a change: it neither keeps the overlay up nor moves a value.
//!
//! Pure: no I/O, no allocation.
const std = @import("std");
const config = @import("../config.zig");
const targets = @import("../scene/targets.zig");
const overlay_times = @import("../scene/overlay_times.zig");
const preferences = @import("../disk/preferences.zig");

/// What the knob sets now: the brake; with SHIFT held or cooling, the start; with the jog's
/// top held, the lift ramp (D38, D117, D120).
pub const Knob = enum(u8) { brake, start, lift };

/// The time presets: each sets brake and start together (D62; the values, N13).
pub const Preset = enum(u8) {
    immediate,
    turntable,
    power,

    pub fn times(preset: Preset) config.control.BrakePreset {
        const p = config.control.brake_presets;
        return switch (preset) {
            .immediate => p.immediate,
            .turntable => p.turntable,
            .power => p.power,
        };
    }

    /// Whether `settings` holds this preset's brake and start.
    pub fn holds(preset: Preset, settings: Settings) bool {
        const t = preset.times();
        return settings.brake_ms == t.brake_ms and settings.start_ms == t.start_ms;
    }
};

/// What a drive keeps of a deck's settings.
pub const Kept = preferences.Preferences.Deck;

pub const Settings = struct {
    /// The brake's and the start's times: a speed of one lost or gained in that time (D41).
    brake_ms: u16 = 0,
    start_ms: u16 = 0,
    /// The lift ramp: a let-go on a playing deck returns to the tempo at a speed of one in
    /// this time (D117, D118).
    lift_ms: u16 = config.control.lift_default_ms,
    /// Frozen: the knob sets nothing and sends nothing, and of the overlay only the lock's
    /// toggle takes a touch (D61, D63).
    locked: bool = false,
    /// When the overlay last began to show and was last changed.
    overlay: overlay_times.Times = .{},
    /// The knob's reading at its last change, the centre of its dead band; null before it
    /// was read.
    reading: ?u16 = null,
    /// The knob's own place, as the milliseconds it would set on the line of what it sets;
    /// null before it was read.
    knob_ms: ?u16 = null,
    /// Whether the knob has reached the value it sets since that last changed under it.
    /// Not at the start: the knob's place at power-on sets nothing (N1).
    caught: bool = false,
    /// What the knob set when `caught` was last worked out.
    sets: Knob = .brake,

    /// The value the knob sets as `knob`.
    pub fn of(self: Settings, knob: Knob) u16 {
        return switch (knob) {
            .brake => self.brake_ms,
            .start => self.start_ms,
            .lift => self.lift_ms,
        };
    }

    fn set(self: *Settings, knob: Knob, ms: u16) void {
        switch (knob) {
            .brake => self.brake_ms = ms,
            .start => self.start_ms = ms,
            .lift => self.lift_ms = ms,
        }
    }

    /// Whether the knob, moved from `was` to `now` (milliseconds), reached the value it
    /// sets as `knob`: on it, or passed over it. A knob not read before reaches it only on it.
    pub fn reaches(self: Settings, knob: Knob, was: ?u16, now: u16) bool {
        const v = self.of(knob);
        const from = was orelse now;
        return (from <= v and v <= now) or (now <= v and v <= from);
    }

    /// What the knob sets is now `knob`: if that is not what it set, its place is read on
    /// the new value's line, and it is caught only if it stands on the new value.
    pub fn follow(self: *Settings, knob: Knob) void {
        if (knob == self.sets) return;
        self.sets = knob;
        self.knob_ms = if (self.reading) |r| knobMs(r, knob) else null;
        self.uncatch();
    }

    /// The value the knob sets has changed under it: caught only if the knob is on it.
    fn uncatch(self: *Settings) void {
        self.caught = if (self.knob_ms) |at| at == self.of(self.sets) else false;
    }

    /// The knob read at `reading`, at `t_ns`, as a change seen or, when `level`, as where it
    /// stands (a link's first reply, or the first after a gap). Returns whether a value
    /// moved: a hand's change, for the drive and for the deck.
    ///
    /// A reading within the dead band of the last is nothing, a level as well: the first
    /// reply after lost replies finds a knob nobody touched where it was, give or take its
    /// wobble. A change past the band shows the overlay, locked or not (dark when locked,
    /// D63). A level past it is where the knob is, moved while unheard: taken, and shows
    /// nothing.
    pub fn turned(self: *Settings, reading: u16, level: bool, t_ns: u64) bool {
        if (self.reading) |last| {
            if (@max(last, reading) - @min(last, reading) <= config.control.knob_dead_band) return false;
        }
        if (!level) self.overlay = self.overlay.adjust(t_ns);
        self.reading = reading;
        const was = self.knob_ms;
        const at = knobMs(reading, self.sets);
        self.knob_ms = at;
        if (self.locked) return false;
        if (!self.caught) self.caught = self.reaches(self.sets, was, at);
        if (!self.caught or self.of(self.sets) == at) return false;
        self.set(self.sets, at);
        return true;
    }

    /// A touch on the deck's block on the flank, or on the panel while it is whole: the
    /// overlay shown, or kept up.
    pub fn shown(self: *Settings, t_ns: u64) void {
        self.overlay = self.overlay.adjust(t_ns);
    }

    /// A preset chosen: brake and start set together, and the knob catching up to them
    /// (D62). Refused while locked.
    pub fn choose(self: *Settings, preset: Preset) void {
        if (self.locked) return;
        const t = preset.times();
        self.brake_ms = t.brake_ms;
        self.start_ms = t.start_ms;
        self.uncatch();
    }

    /// The lock toggled; unlocked, the knob catches up.
    pub fn toggleLock(self: *Settings) void {
        self.locked = !self.locked;
        if (!self.locked) self.uncatch();
    }

    /// What a drive kept, applied: the knob catches up to it.
    pub fn apply(self: *Settings, from: Kept) void {
        self.brake_ms = from.brake_ms;
        self.start_ms = from.start_ms;
        self.lift_ms = from.lift_ms;
        self.locked = from.locked;
        self.uncatch();
    }

    /// What a drive is to keep.
    pub fn kept(self: Settings) Kept {
        return .{ .brake_ms = self.brake_ms, .start_ms = self.start_ms, .lift_ms = self.lift_ms, .locked = self.locked };
    }
};

/// VINYL SPEED ADJUST's reading as the time it sets as `knob`. A reading within the knob's
/// dead band of a stop is that stop: no time at the 0 stop, the longest at the top. A pot
/// cannot pass its own stop, and one that rests a few readings short of it would never reach
/// a value held at the end of the range, so the knob would never catch it (D54; the dead
/// knob of Colin's unit test, 2026-11-24). Between the two, for the brake and the start a
/// line; for the lift its square, over the same range: a lift is set in tens to hundreds of
/// milliseconds, where a line's dead band is about 45 ms a step and the square's about 13 at
/// 100 ms, and every lift a drive can hold is still reached.
pub fn knobMs(reading: u16, knob: Knob) u16 {
    const zone = config.control.knob_dead_band;
    const top = config.control.vinyl_top;
    const most: u64 = config.control.vinyl_most_ms;
    if (reading <= zone) return 0;
    if (reading >= top - zone) return config.control.vinyl_most_ms;
    const x: u64 = reading - zone;
    const span: u64 = top - 2 * zone;
    return @intCast(switch (knob) {
        .brake, .start => x * most / span,
        .lift => x * x * most / (span * span),
    });
}

comptime {
    std.debug.assert(config.control.vinyl_most_ms <= std.math.maxInt(u16));
    std.debug.assert(config.control.lift_default_ms <= config.control.vinyl_most_ms);
    // a line between the stops' zones
    std.debug.assert(2 * config.control.knob_dead_band < config.control.vinyl_top);
    for (std.enums.values(Preset)) |preset| {
        std.debug.assert(preset.times().brake_ms <= config.control.vinyl_most_ms);
        std.debug.assert(preset.times().start_ms <= config.control.vinyl_most_ms);
    }
}

const testing = std.testing;
const band = config.control.knob_dead_band;

/// The least reading of the knob that sets `ms` or more as the brake: 1,023 readings make
/// 5,000 milliseconds, so not every time has a reading.
fn readingOf(ms: u16) u16 {
    var r: u16 = 0;
    while (knobMs(r, .brake) < ms) r += 1;
    return r;
}

/// The time the knob sets as the brake at the reading for `ms`: what a test holds and
/// expects, so that a reading lands on it.
fn held(ms: u16) u16 {
    return knobMs(readingOf(ms), .brake);
}

test "VINYL SPEED ADJUST is no time within its dead band of 0, the longest within it of its top and past it, rising between: a line for the brake and the start, a square for the lift" {
    const top = config.control.vinyl_top;
    const most: u16 = config.control.vinyl_most_ms;
    for ([_]Knob{ .brake, .start, .lift }) |knob| {
        try testing.expectEqual(@as(u16, 0), knobMs(0, knob));
        try testing.expectEqual(@as(u16, 0), knobMs(band, knob));
        try testing.expectEqual(most, knobMs(top, knob));
        try testing.expectEqual(most, knobMs(top - band, knob));
        try testing.expect(knobMs(top - band - 1, knob) < most);
        try testing.expectEqual(most, knobMs(std.math.maxInt(u16), knob));
        var last: u16 = 0;
        for (0..config.control.vinyl_top + 1) |r| {
            const ms = knobMs(@intCast(r), knob);
            try testing.expect(ms >= last);
            last = ms;
        }
    }
    try testing.expect(knobMs(band + 1, .brake) > 0);
    // the middle reading: half the range as the brake, a quarter as the lift
    try testing.expectEqual(@as(u16, 2_497), knobMs(511, .brake));
    try testing.expectEqual(@as(u16, 1_247), knobMs(511, .lift));
}

test "the lift moves in steps of under 15 ms about its default and under a second's range, where the brake's line moves in about 45" {
    // the least change a hand makes past the dead band, about the default lift
    const r = blk: {
        var at: u16 = 0;
        while (knobMs(at, .lift) < config.control.lift_default_ms) at += 1;
        break :blk at;
    };
    const step_lift = knobMs(r + band + 1, .lift) - knobMs(r, .lift);
    const step_brake = knobMs(r + band + 1, .brake) - knobMs(r, .brake);
    try testing.expect(step_lift < 15);
    try testing.expect(step_brake >= 40);
    // a second of lift is under half the knob's travel
    var second: u16 = 0;
    while (knobMs(second, .lift) < 1_000) second += 1;
    try testing.expect(second < config.control.vinyl_top / 2);
}

test "with JOG MODE the knob's place is read on the lift's line: a knob caught on the brake is not caught on the lift unless it stands on it" {
    var s: Settings = .{ .brake_ms = held(1_000), .lift_ms = 100 };
    _ = s.turned(readingOf(1_000), true, 1);
    try testing.expect(s.caught);
    s.follow(.lift);
    try testing.expectEqual(knobMs(readingOf(1_000), .lift), s.knob_ms.?);
    try testing.expect(!s.caught);
    // turned down past the lift's value on its own line: caught, and it sets the lift there
    var r = readingOf(1_000);
    while (knobMs(r, .lift) > 100) r -= band + 1;
    try testing.expect(s.turned(r, false, 2));
    try testing.expect(s.caught);
    try testing.expectEqual(knobMs(r, .lift), s.lift_ms);
    try testing.expectEqual(held(1_000), s.brake_ms);
}

test "the knob reaches its value on it or passing over it, either way; not read before, only on it" {
    const s: Settings = .{ .brake_ms = 700, .start_ms = 2000, .lift_ms = 100 };
    try testing.expect(s.reaches(.brake, 600, 700));
    try testing.expect(s.reaches(.brake, 600, 800));
    try testing.expect(s.reaches(.brake, 900, 650));
    try testing.expect(!s.reaches(.brake, 600, 690));
    try testing.expect(!s.reaches(.start, 600, 800));
    try testing.expect(s.reaches(.start, 2100, 1990));
    try testing.expect(s.reaches(.lift, 50, 150));
    try testing.expect(s.reaches(.brake, null, 700));
    try testing.expect(!s.reaches(.brake, null, 705));
}

test "at the start the knob's place sets nothing; it catches up to the held value, then follows it" {
    var s: Settings = .{ .brake_ms = held(1_000) };
    // power-on: the knob stands at 2,000 ms, a level; nothing set, nothing shown
    try testing.expect(!s.turned(readingOf(2_000), true, 1));
    try testing.expectEqual(held(1_000), s.brake_ms);
    try testing.expect(!s.caught);
    try testing.expectEqual(@as(u64, 0), s.overlay.shown_ns);
    // turned down, short of the value: shown, nothing set
    try testing.expect(!s.turned(readingOf(1_500), false, 2));
    try testing.expectEqual(held(1_000), s.brake_ms);
    try testing.expect(s.overlay.whole(2 + overlay_times.pop_ns));
    // over the value: caught, and it sets where it stands
    try testing.expect(s.turned(readingOf(500), false, 3));
    try testing.expect(s.caught);
    try testing.expectEqual(held(500), s.brake_ms);
    // and follows it
    try testing.expect(s.turned(readingOf(3_000), false, 4));
    try testing.expectEqual(held(3_000), s.brake_ms);
}

test "a reading within the dead band of the last change is nothing: no value moves and the overlay is not kept up" {
    var s: Settings = .{ .brake_ms = held(1_000) };
    _ = s.turned(readingOf(1_000), true, 1);
    try testing.expect(s.caught);
    try testing.expect(s.turned(readingOf(2_000), false, 10));
    const at = s.overlay;
    const r = readingOf(2_000);
    // a wobble either side, up to the band: nothing
    for ([_]u16{ r + 1, r - 1, r + band, r - band, r }) |wobble| {
        try testing.expect(!s.turned(wobble, false, 20));
        try testing.expectEqual(at, s.overlay);
        try testing.expectEqual(held(2_000), s.brake_ms);
    }
    // past it: a change
    try testing.expect(s.turned(r + band + 1, false, 30));
    try testing.expectEqual(knobMs(r + band + 1, .brake), s.brake_ms);
    // the band is around the last change, not the first: a slow turn moves on
    try testing.expect(s.turned(r + 2 * band + 2, false, 40));
}

test "the first reply after lost replies: a caught knob's level within the band is nothing; past it, taken and shown nothing" {
    var s: Settings = .{ .brake_ms = held(1_000) };
    _ = s.turned(readingOf(1_000), true, 1);
    try testing.expect(s.turned(readingOf(2_000), false, 10));
    const at = s.overlay;
    const r = readingOf(2_000);
    // replies lost; the knob untouched reads within its wobble: no value moves, no hand
    for ([_]u16{ r + band, r - band, r }) |wobble| {
        try testing.expect(!s.turned(wobble, true, 20));
        try testing.expectEqual(held(2_000), s.brake_ms);
        try testing.expectEqual(at, s.overlay);
    }
    // turned while unheard: the value follows the knob, with the overlay as it was
    try testing.expect(s.turned(readingOf(3_000), true, 30));
    try testing.expectEqual(held(3_000), s.brake_ms);
    try testing.expectEqual(at, s.overlay);
}

test "what the knob sets changing under it uncatches it: brake to start, start to lift, and back" {
    var s: Settings = .{ .brake_ms = held(1_000), .start_ms = held(3_000), .lift_ms = held(100) };
    _ = s.turned(readingOf(1_000), true, 1);
    try testing.expect(s.caught);
    // SHIFT held: the start, which the knob is not on
    s.follow(.start);
    try testing.expect(!s.caught);
    try testing.expect(!s.turned(readingOf(2_000), false, 2));
    try testing.expectEqual(held(3_000), s.start_ms);
    try testing.expectEqual(held(1_000), s.brake_ms);
    try testing.expect(s.turned(readingOf(3_500), false, 3));
    try testing.expectEqual(held(3_500), s.start_ms);
    // the jog's top held: the lift, caught when reached
    s.follow(.lift);
    try testing.expect(!s.caught);
    try testing.expect(s.turned(readingOf(0), false, 4));
    try testing.expectEqual(held(0), s.lift_ms);
    try testing.expectEqual(held(3_500), s.start_ms);
    // back to the brake: caught only on it
    s.follow(.brake);
    try testing.expect(!s.caught);
    // the same target again changes nothing
    s.caught = true;
    s.follow(.brake);
    try testing.expect(s.caught);
}

test "a preset sets brake and start, and the knob catches up to it; once caught a turn still sets that time" {
    var s: Settings = .{ .brake_ms = held(1_000) };
    _ = s.turned(readingOf(1_000), true, 1);
    s.choose(.power);
    try testing.expect(Preset.power.holds(s));
    try testing.expect(!s.caught);
    try testing.expect(!s.turned(readingOf(2_000), false, 2));
    try testing.expect(s.turned(readingOf(4_500), false, 3));
    try testing.expectEqual(held(4_500), s.brake_ms);
    try testing.expect(!Preset.power.holds(s));
}

test "locked, the knob sets nothing but still shows the overlay; unlocked, it catches up" {
    var s: Settings = .{ .brake_ms = held(1_000) };
    _ = s.turned(readingOf(1_000), true, 1);
    s.toggleLock();
    try testing.expect(!s.turned(readingOf(3_000), false, 5));
    try testing.expectEqual(held(1_000), s.brake_ms);
    try testing.expect(s.overlay.whole(5 + overlay_times.pop_ns));
    s.choose(.turntable);
    try testing.expectEqual(held(1_000), s.brake_ms);
    s.toggleLock();
    try testing.expect(!s.caught);
    try testing.expect(s.turned(readingOf(500), false, 6));
    try testing.expectEqual(held(500), s.brake_ms);
}

test "a drive's settings applied: each time and the lock, and the knob catching up; and kept as they are" {
    var s: Settings = .{};
    _ = s.turned(readingOf(1_000), true, 1);
    s.apply(.{ .brake_ms = 700, .start_ms = 2_000, .lift_ms = 300, .locked = false });
    try testing.expectEqual(Kept{ .brake_ms = 700, .start_ms = 2_000, .lift_ms = 300, .locked = false }, s.kept());
    try testing.expect(!s.caught);
    try testing.expect(s.turned(readingOf(500), false, 2));
    try testing.expectEqual(held(500), s.brake_ms);
}

test "the overlay pops out at a change and hides 1.5 s after the last" {
    var s: Settings = .{};
    _ = s.turned(0, true, 1);
    const t0: u64 = 10 * std.time.ns_per_s;
    _ = s.turned(500, false, t0);
    try testing.expect(s.overlay.whole(t0 + overlay_times.pop_ns));
    // a second change keeps it up from then
    _ = s.turned(700, false, t0 + std.time.ns_per_s);
    try testing.expect(s.overlay.whole(t0 + std.time.ns_per_s + overlay_times.hide_ns));
    try testing.expectEqual(@as(u64, 0), s.overlay.grown(t0 + std.time.ns_per_s + overlay_times.hide_ns + overlay_times.pop_ns));
}

test "a value held at either end of the range is caught at its stop within the dead band, brake, start and lift: a pot cannot pass its own stop" {
    const top = config.control.vinyl_top;
    const most: u16 = config.control.vinyl_most_ms;
    for ([_]Knob{ .brake, .start, .lift }) |knob| {
        // 0 held, the knob resting a few readings above its 0 stop at power-on: caught
        var low: Settings = .{ .brake_ms = 0, .start_ms = 0, .lift_ms = 0 };
        low.sets = knob;
        try testing.expect(!low.turned(band / 2, true, 1));
        try testing.expect(low.caught);
        // and from the middle, turned down to its stop, never reading 0: caught, the value
        // left at 0, and followed once the knob comes back up
        low = .{ .brake_ms = 0, .start_ms = 0, .lift_ms = 0 };
        low.follow(knob);
        _ = low.turned(500, true, 1);
        try testing.expect(!low.caught);
        try testing.expect(!low.turned(band, false, 2));
        try testing.expect(low.caught);
        try testing.expectEqual(@as(u16, 0), low.of(knob));
        try testing.expect(low.turned(100, false, 3));
        try testing.expectEqual(knobMs(100, knob), low.of(knob));
        // the longest held, the knob resting a few readings short of its top: caught
        var high: Settings = .{ .brake_ms = most, .start_ms = most, .lift_ms = most };
        high.follow(knob);
        _ = high.turned(500, true, 1);
        try testing.expect(!high.caught);
        try testing.expect(!high.turned(top - band, false, 2));
        try testing.expect(high.caught);
        try testing.expectEqual(most, high.of(knob));
        high = .{ .brake_ms = most, .start_ms = most, .lift_ms = most };
        high.sets = knob;
        try testing.expect(!high.turned(top - band / 2, true, 1));
        try testing.expect(high.caught);
    }
}
