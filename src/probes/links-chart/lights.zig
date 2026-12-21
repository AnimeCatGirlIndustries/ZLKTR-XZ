//! The charting probe's lights: a line of its input that begins with one of these words
//! sets fields of the power controller's frame through the driver's state call, so that a
//! sitting can say which field lights what (docs/components/deck/spec/links.md, "Who drives
//! which light"). Pure: a line in, the state changed.
//!
//!   light DECK INDEX VALUE   every light dark, then that deck's byte INDEX (0 to 51) VALUE
//!   add DECK INDEX VALUE     that byte VALUE, the rest as they are
//!   all VALUE                every level (bytes 0 to 47) of both decks VALUE, the flags clear
//!   dark                     every light dark
//!   standby 0|1              the standby light
//!
//! DECK is 1 or 2; INDEX and VALUE are decimal, or hexadecimal after `0x`.
const std = @import("std");
const deck = @import("deck");

pub const State = deck.links.Link.PowerState;
const lights_len = State.lights_len;
/// The levels of a deck's block: its bytes before the flags.
const levels = 48;

/// Every light dark and the mute's release asked: a probe run after the program has had the
/// outputs up asks nothing new of the mute, which nothing sent closes.
pub const rest: State = .{ .lights = @splat(@splat(0)), .mute_off = 1, .standby_light = 0 };

pub const Result = enum {
    /// Not one of the words: a mark.
    mark,
    /// The state changed: to be set.
    set,
    /// One of the words, its numbers not understood: nothing changed.
    bad,
};

pub fn apply(state: *State, line: []const u8) Result {
    var words = std.mem.tokenizeAny(u8, line, " \t");
    const word = words.next() orelse return .mark;
    if (std.mem.eql(u8, word, "dark")) {
        state.lights = rest.lights;
        return .set;
    }
    if (std.mem.eql(u8, word, "all")) {
        const value = number(words.next(), 0xff) orelse return .bad;
        state.lights = rest.lights;
        for (&state.lights) |*block| @memset(block[0..levels], @intCast(value));
        return .set;
    }
    if (std.mem.eql(u8, word, "standby")) {
        state.standby_light = @intCast(number(words.next(), 1) orelse return .bad);
        return .set;
    }
    const only = std.mem.eql(u8, word, "light");
    if (!only and !std.mem.eql(u8, word, "add")) return .mark;
    const of = number(words.next(), 2) orelse return .bad;
    if (of == 0) return .bad;
    const index = number(words.next(), lights_len - 1) orelse return .bad;
    const value = number(words.next(), 0xff) orelse return .bad;
    if (only) state.lights = rest.lights;
    state.lights[of - 1][index] = @intCast(value);
    return .set;
}

fn number(text: ?[]const u8, most: usize) ?usize {
    const value = std.fmt.parseInt(usize, text orelse return null, 0) catch return null;
    return if (value <= most) value else null;
}

const testing = std.testing;

test "a line that begins with a light's word sets the state; another is a mark; numbers out of range change nothing" {
    var s = rest;
    try testing.expectEqual(Result.mark, apply(&s, "pressing LOAD 1"));
    try testing.expectEqual(Result.set, apply(&s, "light 2 0x10 255"));
    try testing.expectEqual(@as(u8, 255), s.lights[1][16]);
    try testing.expectEqual(Result.set, apply(&s, "add 1 49 0x80"));
    try testing.expectEqual(@as(u8, 255), s.lights[1][16]);
    try testing.expectEqual(@as(u8, 0x80), s.lights[0][49]);
    // light: the rest dark again
    try testing.expectEqual(Result.set, apply(&s, "light 1 0 1"));
    try testing.expectEqual(@as(u8, 0), s.lights[1][16]);
    try testing.expectEqual(Result.set, apply(&s, "all 0x20"));
    try testing.expectEqual(@as(u8, 0x20), s.lights[0][47]);
    try testing.expectEqual(@as(u8, 0), s.lights[0][49]);
    try testing.expectEqual(Result.set, apply(&s, "standby 1"));
    try testing.expectEqual(@as(u8, 1), s.standby_light);
    try testing.expectEqual(Result.set, apply(&s, "dark"));
    try testing.expectEqual(rest.lights, s.lights);
    try testing.expectEqual(@as(u8, 1), s.standby_light);
    const before = s;
    for ([_][]const u8{ "light 3 0 1", "light 0 0 1", "light 1 52 1", "light 1 0 256", "light 1 0", "standby 2", "all" }) |bad| {
        try testing.expectEqual(Result.bad, apply(&s, bad));
    }
    try testing.expectEqual(before, s);
    try testing.expectEqual(@as(u8, 1), rest.mute_off);
}
