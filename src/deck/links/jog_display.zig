//! What a jog's display is sent: the 148-byte frame written to a jog's link, made from
//! what the jog is to show (`View`), and the order of the records a jog is sent
//! (`Sender`). Pure: it reads no link and knows nothing of the program but the frame.
//! The plan is docs/components/deck/notes/jog-display-plan.md (JD2, JD3).
//!
//! Offsets are of the frame in the driver's byte order, as xzii's
//! docs/boards/xdj-xz/panel-protocol.md counts them ("Jog artwork and waveform strip", "Jog
//! display modes", "Jog playhead, cue and loop positions"), and as the plan's tables add.
//! A field is written by name when its meaning is known or a candidate; every other byte
//! is a named constant labelled `copied`: sent as the stock program sent it, its meaning
//! not understood, until a capture explains it (Colin, 2026-11-24: "Yes, labelled as
//! copied"). A candidate is matched against tracks of known length and tempo in one or two
//! captures of xzii's (its branch bench/jog-display-capture), with no held-out repeat.
//!
//! A frame carries two records. The first is one record of the stock program's kinds, a
//! status or one fragment of something longer; the second is the same in every frame
//! seen. The frame counter and the check are stamped here, as `idle_frames` stamps them,
//! until the locked kernel stamps both (NOT-MOVED.md, "What a link is sent").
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

/// The display's mode: what the jog draws. Which sets it, and what each shows, is open
/// with Colin (the plan's JDQ2); the bytes are documented.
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
    /// slider or CDJ's turn moves (notes/jog-modes.md), not the slider's reading. The stock
    /// program sends it with no track loaded too.
    tempo: i16 = 0,
    track: Track = .empty,
};

/// The waveform strip: one prefix byte, then 600 columns of seven bytes (documented: xzii's
/// panel-protocol.md, "Jog artwork and waveform strip"), sent as fragments of 58 bytes.
pub const strip_columns = 600;
pub const strip_bytes = 1 + strip_columns * 7;
pub const fragment_bytes = 58;
pub const strip_fragments = (strip_bytes + fragment_bytes - 1) / fragment_bytes;

/// The tallest column the stock program sent: 39. What a height measures, and the limit
/// the jog draws, are not measured.
pub const strip_height_most = 39;
/// copied: the strip's prefix, `80` as the stock program sends it. A strip with `90`, sent
/// by xzii's probe, drew coloured bars in the detailed mode; the prefix's bits are not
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
    /// copied: a record of kind `2d`, one fragment of zeros. The stock program sends it at
    /// a load and in every round while a track is loaded; it was zeros in every capture.
    zeros_2d,
    /// copied: as `zeros_2d`, of kind `30`.
    zeros_30,
    /// The track's length (kind `3f`, a candidate): sent with the length once after it
    /// changes, and with null, zeros, otherwise.
    length: ?Ms,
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
/// (Colin, JDQ3), with the load it is of and a number that moves each time the thread takes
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
/// forms are not known to show, and are not sent (the jog display plan's JD6).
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
        .zeros_2d => 0x2d,
        .zeros_30 => 0x30,
        .length => 0x3f,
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

fn modeOf(mode: Mode) u8 {
    return switch (mode) {
        .info => 0x02,
        .simple => 0x12,
        .artwork => 0x22,
    };
}

/// Candidate: byte 14 of a status record. With no track the stock program sends `08`, as
/// it does playing.
fn transportOf(track: Track) u8 {
    return switch (track) {
        .empty => 0x08,
        .loaded => |l| switch (l.transport) {
            .cued => 0x0c,
            .playing => 0x08,
            .paused => 0x0a,
        },
    };
}

// The frame's header, bytes 0 to 7, bar the mode at 4.
/// copied: `00` in every frame but the first few of a stock start, which send `02`.
const header_0 = 0x00;
/// copied: `00` in the captures of a track loaded; `20` in the frames of 2026-11-13 and
/// one stock start.
const header_1 = 0x00;
/// copied: `22` (one day's captures sent `21`).
const header_5 = 0x22;
/// copied: byte 6, once the stock start has set up: `0c` with no track, as the cold start
/// of 2026-11-24 and the right jog all through the load capture hold it (NOT-MOVED.md,
/// "What a stock cold start sends"); `0e` with a track loaded, where the stock program
/// toggles bit 0 every half second and clears bit 2 for a moment during the load. Neither
/// is reproduced until it is understood.
fn header6(held: bool) u8 {
    return if (held) 0x0e else 0x0c;
}
/// copied: `83` once the stock start has set up; SLIP adds `04`, which is not built.
const header_7 = 0x83;

/// The first record's header, documented.
const record_head = [2]u8{ 0x01, 0x40 };
/// The second record's header.
const second_head = [2]u8{ 0x01, 0xc0 };

// The status record's bytes whose meaning is not known.
/// copied: byte 15, `04`. The stock program toggles bit 1 about every quarter second.
const status_15 = 0x04;
/// copied: byte 16, one value a side as the load capture sent it: `40` left (`20` in
/// another capture), `24` right.
fn status16(deck: board.Deck) u8 {
    return switch (deck) {
        .left => 0x40,
        .right => 0x24,
    };
}
/// copied: byte 17, `41` (`81` on the right in one capture); SLIP adds `08`.
const status_17 = 0x41;
/// copied: byte 18, `01` (`29` in the earliest capture).
const status_18 = 0x01;
/// copied: byte 21, `5e` with no track and `fe` with one (`de` while a load is under way).
fn status21(track: Track) u8 {
    return switch (track) {
        .empty => 0x5e,
        .loaded => 0xfe,
    };
}
/// copied: byte 22, `80` with no loop; it moved as a loop was halved (14, 13, 12, 10),
/// which loops will explain.
const status_22 = 0x80;
/// copied: byte 51, `95` with no tempo; with one it was 9, 6 and 2 for three tracks, which
/// nothing here can make. Written 0 then.
fn status51(bpm: ?u16) u8 {
    return if (bpm == null) 0x95 else 0x00;
}
/// copied: bytes 55 and 56, `ff ff` in every capture.
const status_55 = [2]u8{ 0xff, 0xff };
/// copied: byte 72, 0 with no track, 2 with one (`10` for one track).
fn status72(track: Track) u8 {
    return switch (track) {
        .empty => 0x00,
        .loaded => 0x02,
    };
}
/// copied: byte 73, `0d` in every capture.
const status_73 = 0x0d;

// The second record's bytes, the same in every frame seen bar SLIP.
/// copied: byte 82, `20`; SLIP adds `01`.
const second_82 = 0x20;
/// copied: bytes 83 and 84, `01 01`; 84 blinks with SLIP.
const second_83 = [2]u8{ 0x01, 0x01 };
/// copied: bytes 93 and 94, `7f 7f`, set in the same phase of a stock start as header
/// bytes 6 and 7.
const second_93 = [2]u8{ 0x7f, 0x7f };

/// The minute, second and millisecond form of a time: the playhead's, the length's and
/// the `3f` record's. Minutes past 255 are not measured; a longer time is held there.
pub fn writeClock(out: *[4]u8, ms: Ms) void {
    const most: Ms = 255 * 60_000 + 59_999;
    const t = @min(ms, most);
    out[0] = @intCast(t / 60_000);
    out[1] = @intCast(t / 1000 % 60);
    std.mem.writeInt(u16, out[2..4], @intCast(t % 1000), .little);
}

/// The three-byte form of the cue and the loop: milliseconds, little endian, in the low
/// 23 bits; the 24th is the loop start's flag. A later time is held to the most 23 bits
/// hold (139 minutes); positions past 18 s are not measured.
fn writeThree(out: *[3]u8, ms: Ms, flag: bool) void {
    const v: u24 = @intCast(@min(ms, 0x7f_ffff));
    std.mem.writeInt(u24, out, v | (if (flag) @as(u24, 0x80_0000) else 0), .little);
}

const none_three = [3]u8{ 0xff, 0xff, 0xff };

/// The tempo heard, in hundredths of a BPM: the track's own at the slider's offset.
fn heard(bpm: u16, tempo: i16) u32 {
    const scaled = @as(i64, bpm) * (10_000 + @as(i64, tempo));
    return @intCast(@max(0, @divTrunc(scaled, 10_000)));
}

/// The status record's fields, bytes 14 to 75 of the frame.
fn writeStatus(r: *[frame_len]u8, deck: board.Deck, view: View) void {
    r[14] = transportOf(view.track);
    r[15] = status_15;
    r[16] = status16(deck);
    r[17] = status_17;
    r[18] = status_18;
    r[21] = status21(view.track);
    r[22] = status_22;
    std.mem.writeInt(i16, r[35..37], view.tempo, .little);
    r[55..57].* = status_55;
    r[72] = status72(view.track);
    r[73] = status_73;
    switch (view.track) {
        .empty => {
            r[37..40].* = none_three;
            r[40..43].* = none_three;
            r[43..46].* = none_three;
            r[50] = 0x99;
            r[51] = status51(null);
            r[59..61].* = .{ 0x99, 0x59 };
            r[67..70].* = none_three;
        },
        .loaded => |l| {
            writeClock(r[23..27], l.playhead);
            writeClock(r[27..31], l.length);
            r[31] = 1;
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
            // The second playhead: the slip's when there is one, the playhead until then.
            writeClock(r[46..50], l.playhead);
            if (l.bpm) |bpm| {
                // 33 and 34: the tempo heard, whole and its hundredths as two decimal
                // digits; 50: the whole again; 59 and 60: the track's own in tenths, in
                // the low 12 bits, the top four 5. Candidates.
                const h = heard(bpm, view.tempo);
                r[33] = @intCast(@min(h / 100, 255));
                const hundredths: u8 = @intCast(h % 100);
                r[34] = (hundredths / 10) << 4 | hundredths % 10;
                r[50] = @intCast(@min(bpm / 100, 255));
                r[51] = status51(bpm);
                const tenths: u16 = @min(bpm / 10, 0x0fff);
                std.mem.writeInt(u16, r[59..61], 0x5000 | tenths, .little);
            } else {
                r[50] = 0x99;
                r[51] = status51(null);
                r[59..61].* = .{ 0x99, 0x59 };
            }
            // 67 to 69 and 70: the stock program writes the cue point here, and 2 at 70,
            // once a cue is set by hand with CUE; zeros until CUE is bound.
        },
    }
}

/// One fragment's envelope, bytes 14 to 17: the fragment's number from 1 and the count,
/// each little endian. Every record of `Body` but the status is one fragment of one.
fn writeOneFragment(r: *[frame_len]u8) void {
    std.mem.writeInt(u16, r[14..16], 1, .little);
    std.mem.writeInt(u16, r[16..18], 1, .little);
}

/// The frame for `record`, to deck `deck`'s jog, in `mode`, carrying frame counter
/// `counter`, its check stamped.
pub fn frame(record: Record, deck: board.Deck, mode: Mode, counter: u16, out: *[frame_len]u8) void {
    out.* = @splat(0);
    out[0] = header_0;
    out[1] = header_1;
    out[4] = modeOf(mode);
    out[5] = header_5;
    out[6] = header6(record.held);
    out[7] = header_7;

    switch (record.body) {
        .status => |view| std.debug.assert(record.held == (view.track == .loaded)),
        else => {},
    }
    out[8..10].* = record_head;
    std.mem.writeInt(u16, out[10..12], record.number, .big);
    out[12] = sideOf(deck);
    out[13] = kindOf(record.body);
    switch (record.body) {
        .status => |view| writeStatus(out, deck, view),
        .zeros_2d, .zeros_30, .artwork_clear => writeOneFragment(out),
        .length => |length| {
            writeOneFragment(out);
            if (length) |ms| writeClock(out[18..22], ms);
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
    std.mem.writeInt(u16, out[78..80], counter, .big);
    out[80] = sideOf(deck);
    out[82] = second_82;
    out[83..85].* = second_83;
    out[93..95].* = second_93;
    links.stamp(out);
}

/// What is to be sent of the load the view shows: a strip or picture of another, nothing.
fn ofLoad(track: Track, sends: Sender.Sends) Sender.Sends {
    const id = switch (track) {
        .empty => return .{},
        .loaded => |l| l.id,
    };
    return .{
        .strip = if (sends.strip) |st| (if (st.of == id) st else null) else null,
        .picture = if (sends.picture) |p| (if (p.of == id) p else null) else null,
    };
}

/// Which records go to one jog, in the stock program's order (the plan, "The records sent
/// at a load"): with no track, a status in every frame. At a load, `2d`, `30`, an empty
/// `3f`, the strip and the artwork cleared, then the status. While a track is loaded,
/// rounds of the status, `2d`, `30` and `3f`, the `3f` carrying the length in the first
/// round after it changed. A track let go: the strip and the artwork cleared, which xzii
/// planned and no capture shows, then a status in every frame.
///
/// Fixed size and nothing queued: each call says one record, from the view as it is.
pub const Sender = struct {
    /// The next record's number.
    number: u16 = 0,
    at: At = .empty,
    /// The load the jog was last told of, and whether a `3f` has carried its length.
    told: ?u32 = null,
    length_told: bool = false,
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

    pub const Change = enum { zeros_2d, zeros_30, length, strip_clear, artwork_clear, unloading_strip, unloading_artwork };
    pub const Round = enum { status, zeros_2d, zeros_30, length };

    /// What there is to send beside the status, each when it is ready.
    pub const Sends = struct {
        strip: ?*const Strip = null,
        picture: ?Picture = null,
    };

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
                self.length_told = false;
                self.strip_run = null;
                self.strip_begun = false;
                self.art_run = null;
                self.art_begun = null;
                self.at = .{ .changing = .zeros_2d };
            },
        }
    }

    fn change(self: *Sender, c: Change) Body {
        const body: Body, const after: At = switch (c) {
            .zeros_2d => .{ .zeros_2d, .{ .changing = .zeros_30 } },
            .zeros_30 => .{ .zeros_30, .{ .changing = .length } },
            .length => .{ .{ .length = null }, .{ .changing = .strip_clear } },
            .strip_clear => .{ .strip_clear, .{ .changing = .artwork_clear } },
            .artwork_clear => .{ .artwork_clear, .{ .round = .status } },
            .unloading_strip => .{ .strip_clear, .{ .changing = .unloading_artwork } },
            .unloading_artwork => .{ .artwork_clear, .empty },
        };
        self.at = after;
        return body;
    }

    /// A round: the status, then three records, `2d`, `30` and `3f`. While a strip or the
    /// artwork is being sent its fragments take the three places, the strip's first, the
    /// length first told in its `3f` as ever; the status keeps its place in every round. A
    /// picture taken again for the same load is sent again from its start.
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
            .status => .{ .zeros_2d, .{ .status = view } },
            .zeros_2d => .{ .zeros_30, .zeros_2d },
            .zeros_30 => .{ .length, .zeros_30 },
            .length => .{ .status, .{ .length = null } },
        };
        self.at = .{ .round = after };
        return switch (r) {
            .status => own,
            .length => if (!self.length_told) .{ .length = self.lengthOnce(view.track) } else self.fragment(sends) orelse own,
            .zeros_2d, .zeros_30 => self.fragment(sends) orelse own,
        };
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

    /// The length the first time a `3f` goes out after a load, null after.
    fn lengthOnce(self: *Sender, track: Track) ?Ms {
        if (self.length_told) return null;
        self.length_told = true;
        return switch (track) {
            .empty => null,
            .loaded => |l| l.length,
        };
    }
};

const testing = std.testing;

fn hex(comptime h: []const u8) [h.len / 2]u8 {
    var out: [h.len / 2]u8 = undefined;
    _ = std.fmt.hexToBytes(&out, h) catch unreachable;
    return out;
}

/// The one captured sample, and why it is here: the only honest witness that the status
/// record's fields are where this file writes them is a frame the stock program sent to a
/// jog that took it. The left jog, in SIMPLE, a track loaded and paused at its cue: 5:19.713
/// long, the cue and the playhead at 140 ms, its tempo 83.00 BPM, the slider at its centre.
/// Record number 0x6db7, frame counter 0x3991. From xzii's capture of a load on the left
/// deck (branch bench/jog-display-capture, .tmp/jog-left-heat-01/frames.json, the bus of
/// the left jog, at 289.248 s), each group of four bytes reversed to the driver's order.
const witness = hex("0000000012220f8301406db710210c044041010000fe8000008c000513c90201" ++
    "00530000008c0080ffffff8c000000008c005302000000ffff00003e53000000" ++
    "0000000000000000020d000001c03991100020010100000000000000007f7f00" ++
    "0000000000000000000000000000000000000000000000000000000000000000" ++
    "00000000000000000000000000000000342a0000");

test "the captured status frame is rebuilt from its view, but for the two bytes copied that move" {
    var out: [frame_len]u8 = undefined;
    const view: View = .{ .tempo = 0, .track = .{ .loaded = .{
        .id = 1,
        .transport = .cued,
        .playhead = 140,
        .length = 5 * 60_000 + 19_713,
        .cue = 140,
        .bpm = 8300,
    } } };
    frame(.{ .number = 0x6db7, .held = true, .body = .{ .status = view } }, .left, .simple, 0x3991, &out);
    // byte 6: the stock program's half-second toggle of bit 0, caught set; byte 51: the
    // byte not known that moves with the track
    var expected = witness;
    expected[6] = header6(true);
    expected[51] = 0x00;
    links.stamp(&expected);
    try testing.expectEqualSlices(u8, &expected, &out);
    try testing.expectEqual(@as(u8, 0x0f), witness[6]);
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

fn statusOf(view: View, deck: board.Deck) [frame_len]u8 {
    var out: [frame_len]u8 = undefined;
    frame(.{ .number = 7, .held = view.track == .loaded, .body = .{ .status = view } }, deck, .info, 9, &out);
    return out;
}

test "no track: the transport 08, no length, every position none, no tempo; the slider's offset still sent" {
    const out = statusOf(.{ .tempo = 25 }, .right);
    try testing.expect(links.checked(&out));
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
    frame(.{ .number = 0x6b12, .held = true, .body = .zeros_2d }, .left, .simple, 0x1234, &out);
    try testing.expectEqualSlices(u8, &.{ 0x01, 0x40, 0x6b, 0x12, 0x10, 0x2d, 0x01, 0x00, 0x01, 0x00 }, out[8..18]);
    try testing.expectEqualSlices(u8, &@as([58]u8, @splat(0)), out[18..76]);
    try testing.expectEqualSlices(u8, &.{ 0x01, 0xc0, 0x12, 0x34, 0x10, 0x00, 0x20, 0x01, 0x01 }, out[76..85]);
    try testing.expectEqualSlices(u8, &.{ 0x7f, 0x7f }, out[93..95]);
    try testing.expect(links.checked(&out));
    try testing.expectEqualSlices(u8, &.{ 0, 0 }, out[146..148]);

    frame(.{ .number = 1, .held = true, .body = .{ .length = 5 * 60_000 + 19_713 } }, .left, .simple, 0, &out);
    try testing.expectEqual(@as(u8, 0x3f), out[13]);
    try testing.expectEqualSlices(u8, &.{ 0x05, 0x13, 0xc9, 0x02, 0 }, out[18..23]);
    frame(.{ .number = 1, .held = true, .body = .strip_clear }, .right, .simple, 0, &out);
    try testing.expectEqual(@as(u8, 0x2c), out[13]);
    try testing.expectEqualSlices(u8, &.{ 0x80, 0 }, out[18..20]);
    frame(.{ .number = 1, .held = true, .body = .artwork_clear }, .right, .artwork, 0, &out);
    try testing.expectEqual(@as(u8, 0x33), out[13]);
    try testing.expectEqual(@as(u8, 0x22), out[4]);
    try testing.expectEqualSlices(u8, &.{ 0, 0, 0 }, out[18..21]);
}

fn kinds(sender: *Sender, view: View, comptime n: usize) [n]std.meta.Tag(Body) {
    var out: [n]std.meta.Tag(Body) = undefined;
    for (&out) |*k| k.* = sender.next(view, .{}).body;
    return out;
}

test "the sender: a status every frame with no track; the records of a load; then rounds, the length in the first" {
    var s: Sender = .{};
    const empty: View = .{};
    try testing.expectEqualSlices(std.meta.Tag(Body), &.{ .status, .status, .status }, &kinds(&s, empty, 3));
    const loaded: View = .{ .track = .{ .loaded = .{ .id = 4, .transport = .cued, .playhead = 0, .length = 90_000 } } };
    try testing.expectEqualSlices(std.meta.Tag(Body), &.{
        .zeros_2d, .zeros_30, .length,   .strip_clear, .artwork_clear,
        .status,   .zeros_2d, .zeros_30, .length,      .status,
        .zeros_2d, .zeros_30, .length,
    }, &kinds(&s, loaded, 13));

    // the length goes once, in the first round's 3f; the load's own 3f is empty
    var t: Sender = .{};
    var lengths: [3]?Ms = .{ 1, 1, 1 };
    var i: usize = 0;
    for (0..13) |_| switch (t.next(loaded, .{}).body) {
        .length => |l| {
            lengths[i] = l;
            i += 1;
        },
        else => {},
    };
    try testing.expectEqualSlices(?Ms, &.{ null, 90_000, null }, &lengths);
}

test "the sender: a new load midway through a round starts the load's records again; a track let go clears and goes back to statuses" {
    var s: Sender = .{};
    const first: View = .{ .track = .{ .loaded = .{ .id = 1, .transport = .playing, .playhead = 0, .length = 1000 } } };
    _ = kinds(&s, first, 7);
    const second: View = .{ .track = .{ .loaded = .{ .id = 2, .transport = .cued, .playhead = 0, .length = 2000 } } };
    try testing.expectEqualSlices(std.meta.Tag(Body), &.{ .zeros_2d, .zeros_30, .length, .strip_clear, .artwork_clear, .status }, &kinds(&s, second, 6));
    try testing.expectEqualSlices(std.meta.Tag(Body), &.{ .strip_clear, .artwork_clear, .status, .status }, &kinds(&s, .{}, 4));
    // loaded again, then the same load told again: the round goes on, nothing is cleared
    _ = kinds(&s, second, 6);
    try testing.expectEqualSlices(std.meta.Tag(Body), &.{ .zeros_2d, .zeros_30, .length, .status, .zeros_2d }, &kinds(&s, second, 5));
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
    frame(.{ .number = 3, .held = true, .body = .{ .strip = f } }, .right, .simple, 0, &out);
    try testing.expectEqualSlices(u8, &.{ 0x20, 0x2c, 73, 0, 73, 0 }, out[12..18]);
    try testing.expectEqualSlices(u8, s.bytes[72 * fragment_bytes ..], out[18 .. 18 + rest]);
    try testing.expect(std.mem.allEqual(u8, out[18 + rest .. 76], 0));
}

test "the sender: a strip of the load shown takes the round's places but the status's and the first length's, fragment by fragment, once" {
    var heights: [strip_columns]u8 = @splat(1);
    var strip: Strip = undefined;
    strip.init(4, &heights);
    var s: Sender = .{};
    const loaded: View = .{ .track = .{ .loaded = .{ .id = 4, .transport = .cued, .playhead = 0, .length = 90_000 } } };
    // the load's records first, the strip not among them
    for (0..5) |_| try testing.expect(s.next(loaded, .{ .strip = &strip }).body != .strip);
    // the first round: the status, two fragments, the length
    try testing.expect(s.next(loaded, .{ .strip = &strip }).body == .status);
    try testing.expectEqual(@as(u16, 0), s.next(loaded, .{ .strip = &strip }).body.strip.index);
    try testing.expectEqual(@as(u16, 1), s.next(loaded, .{ .strip = &strip }).body.strip.index);
    try testing.expectEqual(@as(?Ms, 90_000), s.next(loaded, .{ .strip = &strip }).body.length);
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
    frame(.{ .number = 0, .held = true, .body = .{ .artwork = art[1] } }, .left, .artwork, 0, &out);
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
