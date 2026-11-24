//! A DJ's settings kept on a drive (Colin, OQ3: "synced to user preferences on drive. after
//! ~5 seconds"): what the controller holds, written to a drive's `deck.conf` in core's form
//! (its `settings` table and `config_file` codec), written whole (`whole.zig`). Pure: the
//! disk thread tells it what the controller published, which drives are present and which
//! is being read for a load, asks the ops it names and tells it their results.
//!
//! The controller publishes once at its start, and then only when a hand changes something:
//! a knob's turn, a preset, the lock. The first value is the start's and writes nothing.
//! After a change, the whole held value is written whenever the drive does not hold it:
//! `config.preferences.write_after_ms` after the last change, and at once to a drive that
//! comes later. The drive is the first present, USB 1 first, and stays so while it is
//! present. A write is not begun while that drive is being read for a load. A write that
//! fails is tried again at the next change or on another drive. When the program
//! stops, what is owed is written at once (Colin, 2026-11-24: "Yes, write at stop"), neither
//! its wait nor a load waited for.
//!
//! The values written are those that are not the table's defaults: a file of the defaults
//! is empty.
const std = @import("std");
const board = @import("board");
const core = @import("zlktr_core");
const config = @import("../config.zig");
const files = @import("../files/root.zig");
const io = @import("io.zig");
const whole = @import("whole.zig");

const Socket = board.usb.Socket;
const sockets = board.usb.sockets;

/// The settings' table, a value a deck for each of the board's decks.
pub const Table = core.settings.Settings(board.decks);
const Codec = core.config_file.Codec(Table);

/// The file's name in a drive's root.
pub const file_name = core.config_file.name;

/// What the controller holds of the settings: each deck's three. Plain, no rules: the
/// controller's step makes them.
pub const Preferences = struct {
    deck: [board.decks]Deck = @splat(.{}),

    pub const Deck = struct {
        brake_ms: u16 = 0,
        start_ms: u16 = 0,
        locked: bool = false,
    };

    /// As the table's values.
    pub fn values(self: *const Preferences) Table.Values {
        var out: Table.Values = .defaults();
        for (self.deck, 0..) |d, i| {
            out.set(row.brake_ms, i, d.brake_ms);
            out.set(row.start_ms, i, d.start_ms);
            out.set(row.locked, i, @intFromBool(d.locked));
        }
        return out;
    }
};

/// Each field's row in the table.
const row = struct {
    const brake_ms = Table.find("vinyl.brake_ms").?;
    const start_ms = Table.find("vinyl.start_ms").?;
    const locked = Table.find("vinyl.locked").?;
};

comptime {
    // a field's defaults are the table's, and a value of the table fits the field
    const d: Preferences.Deck = .{};
    for ([_]struct { usize, u32 }{ .{ row.brake_ms, d.brake_ms }, .{ row.start_ms, d.start_ms }, .{ row.locked, @intFromBool(d.locked) } }) |pair| {
        std.debug.assert(Table.rows[pair[0]].default == pair[1]);
        std.debug.assert(Table.rows[pair[0]].scope == .deck);
    }
    for ([_]usize{ row.brake_ms, row.start_ms }) |r| std.debug.assert(Table.rows[r].kind.integer.max <= std.math.maxInt(u16));
    std.debug.assert(Table.rows[row.locked].kind == .boolean);
}

/// How a write ended, for the log.
pub const Ended = union(enum) {
    kept: struct { socket: Socket, bytes: usize },
    failed: struct { socket: Socket, why: files.Fault },
};

pub const Keeper = struct {
    /// What the controller last published, and its generation: null before the first.
    held: Preferences = .{},
    seen: ?u32 = null,
    /// A hand changed something since the start.
    changed: bool = false,
    /// When the last change was made.
    changed_ns: u64 = 0,
    /// The drive the settings are kept on, and what it holds of them as far as is known:
    /// null when not known.
    drive: ?Socket = null,
    on_drive: ?Preferences = null,
    /// The drive a write failed on: not tried again until the next change.
    failed_on: ?Socket = null,
    /// The write in hand.
    writing: ?Writing = null,
    /// The program is stopping: what is owed is written now.
    stopping: bool = false,
    /// The bytes the write in hand writes.
    bytes: [core.config_file.max_bytes]u8 = undefined,

    const Writing = struct {
        socket: Socket,
        machine: whole.Write,
        /// What it writes.
        of: Preferences,
        /// Its op is in flight.
        flying: bool = false,
    };

    const wait_ns: u64 = config.preferences.write_after_ms * std.time.ns_per_ms;

    /// What the controller published, read at `generation`.
    pub fn heard(self: *Keeper, value: *const Preferences, generation: u32, now_ns: u64) void {
        if (self.seen == generation) return;
        const first = self.seen == null;
        self.seen = generation;
        self.held = value.*;
        if (first) return;
        self.changed = true;
        self.changed_ns = now_ns;
        self.failed_on = null;
    }

    /// Whether the drive is to be written: a hand changed something and the drive does not
    /// hold what is held.
    fn owed(self: *const Keeper) bool {
        if (!self.changed) return false;
        const on = self.on_drive orelse return true;
        return !std.meta.eql(on, self.held);
    }

    /// Whether the thread is to look again on its tick: a write is in hand, or one waits
    /// out the time after a change.
    pub fn waiting(self: *const Keeper, now_ns: u64) bool {
        return self.writing != null or (self.owed() and now_ns < self.changed_ns + wait_ns);
    }

    /// The op to ask now, if any: `present` is each socket's drive being present, `reading`
    /// its being read for a load.
    pub fn next(self: *Keeper, now_ns: u64, present: [sockets]bool, reading: [sockets]bool) ?files.Op {
        // the drive kept on, let go: what it holds is no longer known
        if (self.drive) |d| if (!present[@backingInt(d)]) {
            self.drive = null;
            self.on_drive = null;
            if (self.failed_on == d) self.failed_on = null;
        };
        if (self.writing) |*w| return if (w.flying) null else w.machine.next();
        if (!self.owed()) return null;
        if (!self.stopping and now_ns < self.changed_ns + wait_ns) return null;
        const d = self.drive orelse first: {
            const socket = for (std.enums.values(Socket)) |s| {
                if (present[@backingInt(s)]) break s;
            } else return null;
            self.drive = socket;
            break :first socket;
        };
        if (self.failed_on == d or (!self.stopping and reading[@backingInt(d)])) return null;
        const values = self.held.values();
        const defaults: Table.Values = .defaults();
        // the table's lines, a deck each at most, are far under the file's most
        const text = Codec.write(&values, &defaults, &self.bytes).?;
        self.writing = .{ .socket = d, .machine = .init(io.volumeOf(d), file_name, text), .of = self.held };
        return self.writing.?.machine.next();
    }

    /// The program stops: from now what is owed is written at once.
    pub fn stop(self: *Keeper) void {
        self.stopping = true;
    }

    /// The op `next` named is in flight.
    pub fn asked(self: *Keeper) void {
        self.writing.?.flying = true;
    }

    /// The result of the op `next` named: how the write ended, when it has.
    pub fn done(self: *Keeper, result: files.Done) ?Ended {
        const w = if (self.writing) |*w| w else return null;
        w.flying = false;
        w.machine.done(result);
        if (w.machine.next() != null) return null;
        const ended: Ended = switch (w.machine.outcome) {
            .going => unreachable, // a machine with no op left has ended
            .done => kept: {
                if (self.drive == w.socket) self.on_drive = w.of;
                break :kept .{ .kept = .{ .socket = w.socket, .bytes = w.machine.bytes.len } };
            },
            .failed => |why| failed: {
                if (self.drive == w.socket) {
                    self.failed_on = w.socket;
                    self.on_drive = null;
                }
                break :failed .{ .failed = .{ .socket = w.socket, .why = why } };
            },
        };
        self.writing = null;
        return ended;
    }
};

const testing = std.testing;

const none: [sockets]bool = @splat(false);
const usb_1_only: [sockets]bool = .{ true, false };
const both: [sockets]bool = .{ true, true };
const sec = std.time.ns_per_s;

const usb_2_only: [sockets]bool = .{ false, true };

fn takes(op: files.Op) files.Done {
    return switch (op) {
        .open => .{ .opened = .{ .file = .{ .slot = 1, .generation = 1 }, .bytes = 0, .version = 0 } },
        .write => .wrote,
        else => .ok,
    };
}

fn full(op: files.Op) files.Done {
    return switch (op) {
        .write => .{ .failed = .no_space },
        else => takes(op),
    };
}

/// A write from its first op, `op`, each answered by `answer`, to its end: how it ended.
fn through(k: *Keeper, first: files.Op, now_ns: u64, present: [sockets]bool, answer: *const fn (files.Op) files.Done) !Ended {
    var op = first;
    while (true) {
        k.asked();
        // nothing more is asked while an op is in flight
        try testing.expectEqual(@as(?files.Op, null), k.next(now_ns, present, none));
        if (k.done(answer(op))) |ended| return ended;
        op = k.next(now_ns, present, none).?;
    }
}

fn brake(ms: u16) Preferences {
    var p: Preferences = .{};
    p.deck[1].brake_ms = ms;
    return p;
}

test "the held settings as deck.conf's lines: what is not the default, a deck's own with its deck" {
    var p: Preferences = .{};
    p.deck[1].brake_ms = 700;
    p.deck[0].locked = true;
    p.deck[1].locked = true;
    const values = p.values();
    const defaults: Table.Values = .defaults();
    var out: [256]u8 = undefined;
    const text = Codec.write(&values, &defaults, &out).?;
    // in the table's order: the brake differs between the decks, the lock is both decks'
    try testing.expectEqualStrings("deck2.vinyl.brake_ms = 700\nvinyl.locked = on\n", text);
    var back: Table.Values = undefined;
    try testing.expectEqual(core.config_file.Result{ .loaded = 2 }, Codec.parse(text, .drive, &defaults, &back));
    try testing.expectEqualDeep(values, back);
    // the defaults write nothing
    const plain = (Preferences{}).values();
    try testing.expectEqualStrings("", Codec.write(&plain, &defaults, &out).?);
}

test "the start's value writes nothing; a change is written whole to USB 1 the wait after it, and nothing more until the next" {
    var k: Keeper = .{};
    k.heard(&brake(700), 1, 0);
    try testing.expect(!k.waiting(0));
    try testing.expectEqual(@as(?files.Op, null), k.next(60 * sec, both, none));

    k.heard(&brake(1500), 2, 10 * sec);
    try testing.expect(k.waiting(10 * sec));
    try testing.expectEqual(@as(?files.Op, null), k.next(14 * sec, both, none));
    const op = k.next(15 * sec, both, none).?;
    try testing.expectEqualStrings("deck.conf.part", op.open.path);
    try testing.expectEqual(io.volumeOf(.usb_1), op.open.volume);
    try testing.expectEqualStrings("deck2.vinyl.brake_ms = 1500\n", k.writing.?.machine.bytes);
    try testing.expectEqual(Ended{ .kept = .{ .socket = .usb_1, .bytes = 28 } }, try through(&k, op, 15 * sec, both, &takes));
    try testing.expect(!k.waiting(16 * sec));
    try testing.expectEqual(@as(?files.Op, null), k.next(60 * sec, both, none));
}

test "a change in the wait starts it again; settings changed back to what the drive holds are not written" {
    var k: Keeper = .{};
    k.heard(&.{}, 1, 0);
    k.heard(&brake(100), 2, 10 * sec);
    k.heard(&brake(200), 3, 13 * sec);
    try testing.expectEqual(@as(?files.Op, null), k.next(15 * sec, both, none));
    const op = k.next(18 * sec, both, none).?;
    try testing.expectEqualStrings("deck2.vinyl.brake_ms = 200\n", k.writing.?.machine.bytes);
    _ = try through(&k, op, 18 * sec, both, &takes);
    // turned away and back: the drive holds it already
    k.heard(&brake(300), 4, 20 * sec);
    k.heard(&brake(200), 5, 21 * sec);
    try testing.expect(!k.waiting(21 * sec));
    try testing.expectEqual(@as(?files.Op, null), k.next(30 * sec, both, none));
}

test "with no drive nothing is written; a drive that comes later is written at once, USB 2 when it is the one there; pulled, the next drive is written without another change" {
    var k: Keeper = .{};
    k.heard(&.{}, 1, 0);
    k.heard(&brake(700), 2, 10 * sec);
    try testing.expectEqual(@as(?files.Op, null), k.next(20 * sec, none, none));
    // the wait is not ticked out with nowhere to write: the drive's coming wakes the thread
    try testing.expect(!k.waiting(20 * sec));
    const op = k.next(30 * sec, usb_2_only, none).?;
    try testing.expectEqual(io.volumeOf(.usb_2), op.open.volume);
    try testing.expectEqual(Ended{ .kept = .{ .socket = .usb_2, .bytes = 27 } }, try through(&k, op, 30 * sec, usb_2_only, &takes));
    // USB 1 plugged beside it: the drive kept on stays USB 2
    try testing.expectEqual(@as(?files.Op, null), k.next(31 * sec, both, none));
    // USB 2 pulled: USB 1 does not hold the settings
    const again = k.next(32 * sec, usb_1_only, none).?;
    try testing.expectEqual(io.volumeOf(.usb_1), again.open.volume);
}

test "a write is not begun while its drive is read for a load; one that fails is tried again at the next change" {
    var k: Keeper = .{};
    k.heard(&.{}, 1, 0);
    k.heard(&brake(700), 2, 10 * sec);
    try testing.expectEqual(@as(?files.Op, null), k.next(15 * sec, usb_1_only, .{ true, false }));
    const op = k.next(16 * sec, usb_1_only, none).?;
    try testing.expectEqual(Ended{ .failed = .{ .socket = .usb_1, .why = .no_space } }, try through(&k, op, 16 * sec, usb_1_only, &full));
    try testing.expectEqual(@as(?files.Op, null), k.next(60 * sec, usb_1_only, none));
    k.heard(&brake(800), 3, 61 * sec);
    try testing.expect(k.next(66 * sec, usb_1_only, none) != null);
}

test "at the stop what is owed is written at once, neither its wait nor a load waited for; with nothing owed nothing is" {
    var k: Keeper = .{};
    k.heard(&.{}, 1, 0);
    k.stop();
    try testing.expectEqual(@as(?files.Op, null), k.next(1 * sec, usb_1_only, none));

    var owing: Keeper = .{};
    owing.heard(&.{}, 1, 0);
    owing.heard(&brake(700), 2, 10 * sec);
    try testing.expectEqual(@as(?files.Op, null), owing.next(11 * sec, usb_1_only, .{ true, false }));
    owing.stop();
    const op = owing.next(11 * sec, usb_1_only, .{ true, false }).?;
    try testing.expectEqual(Ended{ .kept = .{ .socket = .usb_1, .bytes = 27 } }, try through(&owing, op, 11 * sec, usb_1_only, &takes));
    try testing.expect(owing.writing == null);
}
