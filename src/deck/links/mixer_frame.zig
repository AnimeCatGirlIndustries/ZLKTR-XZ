//! The frame written to the mixer, 96 bytes (docs/components/deck/spec/links.md, "The
//! mixer"), made from its fields. Based on the firmware analysis every field is named: the
//! stock host's builder of the frame names each, and the mixer's own code says where it
//! keeps each and what it does with it, which for the MIDI messages' mode is read in part
//! (the spec's row of byte 5). The seven settings of `Settings` are the deck's to set and
//! were each seen to move alone on the unit under the stock software's utility menu; the
//! other settings are sent as the unit had them
//! (`as_recorded`), players 1 and 2 are sent with no track, and no beat record is sent. With
//! the defaults the frame is the one the stock program settles on after its start, as
//! recorded on the unit in two traced starts, which a test holds it to.
//!
//! What the mixer does with the start, standby and test bits has not been tried on the unit.
//!
//! The counter (8 and 9) and the check are the link driver's: it stamps both on every
//! transfer, so they are left zero here (links.md, "The driver, as the program meets it").
//! The driver moves the counter on every transfer while the link is open for writing, and
//! the mixer reads bytes 10 to 91 only from a frame whose counter has moved.
const std = @import("std");
const board = @import("board");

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
/// computer's controller on channel 1 and on channel 2. None of them is sent.
pub const host_at = 1;

/// Byte 2: bit 6 SHIFT held on deck 1, bit 7 on deck 2, which with byte 1's bit for the
/// channel locks the channel CUE keys under a computer's control. Not sent.
pub const shift_at = 2;

/// Byte 4, the utility settings, a bit each: 0 the equalizer's curve, 1 the master
/// equalizer on the booth too, 2 the peak limiter (these three `Settings`), 3 the
/// microphones to the booth, 4 the talkover's mode, 5 the headphones in stereo, 6 and 7
/// CH3's and CH4's control tone.
pub const settings_at = 4;
/// Byte 5, bits 0 and 1: the mixer's MIDI messages.
pub const midi_at = 5;
/// Byte 6, two bits each: the channel faders' curve, the crossfader's, the master's and the
/// booth's attenuation (all four `Settings`).
pub const curves_at = 6;
/// Byte 7, two bits each: the talkover's level, the USB output's level, the buttons'
/// brightness less one (`of`'s `buttons`), the FX quantize mode.
pub const levels_at = 7;

/// Bytes 8 and 9, the counter: the driver's.
pub const counter_at = 8;

/// Byte 10, bits 0 to 3: a link flag for each player, from player 1.
pub const linked_at = 10;
/// Byte 11: bits 4 to 7 which players' records this frame carries, from player 1; bits 0 to
/// 3 which players' beat records are new.
pub const carried_at = 11;
/// Four players' records of 12 bytes from byte 12, each three big-endian words: the play
/// state, the track's BPM times 100 before the slider, and the tempo as a ratio, 2^20 the
/// track's own speed. The mixer uses them for its beat effects' quantize and tempo alone.
pub const players_at = 12;
pub const player_len = 12;
/// Four beat records of 8 bytes from byte 60: the BPM times 100, and the time from this
/// beat to the next in milliseconds at the track's own speed. None is sent.
pub const beats_at = 60;

/// The settings nobody sets under this program yet, as the unit had them when the stock
/// program's frame was recorded, and the players as the stock program says them with no
/// track loaded.
const as_recorded = struct {
    /// Byte 4 bit 3: the microphones to the booth output too.
    const mic_to_booth: u1 = 1;
    /// Byte 4 bit 4: the talkover's mode, 0 ADVANCED and 1 NORMAL, by the menu at rest.
    const talkover_mode: u1 = 0;
    /// Byte 4 bit 5: the headphones in stereo; 0 is MONO SPLIT.
    const headphones_stereo: u1 = 1;
    /// Byte 4 bits 6 and 7: CH3's and CH4's control tone, 0 PHONO and 1 LINE, which the
    /// mixer uses while the channel's input selector is at the computer.
    const control_tone: [2]u1 = .{ 0, 0 };
    /// The mixer's MIDI messages: 0 off, 1 sent, 2 sent with the time parameter.
    const midi: u2 = 1;
    /// The talkover's level: −24, −18, −12, −6 dB as 0 to 3.
    const talkover_level: u2 = 1;
    /// The USB output's level: −19, −15, −10, −5 dB as 0 to 3.
    const usb_level: u2 = 0;
    /// The FX quantize mode: the host's first mode is 2, its second 3.
    const fx_quantize: u2 = 2;
    /// Players 1 and 2 linked, and their records carried.
    const linked: u4 = 0x03;
    const carried: u8 = 0x30;
    /// A player with no track: the play state 0, no BPM, and the ratio as the stock program
    /// settles it, 0.
    const player = [player_len]u8{ 0, 0, 0, 0, 0x7f, 0xff, 0xff, 0xff, 0, 0, 0, 0 };
};

/// The frame with `settings` and the buttons' brightness less one, `buttons` (the lights'
/// value's to say); every other field as `as_recorded`.
pub fn of(settings: Settings, buttons: u2) [frame_len]u8 {
    var f: [frame_len]u8 = @splat(0);
    f[flags_at] = startup;
    f[settings_at] = @as(u8, @backingInt(settings.eq_curve)) |
        @as(u8, @backingInt(settings.master_eq)) << 1 |
        @as(u8, @intFromBool(settings.peak_limiter)) << 2 |
        @as(u8, as_recorded.mic_to_booth) << 3 |
        @as(u8, as_recorded.talkover_mode) << 4 |
        @as(u8, as_recorded.headphones_stereo) << 5 |
        @as(u8, as_recorded.control_tone[0]) << 6 |
        @as(u8, as_recorded.control_tone[1]) << 7;
    f[midi_at] = as_recorded.midi;
    f[curves_at] = @as(u8, @backingInt(settings.channel_fader_curve)) |
        @as(u8, @backingInt(settings.crossfader_curve)) << 2 |
        @as(u8, @backingInt(settings.master_attenuator)) << 4 |
        @as(u8, @backingInt(settings.booth_attenuator)) << 6;
    f[levels_at] = @as(u8, as_recorded.talkover_level) |
        @as(u8, as_recorded.usb_level) << 2 |
        @as(u8, buttons) << 4 |
        @as(u8, as_recorded.fx_quantize) << 6;
    f[linked_at] = as_recorded.linked;
    f[carried_at] = as_recorded.carried;
    for (0..2) |n| f[players_at + n * player_len ..][0..player_len].* = as_recorded.player;
    return f;
}

const testing = std.testing;
/// The buttons' level the program sends, which is the recorded frame's.
const recorded_buttons: u2 = @import("config").lights.levels.mixer_buttons_less_one;

/// The frame the stock program settles on after its start, as recorded on the unit, with
/// its counter (8, 9) and its check (92, 93) zeroed for the driver.
const recorded: [frame_len]u8 = made: {
    var f = @import("hex.zig").hex("200000002c0105a1002d0330000000007fffffff00000000000000007fffffff" ++
        "0000000000000000000000000000000000000000000000000000000000000000" ++
        "00000000000000000000000000000000000000000000000000000000b8a50000");
    @memset(f[counter_at..][0..2], 0);
    @memset(f[frame_len - links.tail_len ..], 0);
    break :made f;
};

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
    // CH3's and CH4's control tone PHONO; the MIDI messages sent
    try testing.expectEqual(@as(u8, 0), f[settings_at] & 0xc0);
    try testing.expectEqual(@as(u8, 0x01), f[midi_at]);
    // talkover −18 dB, the USB output −19 dB, brightness 2, FX quantize 2
    try testing.expectEqual(@as(u8, 0xa1), f[levels_at]);
    // SHIFT on neither deck; players 1 and 2 linked and carried, each with no track, and
    // nothing of players 3 and 4 or of any beat
    try testing.expectEqual(@as(u8, 0), f[shift_at]);
    try testing.expectEqualSlices(u8, &.{ 0x03, 0x30 }, f[linked_at..][0..2]);
    for (0..2) |n| try testing.expectEqualSlices(u8, &.{ 0, 0, 0, 0, 0x7f, 0xff, 0xff, 0xff, 0, 0, 0, 0 }, f[players_at + n * player_len ..][0..player_len]);
    try testing.expectEqual(beats_at, players_at + 4 * player_len);
    for (f[players_at + 2 * player_len .. beats_at]) |byte| try testing.expectEqual(@as(u8, 0), byte);
    for (f[beats_at..]) |byte| try testing.expectEqual(@as(u8, 0), byte);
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
