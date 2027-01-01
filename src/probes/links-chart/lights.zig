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
//! And by hand, for a question the analysis leaves (a dim pad's blue):
//!
//!   :light DECK INDEX VALUE   every light dark, then that deck's byte INDEX (0 to 51) VALUE
//!   :add DECK INDEX VALUE     that byte VALUE, the rest as they are
//!   :standby 0|1              the REC light, every other dark; the two above leave it
//!
//! DECK is 1 or 2; INDEX and VALUE are decimal, or hexadecimal after `0x`.
const std = @import("std");
const board = @import("board");
const deck = @import("deck");

const jog_display = deck.links.jog_display;
const mixer_frame = deck.links.mixer_frame;

/// A deck's light block in the erp controller's frame: its lights by name and its dark,
/// the lights module's.
const layout = deck.lights.deck_block;
pub const State = layout.State;
const lights_len = layout.len;
const dark = layout.dark;
pub const rest = layout.rest;
const Colour = layout.Colour;
const Keys = deck.lights.jog.Keys;

/// A jog's levels and its four key lights, as the lights module has them for its frame's
/// header: at rest the program's own levels and no key light.
pub const Jog = struct {
    levels: deck.lights.jog.Levels = .{},
    keys: Keys = .{},

    /// The jog's frame with these, on a deck with no track.
    pub fn frame(jog: Jog, side: board.Deck) [jog_display.frame_len]u8 {
        var out: [jog_display.frame_len]u8 = undefined;
        jog_display.frame(.{ .number = 0, .held = false, .body = .{ .status = .{} } }, side, .info, .lit(jog.keys, jog.levels), false, &out);
        return out;
    }
};

/// The mixer's frame as the program writes it, with the buttons' level (byte 7, bits 4 and 5).
pub fn mixerFrame(buttons: u2) [mixer_frame.frame_len]u8 {
    return mixer_frame.of(.{}, buttons);
}
/// The level the program sends.
pub const mixer_rest: u2 = (deck.lights.Levels{}).mixer_buttons;

/// One thing the analysis states: what is set, and what is seen if it is right.
const Step = struct {
    expect: []const u8,
    set: union(enum) {
        /// A deck's twelve colour lights, each a colour of `shown`.
        colours: u1,
        /// Both decks' key lights' byte.
        keys: u8,
        usb_stop: u1,
        rec,
        jog: struct { deck: u1, keys: Keys, buttons: ?u4 = null, ring: ?u4 = null },
        mixer: u2,
    },
};

const all_keys: Keys = .{ .play = true, .cue = true, .loop_in = true, .loop_out = true };

/// The colours a deck's lights are shown in: each colour alone at its full, then the three.
/// The pad mode keys, whose blue is full at red's value; pads 1 to 4; pads 5 to 8 dim.
const shown = made: {
    const full = Colour.full;
    const key_blue = full.red;
    var out: [layout.Light.count]Colour = undefined;
    out[0..4].* = .{ .{ .red = full.red }, .{ .green = full.green }, .{ .blue = key_blue }, .{ .red = full.red, .green = full.green, .blue = key_blue } };
    out[4..8].* = .{ .{ .red = full.red }, .{ .green = full.green }, .{ .blue = full.blue }, full };
    for (out[4..8], out[8..12]) |bright, *dimmed| {
        dimmed.* = bright;
        dimmed.dim = true;
    }
    break :made out;
};

const colours_expect = "the mode keys red, green, blue, white from the left; pads 1 to 4 red, green, blue, white; pads 5 to 8 the same, dimmer";

/// The confirmation, in the order it is walked.
pub const confirm = [_]Step{
    .{ .expect = "left deck: " ++ colours_expect, .set = .{ .colours = 0 } },
    .{ .expect = "right deck: " ++ colours_expect, .set = .{ .colours = 1 } },
    .{ .expect = "both decks: RELOOP, REV, MASTER and MASTER TEMPO lit; SLIP, VINYL, SYNC and TEMPO RESET dark or a glimmer", .set = .{ .keys = 0x55 } },
    .{ .expect = "both decks: SLIP, VINYL, SYNC and TEMPO RESET lit; RELOOP, REV, MASTER and MASTER TEMPO dark or a glimmer", .set = .{ .keys = 0xaa } },
    .{ .expect = "USB1 STOP lit, alone", .set = .{ .usb_stop = 0 } },
    .{ .expect = "USB2 STOP lit, alone", .set = .{ .usb_stop = 1 } },
    .{ .expect = "REC lit, alone", .set = .rec },
    .{ .expect = "left jog: PLAY lit, alone", .set = .{ .jog = .{ .deck = 0, .keys = .{ .play = true } } } },
    .{ .expect = "left jog: CUE lit, alone", .set = .{ .jog = .{ .deck = 0, .keys = .{ .cue = true } } } },
    .{ .expect = "left jog: LOOP IN lit, alone", .set = .{ .jog = .{ .deck = 0, .keys = .{ .loop_in = true } } } },
    .{ .expect = "left jog: LOOP OUT lit, alone", .set = .{ .jog = .{ .deck = 0, .keys = .{ .loop_out = true } } } },
    .{ .expect = "left jog: its four lights at half, its ring dim", .set = .{ .jog = .{ .deck = 0, .keys = all_keys, .buttons = 0, .ring = 1 } } },
    .{ .expect = "left jog: its four lights full, its ring bright", .set = .{ .jog = .{ .deck = 0, .keys = all_keys, .buttons = 2, .ring = 2 } } },
    .{ .expect = "right jog: PLAY lit, alone", .set = .{ .jog = .{ .deck = 1, .keys = .{ .play = true } } } },
    .{ .expect = "right jog: CUE lit, alone", .set = .{ .jog = .{ .deck = 1, .keys = .{ .cue = true } } } },
    .{ .expect = "right jog: LOOP IN lit, alone", .set = .{ .jog = .{ .deck = 1, .keys = .{ .loop_in = true } } } },
    .{ .expect = "right jog: LOOP OUT lit, alone", .set = .{ .jog = .{ .deck = 1, .keys = .{ .loop_out = true } } } },
    .{ .expect = "right jog: its four lights at half, its ring dim", .set = .{ .jog = .{ .deck = 1, .keys = all_keys, .buttons = 0, .ring = 1 } } },
    .{ .expect = "right jog: its four lights full, its ring bright", .set = .{ .jog = .{ .deck = 1, .keys = all_keys, .buttons = 2, .ring = 2 } } },
    .{ .expect = "the mixer's lights and meters at about half (a channel's CUE pressed shows one); MIC ON as it was", .set = .{ .mixer = 0 } },
};

/// The longest line a step says.
pub const say_max = 192;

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
    jogs: [2]Jog = @splat(.{}),
    mixer: u2 = mixer_rest,
    walk: ?Walk = null,

    /// The confirmation's step set, everything else at rest.
    fn set(held: *Held) void {
        const walk = held.walk.?;
        held.* = .{ .walk = walk };
        switch (confirm[walk.step].set) {
            .colours => |of| for (shown, 0..) |colour, light| layout.set(&held.erp.lights[of], @fromBackingInt(@intCast(light)), colour),
            .keys => |bits| for (&held.erp.lights) |*block| {
                block[layout.keys_at] = bits;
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
    for ([_][]const u8{ ":light 3 0 1", ":light 0 0 1", ":light 1 52 1", ":light 1 0 256", ":light 1 0", ":light 1 0 1 lit", ":standby 2", ":confirm 1", ":back", ":step 1", ":dark", ":groups 1", ":" }) |bad| {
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
    const frame = jog.frame(side);
    return .{ frame[4] & 0x0f, frame[5] & 0x0f, frame[6] };
}

test "the confirmation sets, step by step, the bytes the analysis states, each alone, and ends at rest" {
    var held: Held = .{};
    try testing.expectEqual(Result.set, held.apply(":confirm"));
    // a deck's colours: red, green, blue and the dim flag of each light. A mode key's blue
    // is full at 30, a pad's at 90; pads 5 to 8 have the flag
    const colours = [48]u8{
        30, 0, 0, 0, 0, 30, 0, 0, 0, 0, 30, 0, 30, 30, 30, 0,
        30, 0, 0, 0, 0, 30, 0, 0, 0, 0, 90, 0, 30, 30, 90, 0,
        30, 0, 0, 1, 0, 30, 0, 1, 0, 0, 90, 1, 30, 30, 90, 1,
    };
    const rest_jog = jogLights(.{}, .left);
    try testing.expectEqual(0, rest_jog[2]);
    const Want = struct { erp: State = rest, jogs: [2][3]u8, mixer: u2 = mixer_rest };
    const still: Want = .{ .jogs = @splat(rest_jog) };
    var want: [confirm.len]Want = @splat(still);
    want[0].erp.lights[0][0..48].* = colours;
    want[1].erp.lights[1][0..48].* = colours;
    for (&want[2].erp.lights, &want[3].erp.lights) |*odd, *even| {
        odd[49] = 0x55;
        even[49] = 0xaa;
    }
    want[4].erp.lights[0][51] = 1;
    want[5].erp.lights[1][51] = 1;
    want[6].erp.standby_light = 1;
    for (0..2) |side| {
        for ([_]u8{ 0x01, 0x02, 0x04, 0x08 }, 0..) |bit, n| want[7 + 6 * side + n].jogs[side][2] = bit;
        want[11 + 6 * side].jogs[side] = .{ 0, 1, 0x0f };
        want[12 + 6 * side].jogs[side] = .{ 2, 2, 0x0f };
    }
    want[19].mixer = 0;
    for (want, 0..) |step, n| {
        try testing.expectEqual(n, held.walk.?.step);
        try testing.expectEqual(step.erp, held.erp);
        try testing.expectEqual(step.jogs, [2][3]u8{ jogLights(held.jogs[0], .left), jogLights(held.jogs[1], .right) });
        try testing.expectEqual(step.mixer, held.mixer);
        // never the jog's standby, nor its test pattern
        try testing.expectEqual(0, held.jogs[0].frame(.left)[0]);
        try testing.expectEqual(0, held.jogs[1].frame(.right)[0]);
        _ = held.apply("as stated");
    }
    try testing.expectEqual(Held{}, held);
    // with none on the same lines are marks
    try testing.expectEqual(Result.mark, held.apply("as stated"));
}

test "the mixer's step is its frame's two bits, and nothing else of the frame" {
    var held: Held = .{};
    _ = held.apply(":confirm");
    _ = held.apply(":step 20");
    var want = mixer_frame.of(.{}, mixer_rest);
    want[mixer_frame.levels_at] &= ~@as(u8, 0x30);
    try testing.expectEqual(want, mixerFrame(held.mixer));
    try testing.expect(mixer_frame.of(.{}, mixer_rest)[mixer_frame.levels_at] & 0x30 != 0);
}

test "the confirmation goes back a step or to one, says what to expect, and is ended by a stop or by a light set by hand" {
    var held: Held = .{};
    var buf: [say_max]u8 = undefined;
    _ = held.apply(":confirm");
    _ = held.apply("seen");
    _ = held.apply("seen");
    _ = held.apply("seen");
    _ = held.apply("seen");
    try testing.expectEqualStrings("links-chart: step 5 of 20: expect USB1 STOP lit, alone\n", held.walk.?.say(&buf));
    _ = held.apply(":back");
    try testing.expectEqual(3, held.walk.?.step);
    try testing.expectEqual(0xaa, held.erp.lights[0][49]);
    _ = held.apply(":step 7");
    try testing.expectEqualStrings("links-chart: step 7 of 20: expect REC lit, alone\n", held.walk.?.say(&buf));
    try testing.expectEqual(Result.bad, held.apply(":step 21"));
    try testing.expectEqual(6, held.walk.?.step);
    _ = held.apply(":stop");
    try testing.expectEqual(Held{}, held);
    // a light set by hand ends it and leaves no level of it behind
    _ = held.apply(":confirm");
    _ = held.apply(":step 12");
    try testing.expectEqual(0, held.jogs[0].levels.buttons);
    try testing.expectEqual(Result.set, held.apply(":light 2 3 1"));
    try testing.expectEqual(null, held.walk);
    try testing.expectEqual(@as([2]Jog, @splat(.{})), held.jogs);
}
