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

/// The most counts the jog's share holds either way: what takes it to the deck's limit
/// alone, so turning back from any point is felt at once.
const most_turned: i32 = @intCast(@divTrunc(limit * counts_a_turn, a_turn));

/// A deck's tempo: the slider's share and the jog's.
pub const Tempo = struct {
    /// What the slider last asked, in parts a million; null until it has been read.
    slider: ?i32 = null,
    /// The counts CDJ mode's turns have added since TEMPO RESET, clockwise faster.
    turned: i32 = 0,

    /// What the deck is sent: the two shares, held to what a deck holds any tempo to. Null
    /// while neither has given anything.
    pub fn level(self: Tempo) ?i32 {
        if (self.slider == null and self.turned == 0) return null;
        const jog = @divTrunc(@as(i64, self.turned) * a_turn, counts_a_turn);
        return @intCast(std.math.clamp(@as(i64, self.slider orelse 0) + jog, -limit, limit));
    }

    /// The tempo with `by` more counts turned in CDJ mode.
    pub fn turn(self: Tempo, by: i32) Tempo {
        var next = self;
        next.turned = std.math.clamp(self.turned + by, -most_turned, most_turned);
        return next;
    }
};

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

test "a deck's tempo is the slider's share and the jog's, held to the deck's limit; nothing before either has given one" {
    var t: Tempo = .{};
    try testing.expectEqual(@as(?i32, null), t.level());
    t.slider = -12;
    try testing.expectEqual(@as(?i32, -12), t.level());
    // a whole turn clockwise adds what a turn adds; back again takes it away
    t = t.turn(config.deck.jog.counts_a_turn);
    try testing.expectEqual(@as(?i32, -12 + config.control.cdj_ppm_a_turn), t.level());
    t = t.turn(-config.deck.jog.counts_a_turn);
    try testing.expectEqual(@as(?i32, -12), t.level());
    // turned on and on, the jog's share stops at the limit, and the first turn back is felt
    t = t.turn(1_000_000_000);
    try testing.expectEqual(@as(?i32, -12 + config.deck.tempo_limit_ppm), t.level());
    const top = t.level().?;
    t = t.turn(-config.deck.jog.counts_a_turn);
    try testing.expectEqual(@as(?i32, top - config.control.cdj_ppm_a_turn), t.level());
    // and the two together are held to the limit
    t = (Tempo{ .slider = 100_000 }).turn(1_000_000_000);
    try testing.expectEqual(@as(?i32, config.deck.tempo_limit_ppm), t.level());
    // the jog alone, before the slider is read
    try testing.expectEqual(@as(?i32, config.control.cdj_ppm_a_turn), (Tempo{}).turn(config.deck.jog.counts_a_turn).level());
}
