//! The control map: which bytes of which microcontroller's reply are which control, as one
//! table, and the one decoder that reads it. A reply carries the state of every control on
//! its microcontroller, so a reply is a level: the decoder compares each with the link's
//! last good one and says what changed, and after a gap it says every control as it stands
//! instead of trusting an edge.
//!
//! The rows are our own findings on the unit, one control moved at a time while the link
//! was recorded, except where a row says otherwise. Their record, with what each is not yet
//! known to do, is xzii's docs/boards/xdj-xz/panel-protocol.md, "Fields with evidence".
//! Offsets are in the order the kernel's link driver hands a reply over in.
//!
//! Pure: no I/O, no allocation.
const std = @import("std");
const board = @import("board");
const record = @import("record.zig");

const links = board.links;

/// A control something acts on. A row of the map that no control is bound to yet has no
/// case here (NOT-MOVED.md says what brings each).
pub const Control = union(enum) {
    /// A deck's TEMPO slider: 14 bits used, larger towards the top.
    tempo: board.Deck,
    /// A deck's PLAY key: 1 while it is down, on its own jog's link.
    play: board.Deck,
    /// A deck's LOAD key: 1 while it is down, on the mixer's link.
    load: board.Deck,
    /// The browse encoder: a counter around 0x8000.
    browse,
    /// A deck's platter: a count rising clockwise and wrapping at 16 bits, on its jog's link.
    jog: board.Deck,
    /// A deck's jog top: 1 while a hand is on it.
    jog_touch: board.Deck,
    /// A deck's SHIFT key: 1 while it is down, on the power controller's link, as are the
    /// three below.
    shift: board.Deck,
    /// A deck's JOG MODE key: 1 while it is down.
    jog_mode: board.Deck,
    /// A deck's TEMPO RESET key: 1 while it is down.
    tempo_reset: board.Deck,
    /// A deck's VINYL SPEED ADJUST knob: 10 bits, 0 at one stop.
    vinyl_speed: board.Deck,
    /// The browse encoder's push, 1 while down.
    browse_push,
    /// The MENU key.
    menu,
    /// The key labelled BROWSE, distinct from the rotary selector.
    browse_open,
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
    /// A deck's jog counter, a period that is smaller as the platter turns faster: kept,
    /// and told to nobody until the deck threads read the jogs.
    jog_period: board.Deck,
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
    // DECK QUANTIZE button, 1 while pressed: validated
    .{ .link = .mixer, .offset = 17, .field = .{ .bits = 0x80 }, .reads = .charted },
    // Browse rotation: candidate, with sign confirmed in the marked 2026-11-23 capture:
    // five clockwise clicks increase the counter by five, anticlockwise returns it.
    // docs/components/deck/notes/browser-controls.md records the evidence.
    .{ .link = .mixer, .offset = 20, .field = .word, .reads = .{ .control = .browse } },
    // CH1 volume fader off its bottom stop, 0 at the bottom and 1 above it: validated
    .{ .link = .mixer, .offset = 24, .field = .byte, .reads = .charted },
    // CH2 volume fader off its bottom stop: candidate
    .{ .link = .mixer, .offset = 25, .field = .byte, .reads = .charted },
    // LOAD 1, LOAD 2: validated. Charted under our own program at a sitting at the unit,
    // 2026-11-23 (the charting probe, src/probes/links-chart/): each key pressed three
    // times alone, and again in another order; nothing else of any link changed with them
    .{ .link = .mixer, .offset = 17, .field = .{ .bits = 0x10 }, .reads = .{ .control = .{ .load = .left } } },
    .{ .link = .mixer, .offset = 17, .field = .{ .bits = 0x20 }, .reads = .{ .control = .{ .load = .right } } },
    // Rotary selector push: candidate, three presses in the marked 2026-11-23 capture.
    // Bit 7 of this byte also changes transiently; only bit 0 follows the held key.
    .{ .link = .mixer, .offset = 19, .field = .{ .bits = 0x01 }, .reads = .{ .control = .browse_push } },
    // MENU and BROWSE: candidates, three isolated presses each on 2026-11-25.
    // The complete five-link capture and its scope are in browser-controls.md.
    .{ .link = .mixer, .offset = 16, .field = .{ .bits = 0x08 }, .reads = .{ .control = .menu } },
    .{ .link = .mixer, .offset = 16, .field = .{ .bits = 0x01 }, .reads = .{ .control = .browse_open } },
    // Each deck's PLAY, on its own jog's link: validated, at the same sitting, the same way
    .{ .link = .jog_l, .offset = 4, .field = .{ .bits = 0x01 }, .reads = .{ .control = .{ .play = .left } } },
    .{ .link = .jog_r, .offset = 4, .field = .{ .bits = 0x01 }, .reads = .{ .control = .{ .play = .right } } },
    // Jog period: published (the vendor's jog test, subucom_jogtest_rdy.c)
    .{ .link = .jog_l, .offset = 10, .field = .word, .reads = .{ .jog_period = .left } },
    .{ .link = .jog_r, .offset = 10, .field = .word, .reads = .{ .jog_period = .right } },

    // The rest, candidates: seen at the sitting of 2026-11-23, one control moved at a time,
    // in one run, not yet in the held-out repeat.
    //
    // Each deck's CUE, 1 while it is down: three presses each, each held a second
    .{ .link = .jog_l, .offset = 5, .field = .{ .bits = 0x01 }, .reads = .charted },
    .{ .link = .jog_r, .offset = 5, .field = .{ .bits = 0x01 }, .reads = .charted },
    // The direction of the platter's last step, 1 counting down: flipped with every step
    // of a platter rocked one count at a time. What the place's counts say already
    .{ .link = .jog_l, .offset = 6, .field = .{ .bits = 0x01 }, .reads = .charted },
    .{ .link = .jog_r, .offset = 6, .field = .{ .bits = 0x01 }, .reads = .charted },
    // The jog's top touched, 1 while a hand is on it: three touches each, not turned. Before
    // the place, so that a touch and a turn in one reply are told the touch first
    .{ .link = .jog_l, .offset = 7, .field = .{ .bits = 0x01 }, .reads = .{ .control = .{ .jog_touch = .left } } },
    .{ .link = .jog_r, .offset = 7, .field = .{ .bits = 0x01 }, .reads = .{ .control = .{ .jog_touch = .right } } },
    // The platter's place: a count rising clockwise and wrapping, high byte first; about
    // 1,720 to 1,750 counts in each of two quarter turns, the counts a turn not yet measured
    .{ .link = .jog_l, .offset = 8, .field = .word, .reads = .{ .control = .{ .jog = .left } } },
    .{ .link = .jog_r, .offset = 8, .field = .word, .reads = .{ .control = .{ .jog = .right } } },
    // SHIFT, JOG MODE, TEMPO RESET: each 1 while it is down, pressed twice a second apart;
    // the right deck's each the left's byte plus 12. SHIFT before VINYL SPEED ADJUST, so
    // that SHIFT and the knob in one reply are told SHIFT first
    .{ .link = .power, .offset = 11, .field = .{ .bits = 0x01 }, .reads = .{ .control = .{ .shift = .left } } },
    .{ .link = .power, .offset = 23, .field = .{ .bits = 0x01 }, .reads = .{ .control = .{ .shift = .right } } },
    .{ .link = .power, .offset = 9, .field = .{ .bits = 0x08 }, .reads = .{ .control = .{ .jog_mode = .left } } },
    .{ .link = .power, .offset = 21, .field = .{ .bits = 0x08 }, .reads = .{ .control = .{ .jog_mode = .right } } },
    .{ .link = .power, .offset = 9, .field = .{ .bits = 0x80 }, .reads = .{ .control = .{ .tempo_reset = .left } } },
    .{ .link = .power, .offset = 21, .field = .{ .bits = 0x80 }, .reads = .{ .control = .{ .tempo_reset = .right } } },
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
    /// Each deck's jog period as last read; 0 before its link's first reply.
    jog_period: [board.decks]u16 = @splat(0),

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
                .jog_period => |deck| self.jog_period[@backingInt(deck)] = value,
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
/// Recorded on the unit under the stock software on 2026-11-13 by xzii's panel capture
/// harness, the left slider being moved while the stock program's reads of the link were
/// traced: bus traffic, nothing of the deck's software or storage. The capture's own
/// analysis read the left slider as 8156 in it, and records that the right slider's bytes held
/// 0 throughout that run. It is
/// the sample `first_observed` of the first run in xzii's
/// docs/components/bench/reference/panel-tempo-fixtures.json at bfd982e7, kept in that
/// file's byte order so that it can be compared with it: the stock program's, in which each
/// group of four bytes is the wire's reversed.
const unit_reply = "dc1f000000009f1f00000000000000000000f01e00000000010000000000000100007b7c";

/// A recorded reply in the wire's order.
fn onTheWire(comptime hex: []const u8) [hex.len / 2]u8 {
    var bytes: [hex.len / 2]u8 = undefined;
    _ = std.fmt.hexToBytes(&bytes, hex) catch unreachable;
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
    try testing.expectEqual(@as(usize, 10), levels.len);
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
    try testing.expectEqual(@as(usize, 10), after.len);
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

test "the browse encoder is told; a byte the map knows and binds to nothing is not uncharted; any other is" {
    var d: Decoder = .{};
    var out: [max_changes]Change = undefined;
    var f = reply(.mixer, &.{ .{ 20, 0x80 }, .{ 24, 1 } });
    // the link's first reply: each of its controls as it stands, the two LOAD keys up
    const levels = d.feed(.mixer, .{ .t_ns = 0, .seq = 0, .bytes = &f }, &out);
    try testing.expectEqual(@as(usize, 6), levels.len);
    try testing.expectEqual(Change{ .control = .browse, .value = 0x8000, .t_ns = 0, .level = true }, levels[0]);
    try testing.expectEqual(Change{ .control = .{ .load = .left }, .value = 0, .t_ns = 0, .level = true }, levels[1]);
    try testing.expectEqual(Change{ .control = .{ .load = .right }, .value = 0, .t_ns = 0, .level = true }, levels[2]);

    // the browse encoder a step on
    f = reply(.mixer, &.{ .{ 20, 0x80 }, .{ 21, 1 }, .{ 24, 1 } });
    const turned = d.feed(.mixer, .{ .t_ns = 1, .seq = 1, .bytes = &f }, &out);
    try testing.expectEqual(Change{ .control = .browse, .value = 0x8001, .t_ns = 1, .level = false }, turned[0]);

    // quantize pressed and a channel fader down to its stop: known bytes, no control
    f = reply(.mixer, &.{ .{ 17, 0x80 }, .{ 20, 0x80 }, .{ 21, 1 }, .{ 24, 0 } });
    try testing.expectEqual(@as(usize, 0), d.feed(.mixer, .{ .t_ns = 2, .seq = 2, .bytes = &f }, &out).len);
    try testing.expectEqual(@as(u32, 0), d.uncharted);

    // bit 0 of the quantize button's byte belongs to no row
    f = reply(.mixer, &.{ .{ 17, 0x81 }, .{ 20, 0x80 }, .{ 21, 1 } });
    try testing.expectEqual(@as(usize, 0), d.feed(.mixer, .{ .t_ns = 3, .seq = 3, .bytes = &f }, &out).len);
    try testing.expectEqual(@as(u32, 1), d.uncharted);
}

test "a jog's reply sets its deck's period, kept and not told; its first reply tells its PLAY key, its touch and its platter as they stand" {
    var d: Decoder = .{};
    var out: [max_changes]Change = undefined;
    // a period of 289 and the platter at 0x1234, each two bytes, high first
    const l = reply(.jog_l, &.{ .{ 8, 0x12 }, .{ 9, 0x34 }, .{ 10, 0x01 }, .{ 11, 0x21 } });
    const first = d.feed(.jog_l, .{ .t_ns = 77, .seq = 0, .bytes = &l }, &out);
    try testing.expectEqual(@as(usize, 3), first.len);
    try testing.expectEqual(Change{ .control = .{ .play = .left }, .value = 0, .t_ns = 77, .level = true }, first[0]);
    try testing.expectEqual(Change{ .control = .{ .jog_touch = .left }, .value = 0, .t_ns = 77, .level = true }, first[1]);
    try testing.expectEqual(Change{ .control = .{ .jog = .left }, .value = 0x1234, .t_ns = 77, .level = true }, first[2]);
    try testing.expectEqual([board.decks]u16{ 289, 0 }, d.jog_period);
    var r = reply(.jog_r, &.{.{ 11, 150 }});
    _ = d.feed(.jog_r, .{ .t_ns = 1, .seq = 0, .bytes = &r }, &out);
    try testing.expectEqual([board.decks]u16{ 289, 150 }, d.jog_period);
    // a counter that moved after the check was taken
    r[10] ^= 1;
    _ = d.feed(.jog_r, .{ .t_ns = 2, .seq = 1, .bytes = &r }, &out);
    try testing.expectEqual(@as(u16, 150), d.jog_period[1]);
    try testing.expectEqual(@as(u32, 1), d.bad_check[@backingInt(links.Id.jog_r)]);
    try testing.expectEqual(@as(u32, 1), d.ok[@backingInt(links.Id.jog_l)]);
    try testing.expectEqual(@as(u32, 1), d.ok[@backingInt(links.Id.jog_r)]);
}

test "a jog touched and turned in one reply is told the touch first, then the platter; its CUE and its direction are known and not told" {
    var d: Decoder = .{};
    var out: [max_changes]Change = undefined;
    _ = d.feed(.jog_l, .{ .t_ns = 0, .seq = 0, .bytes = &reply(.jog_l, &.{ .{ 8, 0x12 }, .{ 9, 0x34 } }) }, &out);
    // touched, turned back a count (the direction byte set), and CUE down
    const turned = reply(.jog_l, &.{ .{ 5, 0x01 }, .{ 6, 0x01 }, .{ 7, 0x01 }, .{ 8, 0x12 }, .{ 9, 0x33 } });
    const told = d.feed(.jog_l, .{ .t_ns = 1, .seq = 1, .bytes = &turned }, &out);
    try testing.expectEqual(@as(usize, 2), told.len);
    try testing.expectEqual(Change{ .control = .{ .jog_touch = .left }, .value = 1, .t_ns = 1, .level = false }, told[0]);
    try testing.expectEqual(Change{ .control = .{ .jog = .left }, .value = 0x1233, .t_ns = 1, .level = false }, told[1]);
    // the count past its wrap, 0x0000 to 0xffff, is told as it reads: the wrap is the step's
    _ = d.feed(.jog_l, .{ .t_ns = 2, .seq = 2, .bytes = &reply(.jog_l, &.{}) }, &out);
    const wrapped = d.feed(.jog_l, .{ .t_ns = 3, .seq = 3, .bytes = &reply(.jog_l, &.{ .{ 6, 0x01 }, .{ 8, 0xff }, .{ 9, 0xff } }) }, &out);
    try testing.expectEqual(@as(u16, 0xffff), wrapped[0].value);
    try testing.expectEqual(@as(u32, 0), d.uncharted);
    // a bit of the touch's byte beside the touch is no row's
    _ = d.feed(.jog_l, .{ .t_ns = 4, .seq = 4, .bytes = &reply(.jog_l, &.{.{ 7, 0x02 }}) }, &out);
    try testing.expectEqual(@as(u32, 1), d.uncharted);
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

test "every row bound to a control is told, with its value, when its own bytes change, and no other control is" {
    // For each row that names a control: its link's reply at rest (all zeros), then the
    // same reply with only that row's bytes moved. The change told is that control alone,
    // with the value its field reads. A row added to the map is held to this with no test
    // of its own written.
    for (map) |row| {
        const control = switch (row.reads) {
            .control => |c| c,
            .jog_period, .charted => continue,
        };
        const len = links.of(row.link).read;
        var rest: [links.max_read]u8 = @splat(0);
        links.stamp(rest[0..len]);
        var moved: [links.max_read]u8 = @splat(0);
        const want: u16 = switch (row.field) {
            .bits => |mask| value: {
                moved[row.offset] = mask;
                break :value 1;
            },
            .byte => value: {
                moved[row.offset] = 0x5a;
                break :value 0x5a;
            },
            .word => value: {
                std.mem.writeInt(u16, moved[row.offset..][0..2], 0x1234, .big);
                break :value 0x1234;
            },
        };
        links.stamp(moved[0..len]);

        var d: Decoder = .{};
        var out: [max_changes]Change = undefined;
        // the link's first reply: its controls as they stand, levels
        for (d.feed(row.link, .{ .t_ns = 1, .seq = 10, .bytes = rest[0..len] }, &out)) |change| try testing.expect(change.level);
        const told = d.feed(row.link, .{ .t_ns = 2, .seq = 11, .bytes = moved[0..len] }, &out);
        try testing.expectEqual(@as(usize, 1), told.len);
        try testing.expectEqual(Change{ .control = control, .value = want, .t_ns = 2, .level = false }, told[0]);
        // and back at rest: the control told again, at rest
        const back = d.feed(row.link, .{ .t_ns = 3, .seq = 12, .bytes = rest[0..len] }, &out);
        try testing.expectEqual(@as(usize, 1), back.len);
        try testing.expectEqual(Change{ .control = control, .value = 0, .t_ns = 3, .level = false }, back[0]);
    }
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
    // the power controller's ten: each deck's slider, SHIFT, JOG MODE, TEMPO RESET and knob
    try testing.expectEqual(@as(usize, 10), max_changes);
}
