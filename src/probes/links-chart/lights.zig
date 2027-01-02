//! The charting probe's lights: a line of its input that begins with a colon sets light
//! fields, the erp controller's through the driver's state call and the jogs' and the
//! mixer's in the frame they are written. Which field is which light is stated from the
//! firmware analysis (docs/components/deck/spec/links.md, "Who drives which light"); the
//! probe sets what the analysis states and says what is then seen if it is right. Pure: a
//! line in, the state changed.
//!
//!   :confirm                  the confirmation: each step sets one stated thing, everything
//!                             else at rest, and says what to expect
//!   :back                     the step before
//!   :step N                   the confirmation's step N, from 1
//!   :stop                     everything at rest, the confirmation ended
//!
//! While the confirmation is on, a line with no colon is what was seen at its step: it is
//! said as a mark and the next step is set, an empty one too. With none on it is a mark.
//!
//! And by hand, for a look no step gives:
//!
//!   :light DECK INDEX VALUE   every light dark, then that deck's byte INDEX (0 to 51) VALUE
//!   :add DECK INDEX VALUE     that byte VALUE, the rest as they are
//!   :standby 0|1              the REC light, every other dark; the two above leave it
//!
//! DECK is 1 or 2; INDEX and VALUE are decimal, or hexadecimal after `0x`.
const std = @import("std");
const board = @import("board");
const deck = @import("deck");
const devices = @import("devices");

const jog_display = devices.links.jog_display;
const mixer_frame = devices.links.mixer_frame;

/// A deck's light block in the erp controller's frame: its lights by name and its dark,
/// the lights module's.
const layout = devices.lights.deck_block;
pub const State = layout.State;
const lights_len = layout.len;
pub const rest = layout.rest;
const Colour = layout.Colour;
const Keys = devices.lights.jog.Keys;

/// A jog's lights, the lights module's: its levels and its four key lights, as its frame's
/// header carries them.
const Jog = devices.lights.jog.Jog;
/// A jog at rest: lit, at the program's own levels, with no key light and its deck's SLIP off.
pub const jog_rest: Jog = .{};

/// A jog's frame with its lights as `jog` has them, on a deck with no track.
pub fn jogFrame(jog: Jog, side: board.Deck) [jog_display.frame_len]u8 {
    var out: [jog_display.frame_len]u8 = undefined;
    jog_display.frame(.{ .number = 0, .body = .{ .status = .{} } }, side, .info, jog, &out);
    return out;
}

/// The mixer's frame as the program writes it, with the buttons' level (byte 7, bits 4 and 5).
pub fn mixerFrame(buttons: u2) [mixer_frame.frame_len]u8 {
    return mixer_frame.of(.{ .buttons = buttons });
}
/// The level the program sends.
pub const mixer_rest: u2 = (deck.lights.Levels{}).mixer_buttons;

/// One thing the analysis states: what is set, and what is seen if it is right.
const Step = struct {
    expect: []const u8,
    set: union(enum) {
        /// A deck's twelve colour lights, all in one way.
        colours: struct { deck: u1, show: Show },
        /// Both decks' key lights, these lit.
        keys: []const layout.Key,
        usb_stop: u1,
        rec,
        jog: struct { deck: u1, keys: Keys, buttons: ?u4 = null, ring: ?u4 = null },
        mixer: u2,
    },
};

/// How a deck's twelve colour lights are shown: one colour at its full on every light,
/// which is the colours' order in each light's bytes; then white by its stated counts,
/// half of them with the dim flag.
const Show = enum { red, green, blue, white_half_dim };

/// The lights the white step dims: two of the pad mode keys and the lower row of pads.
const dimmed = [_]layout.Light{ .slip_loop, .beat_jump, .pad(5), .pad(6), .pad(7), .pad(8) };

/// A light's colour at a step. A pad mode key's blue is full at red's value, a pad's at its
/// own.
fn colourOf(light: layout.Light, show: Show) Colour {
    const full = Colour.full;
    const blue = if (@backingInt(light) < @backingInt(layout.Light.pad(1))) full.red else full.blue;
    return switch (show) {
        .red => .{ .red = full.red },
        .green => .{ .green = full.green },
        .blue => .{ .blue = blue },
        .white_half_dim => .{ .red = layout.white.red, .green = layout.white.green, .blue = layout.white.blue, .dim = std.mem.indexOfScalar(layout.Light, &dimmed, light) != null },
    };
}

const all_keys: Keys = .{ .play = true, .cue = true, .loop_in = true, .loop_out = true };

/// A deck's four colour steps.
fn coloursOf(comptime deck_at: u1, comptime name: []const u8) [4]Step {
    return .{
        .{ .expect = name ++ " deck: the four pad mode keys and the eight pads red", .set = .{ .colours = .{ .deck = deck_at, .show = .red } } },
        .{ .expect = name ++ " deck: the four pad mode keys and the eight pads green", .set = .{ .colours = .{ .deck = deck_at, .show = .green } } },
        .{ .expect = name ++ " deck: the four pad mode keys and the eight pads blue", .set = .{ .colours = .{ .deck = deck_at, .show = .blue } } },
        .{ .expect = name ++ " deck: HOT CUE, BEAT LOOP and pads 1 to 4 white; SLIP LOOP and BEAT JUMP a dim white; pads 5 to 8 blue, their red and green dimmed and their blue not", .set = .{ .colours = .{ .deck = deck_at, .show = .white_half_dim } } },
    };
}

/// A jog's six steps.
fn jogOf(comptime deck_at: u1, comptime name: []const u8) [6]Step {
    return .{
        .{ .expect = name ++ " jog: PLAY lit, alone", .set = .{ .jog = .{ .deck = deck_at, .keys = .{ .play = true } } } },
        .{ .expect = name ++ " jog: CUE lit, alone", .set = .{ .jog = .{ .deck = deck_at, .keys = .{ .cue = true } } } },
        .{ .expect = name ++ " jog: LOOP IN lit, alone", .set = .{ .jog = .{ .deck = deck_at, .keys = .{ .loop_in = true } } } },
        .{ .expect = name ++ " jog: LOOP OUT lit, alone", .set = .{ .jog = .{ .deck = deck_at, .keys = .{ .loop_out = true } } } },
        .{ .expect = name ++ " jog: its four lights at half, its ring dim", .set = .{ .jog = .{ .deck = deck_at, .keys = all_keys, .buttons = 0, .ring = 1 } } },
        .{ .expect = name ++ " jog: its four lights full, its ring bright", .set = .{ .jog = .{ .deck = deck_at, .keys = all_keys, .buttons = 2, .ring = 2 } } },
    };
}

/// The confirmation, in the order it is walked.
pub const confirm = coloursOf(0, "left") ++ coloursOf(1, "right") ++ [_]Step{
    .{ .expect = "both decks: RELOOP, REV, MASTER and MASTER TEMPO lit; SLIP, VINYL, SYNC and TEMPO RESET dark or a glimmer", .set = .{ .keys = &.{ .reloop, .reverse, .master, .master_tempo } } },
    .{ .expect = "both decks: SLIP, VINYL, SYNC and TEMPO RESET lit; RELOOP, REV, MASTER and MASTER TEMPO dark or a glimmer", .set = .{ .keys = &.{ .slip, .vinyl, .sync, .tempo_reset } } },
    .{ .expect = "USB1 STOP lit, alone", .set = .{ .usb_stop = 0 } },
    .{ .expect = "USB2 STOP lit, alone", .set = .{ .usb_stop = 1 } },
    .{ .expect = "REC lit, alone", .set = .rec },
} ++ jogOf(0, "left") ++ jogOf(1, "right") ++ [_]Step{
    .{ .expect = "the mixer's lights and meters at about half (a channel's CUE pressed shows one); MIC ON as it was", .set = .{ .mixer = 0 } },
};

/// The longest line a step says.
pub const say_max = 224;

/// The confirmation, as far as it has come.
pub const Walk = struct {
    /// The step set now, from 0.
    step: u8 = 0,

    pub fn steps(_: Walk) u8 {
        return confirm.len;
    }

    /// A line that says which step this is and what is seen if the analysis is right.
    pub fn say(walk: Walk, buf: *[say_max]u8) []const u8 {
        return std.fmt.bufPrint(buf, "links-chart: step {d} of {d}: expect {s}\n", .{ walk.step + 1, confirm.len, confirm[walk.step].expect }) catch unreachable;
    }
};

comptime {
    for (confirm) |step| std.debug.assert(std.fmt.count("links-chart: step {d} of {d}: expect {s}\n", .{ confirm.len, confirm.len, step.expect }) <= say_max);
}

/// Every light field the probe sets, as it stands.
pub const Held = struct {
    erp: State = rest,
    jogs: [2]Jog = @splat(jog_rest),
    mixer: u2 = mixer_rest,
    walk: ?Walk = null,

    /// The confirmation's step set, everything else at rest.
    fn set(held: *Held) void {
        const walk = held.walk.?;
        held.* = .{ .walk = walk };
        switch (confirm[walk.step].set) {
            .colours => |of| for (std.enums.values(layout.Light)) |light| layout.set(&held.erp.lights[of.deck], light, colourOf(light, of.show)),
            .keys => |lit| for (&held.erp.lights) |*block| {
                for (lit) |key| layout.setKey(block, key, true);
            },
            .usb_stop => |of| layout.setUsbStop(&held.erp.lights[of], true),
            .rec => held.erp.standby_light = 1,
            .jog => |jog| {
                held.jogs[jog.deck].keys = jog.keys;
                if (jog.buttons) |level| held.jogs[jog.deck].levels.buttons = level;
                if (jog.ring) |level| held.jogs[jog.deck].levels.ring = level;
            },
            .mixer => |level| held.mixer = level,
        }
    }

    /// The lights as a line of the input leaves them.
    pub fn apply(held: *Held, line: []const u8) Result {
        const typed = std.mem.trim(u8, line, " \t\r");
        if (std.mem.startsWith(u8, typed, ":")) {
            var next = held.*;
            next.command(typed[1..]) catch return .bad;
            held.* = next;
            return .set;
        }
        const walk = &(held.walk orelse return .mark);
        const step = walk.step + 1;
        if (step == walk.steps()) {
            held.* = .{};
        } else {
            held.walk.?.step = step;
            held.set();
        }
        return .set;
    }

    fn command(held: *Held, line: []const u8) error{NotUnderstood}!void {
        var words = std.mem.tokenizeAny(u8, line, " \t");
        const Word = enum { light, add, standby, stop, confirm, back, step };
        const word = std.meta.stringToEnum(Word, words.next() orelse "") orelse return error.NotUnderstood;
        var walked: ?Walk = null;
        switch (word) {
            .light, .add => {
                const of = try deckOf(&words);
                const index = try number(&words, 0, lights_len - 1);
                const value = try number(&words, 0, 0xff);
                // a light set by hand ends the confirmation, and leaves nothing of it but,
                // for `add`, the erp controller's
                held.* = .{ .erp = if (word == .add) held.erp else .{ .lights = rest.lights, .mute_off = 0, .standby_light = held.erp.standby_light } };
                held.erp.lights[of][index] = value;
            },
            .standby => {
                const value = try number(&words, 0, 1);
                held.* = .{ .erp = .{ .lights = rest.lights, .mute_off = 0, .standby_light = value } };
            },
            .stop => held.* = .{},
            .confirm => walked = .{},
            .back => {
                walked = held.walk orelse return error.NotUnderstood;
                walked.?.step -|= 1;
            },
            .step => {
                walked = held.walk orelse return error.NotUnderstood;
                walked.?.step = try number(&words, 1, walked.?.steps()) - 1;
            },
        }
        if (words.next() != null) return error.NotUnderstood;
        if (walked) |walk| {
            held.walk = walk;
            held.set();
        }
    }
};

pub const Result = enum {
    /// With no walk on, a line that sets nothing: a mark.
    mark,
    /// The state changed: to be set.
    set,
    /// A colon, and no command after it that is understood whole: nothing changed.
    bad,
};

const Words = std.mem.TokenIterator(u8, .any);

fn deckOf(words: *Words) error{NotUnderstood}!u1 {
    return @intCast(try number(words, 1, 2) - 1);
}

fn number(words: *Words, least: u8, most: u8) error{NotUnderstood}!u8 {
    const value = std.fmt.parseInt(u8, words.next() orelse return error.NotUnderstood, 0) catch return error.NotUnderstood;
    return if (value >= least and value <= most) value else error.NotUnderstood;
}

const testing = std.testing;

test "a line that begins with a colon sets the state; another is a mark; a command not understood whole changes nothing" {
    var held: Held = .{};
    try testing.expectEqual(Result.mark, held.apply("pressing LOAD 1"));
    try testing.expectEqual(Result.mark, held.apply("light 2 0x10 255"));
    try testing.expectEqual(Result.set, held.apply(":light 2 0x10 255"));
    try testing.expectEqual(255, held.erp.lights[1][16]);
    try testing.expectEqual(Result.set, held.apply(":add 1 49 0x80"));
    try testing.expectEqual(255, held.erp.lights[1][16]);
    try testing.expectEqual(0x80, held.erp.lights[0][49]);
    // light: the rest dark again
    try testing.expectEqual(Result.set, held.apply(":light 1 0 1"));
    try testing.expectEqual(0, held.erp.lights[1][16]);
    try testing.expectEqual(Result.set, held.apply(":standby 1"));
    try testing.expectEqual(1, held.erp.standby_light);
    const before = held;
    for ([_][]const u8{ ":light 3 0 1", ":light 0 0 1", ":light 1 52 1", ":light 1 0 256", ":light 1 0", ":light 1 0 1 lit", ":standby 2", ":confirm 1", ":back", ":step 1", ":dark", ":walk", ":" }) |bad| {
        try testing.expectEqual(Result.bad, held.apply(bad));
        try testing.expectEqual(before, held);
    }
    try testing.expectEqual(Result.set, held.apply(":stop"));
    try testing.expectEqual(Held{}, held);
}

test "what is seen is never taken for a command" {
    var held: Held = .{};
    _ = held.apply(":confirm");
    for ([_][]const u8{ "dark", "back light off", "stop button lit", "mixer lights dimmer", "jog ring dim", "all pads white", "light blue", "standby light on" }, 1..) |seen, step| {
        try testing.expectEqual(Result.set, held.apply(seen));
        try testing.expectEqual(step, held.walk.?.step);
    }
}

/// The header of a jog's frame that the lights are in: byte 4 (the key lights' level in its
/// low half), byte 5 (the ring's in its low half), byte 6 (the four key lights).
fn jogLights(jog: Jog, side: board.Deck) [3]u8 {
    const frame = jogFrame(jog, side);
    return .{ frame[4] & 0x0f, frame[5] & 0x0f, frame[6] };
}

test "the confirmation sets, step by step, the bytes the analysis states, each alone, and ends at rest" {
    var held: Held = .{};
    try testing.expectEqual(Result.set, held.apply(":confirm"));
    // a deck's four colour steps: each light's red, green, blue and dim flag. A mode key's
    // blue is full at 30, a pad's at 90; white is 21, 30, 33 on both, and at its step SLIP
    // LOOP, BEAT JUMP and pads 5 to 8 have the flag
    const colours = [4][48]u8{
        .{
            30, 0, 0, 0, 30, 0, 0, 0, 30, 0, 0, 0, 30, 0, 0, 0,
            30, 0, 0, 0, 30, 0, 0, 0, 30, 0, 0, 0, 30, 0, 0, 0,
            30, 0, 0, 0, 30, 0, 0, 0, 30, 0, 0, 0, 30, 0, 0, 0,
        },
        .{
            0, 30, 0, 0, 0, 30, 0, 0, 0, 30, 0, 0, 0, 30, 0, 0,
            0, 30, 0, 0, 0, 30, 0, 0, 0, 30, 0, 0, 0, 30, 0, 0,
            0, 30, 0, 0, 0, 30, 0, 0, 0, 30, 0, 0, 0, 30, 0, 0,
        },
        .{
            0, 0, 30, 0, 0, 0, 30, 0, 0, 0, 30, 0, 0, 0, 30, 0,
            0, 0, 90, 0, 0, 0, 90, 0, 0, 0, 90, 0, 0, 0, 90, 0,
            0, 0, 90, 0, 0, 0, 90, 0, 0, 0, 90, 0, 0, 0, 90, 0,
        },
        .{
            21, 30, 33, 0, 21, 30, 33, 0, 21, 30, 33, 1, 21, 30, 33, 1,
            21, 30, 33, 0, 21, 30, 33, 0, 21, 30, 33, 0, 21, 30, 33, 0,
            21, 30, 33, 1, 21, 30, 33, 1, 21, 30, 33, 1, 21, 30, 33, 1,
        },
    };
    const rest_jog = jogLights(jog_rest, .left);
    try testing.expectEqual(0, rest_jog[2]);
    const Want = struct { erp: State = rest, jogs: [2][3]u8, mixer: u2 = mixer_rest };
    const still: Want = .{ .jogs = @splat(rest_jog) };
    var want: [confirm.len]Want = @splat(still);
    for (colours, 0..) |shown, n| {
        want[n].erp.lights[0][0..48].* = shown;
        want[4 + n].erp.lights[1][0..48].* = shown;
    }
    for (&want[8].erp.lights, &want[9].erp.lights) |*odd, *even| {
        odd[49] = 0x55;
        even[49] = 0xaa;
    }
    want[10].erp.lights[0][51] = 1;
    want[11].erp.lights[1][51] = 1;
    want[12].erp.standby_light = 1;
    for (0..2) |side| {
        for ([_]u8{ 0x01, 0x02, 0x04, 0x08 }, 0..) |bit, n| want[13 + 6 * side + n].jogs[side][2] = bit;
        want[17 + 6 * side].jogs[side] = .{ 0, 1, 0x0f };
        want[18 + 6 * side].jogs[side] = .{ 2, 2, 0x0f };
    }
    want[25].mixer = 0;
    try testing.expectEqual(26, confirm.len);
    for (want, 0..) |step, n| {
        try testing.expectEqual(n, held.walk.?.step);
        try testing.expectEqual(step.erp, held.erp);
        try testing.expectEqual(step.jogs, [2][3]u8{ jogLights(held.jogs[0], .left), jogLights(held.jogs[1], .right) });
        try testing.expectEqual(step.mixer, held.mixer);
        // never the jog's standby, nor its test pattern
        try testing.expectEqual(0, jogFrame(held.jogs[0], .left)[0]);
        try testing.expectEqual(0, jogFrame(held.jogs[1], .right)[0]);
        _ = held.apply("as stated");
    }
    try testing.expectEqual(Held{}, held);
    // with none on the same lines are marks
    try testing.expectEqual(Result.mark, held.apply("as stated"));
}

test "the mixer's step is byte 7's bits 4 and 5 of its frame, and nothing else of the frame" {
    var held: Held = .{};
    _ = held.apply(":confirm");
    _ = held.apply(":step 26");
    var want = mixer_frame.of(.{ .buttons = mixer_rest });
    try testing.expect(want[7] & 0x30 != 0);
    want[7] &= ~@as(u8, 0x30);
    try testing.expectEqual(want, mixerFrame(held.mixer));
}

test "the confirmation goes back a step or to one, says what to expect, and is ended by a stop or by a light set by hand" {
    var held: Held = .{};
    var buf: [say_max]u8 = undefined;
    _ = held.apply(":confirm");
    try testing.expectEqualStrings("links-chart: step 1 of 26: expect left deck: the four pad mode keys and the eight pads red\n", held.walk.?.say(&buf));
    for (0..10) |_| _ = held.apply("seen");
    try testing.expectEqualStrings("links-chart: step 11 of 26: expect USB1 STOP lit, alone\n", held.walk.?.say(&buf));
    _ = held.apply(":back");
    try testing.expectEqual(9, held.walk.?.step);
    try testing.expectEqual(0xaa, held.erp.lights[0][49]);
    _ = held.apply(":step 13");
    try testing.expectEqualStrings("links-chart: step 13 of 26: expect REC lit, alone\n", held.walk.?.say(&buf));
    try testing.expectEqual(Result.bad, held.apply(":step 27"));
    try testing.expectEqual(12, held.walk.?.step);
    _ = held.apply(":stop");
    try testing.expectEqual(Held{}, held);
    // a light set by hand ends it and leaves no level of it behind; `light` and `add` leave
    // the REC light as it is, and `standby` sets it with every other dark
    for ([_]struct { line: []const u8, rec: u8, byte: u8 }{
        .{ .line = ":light 2 0 7", .rec = 1, .byte = 7 },
        .{ .line = ":add 2 0 7", .rec = 1, .byte = 7 },
        .{ .line = ":standby 0", .rec = 0, .byte = 0 },
    }) |by_hand| {
        _ = held.apply(":confirm");
        _ = held.apply(":step 18");
        try testing.expectEqual(0, held.jogs[0].levels.buttons);
        _ = held.apply(":step 13");
        try testing.expectEqual(Result.set, held.apply(by_hand.line));
        try testing.expectEqual(null, held.walk);
        try testing.expectEqual(@as([2]Jog, @splat(jog_rest)), held.jogs);
        try testing.expectEqual(mixer_rest, held.mixer);
        try testing.expectEqual(by_hand.rec, held.erp.standby_light);
        try testing.expectEqual(by_hand.byte, held.erp.lights[1][0]);
        _ = held.apply(":stop");
    }
}
