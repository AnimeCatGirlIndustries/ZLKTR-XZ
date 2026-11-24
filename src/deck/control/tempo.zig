//! A deck's tempo as the controller holds it: parts a million of the track's own speed, 0
//! as recorded, which is what a deck is sent (`engine.Command.tempo`). It is the TEMPO
//! slider's share and the jog's: CDJ mode's turns adjust the tempo, and TEMPO RESET clears
//! what they added (Colin, 2026-11-24: "it should cleanly fit into the current abstractions
//! and simply adjust the tempo. tempo reset then clears it. that's it.").
//!
//! Within the hold of the slider's centre the tempo is exactly 0, so the deck's step is
//! exactly the track's and its block copies frames where it would otherwise filter them.
//! Either side it runs in a straight line from the hold's edge to the range at the
//! slider's stop, and is held there past it. Towards the top is slower, as xzii had it;
//! which way the stock unit takes for faster was never confirmed, and is one sign here.
//!
//! Pure, and in whole numbers: no I/O, no allocation, and the same tempo for the same
//! reading on any machine.
const std = @import("std");
const board = @import("board");
const config = @import("../config.zig");

const sliders = config.control.sliders;
const hold: i32 = config.control.tempo_hold;
const range: i32 = config.control.tempo_range_ppm;

comptime {
    std.debug.assert(sliders.len == board.decks);
    // what a slider can ask is inside what a deck holds any tempo to
    std.debug.assert(range <= config.deck.tempo_limit_ppm);
    // each slider has room either side of its hold: the lines below divide by it
    for (sliders) |s| std.debug.assert(@as(i32, s.bottom) < @as(i32, s.centre) - hold and @as(i32, s.centre) + hold < @as(i32, s.top));
}

const limit: i64 = config.deck.tempo_limit_ppm;
const a_turn: i64 = config.control.cdj_ppm_a_turn;
const counts_a_turn: i64 = config.deck.jog.counts_a_turn;

/// A deck's tempo, as the controls hold it: the one value the deck is sent, and which
/// control may write it (docs/components/deck/notes/jog-modes.md, "The tempo, its lock and
/// TEMPO RESET"). Unlocked, the slider writes it, once it has caught it; locked, the slider
/// moves nothing. CDJ's top writes it either way, and a hand on it locks it, in CDJ mode
/// only (LQ1).
pub const Tempo = struct {
    /// What the deck was last given, in parts a million; null until anything has given one.
    value: ?i32 = null,
    /// The slider inactive (Colin: "the slider would be inactive until disabled").
    locked: bool = false,
    /// What the slider asks where it stands; null until it has been read.
    slider: ?i32 = null,
    /// Whether the slider has reached the value since a reset or an unlock left it
    /// elsewhere: until it has, it moves nothing, as the brake knob's (Colin, LQ2 and LQ4 of
    /// jog-modes.md, 2026-11-24). A load leaves the tempo and its lock as they are (LQ3).
    caught: bool = true,
    /// CDJ's turn: the value when the hand took the top, and the counts turned since,
    /// clockwise faster, held to what takes the value to the limit either way.
    base: i32 = 0,
    turned: i32 = 0,

    /// The slider read at `asked`.
    pub fn slide(self: *Tempo, asked: i32) void {
        const was = self.slider;
        self.slider = asked;
        if (self.locked) return;
        if (!self.caught) self.caught = reaches(was, asked, self.value orelse 0);
        if (self.caught) self.value = asked;
    }

    /// A hand on CDJ's top: the lock on, and the turn counted from the value as it is.
    pub fn take(self: *Tempo) void {
        self.locked = true;
        self.base = self.value orelse 0;
        self.turned = 0;
    }

    /// CDJ's top turned `by` counts: the counts summed into the tempo at once (Colin:
    /// "cumulative, in that it gets progressively faster or slower").
    pub fn turn(self: *Tempo, by: i32) void {
        const base: i64 = self.base;
        const lo: i64 = @divTrunc((-limit - base) * counts_a_turn, a_turn);
        const hi: i64 = @divTrunc((limit - base) * counts_a_turn, a_turn);
        self.turned = @intCast(std.math.clamp(@as(i64, self.turned) + by, lo, hi));
        self.value = @intCast(std.math.clamp(base + @divTrunc(@as(i64, self.turned) * a_turn, counts_a_turn), -limit, limit));
    }

    /// TEMPO RESET pressed (Colin: "the tempo reset is just the tempo lock toggle, normally
    /// tempo reset sets to zero, shift + reset locks tempo, one click disables"). Locked: the
    /// lock off, the slider catching up to the value. Else with SHIFT held: the lock on.
    /// Else: the tempo 0, the slider catching up to it.
    pub fn reset(self: *Tempo, shift_held: bool) void {
        if (self.locked) {
            self.locked = false;
        } else if (shift_held) {
            self.locked = true;
            return;
        } else {
            self.value = 0;
        }
        self.caught = if (self.slider) |at| at == (self.value orelse 0) else false;
    }
};

/// Whether the slider, moved from `was` to `now`, reached `v`: on it, or passed over it.
fn reaches(was: ?i32, now: i32, v: i32) bool {
    const from = was orelse now;
    return (from <= v and v <= now) or (now <= v and v <= from);
}

/// The tempo deck `deck`'s slider asks for at `reading`, in parts a million.
pub fn of(deck: board.Deck, reading: u16) i32 {
    const s = sliders[@backingInt(deck)];
    const at: i32 = reading;
    const above = @as(i32, s.centre) + hold;
    const below = @as(i32, s.centre) - hold;
    if (at > above) return -part(at - above, @as(i32, s.top) - above);
    if (at < below) return part(below - at, below - @as(i32, s.bottom));
    return 0;
}

/// `along` of `whole` of the range, held to the whole of it.
fn part(along: i32, whole: i32) i32 {
    return @intCast(@divTrunc(@as(i64, range) * @min(along, whole), whole));
}

const testing = std.testing;

test "within the hold of a slider's centre the tempo is exactly 0: the track's own speed" {
    // the left slider rests at 8,130; the hold is 96 readings either side
    for ([_]u16{ 8130, 8131, 8129, 8130 + 96, 8130 - 96, 8062, 8199 }) |reading| try testing.expectEqual(@as(i32, 0), of(.left, reading));
    // the right slider's centre is its own: 7,678
    for ([_]u16{ 7678, 7678 + 96, 7678 - 96, 7644, 7711 }) |reading| try testing.expectEqual(@as(i32, 0), of(.right, reading));
}

test "one reading past the hold is the first step of the line, not a jump" {
    // the left slider: 8,128 readings from the hold's edge to its top stop, 8,017 to its
    // bottom: one reading is a tenth over that many, about 12 parts a million
    try testing.expectEqual(@as(i32, -12), of(.left, 8130 + 97));
    try testing.expectEqual(@as(i32, 12), of(.left, 8130 - 97));
}

test "towards the top a slider slows its deck and towards the bottom it speeds it, a tenth at either stop" {
    try testing.expectEqual(@as(i32, -100_000), of(.left, 16354));
    try testing.expectEqual(@as(i32, 100_000), of(.left, 17));
    try testing.expectEqual(@as(i32, -100_000), of(.right, 16337));
    try testing.expectEqual(@as(i32, 100_000), of(.right, 15));
    // halfway from the hold's edge to the left slider's top stop: half the range
    try testing.expectEqual(@as(i32, -50_000), of(.left, 8226 + 4064));
}

test "past a stop the tempo is held at the range: no reading a link can give asks for more" {
    try testing.expectEqual(@as(i32, -100_000), of(.left, 16383));
    try testing.expectEqual(@as(i32, -100_000), of(.left, std.math.maxInt(u16)));
    try testing.expectEqual(@as(i32, 100_000), of(.left, 0));
    try testing.expectEqual(@as(i32, 100_000), of(.right, 0));
    for (std.enums.values(board.Deck)) |deck| {
        var reading: u32 = 0;
        while (reading <= std.math.maxInt(u16)) : (reading += 1) {
            const tempo = of(deck, @intCast(reading));
            try testing.expect(tempo >= -100_000 and tempo <= 100_000);
        }
    }
}

test "a slider moved up never speeds its deck: the tempo falls, or stays, with every reading" {
    for (std.enums.values(board.Deck)) |deck| {
        var before = of(deck, 0);
        var reading: u32 = 1;
        while (reading <= std.math.maxInt(u16)) : (reading += 1) {
            const tempo = of(deck, @intCast(reading));
            try testing.expect(tempo <= before);
            before = tempo;
        }
    }
}

test "each slider is read by its own centre: one reading is not one tempo on both decks" {
    // 8,130 is the left slider at rest; the right's rest is 7,678, so there it is 356
    // readings past the hold's edge of the 8,563 to its top stop
    try testing.expectEqual(@as(i32, 0), of(.left, 8130));
    try testing.expectEqual(@as(i32, -4157), of(.right, 8130));
}

test "unlocked, the slider writes the tempo; locked, it moves nothing" {
    var t: Tempo = .{};
    try testing.expectEqual(@as(?i32, null), t.value);
    t.slide(-12);
    try testing.expectEqual(@as(?i32, -12), t.value);
    t.reset(true);
    try testing.expect(t.locked);
    t.slide(50_000);
    try testing.expectEqual(@as(?i32, -12), t.value);
}

test "CDJ's top: a hand on it locks the tempo, its counts go into the tempo at once, summed, held to the limit; turning back is felt at once" {
    var t: Tempo = .{};
    t.slide(20_000);
    t.take();
    try testing.expect(t.locked);
    t.turn(config.deck.jog.counts_a_turn / 10);
    try testing.expectEqual(@as(?i32, 20_000 + config.control.cdj_ppm_a_turn / 10), t.value);
    t.turn(config.deck.jog.counts_a_turn / 10);
    try testing.expectEqual(@as(?i32, 20_000 + config.control.cdj_ppm_a_turn / 5), t.value);
    // the slider, locked out
    t.slide(-90_000);
    try testing.expectEqual(@as(?i32, 20_000 + config.control.cdj_ppm_a_turn / 5), t.value);
    // turned on and on: the limit, and the first tenth of a turn back is a tenth's tempo less
    t.turn(1_000_000_000);
    try testing.expectEqual(@as(?i32, config.deck.tempo_limit_ppm), t.value);
    t.turn(-config.deck.jog.counts_a_turn / 10);
    try testing.expectEqual(@as(?i32, config.deck.tempo_limit_ppm - config.control.cdj_ppm_a_turn / 10), t.value);
    // a second touch counts from where the tempo is
    t.take();
    t.turn(-config.deck.jog.counts_a_turn / 10);
    try testing.expectEqual(@as(?i32, config.deck.tempo_limit_ppm - config.control.cdj_ppm_a_turn / 5), t.value);
}

test "TEMPO RESET: unlocked it sets 0 and the slider catches up from there; SHIFT and it locks; locked, one press unlocks and the slider catches up to the value" {
    var t: Tempo = .{};
    t.slide(30_000);
    t.reset(false);
    try testing.expectEqual(@as(?i32, 0), t.value);
    try testing.expect(!t.caught);
    // the slider moved on its side of 0: nothing; across 0: it writes the tempo again
    t.slide(20_000);
    try testing.expectEqual(@as(?i32, 0), t.value);
    t.slide(-5_000);
    try testing.expectEqual(@as(?i32, -5_000), t.value);
    // SHIFT and TEMPO RESET: locked, the value kept
    t.reset(true);
    try testing.expect(t.locked);
    try testing.expectEqual(@as(?i32, -5_000), t.value);
    t.slide(40_000);
    // TEMPO RESET while locked, with SHIFT or without: unlocked, the value kept, the slider
    // at 40,000 catching up to -5,000
    t.reset(true);
    try testing.expect(!t.locked);
    try testing.expectEqual(@as(?i32, -5_000), t.value);
    t.slide(30_000);
    try testing.expectEqual(@as(?i32, -5_000), t.value);
    t.slide(-6_000);
    try testing.expectEqual(@as(?i32, -6_000), t.value);
}
