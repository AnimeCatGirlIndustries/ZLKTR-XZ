//! The frame written to the mixer, 96 bytes, made by field (docs/components/deck/spec/links.md,
//! "The mixer"). Each field's default is the value the program has always sent, so a frame
//! made from the defaults is the frame the stock program settles on, as recorded on the unit,
//! byte for byte. Every byte no field names is that recorded frame's, copied: sent as the
//! stock program sends it until it is understood or built.
//!
//! The fields' meanings are the stock host's and the mixer's own, read from their code (the
//! reading is in ../xz-vault; xz-linux's mculink spec states it), and the settings were each
//! seen to move alone on the unit under the stock software's utility menu. What the mixer
//! does with the start, standby and test bits has not been tried on the unit.
//!
//! The counter (8 and 9) and the check are the link driver's: it stamps both on every
//! transfer, so they are left zero here (links.md, "The driver, as the program meets it").
const std = @import("std");
const board = @import("board");

const links = board.links;

/// Bytes in a frame written to the mixer.
pub const frame_len = 96;

comptime {
    std.debug.assert(links.of(.mixer).write == frame_len);
}

/// Byte 0 bit 7. Not a pause and not a mute: once the mixer has it, it shuts its USB side,
/// says it is prepared, and some 80 ms later holds its sound processor in reset, which
/// nothing releases but a power cycle. So it is asked only on the way to a power-down.
pub const Standby = enum(u1) { not_asked = 0, before_power_down = 1 };

/// A fader's curve, the channels' or the crossfader's: CURVE 1, 2 or 3 in the utility menu.
pub const Curve = enum(u2) { curve1 = 0, curve2 = 1, curve3 = 2 };

/// An attenuation of the master or the booth output.
pub const Attenuation = enum(u2) { db0 = 0, minus6db = 1, minus12db = 2 };

pub const EqCurve = enum(u1) { equalizer = 0, isolator = 1 };

/// Which outputs the master equalizer acts on.
pub const MasterEq = enum(u1) { master_out = 0, master_out_and_booth = 1 };

/// The talkover's level: byte 7 bits 0 and 1.
pub const TalkoverLevel = enum(u2) { minus24db = 0, minus18db = 1, minus12db = 2, minus6db = 3 };

pub const Frame = struct {
    /// Byte 0 bit 7.
    standby: Standby = .not_asked,
    /// Byte 0 bit 5: the startup flag. With it set, once its own clock has run 7 s, the mixer
    /// starts its tasks; it touches neither the sound processor's reset nor the converters, and
    /// clearing it later does nothing.
    startup: bool = true,
    /// Byte 0 bit 4: asks the mixer for its test mode.
    test_mode: bool = false,
    /// Byte 1 bits 0 to 2: which test pattern.
    test_pattern: u3 = 0,
    /// Byte 1 bits 3 and 4: the host's port state.
    port_state: u2 = 0,
    /// Byte 1 bit 6, bit 7: a computer's controller on channel 1, on channel 2.
    pc_controller_ch1: bool = false,
    pc_controller_ch2: bool = false,
    /// Byte 4 bit 0.
    eq_curve: EqCurve = .equalizer,
    /// Byte 4 bit 1.
    master_eq: MasterEq = .master_out,
    /// Byte 4 bit 2.
    peak_limiter: bool = true,
    /// Byte 4 bit 3: the microphones to the booth output too.
    mic_to_booth: bool = true,
    /// Byte 4 bit 4: the talkover's mode, two of them; which is which is not known.
    talkover_mode: u1 = 0,
    /// Byte 4 bit 5: the headphones in stereo.
    headphones_stereo: bool = true,
    /// Byte 6 bits 0 and 1.
    channel_fader_curve: Curve = .curve2,
    /// Byte 6 bits 2 and 3.
    crossfader_curve: Curve = .curve2,
    /// Byte 6 bits 4 and 5: the mixer's -6 dB and -12 dB lines, not its converters.
    master_attenuator: Attenuation = .db0,
    /// Byte 6 bits 6 and 7.
    booth_attenuator: Attenuation = .db0,
    /// Byte 7 bits 0 and 1.
    talkover_level: TalkoverLevel = .minus18db,
    /// Byte 7 bits 4 and 5: the buttons' brightness, as sent; what each value lights is not
    /// known.
    brightness: u2 = 2,
    /// Byte 7 bits 6 and 7: the FX quantize mode, as sent: the host's first mode is 2, its
    /// second 3; what each is called is not known.
    fx_quantize: u2 = 2,
};

/// copied: the frame the stock program settles on after its start, the same in two traced
/// starts, with the unit's settings as they were. The fields above are written over it; the
/// counter it was recorded with (8 and 9) and its check (92 and 93) are zeroed, the driver's.
/// What else it
/// holds, not yet made by field:
///   0 bit 6     0: the mixer re-arms its link on a 0 to 1 change; the stock host never sets it
///   2 bits 6, 7 a key's state; 4 bits 6, 7, 5 bits 0, 1, 7 bits 2, 3: four utility settings
///               whose meaning is not known (5 bits 0, 1 is 1 as recorded)
///   10, 11      the link's and the beats' flags (11 = 0x30: players 1 and 2 valid)
///   12 to 59    four players: play state, BPM times 100, slider tempo (2^20 its own speed),
///               each a big-endian word; an empty player's BPM 0x7fffffff
///   60 to 91    the four channels' beats
const recorded = hex("200000002c0105a1002d0330000000007fffffff00000000000000007fffffff" ++
    "0000000000000000000000000000000000000000000000000000000000000000" ++
    "00000000000000000000000000000000000000000000000000000000b8a50000");

fn hex(comptime h: []const u8) [h.len / 2]u8 {
    var out: [h.len / 2]u8 = undefined;
    _ = std.fmt.hexToBytes(&out, h) catch unreachable;
    return out;
}

fn flag(on: bool, comptime n: u3) u8 {
    return @as(u8, @intFromBool(on)) << n;
}

/// The frame for `fields`, its counter and check left zero for the driver, which moves the
/// counter on every transfer while the link is open for writing: the mixer reads bytes 10 to
/// 91 only from a frame whose counter has moved.
pub fn write(fields: Frame, out: *[frame_len]u8) void {
    out.* = recorded;
    @memset(out[8..10], 0);
    @memset(out[frame_len - links.tail_len ..], 0);
    // byte 0: bit 6 and bits 0 to 3 stay 0, as the stock host sends them
    out[0] = @as(u8, @backingInt(fields.standby)) << 7 | flag(fields.startup, 5) | flag(fields.test_mode, 4);
    // byte 1: bit 5 stays as recorded
    out[1] = (out[1] & 0x20) | fields.test_pattern | @as(u8, fields.port_state) << 3 |
        flag(fields.pc_controller_ch1, 6) | flag(fields.pc_controller_ch2, 7);
    // byte 4: bits 6 and 7 stay as recorded
    out[4] = (out[4] & 0xc0) | @backingInt(fields.eq_curve) | @as(u8, @backingInt(fields.master_eq)) << 1 |
        flag(fields.peak_limiter, 2) | flag(fields.mic_to_booth, 3) | @as(u8, fields.talkover_mode) << 4 |
        flag(fields.headphones_stereo, 5);
    out[6] = @as(u8, @backingInt(fields.channel_fader_curve)) |
        @as(u8, @backingInt(fields.crossfader_curve)) << 2 |
        @as(u8, @backingInt(fields.master_attenuator)) << 4 |
        @as(u8, @backingInt(fields.booth_attenuator)) << 6;
    // byte 7: bits 2 and 3 stay as recorded
    out[7] = (out[7] & 0x0c) | @backingInt(fields.talkover_level) | @as(u8, fields.brightness) << 4 |
        @as(u8, fields.fx_quantize) << 6;
}

const testing = std.testing;

test "the defaults make the recorded frame, byte for byte, but for its counter and check, left zero" {
    var out: [frame_len]u8 = undefined;
    write(.{}, &out);
    var expected = recorded;
    @memset(expected[8..10], 0);
    @memset(expected[frame_len - links.tail_len ..], 0);
    try testing.expectEqualSlices(u8, &expected, &out);
}

test "byte 0: bit 5 the startup flag, bit 4 the test mode, bit 7 a standby before a power-down; bit 6 never" {
    var out: [frame_len]u8 = undefined;
    write(.{ .startup = false }, &out);
    try testing.expectEqual(@as(u8, 0x00), out[0]);
    write(.{ .test_mode = true }, &out);
    try testing.expectEqual(@as(u8, 0x30), out[0]);
    // the stock host's standby frame: byte 0 0xa0, nothing else of it changed
    write(.{ .standby = .before_power_down }, &out);
    try testing.expectEqual(@as(u8, 0xa0), out[0]);
    // with every byte 0 field set, bit 6 and bits 0 to 3 are still clear
    write(.{ .standby = .before_power_down, .test_mode = true }, &out);
    try testing.expectEqual(@as(u8, 0), out[0] & 0x4f);
}

test "each field moves its own bits alone" {
    var base: [frame_len]u8 = undefined;
    write(.{}, &base);
    const Case = struct { fields: Frame, byte: usize, value: u8 };
    const cases = [_]Case{
        .{ .fields = .{ .test_pattern = 5 }, .byte = 1, .value = 0x05 },
        .{ .fields = .{ .port_state = 3 }, .byte = 1, .value = 0x18 },
        .{ .fields = .{ .pc_controller_ch1 = true }, .byte = 1, .value = 0x40 },
        .{ .fields = .{ .pc_controller_ch2 = true }, .byte = 1, .value = 0x80 },
        .{ .fields = .{ .eq_curve = .isolator }, .byte = 4, .value = 0x2d },
        .{ .fields = .{ .master_eq = .master_out_and_booth }, .byte = 4, .value = 0x2e },
        .{ .fields = .{ .peak_limiter = false }, .byte = 4, .value = 0x28 },
        .{ .fields = .{ .mic_to_booth = false }, .byte = 4, .value = 0x24 },
        .{ .fields = .{ .talkover_mode = 1 }, .byte = 4, .value = 0x3c },
        .{ .fields = .{ .headphones_stereo = false }, .byte = 4, .value = 0x0c },
        .{ .fields = .{ .channel_fader_curve = .curve3 }, .byte = 6, .value = 0x06 },
        .{ .fields = .{ .crossfader_curve = .curve1 }, .byte = 6, .value = 0x01 },
        .{ .fields = .{ .master_attenuator = .minus12db }, .byte = 6, .value = 0x25 },
        .{ .fields = .{ .booth_attenuator = .minus6db }, .byte = 6, .value = 0x45 },
        .{ .fields = .{ .talkover_level = .minus6db }, .byte = 7, .value = 0xa3 },
        .{ .fields = .{ .brightness = 0 }, .byte = 7, .value = 0x81 },
        .{ .fields = .{ .fx_quantize = 3 }, .byte = 7, .value = 0xe1 },
    };
    for (cases) |c| {
        var out: [frame_len]u8 = undefined;
        write(c.fields, &out);
        try testing.expectEqual(c.value, out[c.byte]);
        for (0..links.of(.mixer).write - links.tail_len) |i| {
            if (i != c.byte) try testing.expectEqual(base[i], out[i]);
        }
    }
}
