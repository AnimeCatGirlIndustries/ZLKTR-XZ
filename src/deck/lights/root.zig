//! The lights: one value that holds what each light the program sets is to show, and says
//! what each carrier of such a light is sent. The controls thread owns the value and is its one
//! writer: it hands in each deck's view as it sees it, and writes what the value says into
//! the frames it sends.
//!
//!   the rule        Core's (`core.deck.lights`): a deck's lights from its view, its hot cues
//!                   and a clock; the blinks' times are the configuration's
//!   jog             a jog's lights as its frame's header carries them, and its deck's SLIP
//!   the mixer       its buttons' level, a field of its frame
//!   deck_block      a deck's light block in the erp controller's state: its layout, a
//!                   colour's counts, and the block a deck's lights make
//!   Erp             the erp controller's state as its driver last took it: both blocks
//!                   and the mute's release, given by the controls thread through the
//!                   driver's state call whenever it differs from the one last taken
//!   Lines           the twelve key lights on the SoC's own lines, through the kernel's LED
//!                   class: the keys beside the display and the rotary selector's light,
//!                   from what the interface shows (`Surface`)
//!   Backlight       the panel's backlight, through the kernel: written by the draw thread,
//!                   which orders it with the frames it gives
//!
//! At a start the lights come up from when the machine's owner says they may, each from where it
//! was found: none is given anything before its turn. With the mute closed they are all up at
//! once; with it open one carrier after another, in `Carrier`'s order, each over its time
//! (`config.lights.rise_ms`), so that what they draw never steps together.
//!
//! A light with no stated meaning is dark: docs/components/deck/spec/links.md, "The lights
//! module", lists them.
const std = @import("std");
const board = @import("board");
const config = @import("config");
const core = @import("zlktr_core");
const engine = @import("../engine/root.zig");
const Grid = core.model.grid.Grid;

pub const jog = @import("jog.zig");
pub const deck_block = @import("deck_block.zig");
pub const Backlight = @import("Backlight.zig");
pub const Lines = @import("Lines.zig");
pub const Erp = @import("Erp.zig");

/// A deck's rule: Core's, over the deck's view.
const Rule = core.deck.lights.Of(engine.deck.View);

/// The blinks' times, as the configuration has them: the one place they are written. Each
/// of Core's times is the configuration's of the same name.
const times: core.deck.lights.Times = made: {
    var out: core.deck.lights.Times = undefined;
    for (std.meta.fieldNames(core.deck.lights.Times)) |name| @field(out, name) = @field(config.lights.blinks, name);
    break :made out;
};

/// The levels sent, each in its controller's own form.
pub const Levels = struct {
    jog: jog.Levels = .{},
    /// The mixer section's buttons' brightness less one.
    mixer_buttons: u2 = config.lights.levels.mixer_buttons_less_one,
};

/// What the interface shows that a key's light says: the model's, handed in by the controls
/// thread as it stands at a tick.
const Surface = struct {
    /// QUANTIZE is on.
    quantize: bool = false,
    /// The browser is open.
    browser: bool = false,
    /// The settings menu is open.
    menu: bool = false,
};

/// The carriers of the lights, in the order a start with the mute open brings them up.
pub const Carrier = enum(u8) {
    /// Its colours rise and its key lights turn one after another.
    erp,
    /// One after another.
    lines,
    /// Each jog's frame whole: the jogs keep their lights over a restart.
    jogs,
    /// The panel's backlight, which the draw thread raises.
    panel,
};

/// The controls thread's ticks a carrier takes to come up.
pub const rise_ticks = config.lights.rise_ms / config.control.tick_ms;

/// A deck's hot cues set, a pad each.
pub const Hot = [core.deck.sent.pads]bool;

pub const Lights = struct {
    /// What each deck's rule remembers of the views seen, on the clock `seen` is given, in
    /// milliseconds.
    rules: [board.decks]Rule.State = @splat(.{}),
    levels: Levels = .{},
    surface: Surface = .{},
    /// The ticks the lights have been coming up for.
    risen: u16 = 0,
    /// The blinks' times each light is read at: the configuration's.
    blinks: core.deck.lights.Times = times,

    /// A tick more of the lights' coming up; `at_once` all of it.
    pub fn rise(self: *Lights, at_once: bool) void {
        const all = rise_ticks * std.enums.values(Carrier).len;
        self.risen = if (at_once) all else @min(self.risen + 1, all);
    }

    /// How far a carrier has come up, in `rise_ticks`: 0 until its turn.
    pub fn risenOf(self: *const Lights, carrier: Carrier) u16 {
        return @min(self.risen -| @as(u16, @backingInt(carrier)) * rise_ticks, rise_ticks);
    }

    /// The deck's view as it is seen at `now_ms`, with the hot cues set in the track it
    /// holds and that track's grid, null where none is known; `loading` while its lane loads.
    pub fn seen(self: *Lights, deck: board.Deck, view: *const engine.deck.View, hot: Hot, grid: ?*const Grid, loading: bool, now_ms: u64) void {
        const rule = &self.rules[@backingInt(deck)];
        const first_half = if (view.slip) |under| if (grid) |g| g.firstHalf(under) else null else null;
        rule.* = rule.seen(view, hot, first_half, loading, now_ms);
    }

    /// What the deck's jog is sent at `now_ms`. Its deck's SLIP is the rule's own record of
    /// the view last seen: the frame carries it as it is, not as the rule lights SLIP's key.
    pub fn jogAt(self: *const Lights, deck: board.Deck, now_ms: u64) jog.Jog {
        const rule = &self.rules[@backingInt(deck)];
        const lit = rule.at(self.blinks, now_ms);
        return .{ .keys = .{ .play = lit.play, .cue = lit.cue, .loop_in = lit.loop_in, .loop_out = lit.loop_out }, .slip = rule.slip_on, .levels = self.levels.jog };
    }

    /// The mixer's buttons' level, as its frame carries it.
    pub fn mixerButtons(self: *const Lights) u2 {
        return self.levels.mixer_buttons;
    }

    /// Each deck's light block of the erp controller's state at `now_ms`: the deck's lights
    /// by its rule, and its USB STOP light dark.
    pub fn erpAt(self: *const Lights, now_ms: u64) [board.decks][deck_block.len]u8 {
        var blocks: [board.decks][deck_block.len]u8 = undefined;
        for (&blocks, &self.rules) |*block, *rule| block.* = deck_block.of(rule.at(self.blinks, now_ms));
        return blocks;
    }

    /// The lights on the SoC's lines that are lit: QUANTIZE while it is on, BROWSE while the
    /// browser is open, MENU while the menu is, and the rotary selector's always. The
    /// other eight are dark: nothing says yet what they show.
    pub fn linesAt(self: *const Lights) Lines.Set {
        var lit: Lines.Set = .initOne(.selector);
        if (self.surface.quantize) lit.insert(.quantize);
        if (self.surface.browser) lit.insert(.browse);
        if (self.surface.menu) lit.insert(.menu);
        return lit;
    }
};

const testing = std.testing;

const no_hot: Hot = @splat(false);

test "each of core's times is the configuration's" {
    inline for (comptime std.meta.fieldNames(core.deck.lights.Times)) |name| try testing.expectEqual(@as(u32, @field(config.lights.blinks, name)), @field(times, name));
}

// times no two alike and none a multiple of another, and not the configuration's: a value
// that read the wrong one differs
const odd: core.deck.lights.Times = .{ .play_at_cue_ms = 510, .play_stopped_ms = 430, .cue_stopped_ms = 190, .loop_in_ms = 310, .marked_for_ms = 1370, .looping_ms = 570, .instant_every_ms = 1_010, .instant_for_ms = 130, .away_ms = 270 };

const play = 0x01;
const cue = 0x02;
const loop_in = 0x04;
const loop_out = 0x08;

/// The left jog's byte 6 at `now_ms`.
fn byte6(lights: *const Lights, now_ms: u64) u8 {
    return @bitCast(lights.jogAt(.left, now_ms).keys);
}

test "a deck's states in order, its jog's byte 6 written out at each: each pattern of the rule, a cue marked beside a loop, a load over a track held, each blink counted from when its state began" {
    var lights: Lights = .{ .blinks = odd };
    const track: engine.deck.View = .{ .of = .{ .lane = 0, .load = 1 }, .frames = 1_000_000 };
    // no track: LOOP IN and LOOP OUT, steady
    try testing.expectEqual(@as(u8, loop_in | loop_out), byte6(&lights, 777));
    // its lane loading from 1,000: PLAY lit, LOOP IN blinking at its own time
    lights.seen(.left, &.{}, no_hot, null, true, 1_000);
    try testing.expectEqual(@as(u8, play | loop_in | loop_out), byte6(&lights, 1_000));
    try testing.expectEqual(@as(u8, play | loop_out), byte6(&lights, 1_000 + odd.loop_in_ms));
    try testing.expectEqual(@as(u8, play | loop_in | loop_out), byte6(&lights, 1_000 + 2 * odd.loop_in_ms));
    // the track held on its cue point from 3,000, a load's arrival: PLAY blinking, CUE lit,
    // and no mark
    var on_cue = track;
    on_cue.on_cue = true;
    lights.seen(.left, &on_cue, no_hot, null, false, 3_000);
    try testing.expectEqual(@as(u8, play | cue | loop_in | loop_out), byte6(&lights, 3_000 + odd.loop_in_ms));
    try testing.expectEqual(@as(u8, play | cue | loop_in | loop_out), byte6(&lights, 3_000 + odd.play_stopped_ms));
    try testing.expectEqual(@as(u8, cue | loop_in | loop_out), byte6(&lights, 3_000 + odd.play_at_cue_ms));
    // playing from 4,000: all four, steady
    var playing = track;
    playing.transport = .playing;
    lights.seen(.left, &playing, no_hot, null, false, 4_000);
    try testing.expectEqual(@as(u8, play | cue | loop_in | loop_out), byte6(&lights, 4_000 + odd.play_stopped_ms));
    // stopped away from its cue from 5,000: PLAY and CUE each at its own time, counted from
    // 5,000 (counted from the clock's zero, PLAY would be lit at 5,430)
    var stopped = track;
    stopped.at = .{ .frame = 500 };
    lights.seen(.left, &stopped, no_hot, null, false, 5_000);
    try testing.expectEqual(@as(u8, play | cue | loop_in | loop_out), byte6(&lights, 5_000));
    try testing.expectEqual(@as(u8, play | loop_in | loop_out), byte6(&lights, 5_000 + odd.cue_stopped_ms));
    try testing.expectEqual(@as(u8, cue | loop_in | loop_out), byte6(&lights, 5_000 + odd.play_stopped_ms));
    try testing.expectEqual(@as(u8, loop_in | loop_out), byte6(&lights, 5_000 + odd.play_stopped_ms + odd.cue_stopped_ms));
    // back on its cue point from 8,000: a cue marked, LOOP IN alone blinking for its time
    lights.seen(.left, &on_cue, no_hot, null, false, 8_000);
    try testing.expectEqual(@as(u8, play | cue | loop_in | loop_out), byte6(&lights, 8_000));
    try testing.expectEqual(@as(u8, play | cue | loop_out), byte6(&lights, 8_000 + odd.loop_in_ms));
    try testing.expectEqual(@as(u8, cue | loop_in | loop_out), byte6(&lights, 8_000 + odd.marked_for_ms + odd.loop_in_ms));
    // the same track's cue point moved at 12,000, the deck stopped on it: marked again
    var moved = on_cue;
    moved.cue = 9_000;
    lights.seen(.left, &moved, no_hot, null, false, 12_000);
    try testing.expectEqual(@as(u8, play | cue | loop_out), byte6(&lights, 12_000 + odd.loop_in_ms));
    // playing from 20,000 with a loop started at 21,000: LOOP IN alone blinking
    var started = playing;
    started.cue = 9_000;
    lights.seen(.left, &started, no_hot, null, false, 20_000);
    started.loop = .{ .state = .started, .in = 100 };
    lights.seen(.left, &started, no_hot, null, false, 21_000);
    try testing.expectEqual(@as(u8, play | cue | loop_in | loop_out), byte6(&lights, 21_000));
    try testing.expectEqual(@as(u8, play | cue | loop_out), byte6(&lights, 21_000 + odd.loop_in_ms));
    // played round from 22,000: LOOP IN and LOOP OUT together, at the loop's own time
    var looping = started;
    looping.loop = .{ .state = .looping, .in = 100, .out = 200 };
    lights.seen(.left, &looping, no_hot, null, false, 22_000);
    try testing.expectEqual(@as(u8, play | cue | loop_in | loop_out), byte6(&lights, 22_000 + odd.loop_in_ms));
    try testing.expectEqual(@as(u8, play | cue), byte6(&lights, 22_000 + odd.looping_ms));
    // the loop set and not played, from 23,000: steady
    looping.loop.state = .set;
    lights.seen(.left, &looping, no_hot, null, false, 23_000);
    try testing.expectEqual(@as(u8, play | cue | loop_in | loop_out), byte6(&lights, 23_000 + odd.looping_ms));
    // stopped with a loop started at 30,000, then on its cue point at 30,100, a cue marked:
    // the loop's blink is LOOP IN's, not the mark's, which is lit at this instant
    var marked = moved;
    marked.on_cue = false;
    marked.loop = .{ .state = .started, .in = 100 };
    lights.seen(.left, &marked, no_hot, null, false, 30_000);
    marked.on_cue = true;
    lights.seen(.left, &marked, no_hot, null, false, 30_100);
    try testing.expectEqual(@as(u8, play | cue | loop_out), byte6(&lights, 30_000 + odd.loop_in_ms));
    // played round from 31,000, then on its cue point at 31,100, a cue marked: the loop's
    // blink again, both lights off where the mark's is lit
    marked.on_cue = false;
    marked.transport = .playing;
    marked.loop = .{ .state = .looping, .in = 100, .out = 200 };
    lights.seen(.left, &marked, no_hot, null, false, 31_000);
    marked.on_cue = true;
    marked.transport = .stopped;
    lights.seen(.left, &marked, no_hot, null, false, 31_100);
    try testing.expectEqual(@as(u8, cue), byte6(&lights, 31_100 + 2 * odd.loop_in_ms));
    // its lane loading from 40,000 while it holds the track and plays: the load's pattern
    lights.seen(.left, &playing, no_hot, null, true, 40_000);
    try testing.expectEqual(@as(u8, play | loop_in | loop_out), byte6(&lights, 40_000));
    try testing.expectEqual(@as(u8, play | loop_out), byte6(&lights, 40_000 + odd.loop_in_ms));
}

test "each jog is sent its own deck's lights, with the levels" {
    var lights: Lights = .{ .levels = .{ .jog = .{ .buttons = 3, .display = 4, .ring = 1 } }, .blinks = odd };
    const playing: engine.deck.View = .{ .of = .{ .lane = 0, .load = 1 }, .frames = 1000, .transport = .playing };
    lights.seen(.left, &playing, no_hot, null, false, 1_000);
    try testing.expectEqual(jog.Jog{ .keys = .{ .play = true, .cue = true, .loop_in = true, .loop_out = true }, .levels = lights.levels.jog }, lights.jogAt(.left, 1_500));
    try testing.expectEqual(jog.Jog{ .keys = .{ .loop_in = true, .loop_out = true }, .levels = lights.levels.jog }, lights.jogAt(.right, 1_500));
    // a load on the right deck's lane is the right jog's alone
    lights.seen(.right, &.{}, no_hot, null, true, 3_000);
    try testing.expectEqual(jog.Jog{ .keys = .{ .play = true, .cue = true, .loop_in = true, .loop_out = true }, .levels = lights.levels.jog }, lights.jogAt(.left, 3_000));
    try testing.expectEqual(jog.Jog{ .keys = .{ .play = true, .loop_in = true, .loop_out = true }, .levels = lights.levels.jog }, lights.jogAt(.right, 3_000));
}

test "a deck held away: SLIP goes by the beat of the place underneath and not of the deck's own, in the track's grid, and by its own time with none" {
    // 120 beats a minute, a beat at frame 4,410 and every 22,050 after it
    const grid: Grid = .{ .grid = try .of(&.{4_410}, &.{0}, core.units.beatFramesFromMicroBpm(44_100, 120_000_000), 0) };
    var lights: Lights = .{ .blinks = odd };
    var view: engine.deck.View = .{ .of = .{ .lane = 0, .load = 1 }, .frames = 1_000_000, .transport = .playing, .slip_on = true };
    // the deck's own place is in the other half of a beat each time
    for ([_]struct { under: u32, at: u32, lit: bool }{
        .{ .under = 4_410, .at = 20_000, .lit = true },
        .{ .under = 15_434, .at = 15_435, .lit = true },
        .{ .under = 15_435, .at = 15_434, .lit = false },
        .{ .under = 26_459, .at = 4_410, .lit = false },
        .{ .under = 26_460, .at = 20_000, .lit = true },
    }, 0..) |one, n| {
        const now = 1_000 + n * 100;
        view.at = .{ .frame = one.at };
        view.slip = one.under;
        lights.seen(.left, &view, no_hot, &grid, false, now);
        try testing.expectEqual(one.lit, lights.rules[0].at(odd, now).slip);
    }
    // no grid known: from when the deck went away, at 1,000
    lights.seen(.left, &view, no_hot, null, false, 1_000 + odd.away_ms);
    try testing.expect(!lights.rules[0].at(odd, 1_000 + odd.away_ms).slip);
    try testing.expect(lights.rules[0].at(odd, 1_000 + 2 * odd.away_ms).slip);
}

test "the carriers come up one after another in their order, each over its ticks, and stay; or all at once" {
    var lights: Lights = .{};
    for (std.enums.values(Carrier), 0..) |carrier, at| {
        for (0..rise_ticks) |tick| {
            try testing.expectEqual(tick, lights.risenOf(carrier));
            for (std.enums.values(Carrier)[at + 1 ..]) |later| try testing.expectEqual(0, lights.risenOf(later));
            lights.rise(false);
        }
        try testing.expectEqual(rise_ticks, lights.risenOf(carrier));
    }
    lights.rise(false);
    var cold: Lights = .{};
    cold.rise(true);
    for (std.enums.values(Carrier)) |carrier| for ([_]*const Lights{ &lights, &cold }) |l| try testing.expectEqual(rise_ticks, l.risenOf(carrier));
}

test "a jog's value carries its deck's SLIP as the view last seen said it: its own deck's, and steady where the rule turns SLIP's key over for instant start" {
    var lights: Lights = .{ .blinks = odd };
    try testing.expect(!lights.jogAt(.left, 0).slip);
    const slipped: engine.deck.View = .{ .of = .{ .lane = 0, .load = 1 }, .frames = 1000, .transport = .playing, .slip_on = true, .instant = true };
    lights.seen(.left, &slipped, no_hot, null, false, 1_000);
    // the pulse's first moment: SLIP's key of the deck's block turned over, the jog's value not
    const slip_key = 0x02;
    try testing.expectEqual(@as(u8, 0), lights.erpAt(1_000)[0][deck_block.keys_at] & slip_key);
    try testing.expect(lights.jogAt(.left, 1_000).slip);
    try testing.expect(lights.jogAt(.left, 1_000 + odd.instant_for_ms).slip);
    try testing.expect(!lights.jogAt(.right, 1_000).slip);
}

test "the levels sent are the configuration's" {
    const lights: Lights = .{};
    try testing.expectEqual(@as(u4, config.lights.levels.jog_buttons_less_one), lights.levels.jog.buttons);
    try testing.expectEqual(@as(u4, config.lights.levels.jog_display_less_one), lights.levels.jog.display);
    try testing.expectEqual(@as(u4, config.lights.levels.jog_ring), lights.levels.jog.ring);
    try testing.expectEqual(@as(u2, config.lights.levels.mixer_buttons_less_one), lights.mixerButtons());
}

test "each deck's block of the erp controller's state is its own deck's lights: a mode key chosen, a hot cue's pad, SLIP, REV and a loop's RELOOP; the USB STOP light dark" {
    var lights: Lights = .{ .blinks = odd };
    var hot = no_hot;
    hot[2] = true;
    const left: engine.deck.View = .{ .of = .{ .lane = 0, .load = 1 }, .frames = 1_000_000, .transport = .playing, .slip_on = true, .loop = .{ .state = .set, .in = 100, .out = 200 } };
    lights.seen(.left, &left, hot, null, false, 1_000);
    const right: engine.deck.View = .{ .of = .{ .lane = 1, .load = 2 }, .frames = 1_000_000, .reverse = true, .pads = .beat_jump };
    // hot cues handed in with another mode chosen light no pad
    lights.seen(.right, &right, hot, null, false, 1_000);
    const blocks = lights.erpAt(1_500);

    var want_left = deck_block.dark;
    deck_block.set(&want_left, .hot_cue, .{ .red = 21, .green = 30, .blue = 33 });
    deck_block.set(&want_left, .beat_loop, .{ .red = 5, .green = 3, .dim = true });
    deck_block.set(&want_left, .slip_loop, .{ .blue = 18, .dim = true });
    deck_block.set(&want_left, .beat_jump, .{ .red = 6, .dim = true });
    deck_block.set(&want_left, .pad_3, .{ .red = 21, .green = 30, .blue = 33 });
    deck_block.setKey(&want_left, .reloop, true);
    deck_block.setKey(&want_left, .slip, true);
    try testing.expectEqual(want_left, blocks[@backingInt(board.Deck.left)]);

    var want_right = deck_block.dark;
    deck_block.set(&want_right, .hot_cue, .{ .red = 4, .green = 6, .blue = 6, .dim = true });
    deck_block.set(&want_right, .beat_loop, .{ .red = 5, .green = 3, .dim = true });
    deck_block.set(&want_right, .slip_loop, .{ .blue = 18, .dim = true });
    deck_block.set(&want_right, .beat_jump, .{ .red = 30 });
    deck_block.setKey(&want_right, .reverse, true);
    try testing.expectEqual(want_right, blocks[@backingInt(board.Deck.right)]);

    // in a rev slip held on a deck that goes forward, REV the same
    var held = right;
    held.reverse = false;
    held.rev_slip = true;
    lights.seen(.right, &held, hot, null, false, 1_500);
    try testing.expectEqual(want_right, lights.erpAt(1_500)[@backingInt(board.Deck.right)]);
}

test "a loop played round blinks RELOOP in the deck's block at the loop's own time" {
    var lights: Lights = .{ .blinks = odd };
    const looping: engine.deck.View = .{ .of = .{ .lane = 0, .load = 1 }, .frames = 1_000_000, .transport = .playing, .loop = .{ .state = .looping, .in = 100, .out = 200 } };
    lights.seen(.left, &looping, no_hot, null, false, 2_000);
    const reloop = 0x01;
    try testing.expectEqual(@as(u8, reloop), lights.erpAt(2_000)[0][deck_block.keys_at]);
    try testing.expectEqual(@as(u8, 0), lights.erpAt(2_000 + odd.looping_ms)[0][deck_block.keys_at]);
    try testing.expectEqual(@as(u8, reloop), lights.erpAt(2_000 + 2 * odd.looping_ms)[0][deck_block.keys_at]);
}

test "the lines: the selector's light lit at rest; QUANTIZE, BROWSE and MENU each with what it says, and no other light" {
    var lights: Lights = .{};
    try testing.expectEqual(Lines.Set.initOne(.selector), lights.linesAt());
    lights.surface = .{ .quantize = true };
    try testing.expectEqual(Lines.Set.initMany(&.{ .selector, .quantize }), lights.linesAt());
    lights.surface = .{ .browser = true };
    try testing.expectEqual(Lines.Set.initMany(&.{ .selector, .browse }), lights.linesAt());
    lights.surface = .{ .menu = true };
    try testing.expectEqual(Lines.Set.initMany(&.{ .selector, .menu }), lights.linesAt());
    lights.surface = .{ .quantize = true, .browser = true, .menu = true };
    try testing.expectEqual(Lines.Set.initMany(&.{ .selector, .quantize, .browse, .menu }), lights.linesAt());
}

test {
    _ = jog;
    _ = deck_block;
    _ = Backlight;
    _ = Lines;
    _ = Erp;
}
