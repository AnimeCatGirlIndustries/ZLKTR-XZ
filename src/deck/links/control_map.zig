//! The control map: which bytes of which microcontroller's reply are which control, as one
//! table, and the one decoder that reads it. A reply carries the state of every control on
//! its microcontroller, so a reply is a level: the decoder compares each with the link's
//! last good one and says what changed, and after a gap it says every control as it stands
//! instead of trusting an edge.
//!
//! The rows are our own findings on the unit, one control moved at a time while the link
//! was recorded, except where a row says otherwise. Their record, with what each is not yet
//! known to do, is in docs/components/deck/spec/links.md.
//! Offsets are in the order the kernel's link driver hands a reply over in.
//!
//! Pure: no I/O, no allocation.
const std = @import("std");
const board = @import("board");
const record = @import("record.zig");

const links = board.links;

/// A control something acts on. A row of the map that no control is bound to yet has no
/// case here: a row gets its control in the change that binds it (spec/links.md).
pub const Control = union(enum) {
    /// A deck's TEMPO slider: 14 bits used, larger towards the top.
    tempo: board.Deck,
    /// A deck's LOAD key: 1 while it is down, on the mixer's link.
    load: board.Deck,
    /// The browse encoder: a counter around 0x8000.
    browse,
    /// A deck's SHIFT key: 1 while it is down, on the power controller's link, as are the
    /// three below.
    shift: board.Deck,
    /// A deck's JOG MODE key: 1 while it is down.
    jog_mode: board.Deck,
    /// A deck's TEMPO RESET key: 1 while it is down.
    tempo_reset: board.Deck,
    /// A deck's TEMPO RANGE key: 1 while it is down.
    tempo_range: board.Deck,
    /// A deck's LOOP IN, LOOP OUT and RELOOP/EXIT keys: 1 while each is down.
    loop_in: board.Deck,
    loop_out: board.Deck,
    reloop: board.Deck,
    /// A deck's SLIP key: 1 while it is down.
    slip: board.Deck,
    /// A deck's REV key: 1 while it is down.
    reverse: board.Deck,
    /// A deck's SEARCH keys, forward and back: 1 while down.
    search_forward: board.Deck,
    search_back: board.Deck,
    /// One of a deck's four pad mode keys: 1 while it is down.
    pad_mode: PadKey,
    /// One of a deck's eight pads: 1 while it is down.
    pad: Pad,
    /// A deck's 4 BEAT key: 1 while it is down, as are the four below.
    four_beat: board.Deck,
    /// A deck's CUE/LOOP CALL keys, next and previous.
    call_next: board.Deck,
    call_previous: board.Deck,
    /// A deck's CUE/LOOP MEMORY and DELETE keys.
    memory: board.Deck,
    delete: board.Deck,
    /// A deck's VINYL SPEED ADJUST knob: 10 bits, 0 at one stop.
    vinyl_speed: board.Deck,
    /// The browse encoder's push, 1 while down.
    browse_push,
    /// The MENU key.
    menu,
    /// The key labelled BROWSE, distinct from the rotary selector.
    browse_open,
    /// The standby key, labelled REC: 1 while pressed, on the power controller's link.
    standby,
    /// The QUANTIZE key, one for both decks: 1 while pressed, on the mixer's link.
    quantize,
};

/// The pads a deck has.
pub const pads = 8;

/// A deck's pad, by its number from 0: the pad printed 1 is 0.
pub const Pad = struct {
    deck: board.Deck,
    n: u3,
};

/// A deck's pad mode key, by what is printed on it.
pub const PadKey = struct {
    deck: board.Deck,
    key: Key,

    pub const Key = enum { hot_cue, beat_loop, slip_loop, beat_jump };
};

pub const Field = union(enum) {
    /// One or more bits of a byte: 1 when any is set.
    bits: u8,
    byte,
    /// 16 bits, high byte first.
    word,

    fn len(self: Field) usize {
        return switch (self) {
            .bits, .byte => 1,
            .word => 2,
        };
    }
};

/// What a row's value is to the decoder.
pub const Reads = union(enum) {
    /// A change of it is told.
    control: Control,
    /// Known, and bound to nothing: a change of it is not a change the map does not know.
    charted,
};

pub const Row = struct {
    link: links.Id,
    offset: u8,
    field: Field,
    reads: Reads,
};

/// The one place a control's position is declared. A row's comment is its name in the
/// record of evidence and how it is known: validated (seen and confirmed on the unit in
/// repeated runs), candidate (seen in one run), or published (from the vendor's published
/// source only, never seen by us).
pub const map = [_]Row{
    // Left TEMPO slider, Right TEMPO slider: validated
    .{ .link = .power, .offset = 2, .field = .word, .reads = .{ .control = .{ .tempo = .left } } },
    .{ .link = .power, .offset = 14, .field = .word, .reads = .{ .control = .{ .tempo = .right } } },
    // The mixer's standby prepared, 1 once it has done the first of what a standby request asks:
    // the stock host's own field, read from its code (xz-linux's mculink spec, the mixer's), not
    // yet seen on the unit. Bound when the program asks standby (spec/links.md, "The mixer")
    .{ .link = .mixer, .offset = 0, .field = .{ .bits = 0x80 }, .reads = .charted },
    // The mixer's test mode entered, its pattern in byte 1 bits 0 to 2; and the mixer idle, the
    // host then allowed to stand by by itself (0 to 1 after its first reply): the mixer's and
    // the stock host's fields, read from their code (mixer.md), not seen on the unit
    .{ .link = .mixer, .offset = 0, .field = .{ .bits = 0x10 }, .reads = .charted },
    .{ .link = .mixer, .offset = 0, .field = .{ .bits = 0x08 }, .reads = .charted },
    // DECK QUANTIZE button, 1 while pressed: validated
    .{ .link = .mixer, .offset = 17, .field = .{ .bits = 0x80 }, .reads = .{ .control = .quantize } },
    // Browse rotation: candidate, with sign confirmed in the charting sitting's marked
    // capture of the encoder:
    // five clockwise clicks increase the counter by five, anticlockwise returns it.
    // spec/links.md, "The mixer", gives its standing.
    .{ .link = .mixer, .offset = 20, .field = .word, .reads = .{ .control = .browse } },
    // Channel 1's, channel 2's on-air flag: 1 when the mixer's own rule says the channel is on
    // air (its fader past the curve's threshold, its EQ knobs, the crossfader and more:
    // xz-linux's mculink spec, mixer.md). Seen on the unit with a fader moved alone: 24
    // validated, 25 a candidate. Bound as `on_air` by the play meter (controls.md)
    .{ .link = .mixer, .offset = 24, .field = .byte, .reads = .charted },
    .{ .link = .mixer, .offset = 25, .field = .byte, .reads = .charted },
    // LOAD 1, LOAD 2: validated. Charted under our own program at a sitting at the unit
    // (the charting probe, src/probes/links-chart/): each key pressed three
    // times alone, and again in another order; nothing else of any link changed with them
    .{ .link = .mixer, .offset = 17, .field = .{ .bits = 0x10 }, .reads = .{ .control = .{ .load = .left } } },
    .{ .link = .mixer, .offset = 17, .field = .{ .bits = 0x20 }, .reads = .{ .control = .{ .load = .right } } },
    // Rotary selector push: candidate, three presses in the charting sitting's marked capture.
    // Bit 7 of this byte also changes transiently; only bit 0 follows the held key.
    .{ .link = .mixer, .offset = 19, .field = .{ .bits = 0x01 }, .reads = .{ .control = .browse_push } },
    // MENU and BROWSE: candidates, three isolated presses each at a sitting at the unit.
    // spec/links.md, "The mixer", gives their standing.
    .{ .link = .mixer, .offset = 16, .field = .{ .bits = 0x08 }, .reads = .{ .control = .menu } },
    .{ .link = .mixer, .offset = 16, .field = .{ .bits = 0x01 }, .reads = .{ .control = .browse_open } },
    // The jogs' links have no row: a jog's reply is read by its deck, through the jog's own
    // table of what its bytes say (src/deck/jog/reply.zig; spec/controls.md, "The jog's reply")

    // The rest, candidates: seen at the charting sitting of 2026-11-23, one control moved
    // at a time, in one run, not yet in the held-out repeat. Every key of the power
    // controller's reply below was pressed twice on each deck there, and its bit rose
    // exactly twice (re-read 2026-12-21); the order matches the stock host v1.26's tables.
    //
    // SHIFT, JOG MODE, TEMPO RESET: each 1 while it is down, pressed twice a second apart;
    // the right deck's each the left's byte plus 12. SHIFT before VINYL SPEED ADJUST, so
    // that SHIFT and the knob in one reply are told SHIFT first
    .{ .link = .power, .offset = links.power_shift_bytes[0], .field = .{ .bits = 0x01 }, .reads = .{ .control = .{ .shift = .left } } },
    .{ .link = .power, .offset = links.power_shift_bytes[1], .field = .{ .bits = 0x01 }, .reads = .{ .control = .{ .shift = .right } } },
    .{ .link = .power, .offset = 9, .field = .{ .bits = 0x08 }, .reads = .{ .control = .{ .jog_mode = .left } } },
    .{ .link = .power, .offset = 21, .field = .{ .bits = 0x08 }, .reads = .{ .control = .{ .jog_mode = .right } } },
    .{ .link = .power, .offset = 8, .field = .{ .bits = 0x08 }, .reads = .{ .control = .{ .tempo_range = .left } } },
    .{ .link = .power, .offset = 20, .field = .{ .bits = 0x08 }, .reads = .{ .control = .{ .tempo_range = .right } } },
    .{ .link = .power, .offset = 9, .field = .{ .bits = 0x80 }, .reads = .{ .control = .{ .tempo_reset = .left } } },
    .{ .link = .power, .offset = 21, .field = .{ .bits = 0x80 }, .reads = .{ .control = .{ .tempo_reset = .right } } },
    // LOOP IN, LOOP OUT, RELOOP/EXIT: candidates, each 1 while it is down, the right deck's
    // the left's byte plus 12
    .{ .link = .power, .offset = 8, .field = .{ .bits = 0x01 }, .reads = .{ .control = .{ .loop_in = .left } } },
    .{ .link = .power, .offset = 20, .field = .{ .bits = 0x01 }, .reads = .{ .control = .{ .loop_in = .right } } },
    .{ .link = .power, .offset = 8, .field = .{ .bits = 0x02 }, .reads = .{ .control = .{ .loop_out = .left } } },
    .{ .link = .power, .offset = 20, .field = .{ .bits = 0x02 }, .reads = .{ .control = .{ .loop_out = .right } } },
    .{ .link = .power, .offset = 9, .field = .{ .bits = 0x01 }, .reads = .{ .control = .{ .reloop = .left } } },
    .{ .link = .power, .offset = 21, .field = .{ .bits = 0x01 }, .reads = .{ .control = .{ .reloop = .right } } },
    // SLIP: a candidate, 1 while it is down, bit 1 of RELOOP/EXIT's byte
    .{ .link = .power, .offset = 9, .field = .{ .bits = 0x02 }, .reads = .{ .control = .{ .slip = .left } } },
    .{ .link = .power, .offset = 21, .field = .{ .bits = 0x02 }, .reads = .{ .control = .{ .slip = .right } } },
    // The pad mode keys (HOT CUE, BEAT LOOP, SLIP LOOP, BEAT JUMP), the eight pads, 4 BEAT,
    // CUE/LOOP CALL next and previous, MEMORY and DELETE: candidates, each 1 while it is down,
    // the right deck's the left's byte plus 12. The mode keys before the pads, so
    // that a mode key and a pad in one reply are told the mode first; the pads in their order
    .{ .link = .power, .offset = 6, .field = .{ .bits = 0x01 }, .reads = .{ .control = .{ .pad_mode = .{ .deck = .left, .key = .hot_cue } } } },
    .{ .link = .power, .offset = 18, .field = .{ .bits = 0x01 }, .reads = .{ .control = .{ .pad_mode = .{ .deck = .right, .key = .hot_cue } } } },
    .{ .link = .power, .offset = 6, .field = .{ .bits = 0x02 }, .reads = .{ .control = .{ .pad_mode = .{ .deck = .left, .key = .beat_loop } } } },
    .{ .link = .power, .offset = 18, .field = .{ .bits = 0x02 }, .reads = .{ .control = .{ .pad_mode = .{ .deck = .right, .key = .beat_loop } } } },
    .{ .link = .power, .offset = 6, .field = .{ .bits = 0x04 }, .reads = .{ .control = .{ .pad_mode = .{ .deck = .left, .key = .slip_loop } } } },
    .{ .link = .power, .offset = 18, .field = .{ .bits = 0x04 }, .reads = .{ .control = .{ .pad_mode = .{ .deck = .right, .key = .slip_loop } } } },
    .{ .link = .power, .offset = 6, .field = .{ .bits = 0x08 }, .reads = .{ .control = .{ .pad_mode = .{ .deck = .left, .key = .beat_jump } } } },
    .{ .link = .power, .offset = 18, .field = .{ .bits = 0x08 }, .reads = .{ .control = .{ .pad_mode = .{ .deck = .right, .key = .beat_jump } } } },
    .{ .link = .power, .offset = 7, .field = .{ .bits = 0x01 }, .reads = .{ .control = .{ .pad = .{ .deck = .left, .n = 0 } } } },
    .{ .link = .power, .offset = 7, .field = .{ .bits = 0x02 }, .reads = .{ .control = .{ .pad = .{ .deck = .left, .n = 1 } } } },
    .{ .link = .power, .offset = 7, .field = .{ .bits = 0x04 }, .reads = .{ .control = .{ .pad = .{ .deck = .left, .n = 2 } } } },
    .{ .link = .power, .offset = 7, .field = .{ .bits = 0x08 }, .reads = .{ .control = .{ .pad = .{ .deck = .left, .n = 3 } } } },
    .{ .link = .power, .offset = 7, .field = .{ .bits = 0x10 }, .reads = .{ .control = .{ .pad = .{ .deck = .left, .n = 4 } } } },
    .{ .link = .power, .offset = 7, .field = .{ .bits = 0x20 }, .reads = .{ .control = .{ .pad = .{ .deck = .left, .n = 5 } } } },
    .{ .link = .power, .offset = 7, .field = .{ .bits = 0x40 }, .reads = .{ .control = .{ .pad = .{ .deck = .left, .n = 6 } } } },
    .{ .link = .power, .offset = 7, .field = .{ .bits = 0x80 }, .reads = .{ .control = .{ .pad = .{ .deck = .left, .n = 7 } } } },
    .{ .link = .power, .offset = 19, .field = .{ .bits = 0x01 }, .reads = .{ .control = .{ .pad = .{ .deck = .right, .n = 0 } } } },
    .{ .link = .power, .offset = 19, .field = .{ .bits = 0x02 }, .reads = .{ .control = .{ .pad = .{ .deck = .right, .n = 1 } } } },
    .{ .link = .power, .offset = 19, .field = .{ .bits = 0x04 }, .reads = .{ .control = .{ .pad = .{ .deck = .right, .n = 2 } } } },
    .{ .link = .power, .offset = 19, .field = .{ .bits = 0x08 }, .reads = .{ .control = .{ .pad = .{ .deck = .right, .n = 3 } } } },
    .{ .link = .power, .offset = 19, .field = .{ .bits = 0x10 }, .reads = .{ .control = .{ .pad = .{ .deck = .right, .n = 4 } } } },
    .{ .link = .power, .offset = 19, .field = .{ .bits = 0x20 }, .reads = .{ .control = .{ .pad = .{ .deck = .right, .n = 5 } } } },
    .{ .link = .power, .offset = 19, .field = .{ .bits = 0x40 }, .reads = .{ .control = .{ .pad = .{ .deck = .right, .n = 6 } } } },
    .{ .link = .power, .offset = 19, .field = .{ .bits = 0x80 }, .reads = .{ .control = .{ .pad = .{ .deck = .right, .n = 7 } } } },
    .{ .link = .power, .offset = 8, .field = .{ .bits = 0x04 }, .reads = .{ .control = .{ .four_beat = .left } } },
    .{ .link = .power, .offset = 20, .field = .{ .bits = 0x04 }, .reads = .{ .control = .{ .four_beat = .right } } },
    .{ .link = .power, .offset = 8, .field = .{ .bits = 0x10 }, .reads = .{ .control = .{ .call_next = .left } } },
    .{ .link = .power, .offset = 20, .field = .{ .bits = 0x10 }, .reads = .{ .control = .{ .call_next = .right } } },
    .{ .link = .power, .offset = 8, .field = .{ .bits = 0x20 }, .reads = .{ .control = .{ .call_previous = .left } } },
    .{ .link = .power, .offset = 20, .field = .{ .bits = 0x20 }, .reads = .{ .control = .{ .call_previous = .right } } },
    .{ .link = .power, .offset = 8, .field = .{ .bits = 0x40 }, .reads = .{ .control = .{ .memory = .left } } },
    .{ .link = .power, .offset = 20, .field = .{ .bits = 0x40 }, .reads = .{ .control = .{ .memory = .right } } },
    .{ .link = .power, .offset = 8, .field = .{ .bits = 0x80 }, .reads = .{ .control = .{ .delete = .left } } },
    .{ .link = .power, .offset = 20, .field = .{ .bits = 0x80 }, .reads = .{ .control = .{ .delete = .right } } },
    // A deck's keys with no function yet, candidates as the keys above, each 1 while it is
    // down, the right deck's the left's byte plus 12: MASTER, BEAT SYNC and MASTER
    // TEMPO; TRACK SEARCH forward and back. Each is known and
    // bound to nothing, and gets its control in the change that binds it
    .{ .link = .power, .offset = 9, .field = .{ .bits = 0x70 }, .reads = .charted },
    .{ .link = .power, .offset = 21, .field = .{ .bits = 0x70 }, .reads = .charted },
    // REV, of that group, bound: the deck's direction and its censor (Core's deck spec,
    // "Reverse", "Censor"). Its bit is from analysis, to be seen on a unit
    .{ .link = .power, .offset = 9, .field = .{ .bits = 0x04 }, .reads = .{ .control = .{ .reverse = .left } } },
    .{ .link = .power, .offset = 21, .field = .{ .bits = 0x04 }, .reads = .{ .control = .{ .reverse = .right } } },
    .{ .link = .power, .offset = 10, .field = .{ .bits = 0x0c }, .reads = .charted },
    .{ .link = .power, .offset = 22, .field = .{ .bits = 0x0c }, .reads = .charted },
    // SEARCH forward and back, of that group, bound: the deck's own to hold and time
    // (Core's deck spec, "Search")
    .{ .link = .power, .offset = 10, .field = .{ .bits = 0x01 }, .reads = .{ .control = .{ .search_forward = .left } } },
    .{ .link = .power, .offset = 22, .field = .{ .bits = 0x01 }, .reads = .{ .control = .{ .search_forward = .right } } },
    .{ .link = .power, .offset = 10, .field = .{ .bits = 0x02 }, .reads = .{ .control = .{ .search_back = .left } } },
    .{ .link = .power, .offset = 22, .field = .{ .bits = 0x02 }, .reads = .{ .control = .{ .search_back = .right } } },
    // USB STOP: published, the stock host's table alone; not pressed at the sitting
    .{ .link = .power, .offset = 10, .field = .{ .bits = 0x10 }, .reads = .charted },
    .{ .link = .power, .offset = 22, .field = .{ .bits = 0x10 }, .reads = .charted },
    // The standby key (REC), 1 while pressed (after 20 ms), and one more key, which not
    // known: the power controller's firmware (xz-linux's mculink spec, power-controller.md,
    // "The reply"); the stock host's reading names byte 24 "USB REC"
    .{ .link = .power, .offset = links.power_second_key_byte, .field = .{ .bits = 0x01 }, .reads = .{ .control = .standby } },
    .{ .link = .power, .offset = 25, .field = .{ .bits = 0x01 }, .reads = .charted },
    // 01 at byte 28 and 00 at 29 in every reply the controller makes (power-controller.md)
    .{ .link = .power, .offset = 28, .field = .byte, .reads = .charted },
    // VINYL SPEED ADJUST: 10 bits, high byte first, 0 at one stop and about 1,023 at the
    // other, turned slowly to each and back. Which stop is 0 is not recorded
    .{ .link = .power, .offset = 0, .field = .word, .reads = .{ .control = .{ .vinyl_speed = .left } } },
    .{ .link = .power, .offset = 12, .field = .word, .reads = .{ .control = .{ .vinyl_speed = .right } } },
};

/// The bytes of a link's reply before its check.
fn covered(id: links.Id) usize {
    return links.of(id).read - links.tail_len;
}

const max_covered = links.max_read - links.tail_len;

/// The most controls one link has: the most changes one reply can tell.
pub const max_changes = blk: {
    var most: usize = 0;
    for (links.table) |link| {
        var n: usize = 0;
        for (map) |row| {
            if (row.link == link.id and row.reads == .control) n += 1;
        }
        most = @max(most, n);
    }
    break :blk most;
};

/// Per link, the bits of each byte some row reads: a change outside them is uncharted.
const charted = blk: {
    var known: [links.count][max_covered]u8 = @splat(@splat(0));
    for (map) |row| {
        const end = row.offset + row.field.len();
        std.debug.assert(end <= covered(row.link));
        const mask: u8 = switch (row.field) {
            .bits => |m| m,
            .byte, .word => 0xff,
        };
        for (row.offset..end) |i| known[@backingInt(row.link)][i] |= mask;
    }
    break :blk known;
};

fn read(row: Row, frame: []const u8) u16 {
    return switch (row.field) {
        .bits => |mask| @intFromBool(frame[row.offset] & mask != 0),
        .byte => frame[row.offset],
        .word => std.mem.readInt(u16, frame[row.offset..][0..2], .big),
    };
}

pub const Change = struct {
    control: Control,
    value: u16,
    /// When the reply changed to this.
    t_ns: u64,
    /// True when this is the control as it stands, not a change seen: the link's first
    /// reply, or the first after replies were lost.
    level: bool,
};

pub const Decoder = struct {
    last: [links.count][max_covered]u8 = @splat(@splat(0)),
    /// The number each link's next reply should carry, once one was decoded.
    next: [links.count]?u32 = @splat(null),
    /// Replies whose check passed, and failed, per link.
    ok: [links.count]u32 = @splat(0),
    bad_check: [links.count]u32 = @splat(0),
    /// Replies in which a bit no row reads differed from the reply before.
    uncharted: u32 = 0,

    /// One reply of `id`: the controls it changed, written to `out`. A reply that fails its
    /// check changes nothing, and the link's last good one stands.
    pub fn feed(self: *Decoder, id: links.Id, frame: record.Frame, out: *[max_changes]Change) []const Change {
        const l = @backingInt(id);
        if (frame.bytes.len != links.of(id).read or !links.checked(frame.bytes)) {
            self.bad_check[l] += 1;
            return out[0..0];
        }
        self.ok[l] += 1;
        const n = covered(id);
        const last = self.last[l][0..n];
        const now = frame.bytes[0..n];
        const level = if (self.next[l]) |expected| frame.seq != expected else true;
        self.next[l] = frame.seq +% 1;

        var count: usize = 0;
        for (map) |row| {
            if (row.link != id) continue;
            const value = read(row, now);
            switch (row.reads) {
                .control => |control| if (level or value != read(row, last)) {
                    out[count] = .{ .control = control, .value = value, .t_ns = frame.t_ns, .level = level };
                    count += 1;
                },
                .charted => {},
            }
        }
        if (!level) {
            for (last, now, charted[l][0..n]) |a, b, known| {
                if ((a ^ b) & ~known != 0) {
                    self.uncharted += 1;
                    break;
                }
            }
        }
        @memcpy(last, now);
        return out[0..count];
    }
};

const testing = std.testing;

/// A reply of `id` that is all zeros but what `set` writes, with its check.
fn reply(comptime id: links.Id, set: []const struct { usize, u8 }) [links.of(id).read]u8 {
    var frame: [links.of(id).read]u8 = @splat(0);
    for (set) |s| frame[s[0]] = s[1];
    const n = covered(id);
    std.mem.writeInt(u16, frame[n..][0..2], links.check(frame[0..n]), .big);
    return frame;
}

/// One reply of the unit's power controller, kept as the witness that the map reads the
/// real thing: that a reply off the unit passes our check, and that the two TEMPO sliders
/// are at bytes 2 and 14, 16 bits each, high byte first, once the reply is in the wire's
/// order. Every other reply in these tests is made in the test.
///
/// Recorded on the unit under the stock software by a panel capture harness, the left
/// slider being moved while the stock program's reads of the link were
/// traced: bus traffic, nothing of the deck's software or storage. The capture's own
/// analysis read the left slider as 8156 in it, and records that the right slider's bytes held
/// 0 throughout that run. The sample uses the stock program's byte order, in which each
/// group of four bytes is the wire's reversed.
const unit_reply = "dc1f000000009f1f00000000000000000000f01e00000000010000000000000100007b7c";

/// A recorded reply in the wire's order.
fn onTheWire(comptime spelled: []const u8) [spelled.len / 2]u8 {
    var bytes = @import("hex.zig").hex(spelled);
    var i: usize = 0;
    while (i + 4 <= bytes.len) : (i += 4) std.mem.reverse(u8, bytes[i..][0..4]);
    return bytes;
}

/// The power controller's reply with the left TEMPO slider at `left` and the right at
/// `right`, and nothing else in it.
fn sliders(left: u16, right: u16) [links.of(.power).read]u8 {
    return reply(.power, &.{
        .{ 2, @intCast(left >> 8) },
        .{ 3, @truncate(left) },
        .{ 14, @intCast(right >> 8) },
        .{ 15, @truncate(right) },
    });
}

const power = @backingInt(links.Id.power);

test "a reply off the unit passes the check and gives both tempo sliders where the capture read them" {
    var d: Decoder = .{};
    var out: [max_changes]Change = undefined;
    const first = onTheWire(unit_reply);
    try testing.expect(links.checked(&first));
    const levels = d.feed(.power, .{ .t_ns = 5, .seq = 40, .bytes = &first }, &out);
    // the link's first reply: every control on it as it stands, the sliders first
    try testing.expectEqual(@as(usize, 61), levels.len);
    try testing.expectEqual(Change{ .control = .{ .tempo = .left }, .value = 8156, .t_ns = 5, .level = true }, levels[0]);
    try testing.expectEqual(Change{ .control = .{ .tempo = .right }, .value = 0, .t_ns = 5, .level = true }, levels[1]);
    // its keys up and its knobs at 0
    for (levels[2..]) |level| try testing.expectEqual(@as(u16, 0), level.value);
    try testing.expectEqual(@as(u32, 1), d.ok[power]);
}

test "a slider moved is told as that slider's change, with its value and the reply's time; the other is not" {
    var d: Decoder = .{};
    var out: [max_changes]Change = undefined;
    // both at rest near their centres
    _ = d.feed(.power, .{ .t_ns = 5, .seq = 40, .bytes = &sliders(8156, 8095) }, &out);
    // the left one down to its bottom stop's reading, then up to its top stop's: the ends of
    // the 14 bits it uses
    const lowest = d.feed(.power, .{ .t_ns = 6, .seq = 41, .bytes = &sliders(20, 8095) }, &out);
    try testing.expectEqual(@as(usize, 1), lowest.len);
    try testing.expectEqual(Change{ .control = .{ .tempo = .left }, .value = 20, .t_ns = 6, .level = false }, lowest[0]);
    const highest = d.feed(.power, .{ .t_ns = 7, .seq = 42, .bytes = &sliders(16354, 8095) }, &out);
    try testing.expectEqual(@as(usize, 1), highest.len);
    try testing.expectEqual(@as(u16, 16354), highest[0].value);
    // and the right one alone
    const right = d.feed(.power, .{ .t_ns = 8, .seq = 43, .bytes = &sliders(16354, 15) }, &out);
    try testing.expectEqual(@as(usize, 1), right.len);
    try testing.expectEqual(Change{ .control = .{ .tempo = .right }, .value = 15, .t_ns = 8, .level = false }, right[0]);
    try testing.expectEqual(@as(u32, 4), d.ok[power]);
    try testing.expectEqual(@as(u32, 0), d.uncharted);
}

test "a reply that repeats tells nothing; a reply after a gap tells levels" {
    var d: Decoder = .{};
    var out: [max_changes]Change = undefined;
    const same = sliders(8156, 8095);
    _ = d.feed(.power, .{ .t_ns = 0, .seq = 0, .bytes = &same }, &out);
    try testing.expectEqual(@as(usize, 0), d.feed(.power, .{ .t_ns = 1, .seq = 1, .bytes = &same }, &out).len);
    // seq 2 was never read: nothing is known of what happened between
    const after = d.feed(.power, .{ .t_ns = 3, .seq = 3, .bytes = &same }, &out);
    try testing.expectEqual(@as(usize, 61), after.len);
    for (after) |change| try testing.expect(change.level);
}

test "a reply that fails its check changes nothing" {
    var d: Decoder = .{};
    var out: [max_changes]Change = undefined;
    _ = d.feed(.power, .{ .t_ns = 0, .seq = 0, .bytes = &sliders(8156, 8095) }, &out);
    // the left slider moved, and a bit of the reply flipped after its check was taken
    var bad = sliders(20, 8095);
    bad[3] ^= 1;
    try testing.expectEqual(@as(usize, 0), d.feed(.power, .{ .t_ns = 1, .seq = 1, .bytes = &bad }, &out).len);
    try testing.expectEqual(@as(u32, 1), d.bad_check[power]);
    // the good reply that follows is compared with the last good one, and seq 1 counts as lost
    const good = sliders(20, 8095);
    const next = d.feed(.power, .{ .t_ns = 2, .seq = 2, .bytes = &good }, &out);
    try testing.expectEqual(@as(u16, 20), next[0].value);
    try testing.expect(next[0].level);
    // a reply that is not this link's length is no good reply either
    try testing.expectEqual(@as(usize, 0), d.feed(.power, .{ .t_ns = 3, .seq = 3, .bytes = good[0..33] }, &out).len);
    try testing.expectEqual(@as(u32, 2), d.bad_check[power]);
}

test "the browse encoder and QUANTIZE are told; a byte the map knows and binds to nothing is not uncharted; any other is" {
    var d: Decoder = .{};
    var out: [max_changes]Change = undefined;
    var f = reply(.mixer, &.{ .{ 20, 0x80 }, .{ 24, 1 } });
    // the link's first reply: each of its controls as it stands, QUANTIZE and the two LOAD
    // keys up
    const levels = d.feed(.mixer, .{ .t_ns = 0, .seq = 0, .bytes = &f }, &out);
    try testing.expectEqual(@as(usize, 7), levels.len);
    try testing.expectEqual(Change{ .control = .quantize, .value = 0, .t_ns = 0, .level = true }, levels[0]);
    try testing.expectEqual(Change{ .control = .browse, .value = 0x8000, .t_ns = 0, .level = true }, levels[1]);
    try testing.expectEqual(Change{ .control = .{ .load = .left }, .value = 0, .t_ns = 0, .level = true }, levels[2]);
    try testing.expectEqual(Change{ .control = .{ .load = .right }, .value = 0, .t_ns = 0, .level = true }, levels[3]);

    // the browse encoder a step on
    f = reply(.mixer, &.{ .{ 20, 0x80 }, .{ 21, 1 }, .{ 24, 1 } });
    const turned = d.feed(.mixer, .{ .t_ns = 1, .seq = 1, .bytes = &f }, &out);
    try testing.expectEqual(Change{ .control = .browse, .value = 0x8001, .t_ns = 1, .level = false }, turned[0]);

    // a channel fader down to its stop, byte 24: a known byte, no control
    f = reply(.mixer, &.{ .{ 20, 0x80 }, .{ 21, 1 }, .{ 24, 0 } });
    try testing.expectEqual(@as(usize, 0), d.feed(.mixer, .{ .t_ns = 2, .seq = 2, .bytes = &f }, &out).len);
    try testing.expectEqual(@as(u32, 0), d.uncharted);

    // QUANTIZE pressed, byte 17 bit 7: told, alone
    f = reply(.mixer, &.{ .{ 17, 0x80 }, .{ 20, 0x80 }, .{ 21, 1 } });
    const pressed = d.feed(.mixer, .{ .t_ns = 3, .seq = 3, .bytes = &f }, &out);
    try testing.expectEqual(@as(usize, 1), pressed.len);
    try testing.expectEqual(Change{ .control = .quantize, .value = 1, .t_ns = 3, .level = false }, pressed[0]);
    try testing.expectEqual(@as(u32, 0), d.uncharted);

    // bit 0 of the QUANTIZE key's byte belongs to no row
    f = reply(.mixer, &.{ .{ 17, 0x81 }, .{ 20, 0x80 }, .{ 21, 1 } });
    try testing.expectEqual(@as(usize, 0), d.feed(.mixer, .{ .t_ns = 4, .seq = 4, .bytes = &f }, &out).len);
    try testing.expectEqual(@as(u32, 1), d.uncharted);
}

/// Where each control is, written out from spec/links.md's two tables and not from `map`: the
/// byte of its link's reply, its bit or its whole width, and the control told; null for a field
/// known and bound to nothing. A row of the map at another byte or bit, or bound to another
/// control, disagrees with its line here.
const placed = [_]struct { links.Id, u8, Field, ?Control }{
    .{ .power, 0, .word, .{ .vinyl_speed = .left } },
    .{ .power, 2, .word, .{ .tempo = .left } },
    .{ .power, 6, .{ .bits = 0x01 }, .{ .pad_mode = .{ .deck = .left, .key = .hot_cue } } },
    .{ .power, 6, .{ .bits = 0x02 }, .{ .pad_mode = .{ .deck = .left, .key = .beat_loop } } },
    .{ .power, 6, .{ .bits = 0x04 }, .{ .pad_mode = .{ .deck = .left, .key = .slip_loop } } },
    .{ .power, 6, .{ .bits = 0x08 }, .{ .pad_mode = .{ .deck = .left, .key = .beat_jump } } },
    .{ .power, 7, .{ .bits = 0x01 }, .{ .pad = .{ .deck = .left, .n = 0 } } },
    .{ .power, 7, .{ .bits = 0x02 }, .{ .pad = .{ .deck = .left, .n = 1 } } },
    .{ .power, 7, .{ .bits = 0x04 }, .{ .pad = .{ .deck = .left, .n = 2 } } },
    .{ .power, 7, .{ .bits = 0x08 }, .{ .pad = .{ .deck = .left, .n = 3 } } },
    .{ .power, 7, .{ .bits = 0x10 }, .{ .pad = .{ .deck = .left, .n = 4 } } },
    .{ .power, 7, .{ .bits = 0x20 }, .{ .pad = .{ .deck = .left, .n = 5 } } },
    .{ .power, 7, .{ .bits = 0x40 }, .{ .pad = .{ .deck = .left, .n = 6 } } },
    .{ .power, 7, .{ .bits = 0x80 }, .{ .pad = .{ .deck = .left, .n = 7 } } },
    .{ .power, 8, .{ .bits = 0x01 }, .{ .loop_in = .left } },
    .{ .power, 8, .{ .bits = 0x02 }, .{ .loop_out = .left } },
    .{ .power, 8, .{ .bits = 0x04 }, .{ .four_beat = .left } },
    .{ .power, 8, .{ .bits = 0x08 }, .{ .tempo_range = .left } },
    .{ .power, 8, .{ .bits = 0x10 }, .{ .call_next = .left } },
    .{ .power, 8, .{ .bits = 0x20 }, .{ .call_previous = .left } },
    .{ .power, 8, .{ .bits = 0x40 }, .{ .memory = .left } },
    .{ .power, 8, .{ .bits = 0x80 }, .{ .delete = .left } },
    .{ .power, 9, .{ .bits = 0x01 }, .{ .reloop = .left } },
    .{ .power, 9, .{ .bits = 0x02 }, .{ .slip = .left } },
    .{ .power, 9, .{ .bits = 0x04 }, .{ .reverse = .left } },
    .{ .power, 9, .{ .bits = 0x08 }, .{ .jog_mode = .left } },
    .{ .power, 9, .{ .bits = 0x10 }, null }, // MASTER
    .{ .power, 9, .{ .bits = 0x20 }, null }, // BEAT SYNC
    .{ .power, 9, .{ .bits = 0x40 }, null }, // MASTER TEMPO
    .{ .power, 9, .{ .bits = 0x80 }, .{ .tempo_reset = .left } },
    .{ .power, 10, .{ .bits = 0x01 }, .{ .search_forward = .left } },
    .{ .power, 10, .{ .bits = 0x02 }, .{ .search_back = .left } },
    .{ .power, 10, .{ .bits = 0x04 }, null }, // TRACK SEARCH forward
    .{ .power, 10, .{ .bits = 0x08 }, null }, // TRACK SEARCH back
    .{ .power, 10, .{ .bits = 0x10 }, null }, // USB STOP
    .{ .power, 11, .{ .bits = 0x01 }, .{ .shift = .left } },
    .{ .power, 12, .word, .{ .vinyl_speed = .right } },
    .{ .power, 14, .word, .{ .tempo = .right } },
    .{ .power, 18, .{ .bits = 0x01 }, .{ .pad_mode = .{ .deck = .right, .key = .hot_cue } } },
    .{ .power, 18, .{ .bits = 0x02 }, .{ .pad_mode = .{ .deck = .right, .key = .beat_loop } } },
    .{ .power, 18, .{ .bits = 0x04 }, .{ .pad_mode = .{ .deck = .right, .key = .slip_loop } } },
    .{ .power, 18, .{ .bits = 0x08 }, .{ .pad_mode = .{ .deck = .right, .key = .beat_jump } } },
    .{ .power, 19, .{ .bits = 0x01 }, .{ .pad = .{ .deck = .right, .n = 0 } } },
    .{ .power, 19, .{ .bits = 0x02 }, .{ .pad = .{ .deck = .right, .n = 1 } } },
    .{ .power, 19, .{ .bits = 0x04 }, .{ .pad = .{ .deck = .right, .n = 2 } } },
    .{ .power, 19, .{ .bits = 0x08 }, .{ .pad = .{ .deck = .right, .n = 3 } } },
    .{ .power, 19, .{ .bits = 0x10 }, .{ .pad = .{ .deck = .right, .n = 4 } } },
    .{ .power, 19, .{ .bits = 0x20 }, .{ .pad = .{ .deck = .right, .n = 5 } } },
    .{ .power, 19, .{ .bits = 0x40 }, .{ .pad = .{ .deck = .right, .n = 6 } } },
    .{ .power, 19, .{ .bits = 0x80 }, .{ .pad = .{ .deck = .right, .n = 7 } } },
    .{ .power, 20, .{ .bits = 0x01 }, .{ .loop_in = .right } },
    .{ .power, 20, .{ .bits = 0x02 }, .{ .loop_out = .right } },
    .{ .power, 20, .{ .bits = 0x04 }, .{ .four_beat = .right } },
    .{ .power, 20, .{ .bits = 0x08 }, .{ .tempo_range = .right } },
    .{ .power, 20, .{ .bits = 0x10 }, .{ .call_next = .right } },
    .{ .power, 20, .{ .bits = 0x20 }, .{ .call_previous = .right } },
    .{ .power, 20, .{ .bits = 0x40 }, .{ .memory = .right } },
    .{ .power, 20, .{ .bits = 0x80 }, .{ .delete = .right } },
    .{ .power, 21, .{ .bits = 0x01 }, .{ .reloop = .right } },
    .{ .power, 21, .{ .bits = 0x02 }, .{ .slip = .right } },
    .{ .power, 21, .{ .bits = 0x04 }, .{ .reverse = .right } },
    .{ .power, 21, .{ .bits = 0x08 }, .{ .jog_mode = .right } },
    .{ .power, 21, .{ .bits = 0x10 }, null }, // MASTER
    .{ .power, 21, .{ .bits = 0x20 }, null }, // BEAT SYNC
    .{ .power, 21, .{ .bits = 0x40 }, null }, // MASTER TEMPO
    .{ .power, 21, .{ .bits = 0x80 }, .{ .tempo_reset = .right } },
    .{ .power, 22, .{ .bits = 0x01 }, .{ .search_forward = .right } },
    .{ .power, 22, .{ .bits = 0x02 }, .{ .search_back = .right } },
    .{ .power, 22, .{ .bits = 0x04 }, null }, // TRACK SEARCH forward
    .{ .power, 22, .{ .bits = 0x08 }, null }, // TRACK SEARCH back
    .{ .power, 22, .{ .bits = 0x10 }, null }, // USB STOP
    .{ .power, 23, .{ .bits = 0x01 }, .{ .shift = .right } },
    .{ .power, 24, .{ .bits = 0x01 }, .standby },
    .{ .power, 25, .{ .bits = 0x01 }, null }, // a key not known
    .{ .power, 28, .byte, null }, // 01 in every reply
    .{ .mixer, 0, .{ .bits = 0x80 }, null }, // standby prepared
    .{ .mixer, 0, .{ .bits = 0x10 }, null }, // the test mode
    .{ .mixer, 0, .{ .bits = 0x08 }, null }, // idle
    .{ .mixer, 16, .{ .bits = 0x01 }, .browse_open },
    .{ .mixer, 16, .{ .bits = 0x08 }, .menu },
    .{ .mixer, 17, .{ .bits = 0x10 }, .{ .load = .left } },
    .{ .mixer, 17, .{ .bits = 0x20 }, .{ .load = .right } },
    .{ .mixer, 17, .{ .bits = 0x80 }, .quantize },
    .{ .mixer, 19, .{ .bits = 0x01 }, .browse_push },
    .{ .mixer, 20, .word, .browse },
    .{ .mixer, 24, .byte, null }, // channel 1 on air
    .{ .mixer, 25, .byte, null }, // channel 2 on air
};

test "every control is at its byte and bit, told alone when it moves and when it moves back, every other bit of the reply down or up; a field bound to nothing is told as nothing, and is not uncharted" {
    var known: [links.count][max_covered]u8 = @splat(@splat(0));
    for (placed) |place| {
        const id, const offset, const field, const control = place;
        errdefer std.debug.print("{t} byte {d} {any}\n", .{ id, offset, field });
        const len = links.of(id).read;
        for ([_]u8{ 0x00, 0xff }) |others| {
            var rest: [links.max_read]u8 = @splat(others);
            var moved = rest;
            const read_known = &known[@backingInt(id)];
            const before: u16, const after: u16 = switch (field) {
                .bits => |bit| values: {
                    moved[offset] ^= bit;
                    read_known[offset] |= bit;
                    break :values .{ others & 1, ~others & 1 };
                },
                .byte => values: {
                    moved[offset] = 0x5a;
                    read_known[offset] = 0xff;
                    break :values .{ others, 0x5a };
                },
                // high byte first
                .word => values: {
                    moved[offset..][0..2].* = .{ 0x12, 0x34 };
                    read_known[offset..][0..2].* = .{ 0xff, 0xff };
                    break :values .{ others * @as(u16, 0x101), 0x1234 };
                },
            };
            links.stamp(rest[0..len]);
            links.stamp(moved[0..len]);

            var d: Decoder = .{};
            var out: [max_changes]Change = undefined;
            _ = d.feed(id, .{ .t_ns = 1, .seq = 10, .bytes = rest[0..len] }, &out);
            for ([_][]const u8{ moved[0..len], rest[0..len] }, [_]u16{ after, before }, 2..) |bytes, value, t| {
                const told = d.feed(id, .{ .t_ns = t, .seq = @intCast(9 + t), .bytes = bytes }, &out);
                const want = [_]Change{.{ .control = control orelse .browse, .value = value, .t_ns = t, .level = false }};
                try testing.expectEqualSlices(Change, if (control == null) &.{} else &want, told);
            }
            try testing.expectEqual(@as(u32, 0), d.uncharted);
        }
    }
    // and the map reads no bit that has no line above
    try testing.expectEqual(known, charted);
}

test "a deck's pad mode key and its pads down in one reply are told the key first, then the pads in their order" {
    var out: [max_changes]Change = undefined;
    for ([_]board.Deck{ .left, .right }, [_]usize{ 6, 18 }) |deck, at| {
        var d: Decoder = .{};
        var bytes = reply(.power, &.{});
        _ = d.feed(.power, .{ .t_ns = 0, .seq = 0, .bytes = &bytes }, &out);
        bytes[at..][0..2].* = .{ 0x08, 0xff };
        links.stamp(&bytes);
        const told = d.feed(.power, .{ .t_ns = 1, .seq = 1, .bytes = &bytes }, &out);
        try testing.expectEqual(@as(usize, 1 + pads), told.len);
        try testing.expectEqual(Control{ .pad_mode = .{ .deck = deck, .key = .beat_jump } }, told[0].control);
        for (told[1..], 0..) |pad, n| try testing.expectEqual(Control{ .pad = .{ .deck = deck, .n = @intCast(n) } }, pad.control);
    }
}

test "SHIFT and VINYL SPEED ADJUST moved in one reply are told SHIFT first" {
    var d: Decoder = .{};
    var out: [max_changes]Change = undefined;
    _ = d.feed(.power, .{ .t_ns = 0, .seq = 0, .bytes = &sliders(8156, 8095) }, &out);
    // the right deck's SHIFT down and its knob at its far stop, the sliders where they were
    const keys = reply(.power, &.{ .{ 2, 0x1f }, .{ 3, 0xdc }, .{ 12, 0x03 }, .{ 13, 0xff }, .{ 14, 0x1f }, .{ 15, 0x9f }, .{ 23, 0x01 } });
    const told = d.feed(.power, .{ .t_ns = 1, .seq = 1, .bytes = &keys }, &out);
    try testing.expectEqual(@as(usize, 2), told.len);
    try testing.expectEqual(Change{ .control = .{ .shift = .right }, .value = 1, .t_ns = 1, .level = false }, told[0]);
    try testing.expectEqual(Change{ .control = .{ .vinyl_speed = .right }, .value = 0x3ff, .t_ns = 1, .level = false }, told[1]);
}

test "every row lies inside its link's checked bytes and no two rows of a link read the same bit" {
    for (map, 0..) |a, i| {
        try testing.expect(a.offset + a.field.len() <= covered(a.link));
        for (map[i + 1 ..]) |b| {
            if (a.link != b.link) continue;
            const apart = a.offset + a.field.len() <= b.offset or b.offset + b.field.len() <= a.offset;
            // two keys may share a byte, each its own bits
            const bits_apart = a.offset == b.offset and a.field == .bits and b.field == .bits and a.field.bits & b.field.bits == 0;
            try testing.expect(apart or bits_apart);
        }
    }
}
