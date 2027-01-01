//! A load's reads of its file, several in flight at once: what has arrived of it, which
//! bytes are asked, and what is asked next. Places are asked one after another; their
//! results come in any order, and what has arrived ends at the first place not yet whole. No
//! I/O: the loader asks what `next` says and tells what came of it (spec/files.md, "Several
//! reads in flight from a peer").
const std = @import("std");
const config = @import("config");

const Reads = @This();

/// The most a load has in flight, a peer's.
pub const most = config.load.peer_reads;
const tries = config.load.read_tries;

/// The file's bytes up to here have arrived, without a gap.
arrived: u64 = 0,
/// The file's bytes up to here have been asked. Never goes back.
asked: u64 = 0,
/// Where the file ends: its length as it was opened, or where a read came short.
end: u64 = 0,
/// Nothing more is asked, whatever has arrived.
stopped: bool = false,
place: [most]?Place = @splat(null),

/// A stretch of the file asked, from when it is asked until what has arrived takes it in.
const Place = struct {
    at: u64,
    len: u32,
    state: enum { flying, landed, failed } = .flying,
    /// Reads of it that failed.
    failures: u8 = 0,
};

/// A read to ask: which place it is, where in the file it begins and how much it is.
pub const Ask = struct { place: u8, at: u64, len: u32 };

/// The reads of a file of `end` bytes from its byte `from` on.
pub fn begin(from: u64, end: u64) Reads {
    return .{ .arrived = from, .asked = from, .end = end };
}

/// The next read to ask, of `step` bytes at most, with `free` bytes of the window after the
/// last asked: a place whose read failed again, the first of them first; else the next of the
/// file. Past a place that has failed for the last time nothing is asked; those before it
/// still are, until they are in or lost themselves, so a load never stands with one to ask.
pub fn next(self: *const Reads, step: u32, free: usize) ?Ask {
    if (self.stopped) return null;
    var again: ?Ask = null;
    var open: ?u8 = null;
    var lost_at: ?u64 = null;
    for (self.place, 0..) |maybe, i| {
        const p = maybe orelse {
            if (open == null) open = @intCast(i);
            continue;
        };
        if (p.state != .failed) continue;
        if (p.failures >= tries) {
            lost_at = @min(lost_at orelse p.at, p.at);
        } else if (again == null or p.at < again.?.at) again = .{ .place = @intCast(i), .at = p.at, .len = p.len };
    }
    if (lost_at) |at| return if (again != null and again.?.at < at) again else null;
    if (again) |ask| return ask;
    const len: u32 = @intCast(@min(step, free, self.end -| self.asked));
    return if (len == 0) null else .{ .place = open orelse return null, .at = self.asked, .len = len };
}

/// The read `next` gave is in flight.
pub fn flew(self: *Reads, ask: Ask) void {
    if (self.place[ask.place]) |*p| {
        std.debug.assert(p.state == .failed and p.at == ask.at);
        p.state = .flying;
        return;
    }
    self.place[ask.place] = .{ .at = ask.at, .len = ask.len };
    self.asked = ask.at + ask.len;
}

/// The read at `place` gave `n` bytes: fewer than asked only where the file ends.
pub fn landed(self: *Reads, place: u8, n: u32) void {
    const p = &self.place[place].?;
    std.debug.assert(p.state == .flying and n <= p.len);
    if (n < p.len) self.end = @min(self.end, p.at + n);
    p.state = .landed;
    p.len = n;
    self.settle();
}

/// The read at `place` failed: one of its tries, or none of them when what failed is the
/// session and not the read.
pub fn failed(self: *Reads, place: u8, counts: bool) void {
    const p = &self.place[place].?;
    std.debug.assert(p.state == .flying);
    p.state = .failed;
    p.failures += @intFromBool(counts);
    self.settle();
}

/// What has arrived moved over the first places that are whole, and the places past the
/// file's end let go of.
fn settle(self: *Reads) void {
    var moved = true;
    while (moved) {
        moved = false;
        for (&self.place) |*maybe| {
            const p = maybe.* orelse continue;
            if (p.state == .flying) continue;
            if (p.state == .landed and p.at == self.arrived) {
                self.arrived += p.len;
                moved = true;
            } else if (p.at < self.end) continue;
            maybe.* = null;
        }
    }
}

/// Nothing more is asked: the file's source left, or its load needs no more.
pub fn stop(self: *Reads) void {
    self.stopped = true;
}

/// No more of the file will arrive: all of it has, or nothing more is asked.
pub fn ended(self: *const Reads) bool {
    return self.stopped or self.arrived >= self.end;
}

/// The first bytes missing have failed for the last time: what has arrived is all there is.
pub fn lost(self: *const Reads) bool {
    for (self.place) |maybe| if (maybe) |p| if (p.at == self.arrived and p.state == .failed and p.failures >= tries) return true;
    return false;
}

/// How many are in flight.
pub fn flying(self: *const Reads) u8 {
    var n: u8 = 0;
    for (self.place) |maybe| n += @intFromBool(maybe != null and maybe.?.state == .flying);
    return n;
}

pub fn isFlying(self: *const Reads, place: usize) bool {
    return if (self.place[place]) |p| p.state == .flying else false;
}

/// Nothing past what has arrived is asked, or there: the window may be moved.
pub fn settled(self: *const Reads) bool {
    for (self.place) |maybe| if (maybe != null) return false;
    return true;
}

const testing = std.testing;

/// Ask until there is nothing to ask, and how many were.
fn askAll(reads: *Reads, step: u32, room: usize) u8 {
    var n: u8 = 0;
    while (reads.next(step, room - @as(usize, @intCast(reads.asked - reads.arrived)))) |ask| : (n += 1) reads.flew(ask);
    return n;
}

test "the results of every read in flight, in every order: what has arrived ends at the first not yet whole, and the end is said only once it is reached" {
    comptime std.debug.assert(most == 4);
    for (0..4) |a| for (0..4) |b| for (0..4) |c| for (0..4) |d| {
        const order = [_]u8{ @intCast(a), @intCast(b), @intCast(c), @intCast(d) };
        var seen: u4 = 0;
        for (order) |i| seen |= @as(u4, 1) << @intCast(i);
        if (seen != 0b1111) continue;
        // the last place is the file's last 50 bytes
        var reads: Reads = .begin(1000, 1350);
        try testing.expectEqual(@as(u8, 4), askAll(&reads, 100, 4096));
        var in: [4]bool = @splat(false);
        for (order, 1..) |i, n| {
            try testing.expect(!reads.ended());
            reads.landed(i, if (i == 3) 50 else 100);
            in[i] = true;
            var whole: u64 = 0;
            while (whole < 4 and in[@intCast(whole)]) whole += 1;
            try testing.expectEqual(@min(1000 + whole * 100, 1350), reads.arrived);
            try testing.expectEqual(n == 4, reads.ended());
        }
        try testing.expect(reads.settled() and reads.next(100, 4096) == null);
    };
}

test "a place is asked again as its read fails, before any new one; its tries are its own, and its last is the load's loss once the places before it are in" {
    var reads: Reads = .begin(0, 1000);
    try testing.expectEqual(@as(u8, 4), askAll(&reads, 100, 4096));
    // each fails once: four failures, and none of them a place's last
    for (0..4) |i| reads.failed(@intCast(i), true);
    try testing.expect(!reads.lost() and reads.flying() == 0 and !reads.settled());
    try testing.expectEqual(Ask{ .place = 0, .at = 0, .len = 100 }, reads.next(100, 0).?);
    try testing.expectEqual(@as(u8, 4), askAll(&reads, 100, 4096));
    try testing.expectEqual(@as(u64, 400), reads.asked);
    // the third's tries run out while the two before it are in flight
    reads.failed(2, true);
    reads.flew(reads.next(100, 0).?);
    reads.failed(2, true);
    try testing.expect(reads.next(100, 4096) == null and !reads.lost());
    reads.landed(1, 100);
    try testing.expect(!reads.lost());
    reads.landed(0, 100);
    try testing.expect(reads.lost() and !reads.ended());
    try testing.expectEqual(@as(u64, 200), reads.arrived);
    // one failed by its session's end is no try
    var gone: Reads = .begin(0, 100);
    for (0..2 * tries) |_| {
        gone.flew(gone.next(100, 4096).?);
        gone.failed(0, false);
    }
    try testing.expect(!gone.lost() and gone.next(100, 4096) != null);
}

test "a place that failed for the last time ends what is asked past it, and not the asking again of a place before it" {
    var reads: Reads = .begin(0, 1000);
    try testing.expectEqual(@as(u8, 4), askAll(&reads, 100, 4096));
    for (0..tries) |n| {
        if (n != 0) reads.flew(.{ .place = 1, .at = 100, .len = 100 });
        reads.failed(1, true);
    }
    reads.failed(0, true);
    reads.failed(3, true);
    // the first is asked until it is in or its own tries are out; the last, past the loss, never
    try testing.expect(!reads.lost());
    try testing.expectEqual(Ask{ .place = 0, .at = 0, .len = 100 }, reads.next(100, 4096).?);
    try testing.expectEqual(@as(u8, 1), askAll(&reads, 100, 4096));
    reads.landed(2, 100);
    var out = reads;
    reads.landed(0, 100);
    try testing.expect(reads.lost() and reads.next(100, 4096) == null);
    while (!out.lost()) {
        out.failed(0, true);
        if (out.next(100, 4096)) |ask| out.flew(ask);
    }
    try testing.expectEqual(@as(u64, 0), out.arrived);
}

test "a read that comes short is where the file ends, whatever its length was given as: the places past it are none of it" {
    var reads: Reads = .begin(0, 1000);
    try testing.expectEqual(@as(u8, 4), askAll(&reads, 100, 4096));
    reads.landed(3, 0);
    reads.failed(2, true);
    reads.landed(1, 30);
    try testing.expectEqual(@as(u64, 130), reads.end);
    try testing.expect(!reads.ended() and reads.next(100, 4096) == null);
    reads.landed(0, 100);
    try testing.expect(reads.ended() and reads.settled());
    try testing.expectEqual(@as(u64, 130), reads.arrived);
}

test "no more is asked than the window has room for, nor once it is stopped; what was in flight then still lands" {
    var reads: Reads = .begin(0, 1000);
    try testing.expectEqual(@as(u8, 3), askAll(&reads, 100, 250));
    try testing.expectEqual(@as(u64, 250), reads.asked);
    reads.stop();
    try testing.expect(reads.ended() and reads.flying() == 3);
    reads.landed(0, 100);
    try testing.expectEqual(@as(u64, 100), reads.arrived);
    try testing.expect(reads.next(100, 4096) == null);
}
