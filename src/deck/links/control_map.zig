//! The control map: which bytes of which microcontroller's reply are which control, as one
//! table, and the one decoder that reads it. A reply carries the state of every control on
//! its microcontroller, so a reply is a level: the decoder compares each with the link's
//! last good one and says what changed, and after a gap it says every control as it stands
//! instead of trusting an edge.
//!
//! The rows are stated from the firmware analysis: each controller's own code says where a
//! reply's bit comes from, and for every key and control the stock host's reading of the
//! reply names it and agrees. A row says when it has also been seen on the unit. Their
//! record, with what is inferred, is in docs/components/deck/spec/links.md.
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
    /// A deck's channel on air, by the mixer's own rule: not 0 while it is.
    on_air: board.Deck,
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

/// The one place a control's position is declared. Every row is read from the firmware
/// analysis; a row's comment is its name and what has been seen of it on the unit:
/// validated (confirmed in repeated runs), seen (in one run), or nothing yet.
pub const map = [_]Row{
    // Left TEMPO slider, Right TEMPO slider: validated
    .{ .link = .erp, .offset = 2, .field = .word, .reads = .{ .control = .{ .tempo = .left } } },
    .{ .link = .erp, .offset = 14, .field = .word, .reads = .{ .control = .{ .tempo = .right } } },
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
    // Browse rotation: the mixer's own timer counts the selector, around 0x8000, one a
    // detent. Seen: five clockwise clicks increase the counter by five, anticlockwise
    // returns it.
    .{ .link = .mixer, .offset = 20, .field = .word, .reads = .{ .control = .browse } },
    // Channel 1's, channel 2's on-air flag: 1 when the mixer's own rule says the channel is on
    // air (its fader past the curve's threshold, its EQ knobs, the crossfader and more:
    // xz-linux's mculink spec, mixer.md). 24 is validated, seen on the unit with its fader
    // moved alone; 25 is seen, not yet alone. What the play meter makes of each: controls.md
    .{ .link = .mixer, .offset = 24, .field = .byte, .reads = .{ .control = .{ .on_air = .left } } },
    .{ .link = .mixer, .offset = 25, .field = .byte, .reads = .{ .control = .{ .on_air = .right } } },
    // LOAD 1, LOAD 2: validated. Charted under our own program at a sitting at the unit
    // (the charting probe, src/probes/links-chart/): each key pressed three
    // times alone, and again in another order; nothing else of any link changed with them
    .{ .link = .mixer, .offset = 17, .field = .{ .bits = 0x10 }, .reads = .{ .control = .{ .load = .left } } },
    .{ .link = .mixer, .offset = 17, .field = .{ .bits = 0x20 }, .reads = .{ .control = .{ .load = .right } } },
    // Rotary selector push: seen, three presses. Bit 7 of this byte is one the mixer does
    // not write, and shows the cycle before's bit 0 mirrored: it moves for a moment at a push
    .{ .link = .mixer, .offset = 19, .field = .{ .bits = 0x01 }, .reads = .{ .control = .browse_push } },
    .{ .link = .mixer, .offset = 19, .field = .{ .bits = 0x80 }, .reads = .charted },
    // MENU and BROWSE: seen, three isolated presses each at a sitting at the unit
    .{ .link = .mixer, .offset = 16, .field = .{ .bits = 0x08 }, .reads = .{ .control = .menu } },
    .{ .link = .mixer, .offset = 16, .field = .{ .bits = 0x01 }, .reads = .{ .control = .browse_open } },
    // The rest of the keys the mixer reads by its own converter, each 1 while down, bound
    // to nothing yet: TAG LIST, INFO, rekordbox, LINK, USB1 and USB2 in byte 16; BACK, TAG
    // TRACK, TRACK FILTER, SHORTCUT and TIME MODE/AUTO CUE in byte 17
    .{ .link = .mixer, .offset = 16, .field = .{ .bits = 0x02 }, .reads = .charted },
    .{ .link = .mixer, .offset = 16, .field = .{ .bits = 0x04 }, .reads = .charted },
    .{ .link = .mixer, .offset = 16, .field = .{ .bits = 0x10 }, .reads = .charted },
    .{ .link = .mixer, .offset = 16, .field = .{ .bits = 0x20 }, .reads = .charted },
    .{ .link = .mixer, .offset = 16, .field = .{ .bits = 0x40 }, .reads = .charted },
    .{ .link = .mixer, .offset = 16, .field = .{ .bits = 0x80 }, .reads = .charted },
    .{ .link = .mixer, .offset = 17, .field = .{ .bits = 0x01 }, .reads = .charted },
    .{ .link = .mixer, .offset = 17, .field = .{ .bits = 0x02 }, .reads = .charted },
    .{ .link = .mixer, .offset = 17, .field = .{ .bits = 0x04 }, .reads = .charted },
    .{ .link = .mixer, .offset = 17, .field = .{ .bits = 0x08 }, .reads = .charted },
    .{ .link = .mixer, .offset = 17, .field = .{ .bits = 0x40 }, .reads = .charted },
    // The mixer's switches, from the panel's controller: byte 8 the CH3, CH4 and AUX input
    // selectors, two bits each from bit 0; byte 9 the four channels' crossfader assign, two
    // bits each (0 through, 1 side A, 2 side B); byte 10 MIC1 and MIC2 on, two bits each;
    // byte 11 bit 0 the feedback eliminator's switch, bit 7 the level of a port line
    .{ .link = .mixer, .offset = 8, .field = .{ .bits = 0x3f }, .reads = .charted },
    .{ .link = .mixer, .offset = 9, .field = .byte, .reads = .charted },
    .{ .link = .mixer, .offset = 10, .field = .{ .bits = 0x0f }, .reads = .charted },
    .{ .link = .mixer, .offset = 11, .field = .{ .bits = 0x81 }, .reads = .charted },
    // The touch strip: two touch flags and the chosen touch's zone, its place, then each
    // touch's place
    .{ .link = .mixer, .offset = 12, .field = .word, .reads = .charted },
    .{ .link = .mixer, .offset = 14, .field = .word, .reads = .charted },
    // Channels 3's and 4's on-air flags
    .{ .link = .mixer, .offset = 26, .field = .word, .reads = .charted },
    // The beat effect's state: 28 on, 29 its type (the selector's position, 0 to 13), 30 its
    // channel (0 to 10), 31 quantize, 32 the beats' index plus one, 33 tap, 34 out of range,
    // 35 the master's and the AUX's levels not zero, 36 to 37 the BPM times ten, 38 to 39 a
    // parameter
    .{ .link = .mixer, .offset = 28, .field = .word, .reads = .charted },
    .{ .link = .mixer, .offset = 30, .field = .word, .reads = .charted },
    .{ .link = .mixer, .offset = 32, .field = .word, .reads = .charted },
    .{ .link = .mixer, .offset = 34, .field = .word, .reads = .charted },
    .{ .link = .mixer, .offset = 36, .field = .word, .reads = .charted },
    .{ .link = .mixer, .offset = 38, .field = .word, .reads = .charted },
    // The versions: the sound processor's, the panel controller's, the touch strip's, the
    // mixer controller's own
    .{ .link = .mixer, .offset = 40, .field = .word, .reads = .charted },
    .{ .link = .mixer, .offset = 44, .field = .word, .reads = .charted },
    .{ .link = .mixer, .offset = 46, .field = .word, .reads = .charted },
    .{ .link = .mixer, .offset = 48, .field = .word, .reads = .charted },
    // Bits the mixer's reply builder does not write, which show the cycle before's bits
    // mirrored (byte 19 bit 7 above is one): byte 0 bits 0 to 2, byte 1 bits 5 to 7, byte 8
    // bits 6 and 7, byte 10 bits 4 to 7. And two it echoes: byte 0 bit 6 the frame's own,
    // byte 1 bits 0 to 2 the test pattern's number
    .{ .link = .mixer, .offset = 0, .field = .{ .bits = 0x47 }, .reads = .charted },
    .{ .link = .mixer, .offset = 1, .field = .{ .bits = 0xe7 }, .reads = .charted },
    .{ .link = .mixer, .offset = 8, .field = .{ .bits = 0xc0 }, .reads = .charted },
    .{ .link = .mixer, .offset = 10, .field = .{ .bits = 0xf0 }, .reads = .charted },
    // The jogs' links have no row: a jog's reply is read by its deck, through the jog's own
    // table of what its bytes say (src/deck/jog/reply.zig; spec/controls.md, "The jog's reply")

    // The erp controller's keys. Each is at the bit its key scan puts it and the stock
    // host reads it at, and all but REV, USB STOP and TRACK MARK were also seen at the
    // sitting of 2026-11-23: pressed twice on each deck, the bit rising exactly twice.
    //
    // SHIFT, JOG MODE, TEMPO RESET: each 1 while it is down, pressed twice a second apart;
    // the right deck's each the left's byte plus 12. SHIFT before VINYL SPEED ADJUST, so
    // that SHIFT and the knob in one reply are told SHIFT first
    .{ .link = .erp, .offset = links.erp_shift_bytes[0], .field = .{ .bits = 0x01 }, .reads = .{ .control = .{ .shift = .left } } },
    .{ .link = .erp, .offset = links.erp_shift_bytes[1], .field = .{ .bits = 0x01 }, .reads = .{ .control = .{ .shift = .right } } },
    .{ .link = .erp, .offset = 9, .field = .{ .bits = 0x08 }, .reads = .{ .control = .{ .jog_mode = .left } } },
    .{ .link = .erp, .offset = 21, .field = .{ .bits = 0x08 }, .reads = .{ .control = .{ .jog_mode = .right } } },
    .{ .link = .erp, .offset = 8, .field = .{ .bits = 0x08 }, .reads = .{ .control = .{ .tempo_range = .left } } },
    .{ .link = .erp, .offset = 20, .field = .{ .bits = 0x08 }, .reads = .{ .control = .{ .tempo_range = .right } } },
    .{ .link = .erp, .offset = 9, .field = .{ .bits = 0x80 }, .reads = .{ .control = .{ .tempo_reset = .left } } },
    .{ .link = .erp, .offset = 21, .field = .{ .bits = 0x80 }, .reads = .{ .control = .{ .tempo_reset = .right } } },
    // LOOP IN, LOOP OUT, RELOOP/EXIT: each 1 while it is down, the right deck's the left's
    // byte plus 12
    .{ .link = .erp, .offset = 8, .field = .{ .bits = 0x01 }, .reads = .{ .control = .{ .loop_in = .left } } },
    .{ .link = .erp, .offset = 20, .field = .{ .bits = 0x01 }, .reads = .{ .control = .{ .loop_in = .right } } },
    .{ .link = .erp, .offset = 8, .field = .{ .bits = 0x02 }, .reads = .{ .control = .{ .loop_out = .left } } },
    .{ .link = .erp, .offset = 20, .field = .{ .bits = 0x02 }, .reads = .{ .control = .{ .loop_out = .right } } },
    .{ .link = .erp, .offset = 9, .field = .{ .bits = 0x01 }, .reads = .{ .control = .{ .reloop = .left } } },
    .{ .link = .erp, .offset = 21, .field = .{ .bits = 0x01 }, .reads = .{ .control = .{ .reloop = .right } } },
    // SLIP: 1 while it is down, bit 1 of RELOOP/EXIT's byte
    .{ .link = .erp, .offset = 9, .field = .{ .bits = 0x02 }, .reads = .{ .control = .{ .slip = .left } } },
    .{ .link = .erp, .offset = 21, .field = .{ .bits = 0x02 }, .reads = .{ .control = .{ .slip = .right } } },
    // The pad mode keys (HOT CUE, BEAT LOOP, SLIP LOOP, BEAT JUMP), the eight pads, 4 BEAT,
    // CUE/LOOP CALL next and previous, MEMORY and DELETE: each 1 while it is down, the right
    // deck's the left's byte plus 12. The mode keys are a ladder, one told at a time; a pad
    // is down or up, with no measure of how hard. The mode keys before the pads, so
    // that a mode key and a pad in one reply are told the mode first; the pads in their order
    .{ .link = .erp, .offset = 6, .field = .{ .bits = 0x01 }, .reads = .{ .control = .{ .pad_mode = .{ .deck = .left, .key = .hot_cue } } } },
    .{ .link = .erp, .offset = 18, .field = .{ .bits = 0x01 }, .reads = .{ .control = .{ .pad_mode = .{ .deck = .right, .key = .hot_cue } } } },
    .{ .link = .erp, .offset = 6, .field = .{ .bits = 0x02 }, .reads = .{ .control = .{ .pad_mode = .{ .deck = .left, .key = .beat_loop } } } },
    .{ .link = .erp, .offset = 18, .field = .{ .bits = 0x02 }, .reads = .{ .control = .{ .pad_mode = .{ .deck = .right, .key = .beat_loop } } } },
    .{ .link = .erp, .offset = 6, .field = .{ .bits = 0x04 }, .reads = .{ .control = .{ .pad_mode = .{ .deck = .left, .key = .slip_loop } } } },
    .{ .link = .erp, .offset = 18, .field = .{ .bits = 0x04 }, .reads = .{ .control = .{ .pad_mode = .{ .deck = .right, .key = .slip_loop } } } },
    .{ .link = .erp, .offset = 6, .field = .{ .bits = 0x08 }, .reads = .{ .control = .{ .pad_mode = .{ .deck = .left, .key = .beat_jump } } } },
    .{ .link = .erp, .offset = 18, .field = .{ .bits = 0x08 }, .reads = .{ .control = .{ .pad_mode = .{ .deck = .right, .key = .beat_jump } } } },
    .{ .link = .erp, .offset = 7, .field = .{ .bits = 0x01 }, .reads = .{ .control = .{ .pad = .{ .deck = .left, .n = 0 } } } },
    .{ .link = .erp, .offset = 7, .field = .{ .bits = 0x02 }, .reads = .{ .control = .{ .pad = .{ .deck = .left, .n = 1 } } } },
    .{ .link = .erp, .offset = 7, .field = .{ .bits = 0x04 }, .reads = .{ .control = .{ .pad = .{ .deck = .left, .n = 2 } } } },
    .{ .link = .erp, .offset = 7, .field = .{ .bits = 0x08 }, .reads = .{ .control = .{ .pad = .{ .deck = .left, .n = 3 } } } },
    .{ .link = .erp, .offset = 7, .field = .{ .bits = 0x10 }, .reads = .{ .control = .{ .pad = .{ .deck = .left, .n = 4 } } } },
    .{ .link = .erp, .offset = 7, .field = .{ .bits = 0x20 }, .reads = .{ .control = .{ .pad = .{ .deck = .left, .n = 5 } } } },
    .{ .link = .erp, .offset = 7, .field = .{ .bits = 0x40 }, .reads = .{ .control = .{ .pad = .{ .deck = .left, .n = 6 } } } },
    .{ .link = .erp, .offset = 7, .field = .{ .bits = 0x80 }, .reads = .{ .control = .{ .pad = .{ .deck = .left, .n = 7 } } } },
    .{ .link = .erp, .offset = 19, .field = .{ .bits = 0x01 }, .reads = .{ .control = .{ .pad = .{ .deck = .right, .n = 0 } } } },
    .{ .link = .erp, .offset = 19, .field = .{ .bits = 0x02 }, .reads = .{ .control = .{ .pad = .{ .deck = .right, .n = 1 } } } },
    .{ .link = .erp, .offset = 19, .field = .{ .bits = 0x04 }, .reads = .{ .control = .{ .pad = .{ .deck = .right, .n = 2 } } } },
    .{ .link = .erp, .offset = 19, .field = .{ .bits = 0x08 }, .reads = .{ .control = .{ .pad = .{ .deck = .right, .n = 3 } } } },
    .{ .link = .erp, .offset = 19, .field = .{ .bits = 0x10 }, .reads = .{ .control = .{ .pad = .{ .deck = .right, .n = 4 } } } },
    .{ .link = .erp, .offset = 19, .field = .{ .bits = 0x20 }, .reads = .{ .control = .{ .pad = .{ .deck = .right, .n = 5 } } } },
    .{ .link = .erp, .offset = 19, .field = .{ .bits = 0x40 }, .reads = .{ .control = .{ .pad = .{ .deck = .right, .n = 6 } } } },
    .{ .link = .erp, .offset = 19, .field = .{ .bits = 0x80 }, .reads = .{ .control = .{ .pad = .{ .deck = .right, .n = 7 } } } },
    .{ .link = .erp, .offset = 8, .field = .{ .bits = 0x04 }, .reads = .{ .control = .{ .four_beat = .left } } },
    .{ .link = .erp, .offset = 20, .field = .{ .bits = 0x04 }, .reads = .{ .control = .{ .four_beat = .right } } },
    .{ .link = .erp, .offset = 8, .field = .{ .bits = 0x10 }, .reads = .{ .control = .{ .call_next = .left } } },
    .{ .link = .erp, .offset = 20, .field = .{ .bits = 0x10 }, .reads = .{ .control = .{ .call_next = .right } } },
    .{ .link = .erp, .offset = 8, .field = .{ .bits = 0x20 }, .reads = .{ .control = .{ .call_previous = .left } } },
    .{ .link = .erp, .offset = 20, .field = .{ .bits = 0x20 }, .reads = .{ .control = .{ .call_previous = .right } } },
    .{ .link = .erp, .offset = 8, .field = .{ .bits = 0x40 }, .reads = .{ .control = .{ .memory = .left } } },
    .{ .link = .erp, .offset = 20, .field = .{ .bits = 0x40 }, .reads = .{ .control = .{ .memory = .right } } },
    .{ .link = .erp, .offset = 8, .field = .{ .bits = 0x80 }, .reads = .{ .control = .{ .delete = .left } } },
    .{ .link = .erp, .offset = 20, .field = .{ .bits = 0x80 }, .reads = .{ .control = .{ .delete = .right } } },
    // A deck's keys with no function yet, each 1 while it is down, the right deck's the
    // left's byte plus 12: MASTER, BEAT SYNC and MASTER TEMPO; TRACK SEARCH forward and
    // back. Each is known and bound to nothing, and gets its control in the change that
    // binds it
    .{ .link = .erp, .offset = 9, .field = .{ .bits = 0x70 }, .reads = .charted },
    .{ .link = .erp, .offset = 21, .field = .{ .bits = 0x70 }, .reads = .charted },
    // REV, of that group, bound: the deck's direction and its censor (Core's deck spec,
    // "Reverse", "Censor"). Not yet seen in a reply off the unit
    .{ .link = .erp, .offset = 9, .field = .{ .bits = 0x04 }, .reads = .{ .control = .{ .reverse = .left } } },
    .{ .link = .erp, .offset = 21, .field = .{ .bits = 0x04 }, .reads = .{ .control = .{ .reverse = .right } } },
    .{ .link = .erp, .offset = 10, .field = .{ .bits = 0x0c }, .reads = .charted },
    .{ .link = .erp, .offset = 22, .field = .{ .bits = 0x0c }, .reads = .charted },
    // SEARCH forward and back, of that group, bound: the deck's own to hold and time
    // (Core's deck spec, "Search")
    .{ .link = .erp, .offset = 10, .field = .{ .bits = 0x01 }, .reads = .{ .control = .{ .search_forward = .left } } },
    .{ .link = .erp, .offset = 22, .field = .{ .bits = 0x01 }, .reads = .{ .control = .{ .search_forward = .right } } },
    .{ .link = .erp, .offset = 10, .field = .{ .bits = 0x02 }, .reads = .{ .control = .{ .search_back = .left } } },
    .{ .link = .erp, .offset = 22, .field = .{ .bits = 0x02 }, .reads = .{ .control = .{ .search_back = .right } } },
    // USB STOP: the left deck's byte's bit is USB1 STOP and the right deck's USB2 STOP, both
    // keys on the right deck's board. Not pressed at the sitting
    .{ .link = .erp, .offset = 10, .field = .{ .bits = 0x10 }, .reads = .charted },
    .{ .link = .erp, .offset = 22, .field = .{ .bits = 0x10 }, .reads = .charted },
    // The standby key (REC/WAKE), 1 from a quarter of a millisecond after it goes down until
    // 20 ms after it comes up; and TRACK MARK, a key of the right deck's board
    .{ .link = .erp, .offset = links.erp_second_key_byte, .field = .{ .bits = 0x01 }, .reads = .{ .control = .standby } },
    .{ .link = .erp, .offset = 25, .field = .{ .bits = 0x01 }, .reads = .charted },
    // The power switch, 1 on: the link driver's to act on (`board.links.power_switch_byte`)
    .{ .link = .erp, .offset = 27, .field = .{ .bits = 0x01 }, .reads = .charted },
    // 01 at byte 28 and 00 at 29 in every reply the controller makes (power-controller.md)
    .{ .link = .erp, .offset = 28, .field = .byte, .reads = .charted },
    // The TEMPO slider's centre trimmer, set at the factory, in the slider's own scale: not
    // a control
    .{ .link = .erp, .offset = 4, .field = .word, .reads = .charted },
    .{ .link = .erp, .offset = 16, .field = .word, .reads = .charted },
    // VINYL SPEED ADJUST: 10 bits, high byte first, 0 to 1,023 with the last ten steps at
    // each end held to the end, not inverted by the controller: 0 at the end its track
    // meets ground. Seen turned to each stop and back; which stop reads 0 was not recorded
    .{ .link = .erp, .offset = 0, .field = .word, .reads = .{ .control = .{ .vinyl_speed = .left } } },
    .{ .link = .erp, .offset = 12, .field = .word, .reads = .{ .control = .{ .vinyl_speed = .right } } },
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
    /// Replies whose check passed, and failed, per link. These and `uncharted` are running
    /// totals, which wrap.
    ok: [links.count]u32 = @splat(0),
    bad_check: [links.count]u32 = @splat(0),
    /// Replies in which a bit no row reads differed from the reply before.
    uncharted: u32 = 0,

    /// One reply of `id`: the controls it changed, written to `out`. A reply that fails its
    /// check changes nothing, and the link's last good one stands.
    pub fn feed(self: *Decoder, id: links.Id, frame: record.Frame, out: *[max_changes]Change) []const Change {
        const l = @backingInt(id);
        if (frame.bytes.len != links.of(id).read or !links.checked(frame.bytes)) {
            self.bad_check[l] +%= 1;
            return out[0..0];
        }
        self.ok[l] +%= 1;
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
                    self.uncharted +%= 1;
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
fn sliders(left: u16, right: u16) [links.of(.erp).read]u8 {
    return reply(.erp, &.{
        .{ 2, @intCast(left >> 8) },
        .{ 3, @truncate(left) },
        .{ 14, @intCast(right >> 8) },
        .{ 15, @truncate(right) },
    });
}

const erp = @backingInt(links.Id.erp);

test "a reply off the unit passes the check and gives both tempo sliders where the capture read them" {
    var d: Decoder = .{};
    var out: [max_changes]Change = undefined;
    const first = onTheWire(unit_reply);
    try testing.expect(links.checked(&first));
    const levels = d.feed(.erp, .{ .t_ns = 5, .seq = 40, .bytes = &first }, &out);
    // the link's first reply: every control on it as it stands, the sliders first
    try testing.expectEqual(@as(usize, 61), levels.len);
    try testing.expectEqual(Change{ .control = .{ .tempo = .left }, .value = 8156, .t_ns = 5, .level = true }, levels[0]);
    try testing.expectEqual(Change{ .control = .{ .tempo = .right }, .value = 0, .t_ns = 5, .level = true }, levels[1]);
    // its keys up and its knobs at 0
    for (levels[2..]) |level| try testing.expectEqual(@as(u16, 0), level.value);
    try testing.expectEqual(@as(u32, 1), d.ok[erp]);
}

test "a slider moved is told as that slider's change, with its value and the reply's time; the other is not" {
    var d: Decoder = .{};
    var out: [max_changes]Change = undefined;
    // both at rest near their centres
    _ = d.feed(.erp, .{ .t_ns = 5, .seq = 40, .bytes = &sliders(8156, 8095) }, &out);
    // the left one down to its bottom stop's reading, then up to its top stop's: the ends of
    // the 14 bits it uses
    const lowest = d.feed(.erp, .{ .t_ns = 6, .seq = 41, .bytes = &sliders(20, 8095) }, &out);
    try testing.expectEqual(@as(usize, 1), lowest.len);
    try testing.expectEqual(Change{ .control = .{ .tempo = .left }, .value = 20, .t_ns = 6, .level = false }, lowest[0]);
    const highest = d.feed(.erp, .{ .t_ns = 7, .seq = 42, .bytes = &sliders(16354, 8095) }, &out);
    try testing.expectEqual(@as(usize, 1), highest.len);
    try testing.expectEqual(@as(u16, 16354), highest[0].value);
    // and the right one alone
    const right = d.feed(.erp, .{ .t_ns = 8, .seq = 43, .bytes = &sliders(16354, 15) }, &out);
    try testing.expectEqual(@as(usize, 1), right.len);
    try testing.expectEqual(Change{ .control = .{ .tempo = .right }, .value = 15, .t_ns = 8, .level = false }, right[0]);
    try testing.expectEqual(@as(u32, 4), d.ok[erp]);
    try testing.expectEqual(@as(u32, 0), d.uncharted);
}

test "a reply that repeats tells nothing; a reply after a gap tells levels" {
    var d: Decoder = .{};
    var out: [max_changes]Change = undefined;
    const same = sliders(8156, 8095);
    _ = d.feed(.erp, .{ .t_ns = 0, .seq = 0, .bytes = &same }, &out);
    try testing.expectEqual(@as(usize, 0), d.feed(.erp, .{ .t_ns = 1, .seq = 1, .bytes = &same }, &out).len);
    // seq 2 was never read: nothing is known of what happened between
    const after = d.feed(.erp, .{ .t_ns = 3, .seq = 3, .bytes = &same }, &out);
    try testing.expectEqual(@as(usize, 61), after.len);
    for (after) |change| try testing.expect(change.level);
}

test "a reply that fails its check changes nothing" {
    var d: Decoder = .{};
    var out: [max_changes]Change = undefined;
    _ = d.feed(.erp, .{ .t_ns = 0, .seq = 0, .bytes = &sliders(8156, 8095) }, &out);
    // the left slider moved, and a bit of the reply flipped after its check was taken
    var bad = sliders(20, 8095);
    bad[3] ^= 1;
    try testing.expectEqual(@as(usize, 0), d.feed(.erp, .{ .t_ns = 1, .seq = 1, .bytes = &bad }, &out).len);
    try testing.expectEqual(@as(u32, 1), d.bad_check[erp]);
    // the good reply that follows is compared with the last good one, and seq 1 counts as lost
    const good = sliders(20, 8095);
    const next = d.feed(.erp, .{ .t_ns = 2, .seq = 2, .bytes = &good }, &out);
    try testing.expectEqual(@as(u16, 20), next[0].value);
    try testing.expect(next[0].level);
    // a reply that is not this link's length is no good reply either
    try testing.expectEqual(@as(usize, 0), d.feed(.erp, .{ .t_ns = 3, .seq = 3, .bytes = good[0..33] }, &out).len);
    try testing.expectEqual(@as(u32, 2), d.bad_check[erp]);
}

test "the decoder's counts at their most wrap to nothing with one more" {
    const most = std.math.maxInt(u32);
    const mixer = @backingInt(links.Id.mixer);
    var d: Decoder = .{ .ok = @splat(most), .bad_check = @splat(most), .uncharted = most };
    var out: [max_changes]Change = undefined;
    var f = reply(.mixer, &.{});
    _ = d.feed(.mixer, .{ .t_ns = 0, .seq = 0, .bytes = &f }, &out);
    try testing.expectEqual(@as(u32, 0), d.ok[mixer]);
    // byte 18 is one no row reads
    f = reply(.mixer, &.{.{ 18, 0x01 }});
    _ = d.feed(.mixer, .{ .t_ns = 1, .seq = 1, .bytes = &f }, &out);
    try testing.expectEqual(@as(u32, 0), d.uncharted);
    f[3] ^= 1;
    _ = d.feed(.mixer, .{ .t_ns = 2, .seq = 2, .bytes = &f }, &out);
    try testing.expectEqual(@as(u32, 0), d.bad_check[mixer]);
    try testing.expectEqual(@as(u32, 1), d.ok[mixer]);
}

test "the browse encoder, QUANTIZE and a channel on air are told; a bit the map knows and binds to nothing is not uncharted; any other is" {
    var d: Decoder = .{};
    var out: [max_changes]Change = undefined;
    var f = reply(.mixer, &.{ .{ 20, 0x80 }, .{ 24, 1 } });
    // the link's first reply: each of its controls as it stands, QUANTIZE and the two LOAD
    // keys up, the left channel on air
    const levels = d.feed(.mixer, .{ .t_ns = 0, .seq = 0, .bytes = &f }, &out);
    try testing.expectEqual(@as(usize, 9), levels.len);
    try testing.expectEqual(Change{ .control = .quantize, .value = 0, .t_ns = 0, .level = true }, levels[0]);
    try testing.expectEqual(Change{ .control = .browse, .value = 0x8000, .t_ns = 0, .level = true }, levels[1]);
    try testing.expectEqual(Change{ .control = .{ .on_air = .left }, .value = 1, .t_ns = 0, .level = true }, levels[2]);
    try testing.expectEqual(Change{ .control = .{ .on_air = .right }, .value = 0, .t_ns = 0, .level = true }, levels[3]);
    try testing.expectEqual(Change{ .control = .{ .load = .left }, .value = 0, .t_ns = 0, .level = true }, levels[4]);
    try testing.expectEqual(Change{ .control = .{ .load = .right }, .value = 0, .t_ns = 0, .level = true }, levels[5]);

    // the browse encoder a step on
    f = reply(.mixer, &.{ .{ 20, 0x80 }, .{ 21, 1 }, .{ 24, 1 } });
    const turned = d.feed(.mixer, .{ .t_ns = 1, .seq = 1, .bytes = &f }, &out);
    try testing.expectEqual(Change{ .control = .browse, .value = 0x8001, .t_ns = 1, .level = false }, turned[0]);

    // the left channel's fader down to its stop: off the air; and the mixer idle, byte 0 bit
    // 3, a known bit bound to nothing
    f = reply(.mixer, &.{ .{ 0, 0x08 }, .{ 20, 0x80 }, .{ 21, 1 }, .{ 24, 0 } });
    const down = d.feed(.mixer, .{ .t_ns = 2, .seq = 2, .bytes = &f }, &out);
    try testing.expectEqual(@as(usize, 1), down.len);
    try testing.expectEqual(Change{ .control = .{ .on_air = .left }, .value = 0, .t_ns = 2, .level = false }, down[0]);
    try testing.expectEqual(@as(u32, 0), d.uncharted);

    // QUANTIZE pressed, byte 17 bit 7: told, alone
    f = reply(.mixer, &.{ .{ 17, 0x80 }, .{ 20, 0x80 }, .{ 21, 1 } });
    const pressed = d.feed(.mixer, .{ .t_ns = 3, .seq = 3, .bytes = &f }, &out);
    try testing.expectEqual(@as(usize, 1), pressed.len);
    try testing.expectEqual(Change{ .control = .quantize, .value = 1, .t_ns = 3, .level = false }, pressed[0]);
    try testing.expectEqual(@as(u32, 0), d.uncharted);

    // byte 18 is one the mixer never writes: no row reads it
    f = reply(.mixer, &.{ .{ 17, 0x80 }, .{ 18, 0x01 }, .{ 20, 0x80 }, .{ 21, 1 } });
    try testing.expectEqual(@as(usize, 0), d.feed(.mixer, .{ .t_ns = 4, .seq = 4, .bytes = &f }, &out).len);
    try testing.expectEqual(@as(u32, 1), d.uncharted);
}

/// Where each control is, written out from spec/links.md's two tables and not from `map`: the
/// byte of its link's reply, its bit or its whole width, and the control told; null for a field
/// known and bound to nothing. A row of the map at another byte or bit, or bound to another
/// control, disagrees with its line here.
const placed = [_]struct { links.Id, u8, Field, ?Control }{
    .{ .erp, 0, .word, .{ .vinyl_speed = .left } },
    .{ .erp, 2, .word, .{ .tempo = .left } },
    .{ .erp, 4, .word, null }, // the TEMPO slider's centre trimmer
    .{ .erp, 6, .{ .bits = 0x01 }, .{ .pad_mode = .{ .deck = .left, .key = .hot_cue } } },
    .{ .erp, 6, .{ .bits = 0x02 }, .{ .pad_mode = .{ .deck = .left, .key = .beat_loop } } },
    .{ .erp, 6, .{ .bits = 0x04 }, .{ .pad_mode = .{ .deck = .left, .key = .slip_loop } } },
    .{ .erp, 6, .{ .bits = 0x08 }, .{ .pad_mode = .{ .deck = .left, .key = .beat_jump } } },
    .{ .erp, 7, .{ .bits = 0x01 }, .{ .pad = .{ .deck = .left, .n = 0 } } },
    .{ .erp, 7, .{ .bits = 0x02 }, .{ .pad = .{ .deck = .left, .n = 1 } } },
    .{ .erp, 7, .{ .bits = 0x04 }, .{ .pad = .{ .deck = .left, .n = 2 } } },
    .{ .erp, 7, .{ .bits = 0x08 }, .{ .pad = .{ .deck = .left, .n = 3 } } },
    .{ .erp, 7, .{ .bits = 0x10 }, .{ .pad = .{ .deck = .left, .n = 4 } } },
    .{ .erp, 7, .{ .bits = 0x20 }, .{ .pad = .{ .deck = .left, .n = 5 } } },
    .{ .erp, 7, .{ .bits = 0x40 }, .{ .pad = .{ .deck = .left, .n = 6 } } },
    .{ .erp, 7, .{ .bits = 0x80 }, .{ .pad = .{ .deck = .left, .n = 7 } } },
    .{ .erp, 8, .{ .bits = 0x01 }, .{ .loop_in = .left } },
    .{ .erp, 8, .{ .bits = 0x02 }, .{ .loop_out = .left } },
    .{ .erp, 8, .{ .bits = 0x04 }, .{ .four_beat = .left } },
    .{ .erp, 8, .{ .bits = 0x08 }, .{ .tempo_range = .left } },
    .{ .erp, 8, .{ .bits = 0x10 }, .{ .call_next = .left } },
    .{ .erp, 8, .{ .bits = 0x20 }, .{ .call_previous = .left } },
    .{ .erp, 8, .{ .bits = 0x40 }, .{ .memory = .left } },
    .{ .erp, 8, .{ .bits = 0x80 }, .{ .delete = .left } },
    .{ .erp, 9, .{ .bits = 0x01 }, .{ .reloop = .left } },
    .{ .erp, 9, .{ .bits = 0x02 }, .{ .slip = .left } },
    .{ .erp, 9, .{ .bits = 0x04 }, .{ .reverse = .left } },
    .{ .erp, 9, .{ .bits = 0x08 }, .{ .jog_mode = .left } },
    .{ .erp, 9, .{ .bits = 0x10 }, null }, // MASTER
    .{ .erp, 9, .{ .bits = 0x20 }, null }, // BEAT SYNC
    .{ .erp, 9, .{ .bits = 0x40 }, null }, // MASTER TEMPO
    .{ .erp, 9, .{ .bits = 0x80 }, .{ .tempo_reset = .left } },
    .{ .erp, 10, .{ .bits = 0x01 }, .{ .search_forward = .left } },
    .{ .erp, 10, .{ .bits = 0x02 }, .{ .search_back = .left } },
    .{ .erp, 10, .{ .bits = 0x04 }, null }, // TRACK SEARCH forward
    .{ .erp, 10, .{ .bits = 0x08 }, null }, // TRACK SEARCH back
    .{ .erp, 10, .{ .bits = 0x10 }, null }, // USB1 STOP
    .{ .erp, 11, .{ .bits = 0x01 }, .{ .shift = .left } },
    .{ .erp, 12, .word, .{ .vinyl_speed = .right } },
    .{ .erp, 14, .word, .{ .tempo = .right } },
    .{ .erp, 16, .word, null }, // the right slider's trimmer
    .{ .erp, 18, .{ .bits = 0x01 }, .{ .pad_mode = .{ .deck = .right, .key = .hot_cue } } },
    .{ .erp, 18, .{ .bits = 0x02 }, .{ .pad_mode = .{ .deck = .right, .key = .beat_loop } } },
    .{ .erp, 18, .{ .bits = 0x04 }, .{ .pad_mode = .{ .deck = .right, .key = .slip_loop } } },
    .{ .erp, 18, .{ .bits = 0x08 }, .{ .pad_mode = .{ .deck = .right, .key = .beat_jump } } },
    .{ .erp, 19, .{ .bits = 0x01 }, .{ .pad = .{ .deck = .right, .n = 0 } } },
    .{ .erp, 19, .{ .bits = 0x02 }, .{ .pad = .{ .deck = .right, .n = 1 } } },
    .{ .erp, 19, .{ .bits = 0x04 }, .{ .pad = .{ .deck = .right, .n = 2 } } },
    .{ .erp, 19, .{ .bits = 0x08 }, .{ .pad = .{ .deck = .right, .n = 3 } } },
    .{ .erp, 19, .{ .bits = 0x10 }, .{ .pad = .{ .deck = .right, .n = 4 } } },
    .{ .erp, 19, .{ .bits = 0x20 }, .{ .pad = .{ .deck = .right, .n = 5 } } },
    .{ .erp, 19, .{ .bits = 0x40 }, .{ .pad = .{ .deck = .right, .n = 6 } } },
    .{ .erp, 19, .{ .bits = 0x80 }, .{ .pad = .{ .deck = .right, .n = 7 } } },
    .{ .erp, 20, .{ .bits = 0x01 }, .{ .loop_in = .right } },
    .{ .erp, 20, .{ .bits = 0x02 }, .{ .loop_out = .right } },
    .{ .erp, 20, .{ .bits = 0x04 }, .{ .four_beat = .right } },
    .{ .erp, 20, .{ .bits = 0x08 }, .{ .tempo_range = .right } },
    .{ .erp, 20, .{ .bits = 0x10 }, .{ .call_next = .right } },
    .{ .erp, 20, .{ .bits = 0x20 }, .{ .call_previous = .right } },
    .{ .erp, 20, .{ .bits = 0x40 }, .{ .memory = .right } },
    .{ .erp, 20, .{ .bits = 0x80 }, .{ .delete = .right } },
    .{ .erp, 21, .{ .bits = 0x01 }, .{ .reloop = .right } },
    .{ .erp, 21, .{ .bits = 0x02 }, .{ .slip = .right } },
    .{ .erp, 21, .{ .bits = 0x04 }, .{ .reverse = .right } },
    .{ .erp, 21, .{ .bits = 0x08 }, .{ .jog_mode = .right } },
    .{ .erp, 21, .{ .bits = 0x10 }, null }, // MASTER
    .{ .erp, 21, .{ .bits = 0x20 }, null }, // BEAT SYNC
    .{ .erp, 21, .{ .bits = 0x40 }, null }, // MASTER TEMPO
    .{ .erp, 21, .{ .bits = 0x80 }, .{ .tempo_reset = .right } },
    .{ .erp, 22, .{ .bits = 0x01 }, .{ .search_forward = .right } },
    .{ .erp, 22, .{ .bits = 0x02 }, .{ .search_back = .right } },
    .{ .erp, 22, .{ .bits = 0x04 }, null }, // TRACK SEARCH forward
    .{ .erp, 22, .{ .bits = 0x08 }, null }, // TRACK SEARCH back
    .{ .erp, 22, .{ .bits = 0x10 }, null }, // USB2 STOP
    .{ .erp, 23, .{ .bits = 0x01 }, .{ .shift = .right } },
    .{ .erp, 24, .{ .bits = 0x01 }, .standby },
    .{ .erp, 25, .{ .bits = 0x01 }, null }, // TRACK MARK
    .{ .erp, 27, .{ .bits = 0x01 }, null }, // the power switch
    .{ .erp, 28, .byte, null }, // 01 in every reply
    .{ .mixer, 0, .{ .bits = 0x80 }, null }, // standby prepared
    .{ .mixer, 0, .{ .bits = 0x10 }, null }, // the test mode
    .{ .mixer, 0, .{ .bits = 0x08 }, null }, // idle
    .{ .mixer, 0, .{ .bits = 0x47 }, null }, // the frame's bit 6 echoed; three bits not written
    .{ .mixer, 1, .{ .bits = 0xe7 }, null }, // the test pattern's number; three bits not written
    .{ .mixer, 8, .{ .bits = 0x3f }, null }, // the CH3, CH4 and AUX input selectors
    .{ .mixer, 8, .{ .bits = 0xc0 }, null }, // not written
    .{ .mixer, 9, .byte, null }, // the four crossfader assigns
    .{ .mixer, 10, .{ .bits = 0x0f }, null }, // MIC1 and MIC2 on
    .{ .mixer, 10, .{ .bits = 0xf0 }, null }, // not written
    .{ .mixer, 11, .{ .bits = 0x81 }, null }, // the feedback eliminator's switch; a port line
    .{ .mixer, 12, .word, null }, // the touch strip: flags, zone, the chosen touch's place
    .{ .mixer, 14, .word, null }, // each touch's place
    .{ .mixer, 16, .{ .bits = 0x01 }, .browse_open },
    .{ .mixer, 16, .{ .bits = 0x02 }, null }, // TAG LIST
    .{ .mixer, 16, .{ .bits = 0x04 }, null }, // INFO
    .{ .mixer, 16, .{ .bits = 0x08 }, .menu },
    .{ .mixer, 16, .{ .bits = 0x10 }, null }, // rekordbox
    .{ .mixer, 16, .{ .bits = 0x20 }, null }, // LINK
    .{ .mixer, 16, .{ .bits = 0x40 }, null }, // USB1
    .{ .mixer, 16, .{ .bits = 0x80 }, null }, // USB2
    .{ .mixer, 17, .{ .bits = 0x01 }, null }, // BACK
    .{ .mixer, 17, .{ .bits = 0x02 }, null }, // TAG TRACK
    .{ .mixer, 17, .{ .bits = 0x04 }, null }, // TRACK FILTER
    .{ .mixer, 17, .{ .bits = 0x08 }, null }, // SHORTCUT
    .{ .mixer, 17, .{ .bits = 0x10 }, .{ .load = .left } },
    .{ .mixer, 17, .{ .bits = 0x20 }, .{ .load = .right } },
    .{ .mixer, 17, .{ .bits = 0x40 }, null }, // TIME MODE/AUTO CUE
    .{ .mixer, 17, .{ .bits = 0x80 }, .quantize },
    .{ .mixer, 19, .{ .bits = 0x01 }, .browse_push },
    .{ .mixer, 19, .{ .bits = 0x80 }, null }, // not written
    .{ .mixer, 20, .word, .browse },
    .{ .mixer, 24, .byte, .{ .on_air = .left } },
    .{ .mixer, 25, .byte, .{ .on_air = .right } },
    .{ .mixer, 26, .word, null }, // channels 3 and 4 on air
    .{ .mixer, 28, .word, null }, // the beat effect: on, its type
    .{ .mixer, 30, .word, null }, // its channel, quantize
    .{ .mixer, 32, .word, null }, // the beats' index, tap
    .{ .mixer, 34, .word, null }, // out of range; the master's and the AUX's levels
    .{ .mixer, 36, .word, null }, // the BPM times ten
    .{ .mixer, 38, .word, null }, // a parameter
    .{ .mixer, 40, .word, null }, // the sound processor's version
    .{ .mixer, 44, .word, null }, // the panel controller's version
    .{ .mixer, 46, .word, null }, // the touch strip's version
    .{ .mixer, 48, .word, null }, // the mixer controller's own version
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
        var bytes = reply(.erp, &.{});
        _ = d.feed(.erp, .{ .t_ns = 0, .seq = 0, .bytes = &bytes }, &out);
        bytes[at..][0..2].* = .{ 0x08, 0xff };
        links.stamp(&bytes);
        const told = d.feed(.erp, .{ .t_ns = 1, .seq = 1, .bytes = &bytes }, &out);
        try testing.expectEqual(@as(usize, 1 + pads), told.len);
        try testing.expectEqual(Control{ .pad_mode = .{ .deck = deck, .key = .beat_jump } }, told[0].control);
        for (told[1..], 0..) |pad, n| try testing.expectEqual(Control{ .pad = .{ .deck = deck, .n = @intCast(n) } }, pad.control);
    }
}

test "SHIFT and VINYL SPEED ADJUST moved in one reply are told SHIFT first" {
    var d: Decoder = .{};
    var out: [max_changes]Change = undefined;
    _ = d.feed(.erp, .{ .t_ns = 0, .seq = 0, .bytes = &sliders(8156, 8095) }, &out);
    // the right deck's SHIFT down and its knob at its far stop, the sliders where they were
    const keys = reply(.erp, &.{ .{ 2, 0x1f }, .{ 3, 0xdc }, .{ 12, 0x03 }, .{ 13, 0xff }, .{ 14, 0x1f }, .{ 15, 0x9f }, .{ 23, 0x01 } });
    const told = d.feed(.erp, .{ .t_ns = 1, .seq = 1, .bytes = &keys }, &out);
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
