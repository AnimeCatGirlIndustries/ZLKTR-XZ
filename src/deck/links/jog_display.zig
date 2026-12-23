//! What a jog's display is sent: the 148-byte frame written to a jog's link, made from
//! what the jog is to show (`View`), and the order of the records a jog is sent
//! (`Sender`). Pure: it reads no link and knows nothing of the program but the frame.
//! The spec is docs/components/deck/spec/jog-display.md.
//!
//! Offsets follow the link driver's byte order.
//! A field is written by name when its meaning is known or a candidate; every other byte
//! is a named constant labelled `copied`: sent as the stock program sent it, its meaning
//! not understood until a capture explains it. Candidates match one or two captures
//! of known tracks and have no held-out repeat.
//!
//! A frame carries two records. The first is one record of the stock program's kinds, a
//! status or one fragment of something longer; the second is the same in every frame
//! seen. The frame counter (78 and 79) and the check are the link driver's: it stamps both
//! on every transfer, so they are left zero here (spec/links.md, "The driver, as the program
//! meets it").
const std = @import("std");
const board = @import("board");

const links = board.links;

/// Bytes in a frame written to a jog.
pub const frame_len = 148;

comptime {
    std.debug.assert(links.of(.jog_l).write == frame_len and links.of(.jog_r).write == frame_len);
}

/// The link a deck's jog is on.
pub fn linkOf(deck: board.Deck) links.Id {
    return switch (deck) {
        .left => .jog_l,
        .right => .jog_r,
    };
}

/// A time in milliseconds.
pub const Ms = u32;

/// The display's mode: what the jog draws (spec/jog-display.md, "The display mode"); the
/// bytes are documented.
pub const Mode = enum { info, simple, artwork };

/// The transport as the jog draws it. Not the deck's transport: the controls thread
/// derives it from the deck's report, `cued` being stopped with the position at the cue.
pub const Transport = enum { cued, playing, paused };

/// A loop held: where it starts and where it ends.
pub const Loop = struct { start: Ms, end: Ms };

/// What a jog shows of a deck that holds a track.
pub const Loaded = struct {
    /// Which load this is: a new number is a new track, and the jog is sent the records
    /// of a load. The controls thread takes it from the deck's report.
    id: u32,
    transport: Transport,
    playhead: Ms,
    length: Ms,
    /// The cue point; null when the deck has none.
    cue: ?Ms = null,
    loop: ?Loop = null,
    /// The track's own tempo in hundredths of a BPM; null until a deck has one (a grid).
    bpm: ?u16 = null,
    /// While slip holds the deck away, the place its motor has gone on to, where it returns
    /// to; null while nothing holds it away.
    slip: ?Ms = null,
};

pub const Track = union(enum) {
    empty,
    loaded: Loaded,
};

/// What a jog is to show, one deck. Made by value on the controls thread's tick from the
/// deck's report and the controller's state.
pub const View = struct {
    /// The deck's tempo, its offset from the track's own speed in hundredths of a percent:
    /// the report's tempo in parts a million over 100. The deck's one tempo, which the
    /// slider and TEMPO RESET move, not the slider's reading. The stock
    /// program sends it with no track loaded too.
    tempo: i16 = 0,
    /// The deck's tempo range, as the display can say it.
    range: Range = .ten,
    track: Track = .empty,
};

/// The tempo ranges a jog's display can say, as status byte 16 holds them: 6, 10 and 16
/// parts a hundred, and WIDE (100).
pub const Range = enum(u3) { six = 1, ten = 2, sixteen = 3, wide = 4 };

/// The hot cues a jog's list holds: the eight entries of a `3f`.
pub const hot_cues = 8;

/// A deck's hot cues as its jog is told them: each one's place, null where none is set.
pub const HotCues = [hot_cues]?Ms;

/// The current hot cues' list, a `3f`'s data: the track's whole time, then the hot cues.
pub const HotList = struct {
    whole: Ms,
    at: HotCues = @splat(null),
};

/// An entry's state for a hot cue that is set. jog.md has the states 0, 1 and 2 and does
/// not say which of 1 and 2 is which: 1 is a first value, not seen at the unit.
const hot_cue_set = 1;
/// An entry's colour, an index into a table of the jog's that is not read: 0, a first value.
const hot_cue_colour = 0;

/// One prefix byte and 600 seven-byte columns, sent in 58-byte fragments.
pub const strip_columns = 600;
pub const strip_bytes = 1 + strip_columns * 7;
pub const fragment_bytes = 58;
pub const strip_fragments = (strip_bytes + fragment_bytes - 1) / fragment_bytes;

/// The tallest column the stock program sent: 39. What a height measures, and the limit
/// the jog draws, are not measured.
pub const strip_height_most = 39;
/// copied: the strip's prefix, `80` as the stock program sends it. A strip with `90`, sent
/// by a probe, drew coloured bars in the detailed mode; the prefix's bits are not
/// understood.
const strip_prefix = 0x80;
/// copied: the colour the stock program gave most columns, RGB565 `0x00d3`. It gave a few
/// columns at the strip's start `0x001e`, perhaps the part played; not understood.
const strip_colour: u16 = 0x00d3;

/// A strip ready to send: its bytes, and the load it is of.
pub const Strip = struct {
    of: u32,
    bytes: [strip_bytes]u8,

    /// The strip of load `of` with these columns' heights, each held to the tallest seen.
    pub fn init(out: *Strip, of: u32, heights: *const [strip_columns]u8) void {
        out.of = of;
        out.bytes[0] = strip_prefix;
        for (heights, 0..) |h, i| {
            const column = out.bytes[1 + 7 * i ..][0..7];
            std.mem.writeInt(u16, column[0..2], strip_colour, .little);
            // bytes 2, 3 and 6 zero; 5 the inner height, 0 as the stock program sends it
            column[2..].* = .{ 0, 0, @min(h, strip_height_most), 0, 0 };
        }
    }
};

/// What a frame's first record carries. Each case is written by one function, and its
/// record's kind byte comes from one switch.
pub const Body = union(enum) {
    status: View,
    /// The cue points' list (kind `2d`): a reference time, a count, entries of five bytes. Sent
    /// empty, all zeros: the program has no cue points. A count above ten would overrun the
    /// jog's own storage: never sent.
    cue_points,
    /// The memory's hot cues (kind `30`): the track's whole time, then eight entries of six
    /// bytes. Sent empty.
    memory_hot_cues,
    /// The current hot cues (kind `3f`): the track's whole time in its first four bytes, then
    /// eight entries of six bytes, a hot cue each: its state, its colour's index, its time.
    /// Null sends all zeros, which clears the jog's list.
    hot_cues: ?HotList,
    /// The waveform strip cleared: one fragment of `80` and zeros (documented).
    strip_clear,
    /// The artwork cleared: one fragment, a length of zero (documented).
    artwork_clear,
    /// One fragment of the waveform strip, of `strip_fragments`.
    strip: Fragment,
    /// One fragment of the artwork: a three-byte length, then the JPEG (documented).
    artwork: Fragment,
};

/// One fragment of a record sent in fragments: its place, from 0, of `count`, and its 58
/// bytes, the last fragment's padded with zeros.
pub const Fragment = struct {
    index: u16,
    count: u16,
    data: [fragment_bytes]u8,
};

/// A picture to show on the jog: a JPEG embedded in the loaded file, passed through as it is
/// with the load it is of and a number that moves each time the thread takes
/// a picture, so that one arriving late for the same load is sent again.
pub const Picture = struct {
    of: u32,
    serial: u32,
    jpeg: []const u8,

    /// Fragments of its record: a three-byte length, then the JPEG.
    pub fn fragments(self: Picture) u16 {
        return @intCast((3 + self.jpeg.len + fragment_bytes - 1) / fragment_bytes);
    }
};

/// The side of a JPEG the jog was seen to show (documented: a 240 x 240 baseline JPEG).
pub const picture_side = 240;

/// Whether `jpeg` is of the form the jog was seen to show: a baseline JPEG (SOF0) of 240 x
/// 240, eight bits, YCbCr 4:2:0 (the first component sampled 2 x 2, the others 1 x 1), with
/// no restart interval. Read from the markers before the scan alone, never decoded; other
/// forms are not known to show, and are not sent (spec/jog-display.md, "The artwork (`33`)").
pub fn pictureFits(jpeg: []const u8) bool {
    if (jpeg.len < 4 or jpeg[0] != 0xff or jpeg[1] != 0xd8) return false;
    var at: usize = 2;
    var baseline = false;
    // each segment moves `at` on by at least four bytes: the loop ends within the bytes
    while (at + 4 <= jpeg.len) {
        if (jpeg[at] != 0xff) return false;
        const marker = jpeg[at + 1];
        // fill bytes before a marker
        if (marker == 0xff) {
            at += 1;
            continue;
        }
        const len = std.mem.readInt(u16, jpeg[at + 2 ..][0..2], .big);
        if (len < 2 or at + 2 + len > jpeg.len) return false;
        const seg = jpeg[at + 4 .. at + 2 + len];
        switch (marker) {
            0xc0 => {
                if (seg.len != 6 + 3 * 3) return false;
                const height = std.mem.readInt(u16, seg[1..3], .big);
                const width = std.mem.readInt(u16, seg[3..5], .big);
                if (seg[0] != 8 or height != picture_side or width != picture_side or seg[5] != 3) return false;
                if (seg[6 + 1] != 0x22 or seg[9 + 1] != 0x11 or seg[12 + 1] != 0x11) return false;
                baseline = true;
            },
            // any other frame's start: extended, progressive, lossless, arithmetic
            0xc1...0xc3, 0xc5...0xc7, 0xc9...0xcb, 0xcd...0xcf => return false,
            // a restart interval other than none
            0xdd => if (seg.len != 2 or std.mem.readInt(u16, seg[0..2], .big) != 0) return false,
            // the scan: everything that decides is before it
            0xda => return baseline,
            else => {},
        }
        at += 2 + len;
    }
    return false;
}

/// One record, with the record number the jog sees: a number moves with each new record,
/// and a frame sent again repeats it.
pub const Record = struct {
    number: u16,
    /// Whether the jog holds a track: said in the header of every frame (byte 6), whatever
    /// its record. A status's view says the same.
    held: bool,
    body: Body,
};

fn kindOf(body: Body) u8 {
    return switch (body) {
        .status => 0x21,
        .cue_points => 0x2d,
        .memory_hot_cues => 0x30,
        .hot_cues => 0x3f,
        .strip_clear => 0x2c,
        .artwork_clear => 0x33,
        .strip => 0x2c,
        .artwork => 0x33,
    };
}

fn sideOf(deck: board.Deck) u8 {
    return switch (deck) {
        .left => 0x10,
        .right => 0x20,
    };
}

/// The display mode's two bits, header byte 4 bits 4 and 5 (`setJogDispMode`).
fn modeOf(mode: Mode) u8 {
    return switch (mode) {
        .info => 0,
        .simple => 1,
        .artwork => 2,
    };
}

/// Status byte 14: bit 3 always set, bit 2 standing at the cue, bit 1 paused, bit 0 slip
/// holding the deck away, which opens the slip time (46 to 49) to the jog. With no track, as
/// the stock program sends it, `08`.
fn transportOf(track: Track) u8 {
    return switch (track) {
        .empty => 0x08,
        .loaded => |l| @as(u8, switch (l.transport) {
            .cued => 0x0c,
            .playing => 0x08,
            .paused => 0x0a,
        }) | @intFromBool(l.slip != null),
    };
}

// The header, bytes 0 to 7 (xz-linux, xz/docs/mculink/spec/jog.md, "The header"): each
// field named, its value what the program sends.

/// Header byte 0 bit 7: the jog's standby. One way: the jog then puts out its backlight, its
/// ring and its four lights and ends its display's task, and nothing brings the display back
/// short of the jog's reset, which is a power cycle. Nothing in this program asks it.
pub const JogStandby = enum(u1) { not_asked = 0, before_power_down = 1 };
const jog_standby: JogStandby = .not_asked;

/// Header byte 0: the standby (bit 7). Bit 6, a change of which re-arms the jog's link, is
/// never set; the test pattern (bit 4) and the screen saver (bit 2) are off; bit 1, the Jog
/// light has a value, is 0 (the stock program sets it in its first few frames only); bit 0,
/// a display mode, 0.
fn header0() u8 {
    return @as(u8, @backingInt(jog_standby)) << 7;
}

/// Header byte 1: PC control, the PC's application certified, USB-B connected, PC control's
/// deck 3 or 4, the calibration's save, the test pattern's number: all 0, as the stock
/// program runs alone. Byte 2, the calibration values, and byte 3, the Jog light's value: 0.
const header_1: u8 = 0;

/// Header byte 4 bits 0 to 3: the pads' and buttons' brightness less one; 2, as captured
/// (2 and 3 light the four key lights fully, any other value half).
const button_brightness_less_one: u8 = 2;
/// Header byte 5: the display's brightness less one (bits 4 to 7) and the ring's brightness
/// (bits 0 to 3): 2 and 2, as captured.
const display_brightness_less_one: u8 = 2;
const ring_brightness: u8 = 2;

/// Header byte 6 bits 0 to 3: the PLAY, CUE, LOOP IN and LOOP OUT lights, set from the deck's
/// state by core's lights (`control/jog_view.zig`, `lightsAt`) and given to `frame`.
pub const Lights = packed struct(u8) {
    play: bool = false,
    cue: bool = false,
    loop_in: bool = false,
    loop_out: bool = false,
    _: u4 = 0,
};

/// Header byte 7: the JogRing light (bit 0), the Vinyl light (bit 1), the deck's SLIP on
/// (bit 2), and the "RT display" flag (bit 7), which the jog takes for its backlight's gate:
/// 0 forces the backlight off.
fn header7(slip: bool) u8 {
    return 0x01 | 0x02 | 0x80 | @as(u8, @intFromBool(slip)) << 2;
}

/// A frame made dark, for standby: header byte 7 clear (the backlight's gate off, the ring
/// and Vinyl lights off) and byte 6's four lights off. Not header byte 0 bit 7, the jog's
/// own standby, which only a reset of the jog undoes.
pub fn darken(out: *[frame_len]u8) void {
    out[6] = 0;
    out[7] = 0;
}

/// The first record's header, documented.
const record_head = [2]u8{ 0x01, 0x40 };
/// The second record's header: its place (bit 0), the second path (byte 77 bit 7), length 64.
const second_head = [2]u8{ 0x01, 0xc0 };

// The status record's fields (jog.md, "The status record"), named, with the values the
// program sends; those the program has no source for yet are as the stock program sent them.

/// Status byte 15: on air (bit 1, the mixer's on-air flag blinking every 500 ms), auto cue
/// (bit 2), the remaining-time mode (bit 3), the jog touched (bit 4). Auto cue set, as at rest.
const status_15: u8 = 0x04;
/// Status byte 16: master tempo (bit 2) and the tempo range (bits 4 to 6, a `Range`). Master
/// tempo is never set: no deck keeps a track's pitch as its tempo moves.
fn status16(range: Range) u8 {
    return @as(u8, @backingInt(range)) << 4;
}
/// Status byte 17: vinyl mode (bits 0, 1), the deck's SLIP on (bit 3), synced (bits 4, 5),
/// the master's colour mode (bits 6, 7; `01` not the master). Vinyl mode 1 and not the master.
fn status17(slip: bool) u8 {
    return 0x41 | @as(u8, @intFromBool(slip)) << 3;
}
/// Status byte 18: the cue countdown running (bits 0, 1), quantize (bit 3), its beat value
/// (bits 4 to 7). copied: `01`, as captured; the jog does not read it.
const status_18: u8 = 0x01;
/// Status byte 21, the validity flags, as jog.md names them. Captured: `5e` no track, `de` a
/// track before its BPM, `fe` with one.
const Validity = packed struct(u8) {
    _: u1 = 0,
    /// Bit 1: always set; jog.md names it no further.
    set_1: bool = true,
    /// Bit 2, the cue is valid: set, as captured, with a cue or without.
    cue: bool = true,
    /// Bit 3, the loop is valid: set, as captured, with a loop or without.
    loop: bool = true,
    /// Bit 4, which the host names "no tempo BPM": set in every frame captured, with a BPM
    /// or without, so set, as captured.
    no_tempo_bpm: bool = true,
    /// Bit 5: the BPM is valid.
    bpm: bool = false,
    /// Bit 6: always set; jog.md names it no further.
    set_6: bool = true,
    /// Bit 7: a track's device is chosen, so the times are valid.
    times: bool = false,
};

fn status21(track: Track) u8 {
    return @bitCast(switch (track) {
        .empty => Validity{},
        .loaded => |l| Validity{ .times = true, .bpm = l.bpm != null },
    });
}
/// Status byte 22: the beat loop's index, 1 to 22, bits 0 to 6; bit 7 set when there is none.
const no_beat_loop: u8 = 0x80;
/// Status bytes 31 and 32: the track's number, low byte first. copied: 1, the program has no
/// track numbers; the jog does not read it.
const track_number: u16 = 1;
/// Status bytes 50 and 51: the BPM in another form, and with none `99 95`; 59 and 60, the
/// track's own BPM, with none `99 59`. The jog reads neither.
const no_bpm_50 = [2]u8{ 0x99, 0x95 };
const no_bpm_59 = [2]u8{ 0x99, 0x59 };
/// A BPM's 12 bits, in 33 and 34 and in 59 and 60.
const bpm_bits_most: u16 = 0x0fff;
/// Byte 60's high nibble, by jog.md the track's own BPM's hundredths digit: copied, `5` in
/// every capture whatever the BPM.
const own_bpm_hundredths: u16 = 5;
/// Status bytes 55 and 56: the cue countdown's value; none.
const no_cue_countdown = [2]u8{ 0xff, 0xff };
/// Status byte 72: the key's index (bits 0 to 5) and two bits of its table. copied: 0 with no
/// track, 2 with one, as captured; the program has no key.
fn keyIndex(track: Track) u8 {
    return switch (track) {
        .empty => 0x00,
        .loaded => 0x02,
    };
}
/// Status byte 73: always 13.
const status_73: u8 = 13;

// The second record's fields (jog.md, "The second record"): drawn by the jog only in its PC
// control view, sent and kept as the stock program runs alone.
/// Byte 82: the logo on (bit 5); the Slip light (bit 0), on with the deck's SLIP.
fn logoAndSlip(slip: bool) u8 {
    return 0x20 | @as(u8, @intFromBool(slip));
}
/// Byte 83 bit 0 the Vinyl light, byte 84 bit 0 the JogRing light: both on.
const vinyl_and_ring = [2]u8{ 0x01, 0x01 };
/// Bytes 93 and 94: the Jog light's value, 7 bits a byte, low first; `7f 7f` none.
const no_jog_light = [2]u8{ 0x7f, 0x7f };

/// The minute, second and millisecond form of a time: the playhead's, the length's and
/// the `3f` record's. Minutes past 255 are not measured; a longer time is held there.
pub fn writeClock(out: *[4]u8, ms: Ms) void {
    const most: Ms = 255 * 60_000 + 59_999;
    const t = @min(ms, most);
    out[0] = @intCast(t / 60_000);
    out[1] = @intCast(t / 1000 % 60);
    std.mem.writeInt(u16, out[2..4], @intCast(t % 1000), .little);
}

/// A `3f`'s data: the whole time, then an entry a hot cue, in the hot cues' order. One not
/// set is left zeros, state 0.
fn writeHotCues(out: *[fragment_bytes]u8, list: HotList) void {
    writeClock(out[0..4], list.whole);
    for (list.at, 0..) |at, i| if (at) |ms| {
        const entry = out[4 + 6 * i ..][0..6];
        entry[0] = hot_cue_set;
        entry[1] = hot_cue_colour;
        writeClock(entry[2..6], ms);
    };
}

/// The three-byte form of the cue and the loop: milliseconds, little endian, in the low
/// 23 bits; the 24th is the loop start's flag. A later time is held to the most 23 bits
/// hold (139 minutes); positions past 18 s are not measured.
fn writeThree(out: *[3]u8, ms: Ms, flag: bool) void {
    const v: u24 = @intCast(@min(ms, 0x7f_ffff));
    std.mem.writeInt(u24, out, v | (if (flag) @as(u24, 0x80_0000) else 0), .little);
}

const none_three = [3]u8{ 0xff, 0xff, 0xff };

/// The tempo heard, in hundredths of a BPM: the track's own at the deck's tempo.
fn heard(bpm: u16, tempo: i16) u32 {
    const scaled = @as(i64, bpm) * (10_000 + @as(i64, tempo));
    return @intCast(@max(0, @divTrunc(scaled, 10_000)));
}

/// The status record's fields, bytes 14 to 75 of the frame.
fn writeStatus(r: *[frame_len]u8, view: View, slip: bool) void {
    r[14] = transportOf(view.track);
    r[15] = status_15;
    r[16] = status16(view.range);
    r[17] = status17(slip);
    r[18] = status_18;
    r[21] = status21(view.track);
    r[22] = no_beat_loop;
    // 35 and 36: the tempo's rate, signed hundredths of a percent, low byte first
    std.mem.writeInt(i16, r[35..37], view.tempo, .little);
    r[55..57].* = no_cue_countdown;
    r[72] = keyIndex(view.track);
    r[73] = status_73;
    switch (view.track) {
        .empty => {
            r[37..40].* = none_three;
            r[40..43].* = none_three;
            r[43..46].* = none_three;
            r[50..52].* = no_bpm_50;
            r[59..61].* = no_bpm_59;
            r[67..70].* = none_three;
        },
        .loaded => |l| {
            // 23 to 26: the time shown; 27 to 30: the track's whole time
            writeClock(r[23..27], l.playhead);
            writeClock(r[27..31], l.length);
            std.mem.writeInt(u16, r[31..33], track_number, .little);
            // The loop's start; with no loop the cue point and the flag (two captures),
            // or none.
            if (l.loop) |loop| {
                writeThree(r[37..40], loop.start, false);
                writeThree(r[40..43], loop.end, false);
            } else {
                if (l.cue) |cue| writeThree(r[37..40], cue, true) else r[37..40].* = none_three;
                r[40..43].* = none_three;
            }
            if (l.cue) |cue| writeThree(r[43..46], cue, false) else r[43..46].* = none_three;
            // 46 to 49: the slip time, where the track would be; the jog reads it only with
            // byte 14's bit. The stock program sends the playhead there with slip off
            writeClock(r[46..50], l.slip orelse l.playhead);
            if (l.bpm) |bpm| {
                // 33 and 34: the BPM heard, its whole part in 12 bits low byte first, its
                // tenths digit in 34's high nibble
                const h = heard(bpm, view.tempo);
                const whole: u16 = @intCast(@min(h / 100, bpm_bits_most));
                const tenths_digit: u8 = @intCast(h / 10 % 10);
                r[33] = @truncate(whole);
                r[34] = @as(u8, @intCast(whole >> 8)) | tenths_digit << 4;
                // 50 and 51: the BPM in the other form, whole part first; 51 not known,
                // written 0. 59 and 60: the track's own in tenths, 12 bits low byte first,
                // then 60's high nibble
                r[50] = @intCast(@min(bpm / 100, 255));
                r[51] = 0;
                const own_tenths: u16 = @min(bpm / 10, bpm_bits_most);
                std.mem.writeInt(u16, r[59..61], own_bpm_hundredths << 12 | own_tenths, .little);
            } else {
                r[50..52].* = no_bpm_50;
                r[59..61].* = no_bpm_59;
            }
            // 67 to 69, 70, 71: the cue marker's place, kind and colour; zeros, as the stock
            // program sent them with no cue set by hand, until CUE is bound
        },
    }
}

/// One fragment's envelope, bytes 14 to 17: the fragment's number from 1 and the count,
/// each little endian. Every record of `Body` but the status is one fragment of one.
fn writeOneFragment(r: *[frame_len]u8) void {
    std.mem.writeInt(u16, r[14..16], 1, .little);
    std.mem.writeInt(u16, r[16..18], 1, .little);
}

/// The frame for `record`, to deck `deck`'s jog, in `mode`, with `lights` lit and the deck's
/// SLIP as `slip` says; its counter and check left zero, for the driver.
pub fn frame(record: Record, deck: board.Deck, mode: Mode, lights: Lights, slip: bool, out: *[frame_len]u8) void {
    out.* = @splat(0);
    out[0] = header0();
    out[1] = header_1;
    out[4] = button_brightness_less_one | modeOf(mode) << 4;
    out[5] = display_brightness_less_one << 4 | ring_brightness;
    out[6] = @bitCast(lights);
    out[7] = header7(slip);

    switch (record.body) {
        .status => |view| std.debug.assert(record.held == (view.track == .loaded)),
        else => {},
    }
    out[8..10].* = record_head;
    std.mem.writeInt(u16, out[10..12], record.number, .big);
    out[12] = sideOf(deck);
    out[13] = kindOf(record.body);
    switch (record.body) {
        .status => |view| writeStatus(out, view, slip),
        .cue_points, .memory_hot_cues, .artwork_clear => writeOneFragment(out),
        .hot_cues => |list| {
            writeOneFragment(out);
            if (list) |l| writeHotCues(out[18..76], l);
        },
        .strip_clear => {
            writeOneFragment(out);
            out[18] = 0x80;
        },
        .strip, .artwork => |f| {
            std.mem.writeInt(u16, out[14..16], f.index + 1, .little);
            std.mem.writeInt(u16, out[16..18], f.count, .little);
            out[18..76].* = f.data;
        },
    }

    out[76..78].* = second_head;
    out[80] = sideOf(deck);
    out[82] = logoAndSlip(slip);
    out[83..85].* = vinyl_and_ring;
    out[93..95].* = no_jog_light;
}

/// What is to be sent of the load the view shows: a strip, a picture or hot cues of another,
/// nothing.
fn ofLoad(track: Track, sends: Sender.Sends) Sender.Sends {
    const id = switch (track) {
        .empty => return .{},
        .loaded => |l| l.id,
    };
    return .{
        .strip = if (sends.strip) |st| (if (st.of == id) st else null) else null,
        .picture = if (sends.picture) |p| (if (p.of == id) p else null) else null,
        .hot_cues = if (sends.hot_cues) |h| (if (h.of == id) h else null) else null,
    };
}

/// Which records go to one jog, in the stock program's order (spec/jog-display.md, "Which
/// record goes next"): with no track, a status in every frame. At a load, `2d`, `30`, an empty
/// `3f`, the strip and the artwork cleared, then the status. While a track is loaded,
/// rounds of the status, `2d`, `30` and `3f`, the `3f` carrying the track's whole time and
/// the deck's hot cues as they stand. A track let go: the strip and the artwork cleared, which no
/// capture shows, then a status in every frame.
///
/// Fixed size and nothing queued: each call says one record, from the view as it is.
pub const Sender = struct {
    /// The next record's number.
    number: u16 = 0,
    at: At = .empty,
    /// The load the jog was last told of, and the hot cues' list a `3f` last carried of it;
    /// null until one has.
    told: ?u32 = null,
    hot_told: ?HotList = null,
    /// The strip's next fragment while one is being sent; and whether the strip of the
    /// present load has been begun.
    strip_run: ?u16 = null,
    strip_begun: bool = false,
    /// The artwork's next fragment while one is being sent; and the picture's number
    /// whose sending was begun.
    art_run: ?u16 = null,
    art_begun: ?u32 = null,

    pub const At = union(enum) {
        /// No track: a status every frame.
        empty,
        /// A track loaded or let go: the records that tell the jog, in order.
        changing: Change,
        /// A track held: the round.
        round: Round,
    };

    pub const Change = enum { cue_points, memory_hot_cues, hot_cues, strip_clear, artwork_clear, unloading_strip, unloading_artwork };
    pub const Round = enum { status, cue_points, memory_hot_cues, hot_cues };

    /// What there is to send beside the status, each when it is ready.
    pub const Sends = struct {
        strip: ?*const Strip = null,
        picture: ?Picture = null,
        /// The deck's hot cues as it last said them, and the load they are of.
        hot_cues: ?Hot = null,
    };

    pub const Hot = struct { of: u32, at: HotCues };

    /// The record for the next frame to this jog. A strip or a picture of another load than
    /// the view's is not sent.
    pub fn next(self: *Sender, view: View, sends: Sends) Record {
        self.follow(view.track);
        const body: Body = switch (self.at) {
            .empty => .{ .status = view },
            .changing => |c| self.change(c),
            .round => |r| self.round(r, view, ofLoad(view.track, sends)),
        };
        const record: Record = .{ .number = self.number, .held = view.track == .loaded, .body = body };
        self.number +%= 1;
        return record;
    }

    /// A new load, or a track let go, starts the records that tell the jog, whatever was
    /// being sent.
    fn follow(self: *Sender, track: Track) void {
        switch (track) {
            .empty => if (self.told != null) {
                self.told = null;
                self.at = .{ .changing = .unloading_strip };
            },
            .loaded => |l| if (self.told != l.id) {
                self.told = l.id;
                self.hot_told = null;
                self.strip_run = null;
                self.strip_begun = false;
                self.art_run = null;
                self.art_begun = null;
                self.at = .{ .changing = .cue_points };
            },
        }
    }

    fn change(self: *Sender, c: Change) Body {
        const body: Body, const after: At = switch (c) {
            .cue_points => .{ .cue_points, .{ .changing = .memory_hot_cues } },
            .memory_hot_cues => .{ .memory_hot_cues, .{ .changing = .hot_cues } },
            .hot_cues => .{ .{ .hot_cues = null }, .{ .changing = .strip_clear } },
            .strip_clear => .{ .strip_clear, .{ .changing = .artwork_clear } },
            .artwork_clear => .{ .artwork_clear, .{ .round = .status } },
            .unloading_strip => .{ .strip_clear, .{ .changing = .unloading_artwork } },
            .unloading_artwork => .{ .artwork_clear, .empty },
        };
        self.at = after;
        return body;
    }

    /// A round: the status, then three records, `2d`, `30` and `3f`, the `3f` the track's
    /// whole time and its hot cues as they stand. While a strip or the artwork is being sent
    /// its fragments take the three places, the strip's first; the status keeps its place in
    /// every round, and so does a `3f` whose list is not the one last sent: the first after
    /// a load, and one after a hot cue is set, moved or cleared. A picture taken again for
    /// the same load is sent again from its start.
    fn round(self: *Sender, r: Round, view: View, sends: Sends) Body {
        if (sends.strip != null and !self.strip_begun) {
            self.strip_begun = true;
            self.strip_run = 0;
        }
        if (sends.picture) |p| if (self.art_begun != p.serial) {
            self.art_begun = p.serial;
            self.art_run = 0;
        };
        const after: Round, const own: Body = switch (r) {
            .status => .{ .cue_points, .{ .status = view } },
            .cue_points => .{ .memory_hot_cues, .cue_points },
            .memory_hot_cues => .{ .hot_cues, .memory_hot_cues },
            .hot_cues => .{ .status, .{ .hot_cues = listOf(view.track, sends.hot_cues) } },
        };
        self.at = .{ .round = after };
        switch (r) {
            .status => return own,
            .hot_cues => if (!std.meta.eql(self.hot_told, own.hot_cues)) {
                self.hot_told = own.hot_cues;
                return own;
            },
            .cue_points, .memory_hot_cues => {},
        }
        return self.fragment(sends) orelse own;
    }

    /// The next fragment of what is being sent: the strip's, then the artwork's.
    fn fragment(self: *Sender, sends: Sends) ?Body {
        if (sends.strip) |s| if (self.strip_run) |i| {
            var f: Fragment = .{ .index = i, .count = strip_fragments, .data = @splat(0) };
            const from = @as(usize, i) * fragment_bytes;
            const to = @min(from + fragment_bytes, strip_bytes);
            @memcpy(f.data[0 .. to - from], s.bytes[from..to]);
            self.strip_run = if (i + 1 < strip_fragments) i + 1 else null;
            return .{ .strip = f };
        };
        if (sends.picture) |p| if (self.art_run) |i| {
            const count = p.fragments();
            var f: Fragment = .{ .index = i, .count = count, .data = @splat(0) };
            // the record's bytes: the JPEG's length in three bytes, little endian, then it
            for (&f.data, @as(usize, i) * fragment_bytes..) |*b, at| b.* = if (at < 3)
                @truncate(p.jpeg.len >> @intCast(8 * at))
            else if (at - 3 < p.jpeg.len)
                p.jpeg[at - 3]
            else
                0;
            self.art_run = if (i + 1 < count) i + 1 else null;
            return .{ .artwork = f };
        };
        return null;
    }

    /// The list of the track shown: its whole time, and its hot cues when there are any said.
    fn listOf(track: Track, hot: ?Hot) ?HotList {
        return switch (track) {
            .empty => null,
            .loaded => |l| .{ .whole = l.length, .at = if (hot) |h| h.at else @splat(null) },
        };
    }
};

const testing = std.testing;

const hex = @import("hex.zig").hex;

/// The one captured sample, and why it is here: the only honest witness that the status
/// record's fields are where this file writes them is a frame the stock program sent to a
/// jog that took it. The left jog, in SIMPLE, a track loaded and paused at its cue: 5:19.713
/// long, the cue and the playhead at 140 ms, its tempo 83.00 BPM, the slider at its centre.
/// Record number 0x6db7, frame counter 0x3991 (the stock program's). From a capture of a
/// load on the left deck at 289.248 s, each group of four bytes
/// reversed to the driver's order.
const witness = hex("0000000012220f8301406db710210c044041010000fe8000008c000513c90201" ++
    "00530000008c0080ffffff8c000000008c005302000000ffff00003e53000000" ++
    "0000000000000000020d000001c03991100020010100000000000000007f7f00" ++
    "0000000000000000000000000000000000000000000000000000000000000000" ++
    "00000000000000000000000000000000342a0000");

test "the captured status frame is rebuilt from its view, but for the byte copied that moves and the driver's counter and check" {
    var out: [frame_len]u8 = undefined;
    // the capture's deck was at its widest range, master tempo off
    const view: View = .{ .tempo = 0, .range = .wide, .track = .{ .loaded = .{
        .id = 1,
        .transport = .cued,
        .playhead = 140,
        .length = 5 * 60_000 + 19_713,
        .cue = 140,
        .bpm = 8300,
    } } };
    // the four lights, PLAY caught lit in its blink at the cue
    frame(.{ .number = 0x6db7, .held = true, .body = .{ .status = view } }, .left, .simple, .{ .play = true, .cue = true, .loop_in = true, .loop_out = true }, false, &out);
    // byte 51: the byte not known that moves with the track
    var expected = witness;
    expected[51] = 0x00;
    // the counter and the check: the driver's, left zero
    @memset(expected[78..80], 0);
    @memset(expected[144..148], 0);
    try testing.expectEqualSlices(u8, &expected, &out);
    try testing.expectEqual(@as(u8, 0x02), witness[51]);
}

test "a time in the clock form: minutes, seconds, then milliseconds little endian; held at 255 minutes" {
    var c: [4]u8 = undefined;
    writeClock(&c, 3 * 60_000 + 37_191);
    try testing.expectEqualSlices(u8, &.{ 3, 37, 0xbf, 0x00 }, &c);
    writeClock(&c, 0);
    try testing.expectEqualSlices(u8, &.{ 0, 0, 0, 0 }, &c);
    writeClock(&c, 59_999);
    try testing.expectEqualSlices(u8, &.{ 0, 59, 0xe7, 0x03 }, &c);
    writeClock(&c, std.math.maxInt(Ms));
    try testing.expectEqualSlices(u8, &.{ 255, 59, 0xe7, 0x03 }, &c);
}

/// The lights a deck holding a track at rest shows: CUE, LOOP IN and LOOP OUT.
const held_lights: Lights = .{ .cue = true, .loop_in = true, .loop_out = true };

/// The counter and the check, the driver's to stamp, left zero.
fn expectUnstamped(out: *const [frame_len]u8) !void {
    try testing.expectEqualSlices(u8, &.{ 0, 0 }, out[78..80]);
    try testing.expectEqualSlices(u8, &@as([4]u8, @splat(0)), out[144..148]);
}

fn statusOf(view: View, deck: board.Deck) [frame_len]u8 {
    var out: [frame_len]u8 = undefined;
    const lights: Lights = if (view.track == .loaded) held_lights else .{ .loop_in = true, .loop_out = true };
    frame(.{ .number = 7, .held = view.track == .loaded, .body = .{ .status = view } }, deck, .info, lights, false, &out);
    return out;
}

test "status byte 16 is the deck's tempo range in bits 4 to 6, and master tempo's bit never set" {
    for ([_]struct { Range, u8 }{ .{ .six, 0x10 }, .{ .ten, 0x20 }, .{ .sixteen, 0x30 }, .{ .wide, 0x40 } }) |r| {
        for (std.enums.values(board.Deck)) |deck| try testing.expectEqual(r[1], statusOf(.{ .range = r[0] }, deck)[16]);
    }
    // a view that says nothing of the range: 10
    try testing.expectEqual(@as(u8, 0x20), statusOf(.{}, .left)[16]);
}

test "no track: the transport 08, no length, every position none, no tempo; the slider's offset still sent" {
    const out = statusOf(.{ .tempo = 25 }, .right);
    try expectUnstamped(&out);
    try testing.expectEqual(@as(u8, 0x20), out[12]);
    try testing.expectEqual(@as(u8, 0x21), out[13]);
    try testing.expectEqual(@as(u8, 0x08), out[14]);
    try testing.expectEqual(@as(u8, 0x5e), out[21]);
    try testing.expectEqualSlices(u8, &.{ 0, 0, 0, 0, 0, 0, 0, 0, 0 }, out[23..32]);
    try testing.expectEqualSlices(u8, &.{ 0x19, 0x00 }, out[35..37]);
    try testing.expectEqualSlices(u8, &(none_three ++ none_three ++ none_three), out[37..46]);
    try testing.expectEqualSlices(u8, &.{ 0x99, 0x95 }, out[50..52]);
    try testing.expectEqualSlices(u8, &.{ 0x99, 0x59 }, out[59..61]);
    try testing.expectEqualSlices(u8, &none_three, out[67..70]);
    try testing.expectEqual(@as(u8, 0x02), out[4]);
    // at rest, as the stock cold start's frames: byte 6 0c, 7 83
    try testing.expectEqualSlices(u8, &.{ 0x0c, 0x83 }, out[6..8]);
}

test "a track playing at a slider's offset: the tempo heard, its hundredths as two digits, the track's own in tenths" {
    const out = statusOf(.{ .tempo = 25, .track = .{ .loaded = .{
        .id = 3,
        .transport = .playing,
        .playhead = 10_932,
        .length = 3 * 60_000 + 37_191,
        .cue = 10_924,
        .bpm = 12_000,
    } } }, .right);
    try testing.expectEqual(@as(u8, 0x08), out[14]);
    try testing.expectEqualSlices(u8, &.{ 0, 10, 0xa4, 0x03 }, out[23..27]);
    try testing.expectEqual(@as(u8, 120), out[33]); // 120.30 heard
    try testing.expectEqual(@as(u8, 0x30), out[34]);
    try testing.expectEqual(@as(u8, 120), out[50]);
    try testing.expectEqualSlices(u8, &.{ 0xb0, 0x54 }, out[59..61]); // 1200 tenths, top four 5
    // no loop: its start is the cue with the flag, its end none
    try testing.expectEqualSlices(u8, &.{ 0xac, 0x2a, 0x80 }, out[37..40]);
    try testing.expectEqualSlices(u8, &none_three, out[40..43]);
    try testing.expectEqualSlices(u8, &.{ 0xac, 0x2a, 0x00 }, out[43..46]);
    try testing.expectEqualSlices(u8, out[23..27], out[46..50]);
    try testing.expectEqual(@as(u8, 0x0e), out[6]);
}

test "each transport its byte; a loop held its start and end with no flag; a slider below centre negative" {
    var l: Loaded = .{ .id = 1, .transport = .paused, .playhead = 0, .length = 60_000, .cue = 500, .loop = .{ .start = 15_567, .end = 17_567 } };
    var out = statusOf(.{ .tempo = -800, .track = .{ .loaded = l } }, .left);
    try testing.expectEqual(@as(u8, 0x0a), out[14]);
    try testing.expectEqualSlices(u8, &.{ 0xcf, 0x3c, 0x00 }, out[37..40]);
    try testing.expectEqualSlices(u8, &.{ 0x9f, 0x44, 0x00 }, out[40..43]);
    try testing.expectEqual(@as(i16, -800), std.mem.readInt(i16, out[35..37], .little));
    l.transport = .cued;
    l.cue = null;
    l.loop = null;
    out = statusOf(.{ .track = .{ .loaded = l } }, .left);
    try testing.expectEqual(@as(u8, 0x0c), out[14]);
    try testing.expectEqualSlices(u8, &(none_three ++ none_three ++ none_three), out[37..46]);
    try testing.expectEqual(@as(u8, 0x99), out[50]);
}

test "a record of one fragment: its kind, fragment 1 of 1, its data; the second record and the check in every frame" {
    var out: [frame_len]u8 = undefined;
    frame(.{ .number = 0x6b12, .held = true, .body = .cue_points }, .left, .simple, held_lights, false, &out);
    try testing.expectEqualSlices(u8, &.{ 0x01, 0x40, 0x6b, 0x12, 0x10, 0x2d, 0x01, 0x00, 0x01, 0x00 }, out[8..18]);
    try testing.expectEqualSlices(u8, &@as([58]u8, @splat(0)), out[18..76]);
    try testing.expectEqualSlices(u8, &.{ 0x01, 0xc0, 0x00, 0x00, 0x10, 0x00, 0x20, 0x01, 0x01 }, out[76..85]);
    try testing.expectEqualSlices(u8, &.{ 0x7f, 0x7f }, out[93..95]);
    try expectUnstamped(&out);
    try testing.expectEqualSlices(u8, &.{ 0, 0 }, out[146..148]);

    // a track's whole time with no hot cue: the time, every entry zeros
    frame(.{ .number = 1, .held = true, .body = .{ .hot_cues = .{ .whole = 5 * 60_000 + 19_713 } } }, .left, .simple, held_lights, false, &out);
    try testing.expectEqual(@as(u8, 0x3f), out[13]);
    try testing.expectEqualSlices(u8, &.{ 0x01, 0x00, 0x01, 0x00, 0x05, 0x13, 0xc9, 0x02 }, out[14..22]);
    try testing.expect(std.mem.allEqual(u8, out[22..76], 0));
    // none at all: zeros, which clears the jog's list
    frame(.{ .number = 1, .held = true, .body = .{ .hot_cues = null } }, .left, .simple, held_lights, false, &out);
    try testing.expectEqual(@as(u8, 0x3f), out[13]);
    try testing.expect(std.mem.allEqual(u8, out[18..76], 0));
    frame(.{ .number = 1, .held = true, .body = .strip_clear }, .right, .simple, held_lights, false, &out);
    try testing.expectEqual(@as(u8, 0x2c), out[13]);
    try testing.expectEqualSlices(u8, &.{ 0x80, 0 }, out[18..20]);
    frame(.{ .number = 1, .held = true, .body = .artwork_clear }, .right, .artwork, held_lights, false, &out);
    try testing.expectEqual(@as(u8, 0x33), out[13]);
    try testing.expectEqual(@as(u8, 0x22), out[4]);
    try testing.expectEqualSlices(u8, &.{ 0, 0, 0 }, out[18..21]);
}

test "the hot cues' record: the whole time, then six bytes a hot cue in their order: set, its colour's index, its time; one not set zeros" {
    var out: [frame_len]u8 = undefined;
    // the second hot cue at 1:02.345 and the eighth at 4:59.999, of a track 5:00.000 long
    var list: HotList = .{ .whole = 300_000 };
    list.at[1] = 62_345;
    list.at[7] = 299_999;
    frame(.{ .number = 2, .held = true, .body = .{ .hot_cues = list } }, .right, .simple, held_lights, false, &out);
    try testing.expectEqualSlices(u8, &.{ 0x20, 0x3f, 0x01, 0x00, 0x01, 0x00 }, out[12..18]);
    try testing.expectEqualSlices(u8, &.{ 0x05, 0x00, 0x00, 0x00 }, out[18..22]);
    const entries = out[22..70];
    for (0..hot_cues) |i| {
        const entry = entries[6 * i ..][0..6];
        switch (i) {
            // 345 is 0x0159, 999 is 0x03e7, low byte first
            1 => try testing.expectEqualSlices(u8, &.{ 0x01, 0x00, 0x01, 0x02, 0x59, 0x01 }, entry),
            7 => try testing.expectEqualSlices(u8, &.{ 0x01, 0x00, 0x04, 0x3b, 0xe7, 0x03 }, entry),
            else => try testing.expect(std.mem.allEqual(u8, entry, 0)),
        }
    }
    // the fragment's last six bytes are no entry's
    try testing.expect(std.mem.allEqual(u8, out[70..76], 0));
    // a hot cue on the track's first frame is set, at a time of zeros
    list = .{ .whole = 300_000 };
    list.at[0] = 0;
    frame(.{ .number = 3, .held = true, .body = .{ .hot_cues = list } }, .right, .simple, held_lights, false, &out);
    try testing.expectEqualSlices(u8, &.{ 0x01, 0x00, 0x00, 0x00, 0x00, 0x00 }, out[22..28]);
}

fn kinds(sender: *Sender, view: View, comptime n: usize) [n]std.meta.Tag(Body) {
    var out: [n]std.meta.Tag(Body) = undefined;
    for (&out) |*k| k.* = sender.next(view, .{}).body;
    return out;
}

test "the sender: a status every frame with no track; the records of a load; then rounds, each with the track's whole time and its hot cues" {
    var s: Sender = .{};
    const empty: View = .{};
    try testing.expectEqualSlices(std.meta.Tag(Body), &.{ .status, .status, .status }, &kinds(&s, empty, 3));
    const loaded: View = .{ .track = .{ .loaded = .{ .id = 4, .transport = .cued, .playhead = 0, .length = 90_000 } } };
    try testing.expectEqualSlices(std.meta.Tag(Body), &.{
        .cue_points, .memory_hot_cues, .hot_cues,        .strip_clear, .artwork_clear,
        .status,     .cue_points,      .memory_hot_cues, .hot_cues,    .status,
        .cue_points, .memory_hot_cues, .hot_cues,
    }, &kinds(&s, loaded, 13));

    // the load's own 3f is empty, which clears the list of the track before; each round's
    // carries the whole time, and the hot cues said of this load: here the third, at 12 s
    var at: HotCues = @splat(null);
    at[2] = 12_000;
    var t: Sender = .{};
    var lists: [3]?HotList = @splat(.{ .whole = 1 });
    var i: usize = 0;
    for (0..13) |_| switch (t.next(loaded, .{ .hot_cues = .{ .of = 4, .at = at } }).body) {
        .hot_cues => |l| {
            lists[i] = l;
            i += 1;
        },
        else => {},
    };
    try testing.expectEqualSlices(?HotList, &.{ null, .{ .whole = 90_000, .at = at }, .{ .whole = 90_000, .at = at } }, &lists);

    // hot cues said of another load are not this track's: the whole time alone
    var u: Sender = .{};
    for (0..8) |_| _ = u.next(loaded, .{ .hot_cues = .{ .of = 3, .at = at } });
    try testing.expectEqual(@as(?HotList, .{ .whole = 90_000 }), u.next(loaded, .{ .hot_cues = .{ .of = 3, .at = at } }).body.hot_cues);
}

test "the sender: a new load midway through a round starts the load's records again; a track let go clears and goes back to statuses" {
    var s: Sender = .{};
    const first: View = .{ .track = .{ .loaded = .{ .id = 1, .transport = .playing, .playhead = 0, .length = 1000 } } };
    _ = kinds(&s, first, 7);
    const second: View = .{ .track = .{ .loaded = .{ .id = 2, .transport = .cued, .playhead = 0, .length = 2000 } } };
    try testing.expectEqualSlices(std.meta.Tag(Body), &.{ .cue_points, .memory_hot_cues, .hot_cues, .strip_clear, .artwork_clear, .status }, &kinds(&s, second, 6));
    try testing.expectEqualSlices(std.meta.Tag(Body), &.{ .strip_clear, .artwork_clear, .status, .status }, &kinds(&s, .{}, 4));
    // loaded again, then the same load told again: the round goes on, nothing is cleared
    _ = kinds(&s, second, 6);
    try testing.expectEqualSlices(std.meta.Tag(Body), &.{ .cue_points, .memory_hot_cues, .hot_cues, .status, .cue_points }, &kinds(&s, second, 5));
}

test "the sender: a hot cue set while a strip is being sent goes out in the round's own 3f, once, the strip going on round it" {
    var heights: [strip_columns]u8 = @splat(1);
    var strip: Strip = undefined;
    strip.init(4, &heights);
    var s: Sender = .{};
    const loaded: View = .{ .track = .{ .loaded = .{ .id = 4, .transport = .cued, .playhead = 0, .length = 90_000 } } };
    // the load's five records and the first round: the status, fragments 0 and 1, the list
    for (0..9) |_| _ = s.next(loaded, .{ .strip = &strip });
    // a round with nothing new: its three places are the strip's
    try testing.expect(s.next(loaded, .{ .strip = &strip }).body == .status);
    for ([_]u16{ 2, 3, 4 }) |index| try testing.expectEqual(index, s.next(loaded, .{ .strip = &strip }).body.strip.index);
    // the first hot cue set at half a second: the round's 3f is the list, not a fragment
    var at: HotCues = @splat(null);
    at[0] = 500;
    const sends: Sender.Sends = .{ .strip = &strip, .hot_cues = .{ .of = 4, .at = at } };
    try testing.expect(s.next(loaded, sends).body == .status);
    for ([_]u16{ 5, 6 }) |index| try testing.expectEqual(index, s.next(loaded, sends).body.strip.index);
    try testing.expectEqual(@as(?HotList, .{ .whole = 90_000, .at = at }), s.next(loaded, sends).body.hot_cues);
    // told: the next round's places are the strip's again, no fragment passed over
    try testing.expect(s.next(loaded, sends).body == .status);
    for ([_]u16{ 7, 8, 9 }) |index| try testing.expectEqual(index, s.next(loaded, sends).body.strip.index);
    // cleared again: the list with none, in its place
    try testing.expect(s.next(loaded, .{ .strip = &strip }).body == .status);
    for ([_]u16{ 10, 11 }) |index| try testing.expectEqual(index, s.next(loaded, .{ .strip = &strip }).body.strip.index);
    try testing.expectEqual(@as(?HotList, .{ .whole = 90_000 }), s.next(loaded, .{ .strip = &strip }).body.hot_cues);
}

test "the sender says in every record whether the jog holds a track, fragments too" {
    var s: Sender = .{};
    try testing.expect(!s.next(.{}, .{}).held);
    const loaded: View = .{ .track = .{ .loaded = .{ .id = 1, .transport = .cued, .playhead = 0, .length = 1 } } };
    for (0..9) |_| try testing.expect(s.next(loaded, .{}).held);
    // let go: the clears and the statuses after say no track
    for (0..3) |_| try testing.expect(!s.next(.{}, .{}).held);
}

test "the sender numbers each record one more than the last, and wraps" {
    var s: Sender = .{ .number = 0xffff };
    try testing.expectEqual(@as(u16, 0xffff), s.next(.{}, .{}).number);
    try testing.expectEqual(@as(u16, 0), s.next(.{}, .{}).number);
}

test "a strip: the prefix, then each column its colour, its height held to the tallest seen, the inner height and the rest zero; 73 fragments of 58" {
    var heights: [strip_columns]u8 = @splat(0);
    heights[0] = 5;
    heights[599] = 200;
    var s: Strip = undefined;
    s.init(9, &heights);
    try testing.expectEqual(@as(u32, 9), s.of);
    try testing.expectEqual(@as(usize, 4201), strip_bytes);
    try testing.expectEqual(@as(usize, 73), strip_fragments);
    try testing.expectEqual(@as(u8, 0x80), s.bytes[0]);
    try testing.expectEqualSlices(u8, &.{ 0xd3, 0x00, 0, 0, 5, 0, 0 }, s.bytes[1..8]);
    try testing.expectEqualSlices(u8, &.{ 0xd3, 0x00, 0, 0, 0, 0, 0 }, s.bytes[8..15]);
    try testing.expectEqualSlices(u8, &.{ 0xd3, 0x00, 0, 0, 39, 0, 0 }, s.bytes[strip_bytes - 7 ..]);

    // its last fragment in a frame: number 73 of 73, what is left of the strip, then zeros
    var out: [frame_len]u8 = undefined;
    var f: Fragment = .{ .index = 72, .count = strip_fragments, .data = @splat(0) };
    const rest = strip_bytes - 72 * fragment_bytes;
    @memcpy(f.data[0..rest], s.bytes[72 * fragment_bytes ..]);
    frame(.{ .number = 3, .held = true, .body = .{ .strip = f } }, .right, .simple, held_lights, false, &out);
    try testing.expectEqualSlices(u8, &.{ 0x20, 0x2c, 73, 0, 73, 0 }, out[12..18]);
    try testing.expectEqualSlices(u8, s.bytes[72 * fragment_bytes ..], out[18 .. 18 + rest]);
    try testing.expect(std.mem.allEqual(u8, out[18 + rest .. 76], 0));
}

test "the sender: a strip of the load shown takes the round's places but the status's and a changed list's, fragment by fragment, once" {
    var heights: [strip_columns]u8 = @splat(1);
    var strip: Strip = undefined;
    strip.init(4, &heights);
    var s: Sender = .{};
    const loaded: View = .{ .track = .{ .loaded = .{ .id = 4, .transport = .cued, .playhead = 0, .length = 90_000 } } };
    // the load's records first, the strip not among them
    for (0..5) |_| try testing.expect(s.next(loaded, .{ .strip = &strip }).body != .strip);
    // the first round: the status, two fragments, the list: the whole time and no hot cue
    try testing.expect(s.next(loaded, .{ .strip = &strip }).body == .status);
    try testing.expectEqual(@as(u16, 0), s.next(loaded, .{ .strip = &strip }).body.strip.index);
    try testing.expectEqual(@as(u16, 1), s.next(loaded, .{ .strip = &strip }).body.strip.index);
    try testing.expectEqual(@as(?HotList, .{ .whole = 90_000 }), s.next(loaded, .{ .strip = &strip }).body.hot_cues);
    // then three fragments a round until the 73rd, the status in each round
    var index: u16 = 2;
    var statuses: u32 = 0;
    while (index < strip_fragments) {
        switch (s.next(loaded, .{ .strip = &strip }).body) {
            .strip => |f| {
                try testing.expectEqual(index, f.index);
                index += 1;
            },
            .status => statuses += 1,
            else => return error.TestUnexpectedResult,
        }
    }
    try testing.expectEqual(@as(u32, 24), statuses);
    // sent once: the rounds go on as before
    var after: [8]std.meta.Tag(Body) = undefined;
    for (&after) |*k| k.* = s.next(loaded, .{ .strip = &strip }).body;
    for (after) |k| try testing.expect(k != .strip);

    // a strip of another load is not sent
    var other: Sender = .{};
    strip.of = 5;
    for (0..40) |_| try testing.expect(other.next(loaded, .{ .strip = &strip }).body != .strip);
}

/// The head of a JPEG, as far as its scan, with the frame's start given: SOI, an APP0, the
/// frame (`sof`, its precision, height, width and the three components' sampling), a
/// restart interval when `restart` is not null, then the scan's header.
fn jpegHead(buf: []u8, sof: u8, height: u16, width: u16, y_sampling: u8, restart: ?u16) []const u8 {
    var n: usize = 0;
    const put = struct {
        fn bytes(b: []u8, at: *usize, what: []const u8) void {
            @memcpy(b[at.*..][0..what.len], what);
            at.* += what.len;
        }
    }.bytes;
    put(buf, &n, &.{ 0xff, 0xd8 });
    put(buf, &n, &.{ 0xff, 0xe0, 0x00, 0x06, 'J', 'F', 'I', 'F' });
    put(buf, &n, &.{ 0xff, sof, 0x00, 17, 8 });
    put(buf, &n, &.{ @truncate(height >> 8), @truncate(height), @truncate(width >> 8), @truncate(width), 3 });
    put(buf, &n, &.{ 1, y_sampling, 0, 2, 0x11, 1, 3, 0x11, 1 });
    if (restart) |r| put(buf, &n, &.{ 0xff, 0xdd, 0x00, 0x04, @truncate(r >> 8), @truncate(r) });
    put(buf, &n, &.{ 0xff, 0xda, 0x00, 0x0c, 3, 1, 0, 2, 0x11, 3, 0x11, 0, 0x3f, 0 });
    return buf[0..n];
}

test "a picture fits the jog when it is a baseline JPEG of 240 x 240, YCbCr 4:2:0, with no restart interval; read from its head alone" {
    var buf: [128]u8 = undefined;
    try testing.expect(pictureFits(jpegHead(&buf, 0xc0, 240, 240, 0x22, null)));
    try testing.expect(pictureFits(jpegHead(&buf, 0xc0, 240, 240, 0x22, 0)));
    // another side, another sampling, progressive, a restart interval: not sent
    try testing.expect(!pictureFits(jpegHead(&buf, 0xc0, 500, 500, 0x22, null)));
    try testing.expect(!pictureFits(jpegHead(&buf, 0xc0, 240, 240, 0x11, null)));
    try testing.expect(!pictureFits(jpegHead(&buf, 0xc2, 240, 240, 0x22, null)));
    try testing.expect(!pictureFits(jpegHead(&buf, 0xc0, 240, 240, 0x22, 16)));
    // not a JPEG, and one cut short before its scan
    try testing.expect(!pictureFits("\x89PNG\r\n\x1a\n"));
    const whole = jpegHead(&buf, 0xc0, 240, 240, 0x22, null);
    try testing.expect(!pictureFits(whole[0 .. whole.len - 14]));
    try testing.expect(!pictureFits(whole[0..20]));
}

test "the artwork: after the strip, its record a three-byte length then the JPEG, fragment by fragment, the last padded; a picture taken again is sent again" {
    var jpeg: [100]u8 = undefined;
    for (&jpeg, 0..) |*b, i| b.* = @intCast(i);
    const loaded: View = .{ .track = .{ .loaded = .{ .id = 4, .transport = .cued, .playhead = 0, .length = 90_000 } } };
    var picture: Picture = .{ .of = 4, .serial = 1, .jpeg = &jpeg };
    try testing.expectEqual(@as(u16, 2), picture.fragments());
    var s: Sender = .{};
    var art: [4]Fragment = undefined;
    var n: usize = 0;
    for (0..20) |_| switch (s.next(loaded, .{ .picture = picture }).body) {
        .artwork => |f| {
            art[n] = f;
            n += 1;
        },
        else => {},
    };
    try testing.expectEqual(@as(usize, 2), n);
    try testing.expectEqual(@as(u16, 0), art[0].index);
    try testing.expectEqual(@as(u16, 2), art[0].count);
    try testing.expectEqualSlices(u8, &.{ 100, 0, 0 }, art[0].data[0..3]);
    try testing.expectEqualSlices(u8, jpeg[0..55], art[0].data[3..]);
    try testing.expectEqualSlices(u8, jpeg[55..], art[1].data[0..45]);
    try testing.expect(std.mem.allEqual(u8, art[1].data[45..], 0));
    var out: [frame_len]u8 = undefined;
    frame(.{ .number = 0, .held = true, .body = .{ .artwork = art[1] } }, .left, .artwork, held_lights, false, &out);
    try testing.expectEqualSlices(u8, &.{ 0x10, 0x33, 2, 0, 2, 0 }, out[12..18]);

    // taken again for the same load: sent again from its start
    picture.serial = 2;
    var again: usize = 0;
    for (0..8) |_| switch (s.next(loaded, .{ .picture = picture }).body) {
        .artwork => |f| {
            if (again == 0) try testing.expectEqual(@as(u16, 0), f.index);
            again += 1;
        },
        else => {},
    };
    try testing.expectEqual(@as(usize, 2), again);

    // with the strip ready too: the strip's fragments go first
    var heights: [strip_columns]u8 = @splat(1);
    var strip: Strip = undefined;
    strip.init(4, &heights);
    var t: Sender = .{};
    var first_art: ?usize = null;
    var last_strip: usize = 0;
    for (0..140) |i| switch (t.next(loaded, .{ .strip = &strip, .picture = picture }).body) {
        .strip => last_strip = i,
        .artwork => if (first_art == null) {
            first_art = i;
        },
        else => {},
    };
    try testing.expect(first_art.? > last_strip);
}

test "the header by name: brightness and mode in byte 4, the display's and ring's in 5, the lights given in 6, the ring, Vinyl and RT display in 7, standby never; a track with no BPM says no BPM is valid" {
    var out: [frame_len]u8 = undefined;
    frame(.{ .number = 0, .held = false, .body = .{ .status = .{} } }, .left, .artwork, .{ .loop_in = true, .loop_out = true }, false, &out);
    try testing.expectEqual(@as(u8, 0x00), out[0]);
    try testing.expectEqual(@as(u8, 0x22), out[4]);
    try testing.expectEqual(@as(u8, 0x22), out[5]);
    const lights: Lights = @bitCast(out[6]);
    try testing.expect(!lights.play and !lights.cue and lights.loop_in and lights.loop_out);
    try testing.expectEqual(@as(u8, 0x83), out[7]);
    try testing.expectEqual(@as(u8, 0x5e), out[21]);
    const held: View = .{ .track = .{ .loaded = .{ .id = 1, .transport = .cued, .playhead = 0, .length = 60_000 } } };
    frame(.{ .number = 1, .held = true, .body = .{ .status = held } }, .left, .simple, .{ .play = true, .cue = true, .loop_in = true, .loop_out = true }, false, &out);
    try testing.expectEqual(@as(u8, 0x12), out[4]);
    try testing.expectEqual(@as(u8, 0x0f), out[6]);
    try testing.expectEqual(@as(u8, 0xde), out[21]);
    try testing.expectEqual(@as(u16, 1), std.mem.readInt(u16, out[31..33], .little));
}

test "SLIP on: header byte 7 bit 2, status byte 17 bit 3 and the Slip light, byte 82 bit 0, in a status and in any other record; held away, status byte 14 bit 0 and the slip time where the motor has gone on to, else the playhead there" {
    var off: [frame_len]u8 = undefined;
    var on: [frame_len]u8 = undefined;
    const held: View = .{ .track = .{ .loaded = .{ .id = 1, .transport = .playing, .playhead = 61_250, .length = 180_000 } } };
    frame(.{ .number = 1, .held = true, .body = .{ .status = held } }, .left, .simple, held_lights, false, &off);
    frame(.{ .number = 1, .held = true, .body = .{ .status = held } }, .left, .simple, held_lights, true, &on);
    try testing.expectEqual(@as(u8, 0x83), off[7]);
    try testing.expectEqual(@as(u8, 0x87), on[7]);
    try testing.expectEqual(@as(u8, 0x41), off[17]);
    try testing.expectEqual(@as(u8, 0x49), on[17]);
    try testing.expectEqual(@as(u8, 0x20), off[82]);
    try testing.expectEqual(@as(u8, 0x21), on[82]);
    // SLIP on and nothing holding the deck away: byte 14 as without, the playhead in 46 to 49
    try testing.expectEqual(@as(u8, 0x08), on[14]);
    try testing.expectEqualSlices(u8, on[23..27], on[46..50]);
    for (on, off, 0..) |with, without, i| if (i != 7 and i != 17 and i != 82) try testing.expectEqual(without, with);
    // a record that is no status says the header's bit and the light all the same
    frame(.{ .number = 2, .held = true, .body = .cue_points }, .right, .simple, held_lights, true, &on);
    try testing.expectEqual(@as(u8, 0x87), on[7]);
    try testing.expectEqual(@as(u8, 0x21), on[82]);
    // held away, the motor gone on to 1:05.500 while the deck is heard at 1:01.250
    var away = held;
    away.track.loaded.slip = 65_500;
    frame(.{ .number = 3, .held = true, .body = .{ .status = away } }, .left, .simple, held_lights, true, &on);
    try testing.expectEqual(@as(u8, 0x09), on[14]);
    try testing.expectEqualSlices(u8, &.{ 1, 1, 250, 0 }, on[23..27]);
    try testing.expectEqualSlices(u8, &.{ 1, 5, 0xf4, 0x01 }, on[46..50]);
}

test "a frame made dark for standby: bytes 6 and 7 zero, byte 0 untouched (the jog's own standby never asked), every other byte as the frame was" {
    var out: [frame_len]u8 = undefined;
    const held: View = .{ .track = .{ .loaded = .{ .id = 1, .transport = .cued, .playhead = 0, .length = 60_000 } } };
    frame(.{ .number = 3, .held = true, .body = .{ .status = held } }, .right, .simple, held_lights, false, &out);
    const lit = out;
    darken(&out);
    try testing.expectEqual(@as(u8, 0), out[6]);
    try testing.expectEqual(@as(u8, 0), out[7]);
    try testing.expectEqual(lit[0], out[0]);
    for (out, lit, 0..) |dark, was, i| if (i != 6 and i != 7) try testing.expectEqual(was, dark);
}

test "the BPM heard: its whole part in 12 bits, low byte first, and its tenths digit in byte 34's high nibble" {
    var out: [frame_len]u8 = undefined;
    // 250.00 BPM at +100 %: 500.0, past a byte
    const v: View = .{ .tempo = 10_000, .track = .{ .loaded = .{ .id = 1, .transport = .playing, .playhead = 0, .length = 1, .bpm = 25_000 } } };
    frame(.{ .number = 0, .held = true, .body = .{ .status = v } }, .left, .simple, held_lights, false, &out);
    try testing.expectEqual(@as(u8, 0xf4), out[33]);
    try testing.expectEqual(@as(u8, 0x01), out[34]);
    // 120.00 at +0.25 %: 120.3
    const w: View = .{ .tempo = 25, .track = .{ .loaded = .{ .id = 1, .transport = .playing, .playhead = 0, .length = 1, .bpm = 12_000 } } };
    frame(.{ .number = 0, .held = true, .body = .{ .status = w } }, .left, .simple, held_lights, false, &out);
    try testing.expectEqualSlices(u8, &.{ 0x78, 0x30 }, out[33..35]);
}
