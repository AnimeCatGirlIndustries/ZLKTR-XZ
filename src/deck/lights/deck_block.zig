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
//! the rule's is a share of 255 of the light's full, and here becomes the controller's own
//! count. The USB STOP light is no deck's and is left dark. The charting probe sets lights
//! by these names too.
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
    /// A pad mode key's blue is full at 30, as its red.
    pub const full: Colour = .{ .red = 30, .green = 30, .blue = 90 };

    /// Not lit: every colour 0 and the flag set, as the stock host sends an unlit light.
    pub const off: Colour = .{ .dim = true };
};

/// The eight key lights of byte 49, each at the bit of its key in the reply's byte 9.
pub const Key = enum(u3) { reloop, slip, reverse, vinyl, master, sync, master_tempo, tempo_reset };

/// The key lights' byte.
pub const keys_at = 49;
/// The byte whose bit 0 is a USB STOP light.
pub const usb_stop_at = 51;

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

/// A deck's lights dark, as the link driver sends them while no program has set any.
pub const dark: [len]u8 = made: {
    var block: [len]u8 = @splat(0);
    for (0..Light.count) |light| set(&block, @fromBackingInt(@intCast(light)), .off);
    break :made block;
};

/// What the stock host divides a dim pad's blue by: the flag takes the full current from a
/// pad's red and green and, by the drawings, not from its blue.
pub const dim_pad_blue_over = 20;

/// A share of 255 of `full`, to the nearest, and never 0 for a share that is not.
fn share(of_255: u8, full: u8) u8 {
    if (of_255 == 0) return 0;
    return @max(1, @as(u8, @intCast((@as(u16, of_255) * full + 127) / 255)));
}

/// What a light is sent for the rule's colour: dark as the stock host sends a light not
/// lit; else each colour its share of the light's full, a pad mode key's blue of 30 and a
/// pad's of 90, with the flag for a dim light and a dim pad's blue divided as well.
fn colourOf(colour: core.deck.lights.Colour, is_pad: bool) Colour {
    if (colour.red == 0 and colour.green == 0 and colour.blue == 0) return .off;
    const blue = share(colour.blue, if (is_pad) Colour.full.blue else Colour.full.red);
    return .{
        .red = share(colour.red, Colour.full.red),
        .green = share(colour.green, Colour.full.green),
        .blue = if (is_pad and colour.dim and blue != 0) @max(1, blue / dim_pad_blue_over) else blue,
        .dim = colour.dim,
    };
}

/// The block a deck's lights make: its four pad mode keys and eight pads in colour, its
/// eight key lights, and the USB STOP light dark.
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
    setKey(&block, .vinyl, lit.vinyl);
    setKey(&block, .master, lit.master);
    setKey(&block, .sync, lit.sync);
    setKey(&block, .master_tempo, lit.master_tempo);
    setKey(&block, .tempo_reset, lit.tempo_reset);
    return block;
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
    // HOT CUE white and dim: a mode key's blue is full at 30
    try testing.expectEqualSlices(u8, &.{ 30, 30, 30, 1 }, block[0..4]);
    // BEAT LOOP orange, chosen: red full, green half of it to the nearest
    try testing.expectEqualSlices(u8, &.{ 30, 15, 0, 0 }, block[4..8]);
    try testing.expectEqualSlices(u8, &.{ 0, 0, 30, 1 }, block[8..12]);
    try testing.expectEqualSlices(u8, &.{ 30, 0, 0, 1 }, block[12..16]);
    // pad 3 white, full: a pad's blue is full at 90; every other pad dark
    try testing.expectEqualSlices(u8, &.{ 30, 30, 90, 0 }, block[24..28]);
    for ([_]usize{ 16, 20, 28, 32, 36, 40, 44 }) |at| try testing.expectEqualSlices(u8, &.{ 0, 0, 0, 1 }, block[at..][0..4]);
    try testing.expectEqual(@as(u8, 0x01 | 0x04), block[keys_at]);
    try testing.expectEqual(@as(u8, 0), block[48]);
    try testing.expectEqual(@as(u8, 0), block[50]);
    try testing.expectEqual(@as(u8, 0), block[usb_stop_at]);
}

test "each key light of the rule is its own bit and no other" {
    const keys = [_]struct { []const u8, u8 }{
        .{ "reloop", 0x01 }, .{ "slip", 0x02 }, .{ "reverse", 0x04 },      .{ "vinyl", 0x08 },
        .{ "master", 0x10 }, .{ "sync", 0x20 }, .{ "master_tempo", 0x40 }, .{ "tempo_reset", 0x80 },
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

test "a colour's share: full at 255, never 0 for a colour that is lit, and a dim pad's blue divided" {
    try testing.expectEqual(Colour{ .red = 30, .green = 30, .blue = 90 }, colourOf(.white, true));
    try testing.expectEqual(Colour{ .red = 30, .green = 30, .blue = 30 }, colourOf(.white, false));
    try testing.expectEqual(Colour.off, colourOf(.dark, true));
    // a dark colour with the dim word is dark all the same
    try testing.expectEqual(Colour.off, colourOf(.{ .dim = true }, false));
    try testing.expectEqual(Colour{ .red = 1, .green = 0, .blue = 1 }, colourOf(.{ .red = 1, .blue = 1 }, true));
    // dim: the flag, and a pad's blue a twentieth; a mode key's blue as it is
    try testing.expectEqual(Colour{ .red = 30, .green = 30, .blue = 4, .dim = true }, colourOf(.{ .red = 255, .green = 255, .blue = 255, .dim = true }, true));
    try testing.expectEqual(Colour{ .red = 30, .green = 30, .blue = 30, .dim = true }, colourOf(.{ .red = 255, .green = 255, .blue = 255, .dim = true }, false));
    try testing.expectEqual(Colour{ .blue = 1, .dim = true }, colourOf(.{ .blue = 20, .dim = true }, true));
}
