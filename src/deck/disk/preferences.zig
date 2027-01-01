//! A DJ's settings kept on a drive (docs/components/deck/spec/files.md, "The settings kept
//! on a drive"): what the controller holds, written to a drive's `deck.conf` in core's form
//! (its `settings` table and `config_file` codec), written whole and read back
//! (`whole.zig`). Pure: the disk thread tells it what the controller published, which drives
//! are present and which is being read for a load, asks the ops it names, tells it their
//! results, and publishes a file it read for the controller.
//!
//! The drive the settings are kept on is the first present with a file, USB 1 first, and
//! stays so while it is present: with no drive kept on, each drive that is present has its
//! file looked for. A file read is given to the controller,
//! whose step applies it only if no hand has changed anything since the start. A wrong line of
//! it costs only itself; a file longer than is read is not applied, and its drive is still the
//! one kept on. A file read from
//! the copy of a save a pull cut is written again as it was read, which finishes that save.
//!
//! The controller publishes once at its start, and then only when a hand changes something:
//! a knob's turn, a preset, the lock. The first value is the start's and writes nothing.
//! After a change, the whole held value is written whenever the drive does not hold it:
//! `config.preferences.write_after_ms` after the last change, and at once to a drive that
//! comes later. With no drive that has a file, it goes to the first present. A write is not
//! begun while that drive is being read for a load. A write that fails is tried again at
//! the next change or on another drive; after a sync that failed, not on that drive until it
//! is mounted anew. When the program stops, what is owed is written at
//! once, neither its wait nor a load waited for.
//!
//! The values written are those that are not the table's defaults, in the file the drive had:
//! a person's comments stay in it where they were, blank lines and the space at a line's ends
//! apart, and a wrong line becomes one (core's `Codec.write`). With no such text, a file of
//! the defaults is empty.
const std = @import("std");
const board = @import("board");
const core = @import("zlktr_core");
const config = @import("config");
const files = @import("../files/root.zig");
const io = @import("io.zig");
const whole = files.whole;
const jog_display = @import("../links/jog_display.zig");
const mixer_frame = @import("../links/mixer_frame.zig");

const Kept = core.control.vinyl.Kept;
const Socket = board.usb.Socket;
const sockets = board.usb.sockets;

/// The settings' table, a value a deck for each of the board's decks.
pub const Table = core.settings.Settings(board.decks);
const Codec = core.config_file.Codec(Table);

/// The file's name in a drive's root.
pub const file_name = core.config_file.name;

/// What the controller holds of the settings: each deck's four (core's `control.vinyl.Kept`),
/// and the jogs' display, the mixer's settings and QUANTIZE, one for the machine. Plain, no
/// rules: the controller's step makes them.
pub const Preferences = struct {
    deck: [board.decks]Kept = @splat((core.control.Vinyl{}).kept()),
    /// What both jogs' displays show; simple by default.
    jog_display: jog_display.Mode = .simple,
    /// The mixer's settings, written in its frame.
    mixer: mixer_frame.Settings = .{},
    /// QUANTIZE, as its key last left it: on until the key says otherwise.
    quantize: bool = true,
    /// Each deck's tempo range, as TEMPO RANGE last left it: its place in core's
    /// `control.tempo.ranges_ppm`.
    tempo_range: [board.decks]u8 = @splat(core.control.tempo.range_default),

    /// As the table's values.
    pub fn values(self: *const Preferences) Table.Values {
        var out: Table.Values = .defaults();
        for (self.deck, 0..) |d, i| d.into(Table, &out, i);
        out.set(row.jog_display, null, switch (self.jog_display) {
            .info => 0,
            .simple => 1,
            .artwork => 2,
        });
        // each mixer setting's option index is its enum's value (checked below)
        const m = self.mixer;
        out.set(row.channel_fader_curve, null, @backingInt(m.channel_fader_curve));
        out.set(row.crossfader_curve, null, @backingInt(m.crossfader_curve));
        out.set(row.master_attenuator, null, @backingInt(m.master_attenuator));
        out.set(row.booth_attenuator, null, @backingInt(m.booth_attenuator));
        out.set(row.eq_curve, null, @backingInt(m.eq_curve));
        out.set(row.master_eq, null, @backingInt(m.master_eq));
        out.set(row.peak_limiter, null, @intFromBool(m.peak_limiter));
        out.set(row.quantize, null, @intFromBool(self.quantize));
        for (self.tempo_range, 0..) |range, i| out.set(row.tempo_range, i, range);
        return out;
    }

    /// From the table's values.
    pub fn of(from: *const Table.Values) Preferences {
        var out: Preferences = .{};
        for (&out.deck, 0..) |*d, i| d.* = .of(Table, from, i);
        // the table's option by its index, as core stores it; the table takes no other value
        out.jog_display = switch (from.v[row.jog_display][0]) {
            0 => .info,
            1 => .simple,
            else => .artwork,
        };
        // the table takes no index past its options, which are the enums' values
        out.mixer = .{
            .channel_fader_curve = @fromBackingInt(@intCast(from.v[row.channel_fader_curve][0])),
            .crossfader_curve = @fromBackingInt(@intCast(from.v[row.crossfader_curve][0])),
            .master_attenuator = @fromBackingInt(@intCast(from.v[row.master_attenuator][0])),
            .booth_attenuator = @fromBackingInt(@intCast(from.v[row.booth_attenuator][0])),
            .eq_curve = @fromBackingInt(@intCast(from.v[row.eq_curve][0])),
            .master_eq = @fromBackingInt(@intCast(from.v[row.master_eq][0])),
            .peak_limiter = from.v[row.peak_limiter][0] != 0,
        };
        out.quantize = from.v[row.quantize][0] != 0;
        // the table takes no index past its options, which are core's ranges
        for (&out.tempo_range, 0..) |*range, i| range.* = @intCast(from.v[row.tempo_range][i]);
        return out;
    }
};

/// Each field's row in the table.
const row = struct {
    const jog_display = Table.find("jog.display").?;
    const channel_fader_curve = Table.find("mixer.channel_fader_curve").?;
    const crossfader_curve = Table.find("mixer.crossfader_curve").?;
    const master_attenuator = Table.find("mixer.master_attenuator").?;
    const booth_attenuator = Table.find("mixer.booth_attenuator").?;
    const eq_curve = Table.find("mixer.eq_curve").?;
    const master_eq = Table.find("mixer.master_eq").?;
    const peak_limiter = Table.find("mixer.peak_limiter").?;
    const quantize = Table.find("quantize").?;
    const tempo_range = Table.find(core.control.tempo.range_name).?;
};

/// A mixer setting's row is one for the machine, a choice whose options are `E`'s values in
/// order (by name, or by `values` where the option stands for a number), its default the
/// field's.
fn mixerChoice(comptime r: usize, comptime E: type, comptime default: E, comptime values: ?[]const i32) void {
    const options = Table.rows[r].kind.choice;
    std.debug.assert(Table.rows[r].scope == .one);
    std.debug.assert(options.len == std.enums.values(E).len);
    for (options, std.enums.values(E), 0..) |o, e, i| {
        std.debug.assert(@backingInt(e) == i);
        if (values) |v| std.debug.assert(o.value.? == v[i]) else std.debug.assert(std.mem.eql(u8, o.name, @tagName(e)));
    }
    std.debug.assert(Table.rows[r].default == @backingInt(default));
}

comptime {
    // the jogs' display: one for the machine, its options the mode's, in its order, its default
    // the field's
    const options = Table.rows[row.jog_display].kind.choice;
    std.debug.assert(Table.rows[row.jog_display].scope == .one);
    std.debug.assert(options.len == std.enums.values(jog_display.Mode).len);
    for (options, std.enums.values(jog_display.Mode)) |o, m| std.debug.assert(std.mem.eql(u8, o.name, @tagName(m)));
    std.debug.assert(std.mem.eql(u8, options[Table.rows[row.jog_display].default].name, @tagName((Preferences{}).jog_display)));
    // the mixer's settings: core's options are the frame's enums, in order
    const m: mixer_frame.Settings = .{};
    mixerChoice(row.channel_fader_curve, mixer_frame.Curve, m.channel_fader_curve, null);
    mixerChoice(row.crossfader_curve, mixer_frame.Curve, m.crossfader_curve, null);
    mixerChoice(row.master_attenuator, mixer_frame.Attenuation, m.master_attenuator, &.{ 0, -6, -12 });
    mixerChoice(row.booth_attenuator, mixer_frame.Attenuation, m.booth_attenuator, &.{ 0, -6, -12 });
    mixerChoice(row.eq_curve, mixer_frame.EqCurve, m.eq_curve, null);
    mixerChoice(row.master_eq, mixer_frame.MasterEq, m.master_eq, null);
    std.debug.assert(Table.rows[row.peak_limiter].kind == .boolean and Table.rows[row.peak_limiter].scope == .one);
    std.debug.assert(Table.rows[row.peak_limiter].default == @intFromBool(m.peak_limiter));
    // QUANTIZE: one for the machine, on or off, its default the field's
    std.debug.assert(Table.rows[row.quantize].kind == .boolean and Table.rows[row.quantize].scope == .one);
    std.debug.assert(Table.rows[row.quantize].default == @intFromBool((Preferences{}).quantize));
    // a deck's tempo range: each deck's own, a choice of core's ranges
    std.debug.assert(Table.rows[row.tempo_range].scope == .deck and Table.rows[row.tempo_range].kind.choice.len == core.control.tempo.ranges_ppm.len);
}

/// What came of a job, for the log; a file read is also for the controller.
pub const Ended = union(enum) {
    /// A drive's file read, which makes it the drive the settings are kept on: its settings,
    /// how many of its lines set one, and its wrong lines, which set nothing.
    read: struct { socket: Socket, preferences: Preferences, lines: usize, wrong: Wrong = .{} },
    /// A drive with no file.
    absent: Socket,
    /// A drive's file longer than core's codec reads: not applied, and written over at the
    /// next change where the drive takes writes.
    too_long: Socket,
    /// A drive's file that could not be read: not tried again while the drive is present.
    unreadable: struct { socket: Socket, why: files.Fault },
    /// The settings written.
    kept: struct { socket: Socket, bytes: usize },
    /// The settings not written, and until when they are not tried again on that drive: the
    /// next change, or its next mount where a sync failed.
    failed: struct { socket: Socket, why: files.Fault, until: enum { change, mounted } },
};

/// How many lines of a file are wrong, and the first of them.
pub const Wrong = struct {
    count: usize = 0,
    first: [config.preferences.wrong_named]core.config_file.Wrong = @splat(.{ .line = 0, .why = .not_a_setting }),

    pub fn named(self: *const Wrong) []const core.config_file.Wrong {
        return self.first[0..@min(self.count, self.first.len)];
    }
};

/// Whether a drive's settings are saved to it, for whoever shows the drive.
pub const Saving = enum {
    /// No save to it has failed: said of a drive the settings are not kept on, too.
    yes,
    /// The last save to it failed, and none has been made since.
    failed,
    /// As `failed`, for want of room.
    full,
    /// Its device takes no writes.
    read_only,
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
    /// Each present drive whose file has been looked for.
    looked: [sockets]bool = @splat(false),
    /// The file the drive kept on had when it was read, whose text a save keeps; no bytes when
    /// it had none, or one too long.
    had: [core.config_file.max_bytes]u8 = undefined,
    had_len: usize = 0,
    /// The drive kept on was read from the copy of a save a pull cut: how many bytes of the
    /// buffer to write there again, which finishes it (core's drive.md).
    cut: ?usize = null,
    /// The drive a write failed on: not tried again until the next change.
    failed_on: ?Socket = null,
    /// Each present drive a sync failed on: not written again until it is mounted anew. The
    /// kernel lets go of what it could not write, and a later sync may answer well without it
    /// (core's drive.md).
    unsynced: [sockets]bool = @splat(false),
    /// Why the last save to each present drive failed: until one is made, or the drive goes.
    unsaved: [sockets]?files.Fault = @splat(null),
    /// Each present drive whose device takes no writes: read as any, and never written.
    read_only: [sockets]bool = @splat(false),
    /// The read or the write in hand: one at a time.
    job: ?Job = null,
    /// The program is stopping: what is owed is written now, and nothing more read.
    stopping: bool = false,
    /// Each present drive to be ejected: what is owed it is written now, with no wait and no
    /// load waited for, and a cut save there is left to its next mount.
    hurried: [sockets]bool = @splat(false),
    /// `next` last held a write back for what no word will end (the wait after a change, or
    /// its drive read for a load), or an op was answered since `next` last looked. The
    /// thread looks again on its tick.
    held_back: bool = false,
    /// The file's bytes, read or to be written; one more than the file's most, to tell a
    /// file too long.
    buffer: [core.config_file.max_bytes + 1]u8 = undefined,

    const Job = struct {
        socket: Socket,
        /// Its op is in flight.
        flying: bool = false,
        work: union(enum) {
            reading: whole.Read,
            writing: struct { machine: whole.Write, of: ?Preferences },
        },

        fn next(self: *const Job) ?files.Op {
            return switch (self.work) {
                .reading => |*r| r.next(),
                .writing => |*w| w.machine.next(),
            };
        }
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

    /// Whether what is held is to be written: a hand changed something and the drive does not
    /// hold it.
    fn owed(self: *const Keeper) bool {
        if (!self.changed) return false;
        const on = self.on_drive orelse return true;
        return !std.meta.eql(on, self.held);
    }

    /// Whether a drive is not to be written now: it takes no writes, or one on it failed.
    fn barred(self: *const Keeper, socket: Socket) bool {
        const s = @backingInt(socket);
        return self.failed_on == socket or self.unsynced[s] or self.read_only[s];
    }

    /// Whether a present drive's settings are saved to it. A cut save that could not be
    /// finished is not a failure here until a hand changes something: its copy is read whole.
    pub fn saving(self: *const Keeper, socket: Socket) Saving {
        const s = @backingInt(socket);
        if (self.read_only[s]) return .read_only;
        if (!self.changed) return .yes;
        return switch (self.unsaved[s] orelse return .yes) {
            .no_space => .full,
            else => .failed,
        };
    }

    /// Whether the thread is to look again on its tick: a job is in hand, or `next` held a
    /// write back that nothing will wake the thread for. It is what `next` last decided, by
    /// the time `next` was given: a second reading of the clock here could find the wait
    /// over that `next` found running, and leave the write with no tick to begin it.
    pub fn waiting(self: *const Keeper) bool {
        return self.job != null or self.held_back;
    }

    /// The op to ask now, if any: `present` is each socket's drive being present, `reading`
    /// its being read for a load.
    pub fn next(self: *Keeper, now_ns: u64, present: [sockets]bool, reading: [sockets]bool) ?files.Op {
        self.held_back = false;
        for (present, &self.looked, &self.unsynced, &self.unsaved, &self.hurried, &self.read_only) |there, *looked, *unsynced, *unsaved, *hurried, *read_only| {
            if (there) continue;
            looked.* = false;
            unsynced.* = false;
            unsaved.* = null;
            hurried.* = false;
            read_only.* = false;
        }
        // the drive kept on, let go: what it holds is no longer known
        if (self.drive) |d| if (!present[@backingInt(d)]) {
            self.drive = null;
            self.on_drive = null;
            self.had_len = 0;
            self.cut = null;
            if (self.failed_on == d) self.failed_on = null;
        };
        if (self.job) |*j| return if (j.flying) null else j.next();
        // with no drive kept on, each present drive's file looked for, USB 1 first
        if (self.drive == null and !self.stopping) for (std.enums.values(Socket)) |socket| {
            const s = @backingInt(socket);
            if (!present[s] or self.looked[s]) continue;
            self.looked[s] = true;
            self.job = .{ .socket = socket, .work = .{ .reading = .init(io.volumeOf(socket), file_name, &self.buffer) } };
            return self.job.?.next();
        };
        const d = self.goesTo(present) orelse return null;
        const owes = self.owed();
        const hurried = self.hurried[@backingInt(d)];
        if (!owes and (self.cut == null or hurried)) return null;
        if (self.barred(d)) return null;
        const waits = owes and now_ns < self.changed_ns + wait_ns;
        if (!self.stopping and !hurried and (waits or reading[@backingInt(d)])) {
            self.held_back = true;
            return null;
        }
        self.drive = d;
        const values = self.held.values();
        const defaults: Table.Values = .defaults();
        // the table's own lines always have room, and a person's text what they leave
        comptime std.debug.assert(Codec.rows_bytes_most <= core.config_file.max_bytes);
        const text = if (owes) Codec.write(&values, &defaults, self.had[0..self.had_len], self.buffer[0..core.config_file.max_bytes]).? else self.buffer[0..self.cut.?];
        self.job = .{ .socket = d, .work = .{ .writing = .{ .machine = .init(io.volumeOf(d), file_name, text), .of = if (owes) self.held else self.on_drive } } };
        self.cut = null;
        return self.job.?.next();
    }

    /// The program stops: from now what is owed is written at once, and nothing more read.
    pub fn stop(self: *Keeper) void {
        self.stopping = true;
    }

    /// A present drive is to be ejected: what is owed it is written at once.
    pub fn hurry(self: *Keeper, socket: Socket) void {
        self.hurried[@backingInt(socket)] = true;
    }

    /// Whether the stop or an eject waits for what is owed.
    pub fn pressed(self: *const Keeper) bool {
        return self.stopping or self.hurried[0] or self.hurried[1];
    }

    /// The drive a write goes to: the one kept on, else the first present that takes writes.
    fn goesTo(self: *const Keeper, present: [sockets]bool) ?Socket {
        return self.drive orelse for (std.enums.values(Socket)) |socket| {
            if (present[@backingInt(socket)] and !self.read_only[@backingInt(socket)]) break socket;
        } else null;
    }

    /// Whether a socket's drive has the keeper's read or write in hand, or is the drive a
    /// write owed now goes to: an eject of it waits for that. Not for a cut save, whose copy
    /// is whole and read again at the next mount.
    pub fn holds(self: *const Keeper, socket: Socket, present: [sockets]bool) bool {
        if (self.job) |j| return j.socket == socket;
        return self.owed() and !self.barred(socket) and self.goesTo(present) == socket;
    }

    /// The op `next` named is in flight.
    pub fn asked(self: *Keeper) void {
        self.job.?.flying = true;
    }

    /// The result of the op `next` named: what came of the job, when it has ended.
    pub fn done(self: *Keeper, result: files.Done) ?Ended {
        const j = if (self.job) |*j| j else return null;
        j.flying = false;
        // an op answered: looked at again, for a job that ends here may leave a write to
        // begin, and an op refused as it was asked is answered after this turn's look
        self.held_back = true;
        const ended: Ended = switch (j.work) {
            .reading => |*r| ended: {
                r.done(result);
                if (r.next() != null) return null;
                break :ended self.found(j.socket, r.outcome, r.copied);
            },
            .writing => |*w| ended: {
                if (result == .failed and w.machine.next().? == .sync) self.unsynced[@backingInt(j.socket)] = true;
                w.machine.done(result);
                if (w.machine.next() != null) return null;
                break :ended switch (w.machine.outcome) {
                    .going => unreachable, // a machine with no op left has ended
                    .done => kept: {
                        if (self.drive == j.socket) self.on_drive = w.of;
                        self.unsaved[@backingInt(j.socket)] = null;
                        break :kept .{ .kept = .{ .socket = j.socket, .bytes = w.machine.bytes.len } };
                    },
                    .failed => |why| failed: {
                        if (self.drive == j.socket) {
                            self.failed_on = j.socket;
                            self.on_drive = null;
                            self.unsaved[@backingInt(j.socket)] = why;
                        }
                        break :failed .{ .failed = .{ .socket = j.socket, .why = why, .until = if (self.unsynced[@backingInt(j.socket)]) .mounted else .change } };
                    },
                };
            },
        };
        self.job = null;
        return ended;
    }

    /// What a drive's file was found to be; `copied` when it was read from the copy.
    fn found(self: *Keeper, socket: Socket, got: whole.Read.Got, copied: bool) Ended {
        switch (got) {
            .going => unreachable, // a machine with no op left has ended
            .absent => return .{ .absent = socket },
            .failed => |why| return .{ .unreadable = .{ .socket = socket, .why = why } },
            .read => |n| {
                // a drive with a file is the drive the settings are kept on, whatever it says
                self.drive = socket;
                // a copy too long is no file of ours: it is not written cut short
                if (copied and n <= core.config_file.max_bytes) self.cut = n;
                const defaults: Table.Values = .defaults();
                var values: Table.Values = undefined;
                var wrong: Wrong = .{};
                const read = Codec.parse(self.buffer[0..n], &defaults, &values, &wrong.first) catch return .{ .too_long = socket };
                wrong.count = read.wrong;
                @memcpy(self.had[0..n], self.buffer[0..n]);
                self.had_len = n;
                const p: Preferences = .of(&values);
                self.on_drive = p;
                return .{ .read = .{ .socket = socket, .preferences = p, .lines = read.set, .wrong = wrong } };
            },
        }
    }
};

const testing = std.testing;

const none: [sockets]bool = @splat(false);
const usb_1_only: [sockets]bool = .{ true, false };
const usb_2_only: [sockets]bool = .{ false, true };
const both: [sockets]bool = .{ true, true };
const sec = std.time.ns_per_s;

const a_file: files.File = .{ .slot = 1, .generation = 1 };

/// A drive with no deck.conf, which takes every write.
fn noFile(op: files.Op) files.Done {
    return switch (op) {
        .open => |o| if (o.access == .read) .{ .failed = .not_found } else .{ .opened = .{ .file = a_file, .bytes = 0, .version = 0 } },
        .write => .wrote,
        else => .ok,
    };
}

/// A drive whose deck.conf says `says`, taken whole by a read.
var says: []const u8 = "";
fn hasFile(op: files.Op) files.Done {
    return switch (op) {
        .open => |o| if (std.mem.eql(u8, o.path, file_name)) .{ .opened = .{ .file = a_file, .bytes = says.len, .version = 0 } } else noFile(op),
        .read => |r| read: {
            @memcpy(r.into[0..says.len], says);
            break :read .{ .read = @intCast(says.len) };
        },
        else => noFile(op),
    };
}

fn full(op: files.Op) files.Done {
    return switch (op) {
        .write => .{ .failed = .no_space },
        else => noFile(op),
    };
}

/// A job from its first op, each answered by `answer`, to its end: what came of it.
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

/// Every present drive looked at and found with no file, up to the first op that is not a
/// read's, which the next `next` names again.
fn noneHaveFiles(k: *Keeper, now_ns: u64, present: [sockets]bool) !void {
    while (k.next(now_ns, present, none)) |op| {
        if (k.job.?.work == .writing) return;
        try testing.expect(try through(k, op, now_ns, present, &noFile) == .absent);
    }
}

fn brake(ms: u16) Preferences {
    var p: Preferences = .{};
    p.deck[1].times.brake_ms = ms;
    return p;
}

/// Fails unless every value in `given`, each field's and each deck's, is not `default`'s.
fn expectEachChanged(given: anytype, default: @TypeOf(given)) !void {
    switch (@typeInfo(@TypeOf(given))) {
        .@"struct" => inline for (comptime std.meta.fieldNames(@TypeOf(given))) |name| {
            errdefer std.debug.print("in {s}\n", .{name});
            try expectEachChanged(@field(given, name), @field(default, name));
        },
        .array => for (given, default) |g, d| try expectEachChanged(g, d),
        else => try testing.expect(given != default),
    }
}

/// Fails unless `p` is one line of deck.conf, beginning as `begins`, and comes back as it was.
fn expectOneLine(p: Preferences, begins: []const u8) !void {
    const values = p.values();
    const defaults: Table.Values = .defaults();
    var out: [256]u8 = undefined;
    const text = Codec.write(&values, &defaults, "", &out).?;
    try testing.expectStringStartsWith(text, begins);
    var back: Table.Values = undefined;
    try testing.expectEqual(core.config_file.Read{ .set = 1 }, try Codec.parse(text, &defaults, &back, &.{}));
    try testing.expectEqual(p, Preferences.of(&back));
}

test "every setting, each away from its default, is its own line of deck.conf and comes back as it was; the defaults write nothing" {
    const given: Preferences = .{
        .deck = .{
            .{ .times = .{ .brake_ms = 700, .start_ms = 300, .lift_ms = 250 }, .locked = true },
            .{ .times = .{ .brake_ms = 1500, .start_ms = 50, .lift_ms = 400 }, .locked = true },
        },
        .jog_display = .artwork,
        .mixer = .{ .channel_fader_curve = .curve1, .crossfader_curve = .curve3, .master_attenuator = .minus12db, .booth_attenuator = .minus6db, .eq_curve = .isolator, .master_eq = .master_out_and_booth, .peak_limiter = false },
        .quantize = false,
        .tempo_range = .{ 3, 0 },
    };
    // a setting added is given here too: at its default it could be forgotten in `values` or `of`
    try expectEachChanged(given, .{});
    const values = given.values();
    const defaults: Table.Values = .defaults();
    var out: [core.config_file.max_bytes]u8 = undefined;
    const text = Codec.write(&values, &defaults, "", &out).?;
    try testing.expectEqualStrings(
        \\deck1.vinyl.brake_ms = 700
        \\deck2.vinyl.brake_ms = 1500
        \\deck1.vinyl.start_ms = 300
        \\deck2.vinyl.start_ms = 50
        \\deck1.vinyl.lift_ms = 250
        \\deck2.vinyl.lift_ms = 400
        \\vinyl.locked = on
        \\jog.display = artwork
        \\mixer.channel_fader_curve = curve1
        \\mixer.crossfader_curve = curve3
        \\mixer.master_attenuator = -12db
        \\mixer.booth_attenuator = -6db
        \\mixer.eq_curve = isolator
        \\mixer.master_eq = master_out_and_booth
        \\mixer.peak_limiter = off
        \\quantize = off
        \\deck1.tempo.range = 50
        \\deck2.tempo.range = 6
        \\
    , text);
    var back: Table.Values = undefined;
    try testing.expectEqual(@as(usize, 0), (try Codec.parse(text, &defaults, &back, &.{})).wrong);
    try testing.expectEqual(given, Preferences.of(&back));
    // and each of these alone: two that are on or off could trade places unseen above
    inline for (comptime std.meta.fieldNames(mixer_frame.Settings)) |name| {
        var alone: Preferences = .{};
        @field(alone.mixer, name) = @field(given.mixer, name);
        try expectOneLine(alone, "mixer." ++ name ++ " = ");
    }
    try expectOneLine(.{ .quantize = false }, "quantize = off\n");
    try expectOneLine(.{ .jog_display = .info }, "jog.display = info\n");
    const plain = (Preferences{}).values();
    try testing.expectEqualStrings("", Codec.write(&plain, &defaults, "", &out).?);
}

test "the start's value writes nothing; a change is written whole to USB 1 the wait after it, and nothing more until the next" {
    var k: Keeper = .{};
    k.heard(&brake(700), 1, 0);
    try noneHaveFiles(&k, 0, both);
    try testing.expectEqual(@as(?files.Op, null), k.next(60 * sec, both, none));
    try testing.expect(!k.waiting());

    // the wait is ticked out: held back a nanosecond short of it, the thread looks again
    // whatever its clock reads after, and the look at the wait's end begins the write
    k.heard(&brake(1500), 2, 70 * sec);
    try testing.expectEqual(@as(?files.Op, null), k.next(75 * sec - 1, both, none));
    try testing.expect(k.waiting());
    const op = k.next(75 * sec, both, none).?;
    try testing.expectEqualStrings("deck.conf.ready", op.open.path);
    try testing.expectEqual(io.volumeOf(.usb_1), op.open.volume);
    try testing.expectEqualStrings("deck2.vinyl.brake_ms = 1500\n", k.job.?.work.writing.machine.bytes);
    try testing.expectEqual(Ended{ .kept = .{ .socket = .usb_1, .bytes = 28 } }, try through(&k, op, 75 * sec, both, &noFile));
    // the write done: one more look, which finds nothing owed, and no tick after it
    try testing.expect(k.waiting());
    try testing.expectEqual(@as(?files.Op, null), k.next(120 * sec, both, none));
    try testing.expect(!k.waiting());
}

test "a change in the wait starts it again; settings changed back to what the drive holds are not written" {
    var k: Keeper = .{};
    k.heard(&.{}, 1, 0);
    try noneHaveFiles(&k, 0, both);
    k.heard(&brake(100), 2, 10 * sec);
    k.heard(&brake(200), 3, 13 * sec);
    try testing.expectEqual(@as(?files.Op, null), k.next(15 * sec, both, none));
    const op = k.next(18 * sec, both, none).?;
    try testing.expectEqualStrings("deck2.vinyl.brake_ms = 200\n", k.job.?.work.writing.machine.bytes);
    _ = try through(&k, op, 18 * sec, both, &noFile);
    // turned away and back: the drive holds it already
    k.heard(&brake(300), 4, 20 * sec);
    k.heard(&brake(200), 5, 21 * sec);
    try testing.expectEqual(@as(?files.Op, null), k.next(30 * sec, both, none));
    try testing.expect(!k.waiting());
}

test "with no drive nothing is written; a drive that comes later is looked at, then written at once; pulled, the next drive is looked at and written without another change" {
    var k: Keeper = .{};
    k.heard(&.{}, 1, 0);
    k.heard(&brake(700), 2, 10 * sec);
    try testing.expectEqual(@as(?files.Op, null), k.next(20 * sec, none, none));
    // the wait is not ticked out with nowhere to write: the drive's coming wakes the thread
    try testing.expect(!k.waiting());
    try noneHaveFiles(&k, 30 * sec, usb_2_only);
    const op = k.next(30 * sec, usb_2_only, none).?;
    try testing.expectEqual(io.volumeOf(.usb_2), op.open.volume);
    try testing.expectEqual(Ended{ .kept = .{ .socket = .usb_2, .bytes = 27 } }, try through(&k, op, 30 * sec, usb_2_only, &noFile));
    // USB 1 plugged beside it: the drive kept on stays USB 2, and USB 1 is not looked at
    try testing.expectEqual(@as(?files.Op, null), k.next(31 * sec, both, none));
    // USB 2 pulled: USB 1 is looked at, and written
    try noneHaveFiles(&k, 32 * sec, usb_1_only);
    const again = k.next(32 * sec, usb_1_only, none).?;
    try testing.expectEqual(io.volumeOf(.usb_1), again.open.volume);
}

test "a write is not begun while its drive is read for a load; one that fails is tried again at the next change" {
    var k: Keeper = .{};
    k.heard(&.{}, 1, 0);
    try noneHaveFiles(&k, 0, usb_1_only);
    k.heard(&brake(700), 2, 10 * sec);
    try testing.expectEqual(@as(?files.Op, null), k.next(15 * sec, usb_1_only, .{ true, false }));
    // held back by the load's read, which ends with no word to this: looked at on the tick
    try testing.expect(k.waiting());
    const op = k.next(16 * sec, usb_1_only, none).?;
    try testing.expectEqual(Ended{ .failed = .{ .socket = .usb_1, .why = .no_space, .until = .change } }, try through(&k, op, 16 * sec, usb_1_only, &full));
    try testing.expectEqual(@as(?files.Op, null), k.next(60 * sec, usb_1_only, none));
    // a write that failed waits for the next change, which wakes the thread: no tick
    try testing.expect(!k.waiting());
    try testing.expectEqual(Saving.full, k.saving(.usb_1));
    try testing.expectEqual(Saving.yes, k.saving(.usb_2));
    // a drive that comes with a write owed and the wait over, its file's first op refused as
    // it was asked: the look that asked it is behind, and the next begins the write
    var late: Keeper = .{};
    late.heard(&.{}, 1, 0);
    late.heard(&brake(700), 2, 10 * sec);
    try testing.expect(late.next(60 * sec, usb_1_only, none) != null);
    _ = late.done(.{ .failed = .no_space });
    try testing.expect(late.job == null and late.waiting());
    try testing.expect(late.next(60 * sec, usb_1_only, none) != null);
    k.heard(&brake(800), 3, 61 * sec);
    // said until a save is made, not until one is tried
    const more = k.next(66 * sec, usb_1_only, none).?;
    try testing.expectEqual(Saving.full, k.saving(.usb_1));
    try testing.expect(try through(&k, more, 66 * sec, usb_1_only, &noFile) == .kept);
    try testing.expectEqual(Saving.yes, k.saving(.usb_1));
}

/// A drive with no deck.conf on which a sync fails.
fn noSync(op: files.Op) files.Done {
    return switch (op) {
        .sync => .{ .failed = .late },
        else => noFile(op),
    };
}

test "a drive a sync failed on is not written again while it is in: not at a change, not at the stop, and an eject does not wait; in again, it is" {
    var k: Keeper = .{};
    k.heard(&.{}, 1, 0);
    try noneHaveFiles(&k, 0, usb_1_only);
    k.heard(&brake(700), 2, 10 * sec);
    const op = k.next(15 * sec, usb_1_only, none).?;
    try testing.expectEqual(Ended{ .failed = .{ .socket = .usb_1, .why = .late, .until = .mounted } }, try through(&k, op, 15 * sec, usb_1_only, &noSync));
    k.heard(&brake(800), 3, 20 * sec);
    try testing.expectEqual(@as(?files.Op, null), k.next(30 * sec, usb_1_only, none));
    try testing.expect(!k.waiting());
    try testing.expect(!k.holds(.usb_1, usb_1_only));
    try testing.expectEqual(Saving.failed, k.saving(.usb_1));
    var stopped = k;
    stopped.stop();
    try testing.expectEqual(@as(?files.Op, null), stopped.next(30 * sec, usb_1_only, none));
    // pulled and in again: looked at, and what is owed written
    try testing.expectEqual(@as(?files.Op, null), k.next(31 * sec, none, none));
    try testing.expectEqual(Saving.yes, k.saving(.usb_1));
    try noneHaveFiles(&k, 32 * sec, usb_1_only);
    try testing.expectEqual(Ended{ .kept = .{ .socket = .usb_1, .bytes = 27 } }, try through(&k, k.next(32 * sec, usb_1_only, none).?, 32 * sec, usb_1_only, &noFile));
}

test "a drive that takes no writes: its settings are read, nothing is asked of it at a change, the stop or an eject, nor for a cut save; with no file, a change goes to the drive beside it" {
    says = "deck2.vinyl.brake_ms = 700\n";
    for ([_]*const fn (files.Op) files.Done{ &hasFile, &cutSave }) |answer| {
        var k: Keeper = .{ .read_only = usb_1_only };
        k.heard(&.{}, 1, 0);
        const read = try through(&k, k.next(1 * sec, both, none).?, 1 * sec, both, answer);
        try testing.expectEqual(brake(700), read.read.preferences);
        try testing.expectEqual(@as(?files.Op, null), k.next(2 * sec, both, none));
        k.heard(&brake(800), 2, 3 * sec);
        try testing.expectEqual(@as(?files.Op, null), k.next(30 * sec, both, none));
        try testing.expect(!k.waiting() and !k.holds(.usb_1, both));
        k.hurry(.usb_1);
        try testing.expectEqual(@as(?files.Op, null), k.next(31 * sec, both, none));
        k.stop();
        try testing.expectEqual(@as(?files.Op, null), k.next(32 * sec, both, none));
    }
    var k: Keeper = .{ .read_only = usb_1_only };
    k.heard(&.{}, 1, 0);
    try noneHaveFiles(&k, 1 * sec, both);
    k.heard(&brake(800), 2, 3 * sec);
    try testing.expect(!k.holds(.usb_1, both) and k.holds(.usb_2, both));
    try testing.expectEqual(Saving.read_only, k.saving(.usb_1));
    try testing.expectEqual(Saving.yes, k.saving(.usb_2));
    const op = k.next(10 * sec, both, none).?;
    try testing.expectEqual(io.volumeOf(.usb_2), op.open.volume);
    // pulled, and one that takes writes put in: it is written
    var next: Keeper = .{ .read_only = usb_1_only };
    next.heard(&.{}, 1, 0);
    next.heard(&brake(800), 2, 3 * sec);
    try noneHaveFiles(&next, 4 * sec, usb_1_only);
    try testing.expectEqual(@as(?files.Op, null), next.next(20 * sec, none, none));
    try noneHaveFiles(&next, 21 * sec, usb_1_only);
    try testing.expect(next.next(21 * sec, usb_1_only, none) != null);
}

/// A drive a save was pulled on: its copy, whole, says `says`.
fn cutSave(op: files.Op) files.Done {
    return switch (op) {
        .open => |o| if (std.mem.eql(u8, o.path, file_name)) noFile(op) else .{ .opened = .{ .file = a_file, .bytes = says.len, .version = 0 } },
        else => hasFile(op),
    };
}

test "a save a pull cut, read from its copy, is finished at once with the bytes read, no hand having changed anything; not while its drive is read for a load, and once" {
    var k: Keeper = .{};
    k.heard(&.{}, 1, 0);
    says = "deck2.vinyl.brake_ms = 700\n";
    const op = k.next(1 * sec, usb_1_only, none).?;
    const read = try through(&k, op, 1 * sec, usb_1_only, &cutSave);
    try testing.expectEqual(brake(700), read.read.preferences);
    try testing.expectEqual(@as(?files.Op, null), k.next(2 * sec, usb_1_only, .{ true, false }));
    try testing.expect(k.waiting());
    // an eject does not wait for it, nor begins it
    try testing.expect(!k.holds(.usb_1, usb_1_only));
    var ejected = k;
    ejected.hurry(.usb_1);
    try testing.expectEqual(@as(?files.Op, null), ejected.next(3 * sec, usb_1_only, none));
    try testing.expect(!ejected.waiting());
    const write = k.next(3 * sec, usb_1_only, none).?;
    try testing.expectEqualStrings(says, k.job.?.work.writing.machine.bytes);
    try testing.expectEqual(Ended{ .kept = .{ .socket = .usb_1, .bytes = 27 } }, try through(&k, write, 3 * sec, usb_1_only, &cutSave));
    try testing.expectEqual(@as(?files.Op, null), k.next(60 * sec, usb_1_only, none));
    try testing.expect(!k.waiting() and !k.holds(.usb_1, usb_1_only));

    // a drive that takes no write is asked once
    var f: Keeper = .{};
    f.heard(&.{}, 1, 0);
    _ = try through(&f, f.next(1 * sec, usb_1_only, none).?, 1 * sec, usb_1_only, &cutSave);
    try testing.expect(try through(&f, f.next(2 * sec, usb_1_only, none).?, 2 * sec, usb_1_only, &readOnly) == .failed);
    try testing.expectEqual(@as(?files.Op, null), f.next(60 * sec, usb_1_only, none));
    // its copy holds the settings whole: not said to have failed until a hand changes one
    try testing.expectEqual(Saving.yes, f.saving(.usb_1));
    f.heard(&brake(800), 2, 61 * sec);
    try testing.expectEqual(Saving.failed, f.saving(.usb_1));
    // pulled before it was finished: what is in the buffer is no other drive's
    var g: Keeper = .{};
    g.heard(&.{}, 1, 0);
    _ = try through(&g, g.next(1 * sec, usb_1_only, none).?, 1 * sec, usb_1_only, &cutSave);
    try testing.expectEqual(@as(?files.Op, null), g.next(2 * sec, none, none));
    try testing.expect(g.next(3 * sec, usb_2_only, none) != null);
    try testing.expect(g.job.?.work == .reading);
}

fn readOnly(op: files.Op) files.Done {
    return switch (op) {
        .remove, .write, .sync => .{ .failed = .read_only },
        else => cutSave(op),
    };
}

test "at the stop what is owed is written at once, neither its wait nor a load waited for, and no drive is looked at; with nothing owed nothing is asked" {
    var k: Keeper = .{};
    k.heard(&.{}, 1, 0);
    k.stop();
    try testing.expectEqual(@as(?files.Op, null), k.next(1 * sec, usb_1_only, none));

    var owing: Keeper = .{};
    owing.heard(&.{}, 1, 0);
    try noneHaveFiles(&owing, 1 * sec, usb_1_only);
    owing.heard(&brake(700), 2, 10 * sec);
    try testing.expectEqual(@as(?files.Op, null), owing.next(11 * sec, usb_1_only, .{ true, false }));
    owing.stop();
    const op = owing.next(11 * sec, usb_1_only, .{ true, false }).?;
    try testing.expectEqual(Ended{ .kept = .{ .socket = .usb_1, .bytes = 27 } }, try through(&owing, op, 11 * sec, usb_1_only, &noFile));
    try testing.expect(owing.job == null);
}

test "changes made while a save is under way are one more save, of the last, the wait after it; a changed drive is written once at a time" {
    var k: Keeper = .{};
    k.heard(&.{}, 1, 0);
    try noneHaveFiles(&k, 0, usb_1_only);
    k.heard(&brake(100), 2, 10 * sec);
    var op = k.next(15 * sec, usb_1_only, none).?;
    var generation: u32 = 3;
    var now: u64 = 15 * sec;
    // a change at every op of a save slower than the wait
    const kept = while (true) {
        k.asked();
        now += 6 * sec;
        k.heard(&brake(@intCast(100 + generation)), generation, now);
        generation += 1;
        try testing.expectEqual(@as(?files.Op, null), k.next(now, usb_1_only, none));
        if (k.done(noFile(op))) |ended| break ended;
        op = k.next(now, usb_1_only, none).?;
    };
    try testing.expectEqual(Ended{ .kept = .{ .socket = .usb_1, .bytes = 27 } }, kept);
    try testing.expectEqual(@as(?files.Op, null), k.next(now + 5 * sec - 1, usb_1_only, none));
    now += 5 * sec;
    _ = try through(&k, k.next(now, usb_1_only, none).?, now, usb_1_only, &noFile);
    try testing.expectEqual(brake(@intCast(100 + generation - 1)), k.on_drive.?);
    try testing.expectEqual(@as(?files.Op, null), k.next(now + 60 * sec, usb_1_only, none));
}

test "an eject hurries what is owed: written at once, not after the wait; the drive it goes to is held until it is written, another is not" {
    var k: Keeper = .{};
    k.heard(&.{}, 1, 0);
    try noneHaveFiles(&k, 1 * sec, both);
    try testing.expect(!k.holds(.usb_1, both));
    k.heard(&brake(700), 2, 10 * sec);
    // owed, and in its wait: USB 1, the first present, is the drive it goes to
    try testing.expect(k.holds(.usb_1, both));
    try testing.expect(!k.holds(.usb_2, both));
    try testing.expectEqual(@as(?files.Op, null), k.next(11 * sec, both, none));
    // the other's eject hurries nothing of this one's; its own waits for no load either
    try testing.expect(!k.pressed());
    k.hurry(.usb_2);
    try testing.expect(k.pressed());
    try testing.expectEqual(@as(?files.Op, null), k.next(11 * sec, both, none));
    k.hurry(.usb_1);
    const op = k.next(11 * sec, both, .{ true, false }).?;
    try testing.expect(k.holds(.usb_1, both));
    try testing.expectEqual(Ended{ .kept = .{ .socket = .usb_1, .bytes = 27 } }, try through(&k, op, 11 * sec, both, &noFile));
    // written: nothing is owed
    try testing.expect(!k.holds(.usb_1, both));
}

test "an eject with nothing owed hurries no later save: the next drive's change waits" {
    var k: Keeper = .{};
    k.heard(&.{}, 1, 0);
    try noneHaveFiles(&k, 1 * sec, usb_1_only);
    k.hurry(.usb_1);
    try testing.expectEqual(@as(?files.Op, null), k.next(2 * sec, usb_1_only, none));
    try testing.expectEqual(@as(?files.Op, null), k.next(3 * sec, none, none));
    try testing.expect(!k.pressed());
    try noneHaveFiles(&k, 4 * sec, usb_1_only);
    k.heard(&brake(700), 2, 5 * sec);
    try testing.expectEqual(@as(?files.Op, null), k.next(6 * sec, usb_1_only, none));
    try testing.expect(k.waiting());
}

test "a drive's file is read at the start for the controller, and its drive kept on; nothing is written back until a hand changes something" {
    var k: Keeper = .{};
    k.heard(&.{}, 1, 0);
    says = "# the DJ's\ndeck2.vinyl.brake_ms = 700\nvinyl.locked = on\n";
    const op = k.next(1 * sec, both, none).?;
    try testing.expectEqualStrings("deck.conf.ready", op.open.path);
    var want: Preferences = .{};
    want.deck[1].times.brake_ms = 700;
    want.deck[0].locked = true;
    want.deck[1].locked = true;
    try testing.expectEqual(Ended{ .read = .{ .socket = .usb_1, .preferences = want, .lines = 2 } }, try through(&k, op, 1 * sec, both, &hasFile));
    // USB 2 is not looked at, and nothing is written
    try testing.expectEqual(@as(?files.Op, null), k.next(60 * sec, both, none));
    // a change: the whole held value written to the drive kept on
    var changed = want;
    changed.deck[0].times.start_ms = 300;
    k.heard(&changed, 2, 61 * sec);
    const write = k.next(66 * sec, both, none).?;
    try testing.expectEqual(io.volumeOf(.usb_1), write.open.volume);
    try testing.expectEqualStrings("# the DJ's\ndeck2.vinyl.brake_ms = 700\nvinyl.locked = on\ndeck1.vinyl.start_ms = 300\n", k.job.?.work.writing.machine.bytes);
}

test "the first drive with a file is the one kept on: USB 1 without one, USB 2 with one; a hand's change before the file was read is written over it at once" {
    var k: Keeper = .{};
    k.heard(&.{}, 1, 0);
    k.heard(&brake(1200), 2, 1 * sec);
    // USB 1 has none
    const first = k.next(10 * sec, both, none).?;
    try testing.expectEqual(Ended{ .absent = .usb_1 }, try through(&k, first, 10 * sec, both, &noFile));
    // USB 2 has one
    says = "deck1.vinyl.start_ms = 50\n";
    const second = k.next(10 * sec, both, none).?;
    try testing.expectEqual(io.volumeOf(.usb_2), second.open.volume);
    const ended = try through(&k, second, 10 * sec, both, &hasFile);
    try testing.expectEqual(@as(u32, 50), ended.read.preferences.deck[0].times.start_ms);
    // the change stands: the held value written to USB 2 at once, the wait long out
    const write = k.next(10 * sec, both, none).?;
    try testing.expectEqual(io.volumeOf(.usb_2), write.open.volume);
    try testing.expectEqualStrings("deck2.vinyl.brake_ms = 1200\n", k.job.?.work.writing.machine.bytes);
}

test "a wrong line costs only itself: it is said, the rest is applied, and nothing is written until a change, which keeps the person's text and makes the wrong line a comment" {
    var k: Keeper = .{};
    k.heard(&.{}, 1, 0);
    says = "# the DJ's\nvinyl.brake_ms = 700 # slow\nvinyl.start_ms = fast\nvinyl.locked = on";
    const op = k.next(1 * sec, usb_1_only, none).?;
    const read = (try through(&k, op, 1 * sec, usb_1_only, &hasFile)).read;
    try testing.expectEqual(@as(usize, 2), read.lines);
    try testing.expectEqualSlices(core.config_file.Wrong, &.{.{ .line = 3, .why = .wrong_value }}, read.wrong.named());
    try testing.expectEqual(@as(u16, 700), read.preferences.deck[0].times.brake_ms);
    try testing.expect(read.preferences.deck[1].locked);
    try testing.expectEqual(@as(?files.Op, null), k.next(60 * sec, usb_1_only, none));
    // three changes, the first not saved and the others saved: each is made in the file as it was read
    var held = read.preferences;
    for ([_]struct { u16, []const u8 }{ .{ 200, "jog.display = info\n" }, .{ 300, "" }, .{ 400, "" } }, 2..) |change, generation| {
        const at = 60 * sec * @as(u64, generation);
        held.deck[1].times.start_ms = change[0];
        held.jog_display = if (change[1].len > 0) .info else .simple;
        k.heard(&held, @intCast(generation), at);
        const write = k.next(at + 5 * sec, usb_1_only, none).?;
        var text: [256]u8 = undefined;
        const want = try std.fmt.bufPrint(&text, "# the DJ's\nvinyl.brake_ms = 700 # slow\n# vinyl.start_ms = fast\nvinyl.locked = on\ndeck2.vinyl.start_ms = {d}\n{s}", change);
        try testing.expectEqualStrings(want, k.job.?.work.writing.machine.bytes);
        // the text is kept for the next, whatever became of this save
        const went = try through(&k, write, at + 5 * sec, usb_1_only, if (generation == 2) &full else &noFile);
        try testing.expect(if (generation == 2) went == .failed else went == .kept);
    }
    // the drive gone, its text is no other drive's
    try noneHaveFiles(&k, 300 * sec, usb_2_only);
    try testing.expectEqualStrings("vinyl.brake_ms = 700\ndeck2.vinyl.start_ms = 400\nvinyl.locked = on\n", k.job.?.work.writing.machine.bytes);
}

test "more wrong lines than are named are counted" {
    var k: Keeper = .{};
    k.heard(&.{}, 1, 0);
    const lines = config.preferences.wrong_named + 4;
    says = comptime repeated: {
        var text: []const u8 = "vinyl.brake_ms = 700\n";
        for (0..lines) |_| text = text ++ "no setting\n";
        break :repeated text;
    };
    const op = k.next(1 * sec, usb_1_only, none).?;
    const read = (try through(&k, op, 1 * sec, usb_1_only, &hasFile)).read;
    try testing.expectEqual(@as(usize, lines), read.wrong.count);
    try testing.expectEqual(@as(usize, config.preferences.wrong_named), read.wrong.named().len);
    for (read.wrong.named(), 2..) |wrong, line| try testing.expectEqual(line, wrong.line);
}

test "a file that cannot be read is not tried again while its drive is in" {
    var u: Keeper = .{};
    u.heard(&.{}, 1, 0);
    const look = u.next(1 * sec, usb_1_only, none).?;
    try testing.expect(try through(&u, look, 1 * sec, usb_1_only, &unreadable) == .unreadable);
    try testing.expectEqual(@as(?files.Op, null), u.next(2 * sec, usb_1_only, none));
    // pulled and plugged again: looked at again
    _ = u.next(3 * sec, none, none);
    try testing.expect(u.next(4 * sec, usb_1_only, none).? == .open);
}

fn unreadable(op: files.Op) files.Done {
    return switch (op) {
        .read => .{ .failed = .failing },
        else => hasFile(op),
    };
}

test "a file longer than core's codec reads is said, not applied, and written over at a change: its drive is the one kept on, before one with no file" {
    var k: Keeper = .{};
    k.heard(&.{}, 1, 0);
    const long: [core.config_file.max_bytes + 1]u8 = @splat('#');
    says = &long;
    try testing.expectEqual(Ended{ .absent = .usb_1 }, try through(&k, k.next(1 * sec, both, none).?, 1 * sec, both, &noFile));
    try testing.expectEqual(Ended{ .too_long = .usb_2 }, try through(&k, k.next(1 * sec, both, none).?, 1 * sec, both, &hasFile));
    try testing.expectEqual(@as(?files.Op, null), k.next(60 * sec, both, none));
    k.heard(&brake(10), 2, 61 * sec);
    _ = k.next(66 * sec, both, none).?;
    try testing.expectEqual(Socket.usb_2, k.job.?.socket);
    try testing.expectEqualStrings("deck2.vinyl.brake_ms = 10\n", k.job.?.work.writing.machine.bytes);
}
