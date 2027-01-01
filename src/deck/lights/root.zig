//! The lights: one value that holds what every light of the controller is to show, and says
//! what each carrier of a light is sent. The controls thread owns the value and is its one
//! writer: it hands in each deck's view as it sees it and the stop's dark, and writes what
//! the value says into the frames it sends.
//!
//!   the rule        Core's (`core.deck.lights`): a deck's PLAY, CUE, LOOP IN and LOOP OUT from
//!                   its view and a clock; the blinks' times are the configuration's
//!   jog             a jog's lights as its frame's header carries them
//!   the mixer       its buttons' level, a field of its frame
//!   deck_block      a deck's light block in the power controller's frame: its layout; the
//!                   program sets none of it yet
//!   Backlight       the panel's backlight, through the kernel: written by the draw thread,
//!                   which orders it with the frames it gives; dark by the same word as here
//!
//! The twelve key lights on the SoC's own lines (docs/components/deck/spec/links.md, "Who
//! drives which light") have no user yet.
const std = @import("std");
const board = @import("board");
const config = @import("config");
const core = @import("zlktr_core");
const engine = @import("../engine/root.zig");

pub const jog = @import("jog.zig");
pub const deck_block = @import("deck_block.zig");
pub const Backlight = @import("Backlight.zig");

pub const Jog = jog.Jog;

/// A deck's rule: Core's, over the deck's view.
pub const Rule = core.deck.lights.Of(engine.deck.View);

/// The blinks' times, as the configuration has them: the one place they are written. Each
/// of Core's times is the configuration's of the same name.
pub const times: core.deck.lights.Times = made: {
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

pub const Lights = struct {
    decks: [board.decks]Deck = @splat(.{}),
    levels: Levels = .{},
    /// Every light the program drives dark, as the stop asks. Not undone.
    dark: bool = false,

    const Deck = struct {
        /// What the rule remembers of the views seen, on the clock `seen` is given, in
        /// milliseconds.
        rule: Rule.State = .{},
    };

    /// The deck's view as it is seen at `now_ms`; `loading` while its lane loads.
    pub fn seen(self: *Lights, deck: board.Deck, view: *const engine.deck.View, loading: bool, now_ms: u64) void {
        const of = &self.decks[@backingInt(deck)];
        of.rule = of.rule.seen(view, loading, now_ms);
    }

    /// What the deck's jog is sent at `now_ms`.
    pub fn jogAt(self: *const Lights, deck: board.Deck, now_ms: u64) Jog {
        return self.jogWith(deck, times, now_ms);
    }

    fn jogWith(self: *const Lights, deck: board.Deck, blinks: core.deck.lights.Times, now_ms: u64) Jog {
        if (self.dark) return .dark(self.levels.jog);
        const of = &self.decks[@backingInt(deck)];
        const lit = of.rule.at(blinks, now_ms);
        return .lit(.{ .play = lit.play, .cue = lit.cue, .loop_in = lit.loop_in, .loop_out = lit.loop_out }, self.levels.jog);
    }

    /// The mixer's buttons' level, as its frame carries it.
    pub fn mixerButtons(self: *const Lights) u2 {
        return self.levels.mixer_buttons;
    }
};

const testing = std.testing;

test "each of core's times is the configuration's" {
    inline for (comptime std.meta.fieldNames(core.deck.lights.Times)) |name| try testing.expectEqual(@as(u32, @field(config.lights.blinks, name)), @field(times, name));
}

// times no two alike and none a multiple of another, and not the configuration's: a value
// that read the wrong one differs
const odd: core.deck.lights.Times = .{ .play_at_cue_ms = 510, .play_stopped_ms = 430, .cue_stopped_ms = 190, .loop_in_ms = 310, .marked_for_ms = 1370, .looping_ms = 570 };

test "a jog is sent its own deck's lights by Core's rule, each blink from when its deck's state began, with the levels" {
    var lights: Lights = .{ .levels = .{ .jog = .{ .buttons = 3, .display = 4, .ring = 1 } } };
    const playing: engine.deck.View = .{ .of = .{ .lane = 0, .load = 1 }, .frames = 1000, .transport = .playing, .slip_on = true };
    const stopped: engine.deck.View = .{ .of = .{ .lane = 1, .load = 2 }, .frames = 1000, .cue = 7 };
    lights.seen(.left, &playing, false, 1_000);
    lights.seen(.right, &stopped, false, 2_000);
    const left = lights.jogWith(.left, odd, 2_000 + odd.play_stopped_ms);
    try testing.expectEqual(Jog.lit(.{ .play = true, .cue = true, .loop_in = true, .loop_out = true }, lights.levels.jog), left);
    // the right deck, stopped away from its cue: PLAY off after its half period, CUE on again after two of its own
    var rule: Rule.State = .{};
    rule = rule.seen(&stopped, false, 2_000);
    const at = 2_000 + odd.play_stopped_ms;
    const want = rule.at(odd, at);
    try testing.expect(!want.play);
    const right = lights.jogWith(.right, odd, at);
    try testing.expectEqual(Jog.lit(.{ .play = want.play, .cue = want.cue, .loop_in = want.loop_in, .loop_out = want.loop_out }, lights.levels.jog), right);
    // a load on the right deck's lane is the right jog's alone
    lights.seen(.right, &stopped, true, 3_000);
    try testing.expectEqual(left, lights.jogWith(.left, odd, 2_000 + odd.play_stopped_ms));
    try testing.expect(!lights.jogWith(.right, odd, 3_000).keys.cue);
}

test "dark: every jog's key lights, ring and Vinyl lights and backlight's gate off and SLIP not said, whatever its deck does; the levels as they are" {
    var lights: Lights = .{};
    const playing: engine.deck.View = .{ .of = .{ .lane = 0, .load = 1 }, .frames = 1000, .transport = .playing, .slip_on = true };
    lights.seen(.left, &playing, false, 0);
    lights.dark = true;
    for (std.enums.values(board.Deck)) |deck| {
        const sent = lights.jogAt(deck, 5);
        try testing.expectEqual(Jog.dark(lights.levels.jog), sent);
        try testing.expectEqual(@as(u8, 0), @as(u8, @bitCast(sent.keys)));
        try testing.expect(!sent.ring and !sent.vinyl and !sent.slip_said and !sent.gate);
    }
    lights.seen(.left, &playing, false, 10);
    try testing.expectEqual(Jog.dark(lights.levels.jog), lights.jogAt(.left, 20));
}

test "the levels are the configuration's until they are set" {
    const lights: Lights = .{};
    try testing.expectEqual(@as(u4, config.lights.levels.jog_buttons_less_one), lights.levels.jog.buttons);
    try testing.expectEqual(@as(u4, config.lights.levels.jog_display_less_one), lights.levels.jog.display);
    try testing.expectEqual(@as(u4, config.lights.levels.jog_ring), lights.levels.jog.ring);
    try testing.expectEqual(@as(u2, config.lights.levels.mixer_buttons_less_one), lights.mixerButtons());
}

test {
    _ = jog;
    _ = deck_block;
    _ = Backlight;
}
