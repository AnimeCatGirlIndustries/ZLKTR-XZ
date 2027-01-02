//! A keyboard's events, as the kernel's event node gives them: each key that goes down, comes
//! up or repeats as a `Report` of core's key with the modifiers held, and which node is a
//! keyboard (`isKeyboard`). `event_node.Device` reads them from the node. What a key asks is
//! core's (`ui.Key`, its `docs/spec/ui.md`).
//!
//! Pure: no I/O, no allocation, no clock read. The events' layout is the kernel's
//! (`os.input`).
const std = @import("std");
const os = @import("os");
const ui = @import("zlktr_core").ui;

const input = os.input;
const Key = ui.Key;
const With = ui.With;

const Row = struct { u16, Key };

/// The keys in the kernel's order, by their codes (linux/input-event-codes.h, `KEY_ESC` on):
/// a code is a key's place, and its name the one on it on a US keyboard. A key not here (the
/// keypad's, a volume or power key) is none of this program's.
const rows = [_]Row{ .{ 1, .escape }, .{ 14, .backspace }, .{ 15, .tab }, .{ 28, .enter }, .{ 57, .space } } ++
    run(2, "1234567890") ++ run(16, "qwertyuiop") ++ run(30, "asdfghjkl") ++ run(44, "zxcvbnm") ++
    [_]Row{
        .{ 59, .f1 },      .{ 60, .f2 },     .{ 61, .f3 },    .{ 62, .f4 },    .{ 63, .f5 },
        .{ 64, .f6 },      .{ 65, .f7 },     .{ 66, .f8 },    .{ 67, .f9 },    .{ 68, .f10 },
        .{ 87, .f11 },     .{ 88, .f12 },    .{ 102, .home }, .{ 103, .up },   .{ 104, .page_up },
        .{ 105, .left },   .{ 106, .right }, .{ 107, .end },  .{ 108, .down }, .{ 109, .page_down },
        .{ 111, .delete },
    };

/// A run of keys whose codes follow one another from `first`, each named by its character.
fn run(comptime first: u16, comptime names: []const u8) [names.len]Row {
    var made: [names.len]Row = undefined;
    for (&made, names, first..) |*row, name, code| row.* = .{ code, @field(Key, &.{name}) };
    return made;
}

/// The modifiers' codes, left and right, each with the modifier it is: `KEY_LEFTCTRL`,
/// `KEY_LEFTSHIFT`, `KEY_RIGHTSHIFT`, `KEY_LEFTALT`, `KEY_RIGHTCTRL`, `KEY_RIGHTALT`,
/// `KEY_LEFTMETA`, `KEY_RIGHTMETA`.
const modifiers = [_]struct { u16, With }{
    .{ 29, .{ .control = true } }, .{ 42, .{ .shift = true } }, .{ 54, .{ .shift = true } },  .{ 56, .{ .alt = true } },
    .{ 97, .{ .control = true } }, .{ 100, .{ .alt = true } },  .{ 125, .{ .super = true } }, .{ 126, .{ .super = true } },
};

/// What a code is to this program, by the code; none past the table.
const Meaning = union(enum) { nothing, key: Key, modifier: u3 };
const meanings: [modifiers[modifiers.len - 1][0] + 1]Meaning = made: {
    var all: [modifiers[modifiers.len - 1][0] + 1]Meaning = @splat(.nothing);
    for (rows) |row| all[row[0]] = .{ .key = row[1] };
    for (modifiers, 0..) |row, i| all[row[0]] = .{ .modifier = i };
    break :made all;
};

/// Whether a node with these keys is a keyboard: it has one of the keys above. A mouse's
/// buttons, a touch screen's and the power switch's are none of them; a keyboard's node of
/// volume and player keys is one only if it has one of them too.
pub fn isKeyboard(has: *const input.Keys) bool {
    for (rows) |row| if (has.isSet(row[0])) return true;
    return false;
}

/// A key gone down or up, with the modifiers held then.
pub const Report = struct {
    /// When, in nanoseconds of the node's clock: the kernel's stamp of the event; for a report
    /// made of levels read and not of events, the time given with them.
    at_ns: u64,
    key: Key,
    with: With = .{},
    down: bool = true,
    /// The key was down already and is told again by the kernel's repeat.
    repeat: bool = false,
};

pub const Decoder = struct {
    const Keys = std.EnumSet(Key);

    /// How a keyboard stands (`event_node.Device`): the keys down, and the modifiers, a bit
    /// each in `modifiers`' order. No axis.
    pub const Levels = struct { keys: Keys = .empty, modifiers: u8 = 0 };
    pub const axes = [0]u16{};
    /// Every key can differ after a loss.
    pub const levels_most = std.enums.values(Key).len;

    pub fn levelsOf(has: *const input.Keys, _: *const [axes.len]i32) Levels {
        var read: Levels = .{};
        for (rows) |row| if (has.isSet(row[0])) read.keys.insert(row[1]);
        for (modifiers, 0..) |row, i| if (has.isSet(row[0])) {
            read.modifiers |= @as(u8, 1) << @intCast(i);
        };
        return read;
    }

    /// The keys told down and not yet up.
    told: Keys = .empty,
    /// The keys found down at the open and not up since: not told.
    found: Keys = .empty,
    /// The modifiers held on this keyboard, as in `Levels`, and no other's. A modifier held at
    /// the open is one held.
    held: u8 = 0,
    /// Events were lost and the levels have not been read since: nothing is told till then. A
    /// modifier can have gone down or up in the loss, and a key told with the wrong one asks
    /// for something else.
    lost: bool = false,

    /// A decoder for a node just opened, standing so. A key found down has asked nothing: it
    /// is not told, nor are its repeats and its release, until it goes down again.
    pub fn start(read: Levels) Decoder {
        return .{ .found = read.keys, .held = read.modifiers };
    }

    /// One event; a report for a key's, with the modifiers as the events before it leave
    /// them, or nothing. A key's event is told at once and not at its SYN_REPORT, so the keys
    /// of one report of the kernel's are told in its order, whose time they all have.
    ///
    /// The kernel lets a device's keys go by itself as the device is taken away
    /// (drivers/input/input.c, `input_disconnect_device`). Those releases are told: a release
    /// does no more than end what its key's press began.
    pub fn feed(self: *Decoder, e: input.Event) ?Report {
        if (e.type != input.EV_KEY or e.code >= meanings.len) return null;
        const key = switch (meanings[e.code]) {
            .nothing => return null,
            .modifier => |i| {
                const bit = @as(u8, 1) << i;
                self.held = if (e.value != 0) self.held | bit else self.held & ~bit;
                return null;
            },
            .key => |key| key,
        };
        // a press says that it came up since, though its release was lost
        if (e.value != 2) self.found.remove(key);
        if (self.lost) return null;
        switch (e.value) {
            0 => {
                if (!self.told.contains(key)) return null;
                self.told.remove(key);
                return .{ .at_ns = e.ns(), .key = key, .with = self.with(), .down = false };
            },
            1 => {
                if (self.told.contains(key)) return null;
                self.told.insert(key);
                return .{ .at_ns = e.ns(), .key = key, .with = self.with() };
            },
            else => return if (self.told.contains(key)) .{ .at_ns = e.ns(), .key = key, .with = self.with(), .repeat = true } else null,
        }
    }

    /// Events were lost: each of them said how one key stood, which the levels say again. A
    /// key down and up again before they are read is not told.
    pub fn dropped(self: *Decoder) void {
        self.lost = true;
    }

    /// How the keyboard stands at `at_ns`, as read from the node after a loss: the next key
    /// that differs from what was last told, those that came up first; nothing once none
    /// does. Asked again until it gives nothing.
    pub fn levels(self: *Decoder, read: Levels, at_ns: u64) ?Report {
        self.lost = false;
        self.held = read.modifiers;
        self.found.setIntersection(read.keys);
        var up = self.told.differenceWith(read.keys).iterator();
        if (up.next()) |key| {
            self.told.remove(key);
            return .{ .at_ns = at_ns, .key = key, .with = self.with(), .down = false };
        }
        var down = read.keys.differenceWith(self.told).differenceWith(self.found).iterator();
        if (down.next()) |key| {
            self.told.insert(key);
            return .{ .at_ns = at_ns, .key = key, .with = self.with() };
        }
        return null;
    }

    /// The modifiers held, either side's as the same one.
    fn with(self: *const Decoder) With {
        var all: u8 = 0;
        for (modifiers, 0..) |row, i| {
            if (self.held & @as(u8, 1) << @intCast(i) != 0) all |= @as(u8, @bitCast(row[1]));
        }
        return @bitCast(all);
    }
};

const testing = std.testing;

fn keyAt(us: usize, code: u16, value: i32) input.Event {
    return .{ .sec = 0, .usec = us, .type = input.EV_KEY, .code = code, .value = value };
}

// codes written out from the kernel's header, apart from the table
const key_p = 25;
const left_ctrl = 29;
const key_l = 38;
const left_shift = 42;
const key_m = 50;
const right_shift = 54;
const right_ctrl = 97;
const up_arrow = 103;
const volume_up = 115;

/// The header's codes of the keys that stand alone in the table, and of each run's ends.
const header = [_]Row{
    .{ 1, .escape },  .{ 2, .@"1" },   .{ 10, .@"9" },     .{ 11, .@"0" },       .{ 14, .backspace },
    .{ 15, .tab },    .{ 16, .q },     .{ key_p, .p },     .{ 28, .enter },      .{ 30, .a },
    .{ key_l, .l },   .{ 44, .z },     .{ key_m, .m },     .{ 57, .space },      .{ 59, .f1 },
    .{ 60, .f2 },     .{ 61, .f3 },    .{ 62, .f4 },       .{ 63, .f5 },         .{ 64, .f6 },
    .{ 65, .f7 },     .{ 66, .f8 },    .{ 67, .f9 },       .{ 68, .f10 },        .{ 87, .f11 },
    .{ 88, .f12 },    .{ 102, .home }, .{ up_arrow, .up }, .{ 104, .page_up },   .{ 105, .left },
    .{ 106, .right }, .{ 107, .end },  .{ 108, .down },    .{ 109, .page_down }, .{ 111, .delete },
};

test "every key of core's has one code of the kernel's, and a code no more than one key; each that stands alone and the ends of each run are the header's" {
    var seen: std.EnumSet(Key) = .empty;
    for (rows) |row| {
        try testing.expect(!seen.contains(row[1]));
        seen.insert(row[1]);
        try testing.expectEqual(Meaning{ .key = row[1] }, meanings[row[0]]);
    }
    try testing.expectEqual(std.enums.values(Key).len, seen.count());
    for (header) |row| try testing.expectEqual(Meaning{ .key = row[1] }, meanings[row[0]]);
    try testing.expectEqual(Meaning.nothing, meanings[volume_up]);
}

test "each side's control, shift, alt and super, by the header's codes, is that modifier alone" {
    for ([_]struct { u16, With }{
        .{ left_ctrl, .{ .control = true } }, .{ right_ctrl, .{ .control = true } },
        .{ left_shift, .{ .shift = true } },  .{ right_shift, .{ .shift = true } },
        .{ 56, .{ .alt = true } },            .{ 100, .{ .alt = true } },
        .{ 125, .{ .super = true } },         .{ 126, .{ .super = true } },
    }) |one| {
        var d: Decoder = .{};
        try testing.expectEqual(@as(?Report, null), d.feed(keyAt(1, one[0], 1)));
        try testing.expectEqual(Report{ .at_ns = 2_000, .key = .up, .with = one[1] }, d.feed(keyAt(2, up_arrow, 1)).?);
        // and by the levels
        var has: input.Keys = .empty;
        has.set(one[0]);
        try testing.expectEqual(d.held, Decoder.levelsOf(&has, &.{}).modifiers);
    }
}

test "a node with one of the keys is a keyboard; one with a mouse's buttons, a touch or keys not in the table is none" {
    var has: input.Keys = .empty;
    try testing.expect(!isKeyboard(&has));
    for ([_]u16{ input.BTN_LEFT, input.BTN_TOUCH, volume_up, left_shift }) |code| has.set(code);
    try testing.expect(!isKeyboard(&has));
    has.set(up_arrow);
    try testing.expect(isKeyboard(&has));
}

test "a key down, repeated and up, each with the modifiers held then; a modifier is none of them, and the other side's holds it on" {
    var d: Decoder = .{};
    try testing.expectEqual(Report{ .at_ns = 1_000, .key = .up }, d.feed(keyAt(1, up_arrow, 1)).?);
    try testing.expectEqual(Report{ .at_ns = 2_000, .key = .up, .repeat = true }, d.feed(keyAt(2, up_arrow, 2)).?);
    try testing.expectEqual(@as(?Report, null), d.feed(keyAt(3, left_shift, 1)));
    try testing.expectEqual(@as(?Report, null), d.feed(keyAt(3, right_shift, 1)));
    try testing.expectEqual(@as(?Report, null), d.feed(keyAt(3, right_ctrl, 1)));
    try testing.expectEqual(@as(?Report, null), d.feed(keyAt(3, left_shift, 0)));
    try testing.expectEqual(Report{ .at_ns = 4_000, .key = .up, .with = .{ .shift = true, .control = true }, .down = false }, d.feed(keyAt(4, up_arrow, 0)).?);
    try testing.expectEqual(@as(?Report, null), d.feed(keyAt(5, right_shift, 0)));
    try testing.expectEqual(Report{ .at_ns = 6_000, .key = .p, .with = .{ .control = true } }, d.feed(keyAt(6, key_p, 1)).?);
    // a key not in the table, past it, and an event that is no key's
    try testing.expectEqual(@as(?Report, null), d.feed(keyAt(7, volume_up, 1)));
    try testing.expectEqual(@as(?Report, null), d.feed(keyAt(7, input.BTN_LEFT, 1)));
    try testing.expectEqual(@as(?Report, null), d.feed(.{ .sec = 0, .usec = 8, .type = input.EV_SYN, .code = input.SYN_REPORT, .value = 0 }));
}

test "a key down as the node is opened asks nothing: neither its repeats nor its release is told, and its next press is; a modifier down then is held" {
    var has: input.Keys = .empty;
    has.set(up_arrow);
    has.set(left_ctrl);
    var d: Decoder = .start(Decoder.levelsOf(&has, &.{}));
    try testing.expectEqual(@as(?Report, null), d.feed(keyAt(1, up_arrow, 2)));
    // nor does a loss make a press of it
    try testing.expectEqual(@as(?Report, null), d.levels(Decoder.levelsOf(&has, &.{}), 2));
    try testing.expectEqual(@as(?Report, null), d.feed(keyAt(3, up_arrow, 0)));
    try testing.expectEqual(Report{ .at_ns = 4_000, .key = .up, .with = .{ .control = true } }, d.feed(keyAt(4, up_arrow, 1)).?);
}

test "a key down at the open that came up in a loss is a press when it is down again, whether its press came before the levels were read or after another loss" {
    var has: input.Keys = .empty;
    has.set(up_arrow);
    const down = Decoder.levelsOf(&has, &.{});
    // its press after the loss and before the levels: the release was lost
    var d: Decoder = .start(down);
    d.dropped();
    try testing.expectEqual(@as(?Report, null), d.feed(keyAt(1, up_arrow, 1)));
    try testing.expectEqual(Report{ .at_ns = 2, .key = .up }, d.levels(down, 2).?);
    try testing.expectEqual(Report{ .at_ns = 3_000, .key = .up, .repeat = true }, d.feed(keyAt(3, up_arrow, 2)).?);
    // up by the levels of one loss and down by the next one's
    d = .start(down);
    d.dropped();
    try testing.expectEqual(@as(?Report, null), d.levels(.{}, 4));
    d.dropped();
    try testing.expectEqual(Report{ .at_ns = 5, .key = .up }, d.levels(down, 5).?);
}

test "after a loss each key that differs is told once by the levels, those come up first, with the modifiers as they then stand" {
    var d: Decoder = .{};
    for ([_]u16{ up_arrow, key_p }) |code| _ = d.feed(keyAt(1, code, 1)).?;
    _ = d.feed(keyAt(1, left_shift, 1));
    d.dropped();
    // SHIFT came up in the loss: L, down after it and before the levels are read, is not told
    // with SHIFT, nor is M, which is up again by then
    for ([_]input.Event{ keyAt(5, key_l, 1), keyAt(6, key_m, 1), keyAt(7, key_m, 0) }) |e| try testing.expectEqual(@as(?Report, null), d.feed(e));
    // the arrow stands, and P came up in the loss
    var has: input.Keys = .empty;
    has.set(up_arrow);
    has.set(key_l);
    const read = Decoder.levelsOf(&has, &.{});
    try testing.expectEqual(Report{ .at_ns = 9, .key = .p, .down = false }, d.levels(read, 9).?);
    try testing.expectEqual(Report{ .at_ns = 9, .key = .l }, d.levels(read, 9).?);
    try testing.expectEqual(@as(?Report, null), d.levels(read, 9));
    // the arrow's own release is still told
    try testing.expectEqual(Report{ .at_ns = 10_000, .key = .up, .down = false }, d.feed(keyAt(10, up_arrow, 0)).?);
}

test "as many keys as there are can differ after a loss, and each is told" {
    var has: input.Keys = .empty;
    for (rows) |row| has.set(row[0]);
    var d: Decoder = .{};
    var n: usize = 0;
    while (d.levels(Decoder.levelsOf(&has, &.{}), 1)) |_| n += 1;
    try testing.expectEqual(Decoder.levels_most, n);
}
