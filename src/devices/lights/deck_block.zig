//! A deck's light block in the erp controller's frame, 52 bytes (the frame's bytes 0 to 51
//! for deck 1 and 52 to 103 for deck 2): which byte is which light, and the block with every
//! light dark. Based on the firmware analysis, the controller's own code and the stock
//! host's builder of this frame (docs/components/deck/spec/links.md, "The erp controller's
//! lights"):
//!
//!   0 to 47   twelve colour lights of four bytes: red, green, blue, and a flag that dims
//!             the light. The four pad mode keys, then pads 1 to 8. Which of a light's three
//!             lines is which colour is traced on the drawings for one group of lights and
//!             inferred for the rest
//!   48, 50    not read
//!   49        eight key lights, a bit each, in the order of the keys in reply byte 9
//!   51        bit 0 a USB STOP light: USB1's in deck 1's block, USB2's in deck 2's
//!
//! `of` is the block a deck's lights make, by Core's rule (`core.deck.lights`): a colour of
//! the rule's is red, green and blue of 255, and `counts` makes of it the controller's own
//! counts for these lights. The USB STOP light is no deck's: `setUsbStop` sets it in the block
//! made. The charting probe sets lights by these names too.
const std = @import("std");
const core = @import("zlktr_core");
const Link = @import("../links/Link.zig");

pub const State = Link.ErpState;
pub const len = State.lights_len;

/// A colour light, in the block's order.
pub const Light = enum(u8) {
    hot_cue,
    beat_loop,
    slip_loop,
    beat_jump,
    pad_1,
    pad_2,
    pad_3,
    pad_4,
    pad_5,
    pad_6,
    pad_7,
    pad_8,

    pub const count = std.enums.values(Light).len;

    /// The light's first byte in the block: its red.
    pub fn at(light: Light) u8 {
        return @as(u8, @backingInt(light)) * bytes;
    }

    /// Pad `n`, 1 to 8.
    pub fn pad(n: u4) Light {
        std.debug.assert(n >= 1 and n <= 8);
        return @fromBackingInt(@as(u8, @backingInt(Light.pad_1)) + n - 1);
    }

    /// The bytes of one light.
    const bytes = 4;
};

/// What a colour light is sent. A colour is the time it is on in the controller's own
/// cycle, so nothing is clamped: at `full` or more a colour is on for all of its share.
pub const Colour = struct {
    red: u8 = 0,
    green: u8 = 0,
    blue: u8 = 0,
    /// The light's full current taken away, a lesser one left.
    dim: bool = false,

    /// The least value at which each colour is fully on: red and green 30, a pad's blue 90.
    /// A pad mode key's blue is full at 30, as its red. Every colour full is not white:
    /// `white`.
    pub const full: Colour = .{ .red = 30, .green = 30, .blue = 90 };

    /// Not lit: every colour 0 and the flag set, as the stock host sends an unlit light.
    pub const off: Colour = .{ .dim = true };
};

/// The eight key lights of byte 49, each at the bit of its key in the reply's byte 9.
pub const Key = enum(u3) { reloop, slip, reverse, vinyl, master, sync, master_tempo, tempo_reset };

/// The key lights' byte.
pub const keys_at = 49;
/// The byte whose bit 0 is a USB STOP light.
const usb_stop_at = 51;

pub fn set(block: *[len]u8, light: Light, colour: Colour) void {
    block[light.at()..][0..Light.bytes].* = .{ colour.red, colour.green, colour.blue, @intFromBool(colour.dim) };
}

pub fn setKey(block: *[len]u8, key: Key, lit: bool) void {
    const bit = @as(u8, 1) << @backingInt(key);
    block[keys_at] = if (lit) block[keys_at] | bit else block[keys_at] & ~bit;
}

pub fn setUsbStop(block: *[len]u8, lit: bool) void {
    block[usb_stop_at] = @intFromBool(lit);
}

pub fn usbStopLit(block: *const [len]u8) bool {
    return block[usb_stop_at] & 1 != 0;
}

/// A deck's lights dark, as the link driver sends them while no program has set any.
pub const dark: [len]u8 = made: {
    var block: [len]u8 = @splat(0);
    for (0..Light.count) |light| set(&block, @fromBackingInt(@intCast(light)), .off);
    break :made block;
};

/// The counts that show white: with every colour full, 30, 30 and 90, a light is blue.
pub const white: Colour = .{ .red = 21, .green = 30, .blue = 33 };

/// What a dim pad mode key's three counts are divided by, beside the flag.
const dim_mode_over = 5;
/// What a dim pad's blue count is divided by: the flag takes the full current from a pad's
/// red and green and, by the drawings, not from its blue.
const dim_pad_blue_over = 20;

/// A colour of 255 as red's or green's count, 0 to 30.
fn count30(of_255: u8) u8 {
    return @intCast((@as(u16, of_255) * 31) >> 8);
}

/// A colour of 255 as blue's count, 0 to 90.
fn count90(of_255: u8) u8 {
    return @intCast((@as(u16, of_255) * 91) >> 8);
}

/// `of_255` raised to `power` as a share of 255, towards 0.
fn curved(of_255: u8, power: f64) u8 {
    return @intFromFloat(std.math.pow(f64, @as(f64, @floatFromInt(of_255)) / 255.0, power) * 255.0);
}

/// `parts` of 255 of `of_255`, towards 0.
fn part(of_255: u8, parts: u8) u8 {
    return @intCast(@as(u16, of_255) * parts / 255);
}

/// The counts that show a colour of red, green and blue of 255 on one of these lights,
/// based on the firmware analysis (the stock host's conversion, links.md, "The colours'
/// counts"). The three colours of a light are not equally bright for a count,
/// so a mixed colour is not its three shares: a grey is that share of `white`, and any
/// other colour has the lesser colours drawn down by which of the three is greatest. A
/// colour alone is its share: red and green of 30, blue of 90.
pub fn counts(red: u8, green: u8, blue: u8) Colour {
    if (red == green and green == blue) {
        const share = @as(u16, red) + 1;
        return .{
            .red = @intCast((white.red * share) >> 8),
            .green = @intCast((white.green * share) >> 8),
            .blue = @intCast((white.blue * share) >> 8),
        };
    }
    if (blue >= red and blue >= green) {
        if (green > red) return .{
            .red = count30(red),
            .green = count30(curved(green, 0.8095238095238095)),
            .blue = count90(blue - part(green, 150)),
        };
        return .{
            .red = count30(curved(red, 0.6746031746031746)),
            .green = count30(green),
            .blue = count90(blue - part(red, 129)),
        };
    }
    if (green > red) {
        if (blue > red) return .{ .red = count30(red), .green = count30(green), .blue = count90(part(blue, 105)) };
        return .{ .red = count30(part(red, 173)), .green = count30(green), .blue = count90(blue) };
    }
    if (blue >= green) return .{ .red = count30(red), .green = count30(green), .blue = count90(part(blue, 126)) };
    return .{
        .red = count30(red - part(green, 82)),
        .green = count30(curved(green, 0.9826589595375722)),
        .blue = count90(blue),
    };
}

/// What a light is sent for the rule's colour: dark as the stock host sends a light not
/// lit, as is a colour too faint to make a count; else the colour's counts, and for a dim
/// light the flag with a pad mode key's three counts, or a pad's blue, divided as well. A
/// count that is not 0 is never divided to 0.
fn colourOf(colour: core.deck.lights.Colour, is_pad: bool) Colour {
    var sent = counts(colour.red, colour.green, colour.blue);
    if (sent.red == 0 and sent.green == 0 and sent.blue == 0) return .off;
    if (!colour.dim) return sent;
    sent.dim = true;
    if (is_pad) {
        sent.blue = less(sent.blue, dim_pad_blue_over);
    } else {
        sent.red = less(sent.red, dim_mode_over);
        sent.green = less(sent.green, dim_mode_over);
        sent.blue = less(sent.blue, dim_mode_over);
    }
    return sent;
}

/// `count` divided by `over`, and never 0 for a count that is not.
fn less(count: u8, over: u8) u8 {
    return if (count == 0) 0 else @max(1, count / over);
}

/// The block a deck's lights make: its four pad mode keys and eight pads in colour, its
/// key lights that have a meaning, and the other key lights and the USB STOP light dark.
pub fn of(lit: core.deck.lights.Lights) [len]u8 {
    var block = dark;
    const modes = [_]struct { core.deck.sent.PadMode, Light }{
        .{ .hot_cue, .hot_cue }, .{ .beat_loop, .beat_loop }, .{ .slip_loop, .slip_loop }, .{ .beat_jump, .beat_jump },
    };
    for (modes) |mode| set(&block, mode[1], colourOf(lit.modes.get(mode[0]), false));
    for (lit.pads, 1..) |pad, n| set(&block, .pad(@intCast(n)), colourOf(pad, true));
    setKey(&block, .reloop, lit.reloop);
    setKey(&block, .slip, lit.slip);
    setKey(&block, .reverse, lit.reverse);
    setKey(&block, .tempo_reset, lit.tempo_reset);
    return block;
}

/// The block `along` of `whole` of the way from `from` to `to`: each colour's counts between the
/// two; its flag, which takes the full current away at once, set only at the end and gone as soon
/// as it moves; the key lights, which only are on or off, turned one
/// after another, a bit an eighth of the way.
pub fn between(from: *const [len]u8, to: *const [len]u8, along: u16, whole: u16) [len]u8 {
    if (along == 0) return from.*;
    var block = to.*;
    for (block[0 .. Light.count * Light.bytes], 0..) |*byte, i| if (i % Light.bytes == Light.bytes - 1) {
        if (along < whole) byte.* = from[i] & to[i];
    } else {
        const moved = @divTrunc((@as(i32, to[i]) - from[i]) * along, whole);
        byte.* = @intCast(from[i] + moved);
    };
    const turned: u8 = @intCast((@as(u16, 1) << @intCast(@as(u32, 8) * along / whole)) - 1);
    block[keys_at] = (from[keys_at] & ~turned) | (to[keys_at] & turned);
    return block;
}

test "a block on its way: as found at the start, the counts half way at half the way, the key lights one at a time, and as wanted at the end" {
    var from = dark;
    set(&from, .pad_1, .{ .red = 20, .green = 0, .blue = 10 });
    setKey(&from, .tempo_reset, true);
    var to = dark;
    set(&to, .pad_1, .{ .red = 10, .green = 30, .blue = 10 });
    set(&to, .pad_2, .{ .blue = 90 });
    for ([_]Key{ .reloop, .slip }) |key| setKey(&to, key, true);
    try testing.expectEqual(from, between(&from, &to, 0, 50));
    const half = between(&from, &to, 25, 50);
    try testing.expectEqualSlices(u8, &.{ 15, 15, 10, 0, 0, 0, 45, 0 }, half[Light.pad_1.at()..][0..8]);
    // four of the eight turned: the two to light are lit, the one to go out is not reached
    try testing.expectEqual(@as(u8, 0x83), half[keys_at]);
    try testing.expectEqual(@as(u8, 0x80), between(&from, &to, 6, 50)[keys_at]);
    try testing.expectEqual(@as(u8, 0x81), between(&from, &to, 7, 50)[keys_at]);
    try testing.expectEqual(to, between(&from, &to, 50, 50));
}

test "the flag that takes a light's full current: set only at the end of the way, and gone at its start" {
    const flag = Light.pad_1.at() + Light.bytes - 1;
    var full = dark;
    set(&full, .pad_1, white);
    // a pad lit in full, put out: its counts fall with the full current still there
    for (0..50) |along| try testing.expectEqual(@as(u8, 0), between(&full, &dark, @intCast(along), 50)[flag]);
    try testing.expectEqual(dark, between(&full, &dark, 50, 50));
    // a dark pad lit: its counts rise with it
    for (1..51) |along| try testing.expectEqual(@as(u8, 0), between(&dark, &full, @intCast(along), 50)[flag]);
}

/// Every light dark, and the mute's release not asked: a light needs no sound, and a mute
/// that is open already is closed by nothing sent.
pub const rest: State = .{ .lights = @splat(dark), .mute_off = 0, .standby_light = 0 };

const testing = std.testing;

test "the dark block: each colour light's flag set and nothing else" {
    for (dark, 0..) |byte, at| try testing.expectEqual(@as(u8, @intFromBool(at < 48 and at % 4 == 3)), byte);
}

test "the twelve colour lights at the controller's bytes: the pad mode keys, then the pads" {
    const want = [_]struct { Light, u8 }{
        .{ .hot_cue, 0 }, .{ .beat_loop, 4 }, .{ .slip_loop, 8 }, .{ .beat_jump, 12 },
        .{ .pad_1, 16 },  .{ .pad_2, 20 },    .{ .pad_3, 24 },    .{ .pad_4, 28 },
        .{ .pad_5, 32 },  .{ .pad_6, 36 },    .{ .pad_7, 40 },    .{ .pad_8, 44 },
    };
    try testing.expectEqual(want.len, Light.count);
    for (want) |row| try testing.expectEqual(row[1], row[0].at());
    for ([_]u8{ 16, 20, 24, 28, 32, 36, 40, 44 }, 1..) |at, n| try testing.expectEqual(at, Light.pad(@intCast(n)).at());
}

test "a colour light's four bytes are red, green, blue and the dim flag, and no other byte moves" {
    var block = dark;
    set(&block, .pad_3, .{ .red = 30, .green = 7, .blue = 90 });
    try testing.expectEqualSlices(u8, &.{ 30, 7, 90, 0 }, block[24..28]);
    set(&block, .beat_jump, .{ .blue = 30, .dim = true });
    try testing.expectEqualSlices(u8, &.{ 0, 0, 30, 1 }, block[12..16]);
    for (block, dark, 0..) |now, was, at| {
        if ((at < 12 or at >= 16) and (at < 24 or at >= 28)) try testing.expectEqual(was, now);
    }
    set(&block, .pad_3, .off);
    set(&block, .beat_jump, .off);
    try testing.expectEqual(dark, block);
}

test "the key lights' bits in byte 49, and the USB STOP light in byte 51" {
    const want = [_]struct { Key, u8 }{
        .{ .reloop, 0x01 }, .{ .slip, 0x02 }, .{ .reverse, 0x04 },      .{ .vinyl, 0x08 },
        .{ .master, 0x10 }, .{ .sync, 0x20 }, .{ .master_tempo, 0x40 }, .{ .tempo_reset, 0x80 },
    };
    for (want) |row| {
        var block = dark;
        setKey(&block, row[0], true);
        try testing.expectEqual(row[1], block[49]);
        block[49] = 0xff;
        setKey(&block, row[0], false);
        try testing.expectEqual(~row[1], block[49]);
    }
    var block = dark;
    setUsbStop(&block, true);
    try testing.expectEqual(1, block[51]);
    block[51] = 0xff;
    setUsbStop(&block, false);
    try testing.expectEqual(0, block[51]);
    block[49] = 0;
    try testing.expectEqual(dark, block);
}

test "a deck's lights as the block's bytes: each pad mode key in its colour, the chosen one full and the others dim; a pad lit white, the others dark; each key light at its bit" {
    var lit: core.deck.lights.Lights = .{};
    for (std.enums.values(core.deck.sent.PadMode)) |mode| {
        var colour: core.deck.lights.Colour = .of(mode);
        colour.dim = mode != .beat_loop;
        lit.modes.set(mode, colour);
    }
    lit.pads[2] = .white;
    lit.reloop = true;
    lit.reverse = true;
    const block = of(lit);
    // HOT CUE white and dim: white's counts, each a fifth
    try testing.expectEqualSlices(u8, &.{ 4, 6, 6, 1 }, block[0..4]);
    // BEAT LOOP orange, chosen: red drawn down by the green beside it
    try testing.expectEqualSlices(u8, &.{ 25, 15, 0, 0 }, block[4..8]);
    // SLIP LOOP blue and BEAT JUMP red, dim: a fifth of 90 and of 30
    try testing.expectEqualSlices(u8, &.{ 0, 0, 18, 1 }, block[8..12]);
    try testing.expectEqualSlices(u8, &.{ 6, 0, 0, 1 }, block[12..16]);
    // pad 3 white, not dim; every other pad dark
    try testing.expectEqualSlices(u8, &.{ 21, 30, 33, 0 }, block[24..28]);
    for ([_]usize{ 16, 20, 28, 32, 36, 40, 44 }) |at| try testing.expectEqualSlices(u8, &.{ 0, 0, 0, 1 }, block[at..][0..4]);
    try testing.expectEqual(@as(u8, 0x01 | 0x04), block[keys_at]);
    try testing.expectEqual(@as(u8, 0), block[48]);
    try testing.expectEqual(@as(u8, 0), block[50]);
    try testing.expectEqual(@as(u8, 0), block[usb_stop_at]);
}

test "each key light of the rule is its own bit and no other" {
    const keys = [_]struct { []const u8, u8 }{
        .{ "reloop", 0x01 }, .{ "slip", 0x02 }, .{ "reverse", 0x04 },
    };
    inline for (keys) |key| {
        var lit: core.deck.lights.Lights = .{};
        @field(lit, key[0]) = true;
        const block = of(lit);
        try testing.expectEqual(key[1], block[keys_at]);
        // no colour light lit by it, and the jog's four are no light of the block
        var rest_of = block;
        rest_of[keys_at] = 0;
        try testing.expectEqual(dark, rest_of);
    }
    try testing.expectEqual(dark, of(.{ .play = true, .cue = true, .loop_in = true, .loop_out = true }));
}

test "a colour's counts: one colour alone its share, white and its greys, and each of the six orders of a mixed colour" {
    const rows = [_]struct { [3]u8, [3]u8 }{
        // one colour alone
        .{ .{ 255, 0, 0 }, .{ 30, 0, 0 } },
        .{ .{ 0, 255, 0 }, .{ 0, 30, 0 } },
        .{ .{ 0, 0, 255 }, .{ 0, 0, 90 } },
        .{ .{ 0, 0, 33 }, .{ 0, 0, 11 } },
        // white and a grey
        .{ .{ 255, 255, 255 }, .{ 21, 30, 33 } },
        .{ .{ 127, 127, 127 }, .{ 10, 15, 16 } },
        .{ .{ 63, 63, 63 }, .{ 5, 7, 8 } },
        // two colours full
        .{ .{ 255, 255, 0 }, .{ 20, 30, 0 } },
        .{ .{ 0, 255, 255 }, .{ 0, 30, 37 } },
        .{ .{ 255, 0, 255 }, .{ 30, 0, 44 } },
        // the rule's orange, and one of each other order
        .{ .{ 255, 128, 0 }, .{ 25, 15, 0 } },
        .{ .{ 255, 140, 0 }, .{ 25, 17, 0 } },
        .{ .{ 0, 112, 255 }, .{ 0, 15, 67 } },
        .{ .{ 40, 226, 20 }, .{ 3, 27, 7 } },
        .{ .{ 20, 226, 120 }, .{ 2, 27, 17 } },
        .{ .{ 224, 100, 27 }, .{ 23, 12, 9 } },
        .{ .{ 224, 27, 100 }, .{ 27, 3, 17 } },
    };
    for (rows) |row| {
        const got = counts(row[0][0], row[0][1], row[0][2]);
        try testing.expectEqual(row[1], [3]u8{ got.red, got.green, got.blue });
        try testing.expect(!got.dim);
    }
    // no count is past its full, whatever the colour
    var red: u16 = 0;
    while (red < 256) : (red += 5) {
        var green: u16 = 0;
        while (green < 256) : (green += 5) {
            var blue: u16 = 0;
            while (blue < 256) : (blue += 5) {
                const got = counts(@intCast(red), @intCast(green), @intCast(blue));
                try testing.expect(got.red <= Colour.full.red and got.green <= Colour.full.green and got.blue <= Colour.full.blue);
            }
        }
    }
}

test "a light's colour as sent: dark with the flag; dim a pad mode key's three counts a fifth and a pad's blue a twentieth, never to 0" {
    try testing.expectEqual(white, colourOf(.white, true));
    try testing.expectEqual(white, colourOf(.white, false));
    try testing.expectEqual(Colour.off, colourOf(.dark, true));
    // a dark colour with the dim word is dark all the same, and so is one under a count
    try testing.expectEqual(Colour.off, colourOf(.{ .dim = true }, false));
    try testing.expectEqual(Colour.off, colourOf(.{ .red = 8 }, true));
    try testing.expectEqual(Colour{ .red = 1 }, colourOf(.{ .red = 9 }, true));
    // dim white: a pad's red and green as they are and its blue a twentieth; a mode key's a fifth
    try testing.expectEqual(Colour{ .red = 21, .green = 30, .blue = 1, .dim = true }, colourOf(.{ .red = 255, .green = 255, .blue = 255, .dim = true }, true));
    try testing.expectEqual(Colour{ .red = 4, .green = 6, .blue = 6, .dim = true }, colourOf(.{ .red = 255, .green = 255, .blue = 255, .dim = true }, false));
    // a dim pad's blue alone: 90 a twentieth
    try testing.expectEqual(Colour{ .blue = 4, .dim = true }, colourOf(.{ .blue = 255, .dim = true }, true));
    // a count that is lit stays lit
    try testing.expectEqual(Colour{ .blue = 1, .dim = true }, colourOf(.{ .blue = 33, .dim = true }, true));
    try testing.expectEqual(Colour{ .red = 1, .dim = true }, colourOf(.{ .red = 30, .dim = true }, false));
}
