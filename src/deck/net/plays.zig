//! Plays to report: a play of a file read from another device is counted by the device
//! that holds the file, so the deck tells it (docs/components/deck/spec/net.md, "A play
//! reported to the device that holds the file"). The plays not yet answered, and the ask of
//! one: the holder's `ctl` opened for writing, the line written in one message, the file
//! closed. The line is zlktr-core's (`core.ctl`, its docs/spec/ctl.md).
//!
//! Pure: the disk thread gives it the time, the peer present and each op's result, and asks
//! the ops it gives of its files. In memory only: a restart of the program loses what was
//! not answered.
const std = @import("std");
const core = @import("zlktr_core");
const config = @import("config");
const files = @import("../files/root.zig");

const Uid = core.ids.Uid;

/// The longest path under a library's `audio/` a play names: a file's longest path.
pub const path_most = config.browser.path_bytes;

/// The longest line: `played`, two uids, `file`, a version and the path, with its newline.
pub const line_most = "played ".len + Uid.text_bytes + 1 + Uid.text_bytes + " file ".len + 10 + 1 + path_most + 1;

/// A play that counted, of a file read from `holder`.
pub const Play = struct {
    /// The device the file was read from: the play is asked of it and of no other.
    holder: Uid,
    /// The library the file is in, as its directory names it.
    library: [Uid.text_bytes]u8,
    /// The play's own uid: asked again, the holder counts it once.
    uid: u64,
    /// The file's version as its open gave it.
    version: u32,
    path: [path_most]u8 = undefined,
    path_len: u16 = 0,

    /// A play of the file at `path` under the library's `audio/`; null for a path longer
    /// than one kept.
    pub fn of(holder: Uid, library: *const [Uid.text_bytes]u8, uid: u64, version: u32, path: []const u8) ?Play {
        if (path.len > path_most) return null;
        var play: Play = .{ .holder = holder, .library = library.*, .uid = uid, .version = version, .path_len = @intCast(path.len) };
        @memcpy(play.path[0..path.len], path);
        return play;
    }

    pub fn pathText(self: *const Play) []const u8 {
        return self.path[0..self.path_len];
    }

    /// The line the holder's `ctl` is written, into `out`: zlktr-core's writer makes it
    /// (`core.ctl.writePlayed`), so it is one its reader takes. Null for a play that has no
    /// such line: a library's name that is no uid, a path the grammar refuses.
    pub fn line(self: *const Play, out: *[line_most]u8) ?[]const u8 {
        const library = Uid.parse(&self.library) orelse return null;
        // `line_most` holds the longest, so the writer's only refusal is the grammar's
        return core.ctl.writePlayed(out, .{ .library = library, .play = .from(self.uid), .what = .{ .file = .{ .version = self.version, .path = self.pathText() } } }) catch null;
    }
};

/// What became of an ask, for the thread's log.
pub const Outcome = union(enum) {
    /// Nothing to say yet: the ask goes on.
    none,
    /// The holder took the line: the play is counted there and forgotten here.
    counted,
    /// The holder would not, and asking again changes nothing: forgotten.
    forgotten: files.Fault,
    /// Not now: kept, and asked again.
    again: files.Fault,
};

pub fn Plays(comptime most: u8) type {
    if (most == 0) @compileError("at least one play is kept");
    return struct {
        const Self = @This();

        /// The plays not yet answered, oldest first.
        list: [most]Play = undefined,
        count: u8 = 0,
        /// Plays that gave way to newer ones in a full list.
        dropped: u32 = 0,
        /// The device reached now, if one is.
        holder: ?Uid = null,
        /// The ask in hand.
        stage: enum { idle, open, write, close } = .idle,
        flying: bool = false,
        /// The play being asked, by its uid: it may have given way meanwhile.
        asking: u64 = 0,
        file: ?files.File = null,
        /// What the write came to, said once the file is closed.
        wrote: Outcome = .none,
        /// No ask begins before this: the wait after a holder said not now.
        after_ns: u64 = 0,
        /// The line being written: the write borrows it until its result.
        text: [line_most]u8 = undefined,
        text_len: usize = 0,

        /// A play that counted. A line zlktr-core's grammar would refuse is never sent, so
        /// such a play is not kept: false. With every place held the oldest gives way.
        pub fn add(self: *Self, play: *const Play) bool {
            var out: [line_most]u8 = undefined;
            _ = play.line(&out) orelse return false;
            if (self.count == most) {
                std.mem.copyForwards(Play, self.list[0 .. most - 1], self.list[1..most]);
                self.count -= 1;
                self.dropped += 1;
            }
            self.list[self.count] = play.*;
            self.count += 1;
            return true;
        }

        /// The device reached now, or none. An ask in hand is ended by its ops' own
        /// results, which a session's end fails.
        pub fn reached(self: *Self, holder: ?Uid) void {
            self.holder = holder;
        }

        /// Whether a turn may bring an op: an ask is in hand, or a play of the device
        /// reached waits. The wait after "not now" is `due`'s.
        pub fn waiting(self: *const Self) bool {
            if (self.stage != .idle) return !self.flying;
            return self.first() != null;
        }

        /// When the next ask may begin, while one waits on the wait after "not now"; null
        /// when nothing waits on time.
        pub fn due(self: *const Self) ?u64 {
            if (self.stage != .idle or self.first() == null) return null;
            return self.after_ns;
        }

        /// The op to ask next of `volume`, the holder's files, if one is: the caller says
        /// `asked` when it is in flight, and asks again when there was no room.
        pub fn next(self: *Self, volume: files.Volume, now_ns: u64) ?files.Op {
            if (self.flying) return null;
            if (self.stage == .idle) {
                if (now_ns < self.after_ns) return null;
                const i = self.first() orelse return null;
                const play = &self.list[i];
                self.asking = play.uid;
                self.text_len = play.line(&self.text).?.len; // `add` kept none without a line
                self.wrote = .none;
                self.file = null;
                self.stage = .open;
            }
            return switch (self.stage) {
                .idle => unreachable,
                .open => .{ .open = .{ .volume = volume, .path = "ctl", .access = .write } },
                .write => .{ .write = .{ .file = self.file.?, .offset = 0, .bytes = self.text[0..self.text_len] } },
                .close => .{ .close = self.file.? },
            };
        }

        pub fn asked(self: *Self) void {
            self.flying = true;
        }

        /// The result of the op last given, at `now_ns`: what became of the ask, once it
        /// is over.
        pub fn done(self: *Self, result: files.Done, now_ns: u64) Outcome {
            self.flying = false;
            switch (self.stage) {
                .idle => return .none,
                .open => {
                    if (result == .opened) {
                        self.file = result.opened.file;
                        self.stage = .write;
                        return .none;
                    }
                    return self.end(judged(if (result == .failed) result.failed else .failing), now_ns);
                },
                .write => {
                    self.wrote = if (result == .wrote) .counted else judged(if (result == .failed) result.failed else .failing);
                    self.stage = .close;
                    return .none;
                },
                // however the close went, the write said what the holder did
                .close => return self.end(self.wrote, now_ns),
            }
        }

        fn end(self: *Self, outcome: Outcome, now_ns: u64) Outcome {
            self.stage = .idle;
            self.file = null;
            switch (outcome) {
                .none => unreachable,
                .counted, .forgotten => self.forget(self.asking),
                .again => |why| if (why != .gone) {
                    self.after_ns = now_ns + config.net.reconnect_ms * std.time.ns_per_ms;
                },
            }
            return outcome;
        }

        /// What a fault means for a play. The holder saying no (it keeps no plays, it has
        /// no such library or file, it takes no writes, it has no `ctl`) is not changed by
        /// asking again. Not now, the session gone, an op late or failing: asked again.
        fn judged(why: files.Fault) Outcome {
            return switch (why) {
                .gone, .late, .failing => .{ .again = why },
                .not_found, .not_a_file, .no_space, .read_only, .refused => .{ .forgotten = why },
            };
        }

        /// The oldest play of the device reached.
        fn first(self: *const Self) ?usize {
            const holder = self.holder orelse return null;
            for (self.list[0..self.count], 0..) |*play, i| if (play.holder == holder) return i;
            return null;
        }

        fn forget(self: *Self, uid: u64) void {
            for (self.list[0..self.count], 0..) |*play, i| if (play.uid == uid) {
                std.mem.copyForwards(Play, self.list[i .. self.count - 1], self.list[i + 1 .. self.count]);
                self.count -= 1;
                return;
            };
        }
    };
}

const testing = std.testing;
const sec = std.time.ns_per_s;
const P = Plays(3);
const desktop: Uid = .from(0x0FED_CBA9_8765_4321);
const other: Uid = .from(0x1111_2222_3333_4444);
const lib_name = "aaaabbbbccccdddd";
const peer_files: files.Volume = .of(3);
const ctl_file: files.File = .{ .slot = 2, .generation = 7 };
const retry_ns = config.net.reconnect_ms * std.time.ns_per_ms;

fn heard(holder: Uid, uid: u64, path: []const u8) Play {
    return Play.of(holder, lib_name, uid, 7, path).?;
}

/// One whole ask, the holder answering the write with `write`: what became of it.
fn ask(p: *P, now_ns: u64, write: files.Done) !Outcome {
    try testing.expectEqualStrings("ctl", p.next(peer_files, now_ns).?.open.path);
    p.asked();
    try testing.expectEqual(Outcome.none, p.done(.{ .opened = .{ .file = ctl_file, .bytes = 0, .version = 0 } }, now_ns));
    try testing.expectEqual(ctl_file, p.next(peer_files, now_ns).?.write.file);
    p.asked();
    try testing.expectEqual(Outcome.none, p.done(write, now_ns));
    try testing.expectEqual(ctl_file, p.next(peer_files, now_ns).?.close);
    p.asked();
    return p.done(.ok, now_ns);
}

test "a play's line is the one zlktr-core's grammar reads back: the library, the play, the file's version and its path" {
    var out: [line_most]u8 = undefined;
    const made = heard(desktop, 0x0123_4567_89AB_CDEF, "House/a tone.wav");
    const text = made.line(&out).?;
    try testing.expectEqualStrings("played aaaabbbbccccdddd 0123456789abcdef file 7 House/a tone.wav\n", text);
    const read = try core.ctl.parsePlayed(text);
    try testing.expectEqual(Uid.from(0xaaaa_bbbb_cccc_dddd), read.library);
    try testing.expectEqual(Uid.from(0x0123_4567_89AB_CDEF), read.play);
    try testing.expectEqual(@as(u32, 7), read.what.file.version);
    try testing.expectEqualStrings("House/a tone.wav", read.what.file.path);
    // the longest path fits the line: names of four bytes, since one name is at most 765
    var long: [path_most]u8 = undefined;
    for (&long, 0..) |*c, i| c.* = if (i % 5 == 4 and i != long.len - 1) '/' else 'a';
    try testing.expectEqual(line_most - (10 - 1), heard(desktop, 1, &long).line(&out).?.len);
    // a library's directory named in upper case is the same library: written as Core writes a uid
    var upper = made;
    upper.library = "AAAABBBBCCCCDDDD".*;
    try testing.expectEqualStrings("played aaaabbbbccccdddd 0123456789abcdef file 7 House/a tone.wav\n", upper.line(&out).?);
}

test "a play is asked of its holder when that device is reached: ctl opened for writing, the line written whole at offset 0, the file closed; counted, it is forgotten" {
    var p: P = .{};
    try testing.expect(p.add(&heard(desktop, 0xA, "a.wav")));
    // nobody reached, or another device: nothing is asked
    try testing.expect(!p.waiting());
    try testing.expectEqual(@as(?files.Op, null), p.next(peer_files, 0));
    p.reached(other);
    try testing.expectEqual(@as(?files.Op, null), p.next(peer_files, 0));
    p.reached(desktop);
    try testing.expect(p.waiting());
    const open = p.next(peer_files, 0).?.open;
    try testing.expectEqual(peer_files, open.volume);
    try testing.expectEqualStrings("ctl", open.path);
    try testing.expectEqual(files.op.Access.write, open.access);
    // no room for the op: the same one is given again
    try testing.expectEqualStrings("ctl", p.next(peer_files, 0).?.open.path);
    p.asked();
    try testing.expectEqual(@as(?files.Op, null), p.next(peer_files, 0));
    try testing.expect(!p.waiting());
    _ = p.done(.{ .opened = .{ .file = ctl_file, .bytes = 0, .version = 0 } }, 0);
    const write = p.next(peer_files, 0).?.write;
    try testing.expectEqual(@as(u64, 0), write.offset);
    try testing.expectEqualStrings("played aaaabbbbccccdddd 000000000000000a file 7 a.wav\n", write.bytes);
    p.asked();
    _ = p.done(.wrote, 0);
    p.asked();
    try testing.expectEqual(Outcome.counted, p.done(.ok, 0));
    try testing.expectEqual(@as(u8, 0), p.count);
    try testing.expect(!p.waiting());
}

test "plays are asked one at a time, the oldest of the device reached first; another device's wait for it" {
    var p: P = .{};
    try testing.expect(p.add(&heard(other, 1, "x.wav")));
    try testing.expect(p.add(&heard(desktop, 2, "a.wav")));
    try testing.expect(p.add(&heard(desktop, 3, "b.wav")));
    p.reached(desktop);
    try testing.expectEqual(Outcome.counted, try ask(&p, 0, .wrote));
    try testing.expectEqual(@as(u64, 3), blk: {
        _ = p.next(peer_files, 0);
        break :blk p.asking;
    });
    p.asked();
    _ = p.done(.{ .failed = .gone }, 0);
    // the other device's play is still kept, and asked when that device is reached
    p.reached(other);
    try testing.expectEqual(Outcome.counted, try ask(&p, 0, .wrote));
    try testing.expectEqual(@as(u8, 1), p.count);
    try testing.expectEqual(@as(u64, 3), p.list[0].uid);
}

test "a holder that says no is not asked again; one that says not now is, after the wait, with the same play" {
    var p: P = .{};
    p.reached(desktop);
    for ([_]files.Fault{ .refused, .read_only, .not_found, .no_space }) |no| {
        try testing.expect(p.add(&heard(desktop, 5, "a.wav")));
        try testing.expectEqual(Outcome{ .forgotten = no }, try ask(&p, 0, .{ .failed = no }));
        try testing.expectEqual(@as(u8, 0), p.count);
    }
    try testing.expect(p.add(&heard(desktop, 6, "a.wav")));
    try testing.expectEqual(Outcome{ .again = .failing }, try ask(&p, 10 * sec, .{ .failed = .failing }));
    try testing.expectEqual(@as(u8, 1), p.count);
    try testing.expectEqual(@as(?files.Op, null), p.next(peer_files, 10 * sec + retry_ns - 1));
    try testing.expectEqual(@as(?u64, 10 * sec + retry_ns), p.due());
    try testing.expectEqual(Outcome.counted, try ask(&p, 10 * sec + retry_ns, .wrote));
    try testing.expectEqual(@as(u64, 6), p.asking);
    // a holder with no ctl at all: its open is refused, and that is a no
    try testing.expect(p.add(&heard(desktop, 7, "a.wav")));
    _ = p.next(peer_files, 60 * sec);
    p.asked();
    try testing.expectEqual(Outcome{ .forgotten = .not_found }, p.done(.{ .failed = .not_found }, 60 * sec));
    try testing.expectEqual(@as(u8, 0), p.count);
}

test "a session that ends before the answer keeps the play: asked again of the same device with the same uid, with no wait" {
    var p: P = .{};
    p.reached(desktop);
    try testing.expect(p.add(&heard(desktop, 9, "a.wav")));
    // the session ends with the write in flight: the write fails, and so does the close
    _ = p.next(peer_files, 0);
    p.asked();
    _ = p.done(.{ .opened = .{ .file = ctl_file, .bytes = 0, .version = 0 } }, 0);
    _ = p.next(peer_files, 0);
    p.asked();
    try testing.expectEqual(Outcome.none, p.done(.{ .failed = .gone }, 0));
    try testing.expectEqual(ctl_file, p.next(peer_files, 0).?.close);
    p.asked();
    try testing.expectEqual(Outcome{ .again = .gone }, p.done(.{ .failed = .gone }, 0));
    p.reached(null);
    try testing.expectEqual(@as(?files.Op, null), p.next(peer_files, 1));
    p.reached(desktop);
    try testing.expectEqual(Outcome.counted, try ask(&p, 1, .wrote));
    try testing.expectEqual(@as(u64, 9), p.asking);
    // an op late is asked again after the wait
    try testing.expect(p.add(&heard(desktop, 10, "a.wav")));
    try testing.expectEqual(Outcome{ .again = .late }, try ask(&p, 2 * sec, .{ .failed = .late }));
    try testing.expectEqual(@as(?u64, 2 * sec + retry_ns), p.due());
}

test "a full list gives up its oldest play and counts it; a play given up while it was asked is not missed; a line the grammar refuses is not kept" {
    var p: P = .{};
    p.reached(desktop);
    for (1..4) |i| try testing.expect(p.add(&heard(desktop, i, "a.wav")));
    // the oldest is being asked when a fourth arrives
    _ = p.next(peer_files, 0);
    p.asked();
    try testing.expect(p.add(&heard(desktop, 4, "a.wav")));
    try testing.expectEqual(@as(u32, 1), p.dropped);
    try testing.expectEqual(@as(u64, 2), p.list[0].uid);
    _ = p.done(.{ .opened = .{ .file = ctl_file, .bytes = 0, .version = 0 } }, 0);
    _ = p.next(peer_files, 0);
    p.asked();
    _ = p.done(.wrote, 0);
    _ = p.next(peer_files, 0);
    p.asked();
    try testing.expectEqual(Outcome.counted, p.done(.ok, 0));
    try testing.expectEqual(@as(u8, 3), p.count);
    // a hidden file's name, and a library's name that is no uid, make no line
    try testing.expect(!p.add(&heard(desktop, 5, ".hidden.wav")));
    var odd = heard(desktop, 6, "a.wav");
    odd.library = "not sixteen hex!".*;
    try testing.expect(!p.add(&odd));
    // nor does a name longer than a drive holds, which Core's writer refuses
    const name: [files.op.name_bytes + 1]u8 = @splat('n');
    try testing.expect(!p.add(&heard(desktop, 7, &name)));
    try testing.expect(p.add(&heard(desktop, 7, name[0..files.op.name_bytes])));
    try testing.expectEqual(@as(u8, 3), p.count);
}
