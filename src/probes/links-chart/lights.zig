//! The charting probe's lights: a line of its input that begins with a colon sets light
//! fields, the power controller's through the driver's state call and the jogs' and the
//! mixer's in the frame they are written, so that a sitting can say which field lights what
//! (docs/components/deck/spec/links.md, "Who drives which light"). Pure: a line in, the state
//! changed.
//!
//!   :light DECK INDEX VALUE   every light dark, then that deck's byte INDEX (0 to 51) VALUE
//!   :add DECK INDEX VALUE     that byte VALUE, the rest as they are
//!   :all VALUE                every level (bytes 0 to 47) of both decks VALUE, the flags clear
//!   :standby 0|1              the standby light, every other dark; the three above leave it
//!   :stop                     everything at rest, a walk ended
//!
//! And a walk, which sets one thing a step, everything else at rest:
//!
//!   :groups DECK         whether four levels are one light: pad 1's four alone and together;
//!                        then each group of four together, then each on/off light
//!   :bytes DECK          each of the 48 levels changed alone
//!   :levels DECK INDEX   that one level at each of `level_values`
//!   :jog DECK            the jog's buttons, display and ring, each at each of its levels
//!   :mixer               the mixer's buttons at each of their four levels
//!   :back                the step before
//!   :step N              the walk's step N, from 1
//!
//! While a walk is on, a line with no colon is what was seen at its step: it is said as a
//! mark and the next step is set, an empty one too. With no walk on it is a mark.
//!
//! DECK is 1 or 2; INDEX and VALUE are decimal, or hexadecimal after `0x`.
const std = @import("std");
const board = @import("board");
const deck = @import("deck");

const jog_display = deck.links.jog_display;
const mixer_frame = deck.links.mixer_frame;

pub const State = deck.links.Link.PowerState;
const lights_len = State.lights_len;
/// The levels of a deck's block: its bytes before the flags.
const levels = 48;

/// A deck's lights dark, as the link driver sends them while no program has set any: 1 in
/// each fourth level.
const dark: [lights_len]u8 = made: {
    var block: [lights_len]u8 = @splat(0);
    for (0..groups) |group| block[group * 4 + 3] = 1;
    break :made block;
};

/// Every light dark, and the mute's release not asked: a light needs no sound, and a mute
/// that is open already is closed by nothing sent.
pub const rest: State = .{ .lights = @splat(dark), .mute_off = 0, .standby_light = 0 };

/// The levels in fours, as a colour light would have them: red, green, blue, and a fourth
/// that is 1 in the dark block.
const groups = levels / 4;
/// The group of pad 1, by the stock program's tables.
const pad_1 = 4;
/// What a walk sets each of a group's four to: the greatest the stock program sends of each
/// colour, and the fourth cleared.
const lit = [4]u8{ 30, 30, 90, 0 };
/// What one level is walked through: up to the stock program's greatest for red and green,
/// then its greatest for blue, then every bit.
pub const level_values = [_]u8{ 1, 3, 6, 12, 18, 24, 30, 31, 60, 90, 255 };
/// The two bytes of a block that hold on/off lights, and which bits of each.
const flags = [_]struct { at: u8, bits: u8 }{ .{ .at = 49, .bits = 8 }, .{ .at = 51, .bits = 1 } };

/// A jog's levels, as its frame's header holds them (xz-linux, xz/docs/mculink/spec/jog.md,
/// "The header"): the buttons' (byte 4, low half), the display's (byte 5, high half) and the
/// ring's (byte 5, low half).
pub const Jog = struct {
    buttons: u4 = 2,
    display: u4 = 2,
    ring: u4 = 2,
    /// Its four button lights, lit while the jog is walked so that their level is seen.
    lit: bool = false,

    /// The jog's frame with these, on a deck with no track.
    pub fn frame(jog: Jog, side: board.Deck) [jog_display.frame_len]u8 {
        var out: [jog_display.frame_len]u8 = undefined;
        jog_display.frame(.{ .number = 0, .held = false, .body = .{ .status = .{} } }, side, .info, .{ .play = jog.lit, .cue = jog.lit, .loop_in = jog.lit, .loop_out = jog.lit }, false, &out);
        out[4] = (out[4] & 0xf0) | jog.buttons;
        out[5] = @as(u8, jog.display) << 4 | jog.ring;
        return out;
    }
};
/// The levels a jog's walk goes through, a field at a time: the buttons' and the display's
/// five, the ring's off, dim, bright and one more.
const jog_levels = [_]struct { field: enum { buttons, display, ring }, count: u8 }{
    .{ .field = .buttons, .count = 5 },
    .{ .field = .display, .count = 5 },
    .{ .field = .ring, .count = 4 },
};

/// The mixer's frame as the program writes it, with the buttons' level (byte 7, bits 4 and 5).
pub fn mixerFrame(buttons: u2) [mixer_frame.frame_len]u8 {
    var out = mixer_frame.of(.{});
    out[mixer_frame.levels_at] = (out[mixer_frame.levels_at] & ~@as(u8, 0x30)) | @as(u8, buttons) << 4;
    return out;
}
pub const mixer_rest: u2 = 2;

/// What is set one thing at a time.
pub const Walk = struct {
    over: union(enum) {
        groups: u1,
        bytes: u1,
        level: struct { deck: u1, index: u8 },
        jog: u1,
        mixer,
    },
    /// The step set now, from 0.
    step: u8 = 0,

    pub fn steps(walk: Walk) u8 {
        return switch (walk.over) {
            .groups => pad_steps + groups + flags[0].bits + flags[1].bits,
            .bytes => levels,
            .level => level_values.len,
            .jog => jog_levels[0].count + jog_levels[1].count + jog_levels[2].count,
            .mixer => 4,
        };
    }

    /// A line that says which step this is and what it sets.
    pub fn say(walk: Walk, held: *const Held, buf: *[96]u8) []const u8 {
        var out: std.Io.Writer = .fixed(buf);
        out.print("links-chart: step {d} of {d}: ", .{ walk.step + 1, walk.steps() }) catch unreachable;
        (switch (walk.over) {
            .groups, .bytes => |of| sayBlock(&out, of, &held.power.lights[of]),
            .level => |level| sayBlock(&out, level.deck, &held.power.lights[level.deck]),
            .jog => |of| out.print("jog {d} buttons {d} display {d} ring {d}\n", .{ @as(u8, of) + 1, held.jogs[of].buttons, held.jogs[of].display, held.jogs[of].ring }),
            .mixer => out.print("mixer buttons {d}\n", .{held.mixer}),
        }) catch unreachable;
        return out.buffered();
    }

    /// The bytes of a deck's block that are not as in the dark one.
    fn sayBlock(out: *std.Io.Writer, of: u1, block: *const [lights_len]u8) std.Io.Writer.Error!void {
        try out.print("deck {d}", .{@as(u8, of) + 1});
        for (block, dark, 0..) |now, was, at| if (now != was) try out.print(" {d}:{d}", .{ at, now });
        try out.print("\n", .{});
    }
};

/// The steps on pad 1's group: each of its four changed alone; the three colours together
/// with the fourth cleared, then with it as it is in the dark.
const pad_steps = 6;

fn groupStep(block: *[lights_len]u8, step: u8) void {
    switch (step) {
        0...3 => block[pad_1 * 4 + step] = lit[step],
        4 => block[pad_1 * 4 ..][0..4].* = lit,
        5 => block[pad_1 * 4 ..][0..3].* = lit[0..3].*,
        else => {
            const group = step - pad_steps;
            if (group < groups) {
                block[@as(usize, group) * 4 ..][0..4].* = lit;
                return;
            }
            var bit = group - groups;
            for (flags) |flag| {
                if (bit < flag.bits) {
                    block[flag.at] = @as(u8, 1) << @intCast(bit);
                    return;
                }
                bit -= flag.bits;
            }
        },
    }
}

/// Every light field the probe sets, as it stands.
pub const Held = struct {
    power: State = rest,
    jogs: [2]Jog = @splat(.{}),
    mixer: u2 = mixer_rest,
    walk: ?Walk = null,

    /// The walk's step set, everything else at rest.
    fn set(held: *Held) void {
        const walk = held.walk.?;
        held.* = .{ .walk = walk };
        switch (walk.over) {
            .groups => |of| groupStep(&held.power.lights[of], walk.step),
            .bytes => |of| held.power.lights[of][walk.step] = lit[walk.step % 4],
            .level => |level| held.power.lights[level.deck][level.index] = level_values[walk.step],
            .jog => |of| {
                held.jogs[of].lit = true;
                var value = walk.step;
                for (jog_levels) |level| {
                    if (value < level.count) {
                        switch (level.field) {
                            inline else => |field| @field(held.jogs[of], @tagName(field)) = @intCast(value),
                        }
                        break;
                    }
                    value -= level.count;
                }
            },
            .mixer => held.mixer = @intCast(walk.step),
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
        const Word = enum { light, add, all, standby, stop, groups, bytes, levels, jog, mixer, back, step };
        const word = std.meta.stringToEnum(Word, words.next() orelse "") orelse return error.NotUnderstood;
        var walked: ?Walk = null;
        switch (word) {
            .light, .add => {
                const of = try deckOf(&words);
                const index = try number(&words, 0, lights_len - 1);
                const value = try number(&words, 0, 0xff);
                // a light set by hand ends a walk, and leaves nothing of it but, for `add`,
                // the power controller's
                held.* = .{ .power = if (word == .add) held.power else .{ .lights = rest.lights, .mute_off = 0, .standby_light = held.power.standby_light } };
                held.power.lights[of][index] = value;
            },
            .all => {
                const value = try number(&words, 0, 0xff);
                held.* = .{ .power = .{ .lights = rest.lights, .mute_off = 0, .standby_light = held.power.standby_light } };
                for (&held.power.lights) |*block| @memset(block[0..levels], value);
            },
            .standby => {
                const value = try number(&words, 0, 1);
                held.* = .{ .power = .{ .lights = rest.lights, .mute_off = 0, .standby_light = value } };
            },
            .stop => held.* = .{},
            .groups => walked = .{ .over = .{ .groups = try deckOf(&words) } },
            .bytes => walked = .{ .over = .{ .bytes = try deckOf(&words) } },
            .jog => walked = .{ .over = .{ .jog = try deckOf(&words) } },
            .mixer => walked = .{ .over = .mixer },
            .levels => {
                const of = try deckOf(&words);
                walked = .{ .over = .{ .level = .{ .deck = of, .index = try number(&words, 0, levels - 1) } } };
            },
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
    try testing.expectEqual(255, held.power.lights[1][16]);
    try testing.expectEqual(Result.set, held.apply(":add 1 49 0x80"));
    try testing.expectEqual(255, held.power.lights[1][16]);
    try testing.expectEqual(0x80, held.power.lights[0][49]);
    // light: the rest dark again
    try testing.expectEqual(Result.set, held.apply(":light 1 0 1"));
    try testing.expectEqual(0, held.power.lights[1][16]);
    try testing.expectEqual(Result.set, held.apply(":all 0x20"));
    try testing.expectEqual(0x20, held.power.lights[0][47]);
    try testing.expectEqual(0, held.power.lights[0][49]);
    try testing.expectEqual(Result.set, held.apply(":standby 1"));
    try testing.expectEqual(1, held.power.standby_light);
    const before = held;
    for ([_][]const u8{ ":light 3 0 1", ":light 0 0 1", ":light 1 52 1", ":light 1 0 256", ":light 1 0", ":light 1 0 1 lit", ":standby 2", ":all", ":levels 1 48", ":levels 1", ":groups", ":back", ":step 1", ":dark", ":" }) |bad| {
        try testing.expectEqual(Result.bad, held.apply(bad));
        try testing.expectEqual(before, held);
    }
    try testing.expectEqual(Result.set, held.apply(":stop"));
    try testing.expectEqual(Held{}, held);
}

test "what is seen is never taken for a command" {
    var held: Held = .{};
    _ = held.apply(":groups 1");
    for ([_][]const u8{ "dark", "back light off", "stop button lit", "mixer lights dimmer", "jog ring dim", "all pads white", "light blue", "standby light on" }, 1..) |seen, step| {
        try testing.expectEqual(Result.set, held.apply(seen));
        try testing.expectEqual(step, held.walk.?.step);
    }
}

/// The bytes of a block that are not as in the dark one, with their values.
fn changed(block: *const [lights_len]u8, buf: *[lights_len][2]u8) []const [2]u8 {
    var n: usize = 0;
    for (block, dark, 0..) |now, was, at| if (now != was) {
        buf[n] = .{ @intCast(at), now };
        n += 1;
    };
    return buf[0..n];
}

test "a deck's walk over its groups: pad 1's four alone and together, each group, each on/off light once; then rest" {
    var held: Held = .{};
    var buf: [lights_len][2]u8 = undefined;
    try testing.expectEqual(Result.set, held.apply(":groups 2"));
    const first = [pad_steps][]const [2]u8{
        &.{.{ 16, 30 }},                                         &.{.{ 17, 30 }},                             &.{.{ 18, 90 }}, &.{.{ 19, 0 }},
        &.{ .{ 16, 30 }, .{ 17, 30 }, .{ 18, 90 }, .{ 19, 0 } }, &.{ .{ 16, 30 }, .{ 17, 30 }, .{ 18, 90 } },
    };
    for (first) |want| {
        try testing.expectEqualSlices([2]u8, want, changed(&held.power.lights[1], &buf));
        try testing.expectEqual(dark, held.power.lights[0]);
        // what was seen moves it on
        try testing.expectEqual(Result.set, held.apply("pad 1, red"));
    }
    for (0..groups) |group| {
        const at: u8 = @intCast(group * 4);
        try testing.expectEqualSlices([2]u8, &.{ .{ at, 30 }, .{ at + 1, 30 }, .{ at + 2, 90 }, .{ at + 3, 0 } }, changed(&held.power.lights[1], &buf));
        _ = held.apply("");
    }
    for (0..8) |bit| {
        try testing.expectEqualSlices([2]u8, &.{.{ 49, @as(u8, 1) << @intCast(bit) }}, changed(&held.power.lights[1], &buf));
        _ = held.apply("");
    }
    try testing.expectEqualSlices([2]u8, &.{.{ 51, 1 }}, changed(&held.power.lights[1], &buf));
    _ = held.apply("");
    try testing.expectEqual(Held{}, held);
    // with no walk on the same lines are marks
    try testing.expectEqual(Result.mark, held.apply("pad 1, red"));
}

test "a deck's walk over its bytes changes each level alone, once" {
    var held: Held = .{};
    var buf: [lights_len][2]u8 = undefined;
    _ = held.apply(":bytes 1");
    for (0..levels) |at| {
        try testing.expectEqualSlices([2]u8, &.{.{ @intCast(at), lit[at % 4] }}, changed(&held.power.lights[0], &buf));
        _ = held.apply("");
    }
    try testing.expectEqual(Held{}, held);
}

test "a walk goes back a step or to one, says its step, and is ended by a stop or by a light set by hand" {
    var held: Held = .{};
    var buf: [96]u8 = undefined;
    _ = held.apply(":levels 1 6");
    _ = held.apply("dim");
    try testing.expectEqualStrings("links-chart: step 2 of 11: deck 1 6:3\n", held.walk.?.say(&held, &buf));
    _ = held.apply(":back");
    _ = held.apply(":back");
    try testing.expectEqualStrings("links-chart: step 1 of 11: deck 1 6:1\n", held.walk.?.say(&held, &buf));
    _ = held.apply(":step 11");
    try testing.expectEqualStrings("links-chart: step 11 of 11: deck 1 6:255\n", held.walk.?.say(&held, &buf));
    try testing.expectEqual(Result.bad, held.apply(":step 12"));
    try testing.expectEqual(10, held.walk.?.step);
    _ = held.apply(":stop");
    try testing.expectEqual(Held{}, held);
    _ = held.apply(":groups 1");
    try testing.expectEqual(Result.set, held.apply(":light 2 3 1"));
    try testing.expectEqual(null, held.walk);
    // and leaves no level of a walk's behind
    _ = held.apply(":jog 1");
    _ = held.apply(":step 6");
    try testing.expectEqual(0, held.jogs[0].display);
    _ = held.apply(":light 2 3 1");
    try testing.expectEqual(@as([2]Jog, @splat(.{})), held.jogs);
}

test "a jog's walk moves one level at a time in its frame, and the mixer's its two bits" {
    var held: Held = .{};
    const still = (Jog{ .lit = true }).frame(.left);
    try testing.expectEqual(0, (Jog{}).frame(.left)[6]);
    _ = held.apply(":jog 1");
    var seen: usize = 0;
    while (held.walk != null) : (seen += 1) {
        const now = held.jogs[0].frame(.left);
        try testing.expectEqual(Jog{}, held.jogs[1]);
        for (now, still, 0..) |a, b, at| if (at != 4 and at != 5) try testing.expectEqual(b, a);
        // never the jog's standby, nor its test pattern
        try testing.expectEqual(0, now[0]);
        const moved = @as(u8, @intFromBool(held.jogs[0].buttons != 2)) + @intFromBool(held.jogs[0].display != 2) + @intFromBool(held.jogs[0].ring != 2);
        try testing.expect(moved <= 1);
        _ = held.apply("");
    }
    try testing.expectEqual(14, seen);
    _ = held.apply(":mixer");
    for ([_]u8{ 0x81, 0x91, 0xa1, 0xb1 }) |byte| {
        var want = mixer_frame.of(.{});
        want[mixer_frame.levels_at] = byte;
        try testing.expectEqual(want, mixerFrame(held.mixer));
        _ = held.apply("");
    }
    try testing.expectEqual(null, held.walk);
    try testing.expectEqual(mixer_frame.of(.{}), mixerFrame(held.mixer));
}
