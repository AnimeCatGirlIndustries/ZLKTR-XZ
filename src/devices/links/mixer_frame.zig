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
//! The start, standby and test bits are stated from the mixer's firmware. The program sets the
//! start bit alone: the standby is the kernel's to ask, at its power-off.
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
pub const Attenuation = enum(u2) {
    db0 = 0,
    minus6db = 1,
    minus12db = 2,

    pub fn decibels(self: Attenuation) i32 {
        return -6 * @as(i32, @backingInt(self));
    }
};

/// EQUALIZER or ISOLATOR.
pub const EqCurve = enum(u1) { equalizer = 0, isolator = 1 };

/// Which outputs the master equalizer acts on.
pub const MasterEq = enum(u1) { master_out = 0, master_out_and_booth = 1 };

/// The mixer's seven validated settings, the deck's to set: a field for each row `mixer.*` of
/// core's settings table, under its name, its options in the enum's order. The defaults are the unit's as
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

/// Byte 0, the mixer's flags. Of them the program sets `startup` alone. Bit 7 is a standby,
/// not a pause and not a mute: once the mixer has it, it shuts its USB side, says it is
/// prepared, and some 80 ms later holds its sound processor in reset, which nothing releases
/// but a power cycle; the kernel asks it at its power-off. Bit 6 re-arms the mixer's link on
/// a 0 to 1 change, and bit 4 asks for its test mode.
const flags_at = 0;
/// Byte 0 bit 5, the startup flag: with it set, once its own clock has run 7 s, the mixer
/// starts its tasks; it touches neither the sound processor's reset nor the converters, and
/// clearing it later does nothing.
const startup: u8 = 0x20;

/// Byte 1 bits 6 and 7: channel 1 and channel 2 take the computer as their source, set, or
/// the SoC's link, clear: the left deck's is channel 1, the right's channel 2. On a change the mixer gives its sound processor no source for the
/// channel, waits for the answer and 50 ms more, and gives it the new one.
const sources_at = 1;
const source_away: [board.decks]u8 = .{ 0x40, 0x80 };

// The rest of byte 1 and byte 2 are sent zero. Byte 1: bits 0 to 2 the test pattern, 3 and 4
// the host's port state. Byte 2:
// bit 6 SHIFT held on deck 1, bit 7 on deck 2, which with byte 1's bit for the channel
// locks the channel CUE keys under a computer's control.

/// Byte 4, the utility settings, a bit each: 0 the equalizer's curve, 1 the master
/// equalizer on the booth too, 2 the peak limiter (these three `Settings`), 3 the
/// microphones to the booth, 4 the talkover's mode, 5 the headphones in stereo, 6 and 7
/// CH3's and CH4's control tone.
const settings_at = 4;
/// Byte 5, bits 0 and 1: the mixer's MIDI messages.
const midi_at = 5;
/// Byte 6, two bits each: the channel faders' curve, the crossfader's, the master's and the
/// booth's attenuation (all four `Settings`).
const curves_at = 6;
/// The master's two bits of byte 6 at 3: the mixer leaves the attenuator's pins as they are.
const attenuator_as_left: u8 = 3;
/// Byte 7, two bits each: the talkover's level, the USB output's level, the buttons'
/// brightness less one (`of`'s `buttons`), the FX quantize mode.
const levels_at = 7;

/// Byte 10, bits 0 to 3: a link flag for each player, from player 1. Bytes 8 and 9 before
/// it are the counter, the driver's.
const linked_at = 10;
/// Byte 11: bits 4 to 7 which players' records this frame carries, from player 1; bits 0 to
/// 3 which players' beat records are new.
const carried_at = 11;
/// Four players' records of 12 bytes from byte 12, each three big-endian words: the play
/// state, the track's BPM times 100 before the slider, and the tempo as a ratio, 2^20 the
/// track's own speed. The mixer uses them for its beat effects' quantize and tempo alone.
/// After them, from byte 60, four beat records of 8 bytes: the BPM times 100, and the time
/// from this beat to the next in milliseconds at the track's own speed. None is sent.
const players_at = 12;
const player_len = 12;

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

/// What a frame says that is the program's to set: every other field is as `as_recorded`.
pub const Sent = struct {
    settings: Settings = .{},
    /// The master attenuator's pins left where they are, whatever `settings` has: where a
    /// program before left them is not known.
    attenuator_left: bool = false,
    /// Each deck's channel off the SoC's links.
    decks_away: [board.decks]bool = @splat(false),
    /// The buttons' brightness less one (the lights' value's to say).
    buttons: u2,
};

/// The frame that says `sent`.
pub fn of(sent: Sent) [frame_len]u8 {
    const settings = sent.settings;
    var f: [frame_len]u8 = @splat(0);
    f[flags_at] = startup;
    for (sent.decks_away, source_away) |away, bit| f[sources_at] |= if (away) bit else 0;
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
        (if (sent.attenuator_left) attenuator_as_left else @as(u8, @backingInt(settings.master_attenuator))) << 4 |
        @as(u8, @backingInt(settings.booth_attenuator)) << 6;
    f[levels_at] = @as(u8, as_recorded.talkover_level) |
        @as(u8, as_recorded.usb_level) << 2 |
        @as(u8, sent.buttons) << 4 |
        @as(u8, as_recorded.fx_quantize) << 6;
    f[linked_at] = as_recorded.linked;
    f[carried_at] = as_recorded.carried;
    for (0..2) |n| f[players_at + n * player_len ..][0..player_len].* = as_recorded.player;
    return f;
}

/// The settings a frame holds.
pub const Held = struct {
    settings: Settings = .{},
    /// The frame leaves the master attenuator's pins as they are, so it does not say where they
    /// stand: `settings` has the default.
    attenuator_left: bool = true,
};

/// The settings `frame` holds: a program's before this one, as the driver gives it back. Null
/// where it holds a value no setting of ours has.
pub fn heldIn(frame: *const [frame_len]u8) ?Held {
    const attenuator = frame[curves_at] >> 4 & 3;
    const left = attenuator == attenuator_as_left;
    return .{ .attenuator_left = left, .settings = .{
        .eq_curve = @fromBackingInt(@as(u1, @truncate(frame[settings_at]))),
        .master_eq = @fromBackingInt(@as(u1, @truncate(frame[settings_at] >> 1))),
        .peak_limiter = frame[settings_at] >> 2 & 1 != 0,
        .channel_fader_curve = std.enums.fromInt(Curve, frame[curves_at] & 3) orelse return null,
        .crossfader_curve = std.enums.fromInt(Curve, frame[curves_at] >> 2 & 3) orelse return null,
        .master_attenuator = if (left) .db0 else @fromBackingInt(@as(u2, @truncate(attenuator))),
        .booth_attenuator = std.enums.fromInt(Attenuation, frame[curves_at] >> 6) orelse return null,
    } };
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
    // the counter, bytes 8 and 9, and the tail are the driver's
    @memset(f[8..10], 0);
    @memset(f[frame_len - links.tail_len ..], 0);
    break :made f;
};

test "the defaults make the frame as recorded: its flags the startup alone; no computer's controller; the settings and levels as the unit had them; its counter and check left zero" {
    const f = of(.{ .buttons = recorded_buttons });
    try testing.expectEqualSlices(u8, &recorded, &f);
    try testing.expectEqual(startup, f[flags_at]);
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
    // players 1 and 2 linked and carried, each with no track, and nothing of players 3 and 4
    // or of any beat
    try testing.expectEqualSlices(u8, &.{ 0x03, 0x30 }, f[linked_at..][0..2]);
    for (0..2) |n| try testing.expectEqualSlices(u8, &.{ 0, 0, 0, 0, 0x7f, 0xff, 0xff, 0xff, 0, 0, 0, 0 }, f[players_at + n * player_len ..][0..player_len]);
    for (f[players_at + 2 * player_len ..]) |byte| try testing.expectEqual(@as(u8, 0), byte);
    try testing.expectEqualSlices(u8, &@as([links.tail_len]u8, @splat(0)), f[frame_len - links.tail_len ..]);
}

test "each setting moves its own bits alone, as each moved under the stock utility menu" {
    const base = of(.{ .buttons = recorded_buttons });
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
        const f = of(.{ .settings = c.settings, .buttons = recorded_buttons });
        try testing.expectEqual(c.value, f[c.byte]);
        for (f, base, 0..) |got, was, i| if (i != c.byte) try testing.expectEqual(was, got);
    }
}

test "the buttons' level moves bits 4 and 5 of byte 7 alone" {
    const base = of(.{ .buttons = recorded_buttons });
    for ([_]u8{ 0x81, 0x91, 0xa1, 0xb1 }, 0..) |byte, level| {
        const f = of(.{ .buttons = @intCast(level) });
        try testing.expectEqual(byte, f[levels_at]);
        for (f, base, 0..) |got, was, i| if (i != levels_at) try testing.expectEqual(was, got);
    }
}

test "the attenuator left as it is moves its two bits alone, whatever the settings have; the decks off the links move byte 1 alone" {
    const base = of(.{ .buttons = recorded_buttons });
    for (std.enums.values(Attenuation)) |attenuation| {
        const f = of(.{ .settings = .{ .master_attenuator = attenuation }, .attenuator_left = true, .buttons = recorded_buttons });
        try testing.expectEqual(@as(u8, 0x35), f[curves_at]);
        for (f, base, 0..) |got, was, i| if (i != curves_at) try testing.expectEqual(was, got);
    }
    for ([_][board.decks]bool{ .{ true, true }, .{ true, false }, .{ false, true } }, [_]u8{ 0xc0, 0x40, 0x80 }) |away, byte| {
        const f = of(.{ .decks_away = away, .buttons = recorded_buttons });
        try testing.expectEqual(byte, f[1]);
        for (f, base, 0..) |got, was, i| if (i != 1) try testing.expectEqual(was, got);
    }
}

test "the settings a frame holds are those it was made from, each at every value, whatever else it says; an attenuator left is said so, and a value of no setting is none" {
    var settings: Settings = .{};
    inline for (comptime std.meta.fieldNames(Settings)) |name| {
        const T = @FieldType(Settings, name);
        const values = if (T == bool) [_]bool{ false, true } else std.enums.values(T);
        for (values) |value| {
            @field(settings, name) = value;
            const held = heldIn(&of(.{ .settings = settings, .decks_away = @splat(true), .buttons = 3 })).?;
            try testing.expectEqual(Held{ .settings = settings, .attenuator_left = false }, held);
        }
    }
    const left = heldIn(&of(.{ .settings = settings, .attenuator_left = true, .buttons = 0 })).?;
    settings.master_attenuator = .db0;
    try testing.expectEqual(Held{ .settings = settings, .attenuator_left = true }, left);
    for ([_]u8{ 0x03, 0x0c, 0xc0 }) |bits| {
        var frame = of(.{ .buttons = 0 });
        frame[curves_at] |= bits;
        try testing.expectEqual(@as(?Held, null), heldIn(&frame));
    }
}
