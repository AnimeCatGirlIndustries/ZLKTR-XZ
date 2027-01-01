//! The frame written to the mixer, 96 bytes (docs/components/deck/spec/links.md, "The
//! mixer"): the frame the stock program settles on after its start, as recorded on the unit,
//! the same in two traced starts with the unit's settings as they were, with the mixer's
//! seven validated settings written over it from the deck's settings (`Settings`). What else
//! is known of its bytes is named below; every other byte is copied, sent as the stock
//! program sends it until it is understood or built.
//!
//! The stock host and mixer define the fields in the kernel's mculink spec. Seven settings were
//! each seen to move alone on the unit under the stock software's utility menu. What the
//! mixer does with the start, standby and test bits has not been tried on the unit.
//!
//! The counter (8 and 9) and the check are the link driver's: it stamps both on every
//! transfer, so they are left zero here (links.md, "The driver, as the program meets it").
//! The driver moves the counter on every transfer while the link is open for writing, and
//! the mixer reads bytes 10 to 91 only from a frame whose counter has moved.
const std = @import("std");
const board = @import("board");
const hex = @import("hex.zig").hex;

const links = board.links;

/// Bytes in a frame written to the mixer.
pub const frame_len = 96;

comptime {
    std.debug.assert(links.of(.mixer).write == frame_len);
}

/// A fader's curve, the channels' or the crossfader's: CURVE 1, 2 or 3.
pub const Curve = enum(u2) { curve1 = 0, curve2 = 1, curve3 = 2 };

/// An attenuation of the master or the booth output: 0, −6 or −12 dB. The master's are the
/// mixer's own −6 and −12 dB lines, not its converters.
pub const Attenuation = enum(u2) { db0 = 0, minus6db = 1, minus12db = 2 };

/// EQUALIZER or ISOLATOR.
pub const EqCurve = enum(u1) { equalizer = 0, isolator = 1 };

/// Which outputs the master equalizer acts on.
pub const MasterEq = enum(u1) { master_out = 0, master_out_and_booth = 1 };

/// The mixer's seven validated settings, the deck's to set (core's settings table, rows
/// `mixer.*`, whose options are in these enums' order). The defaults are the unit's as
/// recorded.
pub const Settings = struct {
    channel_fader_curve: Curve = .curve2,
    crossfader_curve: Curve = .curve2,
    master_attenuator: Attenuation = .db0,
    booth_attenuator: Attenuation = .db0,
    eq_curve: EqCurve = .equalizer,
    master_eq: MasterEq = .master_out,
    peak_limiter: bool = true,
};

/// Byte 0, the mixer's flags.
pub const flags_at = 0;
/// Byte 0 bit 7, a standby: not a pause and not a mute. Once the mixer has it, it shuts its
/// USB side, says it is prepared, and some 80 ms later holds its sound processor in reset,
/// which nothing releases but a power cycle. The kernel asks it at its power-off; the
/// program never does.
pub const standby: u8 = 0x80;
/// Byte 0 bit 6: the mixer re-arms its link on a 0 to 1 change; the stock host never sets it.
pub const rearm: u8 = 0x40;
/// Byte 0 bit 5, the startup flag: with it set, once its own clock has run 7 s, the mixer
/// starts its tasks; it touches neither the sound processor's reset nor the converters, and
/// clearing it later does nothing.
pub const startup: u8 = 0x20;
/// Byte 0 bit 4: asks the mixer for its test mode.
pub const test_mode: u8 = 0x10;

/// Byte 1: bits 0 to 2 the test pattern, 3 and 4 the host's port state, 6 and 7 a
/// computer's controller on channel 1 and on channel 2. As recorded: none of them.
pub const host_at = 1;

/// Byte 4, the utility settings, a bit each unless said: 0 the equalizer's curve, 1 the
/// master equalizer on the booth too, 2 the peak limiter (these three `Settings`), 3 the
/// microphones to the booth, 4 the talkover's mode (two; which is which is not known), 5
/// the headphones in stereo. Bits 6 and 7 not known.
pub const settings_at = 4;
/// Byte 6, two bits each: the channel faders' curve, the crossfader's, the master's and the
/// booth's attenuation (all four `Settings`).
pub const curves_at = 6;
/// Byte 7: bits 0 and 1 the talkover's level (−24, −18, −12, −6 dB), 4 and 5 the buttons'
/// brightness less one (`of`'s `buttons`), 6 and 7 the FX quantize mode as sent (the host's
/// first mode 2, its second 3). Bits 2 and 3 not known.
pub const levels_at = 7;

/// Bytes 8 and 9, the counter: the driver's.
pub const counter_at = 8;

/// copied: as recorded, its counter and check zeroed for the driver. What else it holds:
///   2 bit 6 SHIFT held on deck 1, bit 7 on deck 2; 5 bits 0, 1 a utility setting of the
///               stock host's whose name is not read
///   10, 11      the link's and the beats' flags (11 = 0x30: players 1 and 2 valid)
///   12 to 59    four players: play state, BPM times 100, slider tempo (2^20 its own speed),
///               each a big-endian word; an empty player's BPM 0x7fffffff
///   60 to 91    the four channels' beats
const recorded: [frame_len]u8 = made: {
    var f = hex("200000002c0105a1002d0330000000007fffffff00000000000000007fffffff" ++
        "0000000000000000000000000000000000000000000000000000000000000000" ++
        "00000000000000000000000000000000000000000000000000000000b8a50000");
    @memset(f[counter_at..][0..2], 0);
    @memset(f[frame_len - links.tail_len ..], 0);
    break :made f;
};

/// The frame with `settings` and the buttons' brightness less one, `buttons` (the lights'
/// value's to say), written over the recorded one's bits for them.
pub fn of(settings: Settings, buttons: u2) [frame_len]u8 {
    var f = recorded;
    // byte 7: bits 4 and 5 the buttons' level, the rest as recorded
    f[levels_at] = (f[levels_at] & ~@as(u8, 0x30)) | @as(u8, buttons) << 4;
    // byte 4: bits 0 to 2 the settings', the rest as recorded
    f[settings_at] = (f[settings_at] & ~@as(u8, 0x07)) |
        @as(u8, @backingInt(settings.eq_curve)) |
        @as(u8, @backingInt(settings.master_eq)) << 1 |
        @as(u8, @intFromBool(settings.peak_limiter)) << 2;
    // byte 6: all four's
    f[curves_at] = @as(u8, @backingInt(settings.channel_fader_curve)) |
        @as(u8, @backingInt(settings.crossfader_curve)) << 2 |
        @as(u8, @backingInt(settings.master_attenuator)) << 4 |
        @as(u8, @backingInt(settings.booth_attenuator)) << 6;
    return f;
}

const testing = std.testing;
/// The buttons' level the program sends, which is the recorded frame's.
const recorded_buttons: u2 = @import("config").lights.levels.mixer_buttons_less_one;

test "the defaults make the frame as recorded: its flags the startup alone; no computer's controller; the settings and levels as the unit had them; its counter and check left zero" {
    const f = of(.{}, recorded_buttons);
    try testing.expectEqualSlices(u8, &recorded, &f);
    try testing.expectEqual(startup, f[flags_at]);
    try testing.expectEqual(@as(u8, 0), f[flags_at] & (standby | rearm | test_mode));
    try testing.expectEqual(@as(u8, 0), f[host_at] & 0xdf);
    // EQ curve, master EQ on the master out alone, the peak limiter on, the microphones to
    // the booth, the first talkover mode, the headphones in stereo
    try testing.expectEqual(@as(u8, 0x2c), f[settings_at] & 0x3f);
    // both curves CURVE 2, no attenuation
    try testing.expectEqual(@as(u8, 0x05), f[curves_at]);
    // talkover −18 dB, brightness 2, FX quantize 2
    try testing.expectEqual(@as(u8, 0xa1), f[levels_at] & 0xf3);
    try testing.expectEqualSlices(u8, &.{ 0, 0 }, f[counter_at..][0..2]);
    try testing.expectEqualSlices(u8, &@as([links.tail_len]u8, @splat(0)), f[frame_len - links.tail_len ..]);
}

test "each setting moves its own bits alone, as each moved under the stock utility menu" {
    const base = of(.{}, recorded_buttons);
    const Case = struct { settings: Settings, byte: usize, value: u8 };
    const cases = [_]Case{
        .{ .settings = .{ .eq_curve = .isolator }, .byte = settings_at, .value = 0x2d },
        .{ .settings = .{ .master_eq = .master_out_and_booth }, .byte = settings_at, .value = 0x2e },
        .{ .settings = .{ .peak_limiter = false }, .byte = settings_at, .value = 0x28 },
        .{ .settings = .{ .channel_fader_curve = .curve3 }, .byte = curves_at, .value = 0x06 },
        .{ .settings = .{ .crossfader_curve = .curve1 }, .byte = curves_at, .value = 0x01 },
        .{ .settings = .{ .master_attenuator = .minus12db }, .byte = curves_at, .value = 0x25 },
        .{ .settings = .{ .booth_attenuator = .minus6db }, .byte = curves_at, .value = 0x45 },
    };
    for (cases) |c| {
        const f = of(c.settings, recorded_buttons);
        try testing.expectEqual(c.value, f[c.byte]);
        for (f, base, 0..) |got, was, i| if (i != c.byte) try testing.expectEqual(was, got);
    }
}

test "the buttons' level moves bits 4 and 5 of byte 7 alone" {
    const base = of(.{}, recorded_buttons);
    for ([_]u8{ 0x81, 0x91, 0xa1, 0xb1 }, 0..) |byte, level| {
        const f = of(.{}, @intCast(level));
        try testing.expectEqual(byte, f[levels_at]);
        for (f, base, 0..) |got, was, i| if (i != levels_at) try testing.expectEqual(was, got);
    }
}
