//! The audio arena, which is the deck's cache of audio: one pool of pages shared by every
//! lane, and the bookkeeping of which page holds which stretch of which lane's track. No
//! I/O and no allocation: its memory and its tables are handed to it, placed once.
//!
//! Two kinds of thread use it. The disk thread is its one writer and the only caller of
//! everything but a read. A deck thread only reads (`begin`, `contents`, `end`), which
//! never waits: a page that is not there, is being filled, or was given to something else
//! during the copy is said to be so, and the deck plays silence for it.
//!
//! A track's audio is cut into pages. A lane reserves a count of pages when its track is
//! loaded, the whole track's (a track is made whole: the loader's "converted whole"); the
//! reservation fits the arena or the load is refused. The reservations never add up to more
//! than the arena, so a page within a lane's reservation can always be had from the free
//! pages.
//!
//! A PAGE'S LIFE. Every page of the arena is in one of three states, and these are all the
//! ways between them:
//!
//!   free          nobody's, on the free stack, and not readable.
//!                 `take` gives it to a lane for one page of its track.
//!   being filled  a lane's, counted against that lane, and not readable: the lane's table
//!                 does not name it yet. The disk thread holds a ticket for it, writes its
//!                 `bytes`, and `publish`es it or `abandon`s it; several may be being
//!                 filled at once, up to the shape's count. A ticket whose lane has been
//!                 unloaded since is stale: the page is no longer its holder's, its bytes
//!                 are not handed out, and publishing or abandoning it changes nothing.
//!   resident      named by its lane's table and readable, until its lane is unloaded
//!                 (`release`): not readable from that moment, and free.
//!
//! THE READ, and the order that makes it sound: zlktr-core's docs/spec/realtime.md, "A
//! table that names what a generation guards". The writer closes a page, writes it, opens
//! it, then sets the lane's entry; taking it back, it clears the entry first, then closes
//! the page. A reader loads the entry, begins on the page's generation, copies, loads the
//! entry again, and ends on the generation. The generation unchanged says the page did
//! not change under the copy; the entry naming the page at a moment inside that interval
//! says the contents are this lane's page of its track. Neither check carries the other,
//! and the second look at the entry must come before the end, not after: a page given to
//! another track and back between an end and a later look would pass both. The fences and
//! the order are core's (`rt.Generation`, `endNamed`); none is written here.
//!
//! What the disk thread's calls cost. Unloading a lane walks that lane's own table between
//! the first and last pages it held and looks at nothing else of the arena: there is no
//! table of pages to scan. `walked` counts the entries looked at.
const std = @import("std");
const rt = @import("zlktr_core").rt;

pub const Shape = struct {
    /// Pages in the arena.
    pages: u32,
    /// Bytes in a page.
    page_bytes: u32,
    lanes: u8,
    /// The longest track, in pages.
    max_track_pages: u32,
    /// The most pages being filled at once.
    filling: u8,
};

/// A page of the arena, by its place in it.
pub const Page = u32;

/// One load of a lane: the lane, and how many times it had been unloaded when the track
/// was loaded. What the disk thread gives a deck with a track, and what the deck reads
/// by: after the lane is unloaded no read by this handle is given anything, whatever the
/// lane holds next. 32 bits. The count wraps after 2^24 unloads of one lane.
pub const Loaded = packed struct(u32) { lane: u8, load: u24 };

/// A page being filled, as the disk thread holds it from `take` to `publish` or `abandon`:
/// which page of the arena, for which page of which lane's track, and which load of that
/// lane. A lane's unloading makes every ticket for it stale.
pub const Ticket = struct { page: Page, lane: u8, track_page: u32, load: u24 };

pub fn Arena(comptime shape: Shape) type {
    return struct {
        const Self = @This();

        pub const pages = shape.pages;
        pub const page_bytes = shape.page_bytes;
        pub const lanes = shape.lanes;
        pub const max_track_pages = shape.max_track_pages;
        /// A lane's even share of the arena: the most one lane's track may reserve.
        pub const share = shape.pages / shape.lanes;
        pub const memory_bytes = @as(usize, shape.pages) * shape.page_bytes;

        comptime {
            std.debug.assert(shape.pages != 0 and shape.lanes != 0 and shape.max_track_pages != 0 and shape.filling != 0);
            // a page's place fits an entry beside its present bit
            std.debug.assert(shape.pages <= std.math.maxInt(u31));
        }

        /// One word of a lane's table: whether a page of the arena holds this page of the
        /// lane's track, and which.
        const Entry = packed struct(u32) {
            present: bool = false,
            page: u31 = 0,

            const none: u32 = @bitCast(Entry{});

            fn of(page: Page) u32 {
                return @bitCast(Entry{ .present = true, .page = @intCast(page) });
            }
        };

        const Lane = struct {
            /// Pages reserved, and how many the lane holds, those being filled counted.
            reserved: u32 = 0,
            held: u32 = 0,
            /// Every page the lane holds is between these, both included; `first > last`
            /// when it has held none since it was last unloaded.
            first: u32 = std.math.maxInt(u32),
            last: u32 = 0,
        };

        /// For each lane, which page of the arena holds each page of its track. Written by
        /// the disk thread, read by both.
        map: [lanes][max_track_pages]std.atomic.Value(u32),
        /// Each page's generation: readable while the page is resident, and moved every
        /// time the page is given new contents.
        generation: [pages]rt.Generation,
        /// How many times each lane has been unloaded: which load of it is the present
        /// one. Written by the disk thread as an unload begins, read by both.
        loads: [lanes]std.atomic.Value(u32),
        // from here on, the disk thread's alone
        lane: [lanes]Lane,
        /// Pages nobody holds, as a stack.
        free: [pages]Page,
        free_len: u32,
        /// The pages being filled.
        fills: [shape.filling]?Ticket,
        /// Tickets given back after their lane was unloaded: fills that came to nothing. It wraps.
        stale: u32,
        /// Entries of lanes' tables looked at while finding a page to give up or unloading
        /// a lane: what those walks cost. It wraps.
        walked: u32,
        /// The pages' memory: `pages` times `page_bytes`, the program's to reserve and lock.
        memory: []u8,

        /// Make the arena in place over `memory`: every page free. The arena is placed
        /// once, where it will live, and not moved or copied afterwards.
        pub fn init(self: *Self, memory: []u8) void {
            std.debug.assert(memory.len == memory_bytes);
            for (&self.map) |*table| @memset(table, .init(Entry.none));
            @memset(&self.generation, .{});
            @memset(&self.loads, .init(0));
            @memset(&self.lane, .{});
            for (&self.free, 0..) |*slot, i| slot.* = @intCast(pages - 1 - i);
            self.free_len = pages;
            self.fills = @splat(null);
            self.stale = 0;
            self.walked = 0;
            self.memory = memory;
        }

        // The disk thread's calls.

        pub const Reserved = enum {
            reserved,
            /// It does not fit beside what the other lanes have reserved.
            out_of_memory,
            /// It is fewer than the pages the lane already holds.
            below_use,
        };

        /// Reserve `count` pages for a lane's track, in place of what it had reserved. Refused, with nothing changed, when the reservations would be more
        /// than the arena or fewer than the lane already uses.
        pub fn reserve(self: *Self, l: u8, count: u32) Reserved {
            std.debug.assert(l < lanes);
            var others: u64 = 0;
            for (&self.lane, 0..) |*other, i| {
                if (i != l) others += other.reserved;
            }
            if (others + count > pages) return .out_of_memory;
            if (count < self.lane[l].held) return .below_use;
            self.lane[l].reserved = count;
            return .reserved;
        }

        pub const Taken = union(enum) {
            /// The lane holds that page of its track already, resident in this page of the
            /// arena: there is nothing to fill.
            held: Page,
            /// A page of the arena is the lane's and is being filled: write its `bytes` and
            /// `publish` it, or `abandon` it.
            fresh: Ticket,
            /// That page of the lane's track is being filled already.
            filling,
            /// Not now: as many pages are being filled as may be. The next `publish` or
            /// `abandon` changes that.
            later,
            /// The lane holds all it reserved.
            over_reservation,
        };

        /// A page for `track_page` of lane `l`'s track, while the lane has reservation
        /// left: at once, or `later`.
        pub fn take(self: *Self, l: u8, track_page: u32) Taken {
            std.debug.assert(l < lanes and track_page < max_track_pages);
            const me = &self.lane[l];
            if (self.lookup(l, track_page)) |page| return .{ .held = page };
            if (self.fillFor(l, track_page) != null) return .filling;
            if (me.held >= me.reserved) return .over_reservation;
            const slot = for (&self.fills) |*fill| {
                if (fill.* == null) break fill;
            } else return .later;
            // The pages held, those being filled among them, are fewer than the
            // reservations, which are no more than the arena: one at least is free.
            const got = self.pop().?;
            me.held += 1;
            // closed before it is written: a page that left a lane is closed already, one
            // never used since the start is closed here
            self.generation[got].close();
            const ticket: Ticket = .{ .page = got, .lane = l, .track_page = track_page, .load = self.loaded(l).load };
            slot.* = ticket;
            return .{ .fresh = ticket };
        }

        /// The memory of a page being filled, to write. Null when the ticket is stale: the
        /// page is not its holder's to write.
        pub fn bytes(self: *Self, ticket: Ticket) ?[]u8 {
            _ = self.fillOf(ticket) orelse return null;
            return self.memory[@as(usize, ticket.page) * page_bytes ..][0..page_bytes];
        }

        pub const Given = enum {
            done,
            /// The ticket's lane was unloaded since: nothing was changed.
            stale,
        };

        /// A page being filled is finished: it is resident, and a deck's read gives its
        /// contents from now.
        pub fn publish(self: *Self, ticket: Ticket) Given {
            const fill = self.fillOf(ticket) orelse return self.wasStale();
            const me = &self.lane[ticket.lane];
            // the page first, its entry after: a reader that finds the entry finds
            // finished contents
            self.generation[ticket.page].open();
            self.map[ticket.lane][ticket.track_page].store(Entry.of(ticket.page), .release);
            me.first = @min(me.first, ticket.track_page);
            me.last = @max(me.last, ticket.track_page);
            fill.* = null;
            return .done;
        }

        /// A page being filled is not going to be: it is free again, and the lane holds
        /// nothing for that page of its track.
        pub fn abandon(self: *Self, ticket: Ticket) Given {
            const fill = self.fillOf(ticket) orelse return self.wasStale();
            self.lane[ticket.lane].held -= 1;
            self.push(ticket.page);
            fill.* = null;
            return .done;
        }

        /// The lane's track is unloaded: every page it held is free, those being filled
        /// for it among them, whose tickets are stale from now; its reservation is gone.
        pub fn release(self: *Self, l: u8) void {
            std.debug.assert(l < lanes);
            const me = &self.lane[l];
            // the load ends before anything of it is taken back: a deck that finds its
            // load still the present one after a read knows nothing was taken back under
            // it; and the next load's tickets and handles are told from this one's
            self.loads[l].store(@as(u24, self.loaded(l).load +% 1), .release);
            if (me.first <= me.last) {
                var track_page = me.first;
                while (true) : (track_page += 1) {
                    self.walked +%= 1;
                    if (self.lookup(l, track_page)) |page| self.takeBack(l, track_page, page);
                    if (track_page == me.last) break;
                }
            }
            for (&self.fills) |*fill| {
                const ticket = fill.* orelse continue;
                if (ticket.lane != l) continue;
                self.push(ticket.page);
                fill.* = null;
            }
            me.* = .{};
        }

        /// A resident page of the lane's track leaves it and is free, as a released lane's
        /// pages do; the lane's load goes on, and the page can be taken again within its
        /// reservation. False, with nothing changed, when the lane does not hold that page
        /// resident. A streamed track's pages the playhead has left (disk/Loader.zig).
        pub fn giveUp(self: *Self, l: u8, track_page: u32) bool {
            const page = self.lookup(l, track_page) orelse return false;
            self.takeBack(l, track_page, page);
            return true;
        }

        /// The present load of a lane: what the disk thread gives a deck with the track it
        /// has loaded there. The disk thread's, and so never called while a `release` of
        /// the lane is under way: a handle taken between the load's end and the pages'
        /// taking back would name the new load while the old track's pages were still to
        /// be read.
        pub fn loaded(self: *const Self, l: u8) Loaded {
            std.debug.assert(l < lanes);
            return .{ .lane = l, .load = @intCast(self.loads[l].load(.acquire)) };
        }

        /// Whether a load is still its lane's present one: false from the moment the lane
        /// begins to be unloaded. A deck's, around its reads.
        pub fn isLoaded(self: *const Self, of: Loaded) bool {
            std.debug.assert(of.lane < lanes);
            return self.loads[of.lane].load(.acquire) == of.load;
        }

        /// The page of the arena that holds a page of a lane's track, when it is resident.
        pub fn lookup(self: *const Self, l: u8, track_page: u32) ?Page {
            std.debug.assert(l < lanes and track_page < max_track_pages);
            const entry: Entry = @bitCast(self.map[l][track_page].load(.acquire));
            return if (entry.present) entry.page else null;
        }

        pub const Held = struct { reserved: u32, held: u32 };

        /// What a lane has reserved and holds, the pages being filled for it counted.
        pub fn held(self: *const Self, l: u8) Held {
            const x = self.lane[l];
            return .{ .reserved = x.reserved, .held = x.held };
        }

        // A deck thread's read of one page: the lane's entry, the page's generation, the
        // copy, the entry again, the generation again. `begin` is the first two, `end` the
        // last two; `beginOn` is the second alone, so that a test can come between any two.

        /// A read of one page, begun.
        pub const Reading = struct { page: Page, at: u32 };

        /// Begin to read a page of a lane's track: null when the lane holds none, or the
        /// page it names is not readable. One attempt.
        pub fn begin(self: *const Self, l: u8, track_page: u32) ?Reading {
            return self.beginOn(self.lookup(l, track_page) orelse return null);
        }

        /// Begin on a page a lane's entry named: null when the page is not readable.
        pub fn beginOn(self: *const Self, page: Page) ?Reading {
            const at = self.generation[page].begin() orelse return null;
            return .{ .page = page, .at = at };
        }

        /// The page a read has begun on. Its bytes may change beneath the reader, so they
        /// are read as volatile: each load is made, once, where it is written. What is
        /// copied is only known to be the page's contents when `end` says so: nothing is
        /// decided from it before.
        pub fn contents(self: *const Self, reading: Reading) []const volatile u8 {
            return self.memory[@as(usize, reading.page) * page_bytes ..][0..page_bytes];
        }

        /// End a read: true when what was copied since `begin` is the finished contents of
        /// that page of the lane's track. False, with the copy not to be used, when the
        /// page was given new contents or to something else meanwhile. The second look at
        /// the lane's entry is taken before the generation's end, as core's `endNamed` has
        /// it: an argument is worked out before the call.
        pub fn end(self: *Self, l: u8, track_page: u32, reading: Reading) bool {
            return self.generation[reading.page].endNamed(reading.at, self.lookup(l, track_page) == reading.page);
        }

        // What follows is private to the disk thread's calls.

        /// The fill a ticket is of, when it is still under way.
        fn fillOf(self: *Self, ticket: Ticket) ?*?Ticket {
            for (&self.fills) |*fill| {
                if (fill.*) |under_way| {
                    if (std.meta.eql(under_way, ticket)) return fill;
                }
            }
            return null;
        }

        /// The fill under way for a page of a lane's track.
        fn fillFor(self: *const Self, l: u8, track_page: u32) ?Ticket {
            for (self.fills) |fill| {
                const ticket = fill orelse continue;
                if (ticket.lane == l and ticket.track_page == track_page) return ticket;
            }
            return null;
        }

        fn wasStale(self: *Self) Given {
            self.stale +%= 1;
            return .stale;
        }

        fn pop(self: *Self) ?Page {
            if (self.free_len == 0) return null;
            self.free_len -= 1;
            return self.free[self.free_len];
        }

        fn push(self: *Self, page: Page) void {
            self.free[self.free_len] = page;
            self.free_len += 1;
        }

        /// A resident page leaves its lane: not readable from now, and free.
        fn takeBack(self: *Self, l: u8, track_page: u32, page: Page) void {
            // the entry first, the page after: a reader that still finds the entry has a
            // page nothing has yet been written to
            self.map[l][track_page].store(Entry.none, .release);
            self.generation[page].close();
            self.lane[l].held -= 1;
            self.push(page);
        }
    };
}

const testing = std.testing;

/// Sixteen pages of 8 bytes for four lanes: a share of four each. A track is at most 64
/// pages, and two pages may be being filled at once.
const Small = Arena(.{ .pages = 16, .page_bytes = 8, .lanes = 4, .max_track_pages = 64, .filling = 2 });

var small_memory: [Small.memory_bytes]u8 = undefined;

fn small(a: *Small) void {
    a.init(&small_memory);
}

/// What the disk thread does for one page of a lane's track: take it, write `value` over
/// it, publish it. The page of the arena it is in.
fn load(a: *Small, l: u8, track_page: u32, value: u8) !Page {
    const ticket = switch (a.take(l, track_page)) {
        .fresh => |ticket| ticket,
        else => |other| {
            std.debug.print("take({d}, {d}) gave {s}\n", .{ l, track_page, @tagName(other) });
            return error.NotFresh;
        },
    };
    @memset(a.bytes(ticket).?, value);
    try testing.expectEqual(Small.Given.done, a.publish(ticket));
    return ticket.page;
}

/// What a deck thread does to read one page of a lane's track whole: the first byte of
/// its contents when the read is good, null when it is a miss.
fn read(a: *Small, l: u8, track_page: u32) ?u8 {
    const reading = a.begin(l, track_page) orelse return null;
    var copy: [Small.page_bytes]u8 = undefined;
    for (&copy, a.contents(reading)) |*c, b| c.* = b;
    if (!a.end(l, track_page, reading)) return null;
    for (copy) |b| std.debug.assert(b == copy[0]);
    return copy[0];
}

fn fillsUnderWay(a: *const Small) u32 {
    var n: u32 = 0;
    for (a.fills) |fill| n += @intFromBool(fill != null);
    return n;
}

/// Every count the arena keeps, held against what its tables say: each lane's pages, no
/// page of the arena held twice, and every page somebody's or free.
fn expectConsistent(a: *const Small) !void {
    var owners: [Small.pages]u8 = @splat(0);
    var in_use: u32 = 0;
    for (0..Small.lanes) |i| {
        const l: u8 = @intCast(i);
        var held: u32 = 0;
        for (0..Small.max_track_pages) |t| {
            const track_page: u32 = @intCast(t);
            const page = a.lookup(l, track_page) orelse continue;
            owners[page] += 1;
            // a resident page is readable
            try testing.expect(a.generation[page].begin() != null);
            held += 1;
            try testing.expect(track_page >= a.lane[l].first and track_page <= a.lane[l].last);
        }
        for (a.fills) |fill| {
            const ticket = fill orelse continue;
            if (ticket.lane != l) continue;
            owners[ticket.page] += 1;
            // a page being filled is not readable, is of this load of its lane, and is
            // not also resident
            try testing.expectEqual(@as(?u32, null), a.generation[ticket.page].begin());
            try testing.expectEqual(a.loaded(l).load, ticket.load);
            try testing.expectEqual(@as(?Page, null), a.lookup(l, ticket.track_page));
            held += 1;
        }
        const have = a.held(l);
        try testing.expectEqual(held, have.held);
        try testing.expect(have.held <= have.reserved);
        in_use += held;
    }
    for (a.free[0..a.free_len]) |page| {
        owners[page] += 1;
        // a free page is not readable
        try testing.expectEqual(@as(?u32, null), a.generation[page].begin());
    }
    for (owners) |n| try testing.expectEqual(@as(u8, 1), n);
    try testing.expectEqual(@as(u32, Small.pages), in_use + a.free_len);
}

test "a new arena: every page free and unreadable, every lane's share even, nothing held" {
    var a: Small = undefined;
    small(&a);
    try testing.expectEqual(@as(u32, 16), a.free_len);
    try testing.expectEqual(@as(u32, 4), Small.share);
    for (0..Small.lanes) |l| {
        try testing.expectEqual(Small.Held{ .reserved = 0, .held = 0 }, a.held(@intCast(l)));
        try testing.expectEqual(@as(?Page, null), a.lookup(@intCast(l), 0));
        try testing.expectEqual(@as(?u8, null), read(&a, @intCast(l), 0));
    }
    try expectConsistent(&a);
}

test "a reservation that does not fit beside the others is refused and changes nothing" {
    var a: Small = undefined;
    small(&a);
    try testing.expectEqual(Small.Reserved.reserved, a.reserve(0, 10));
    try testing.expectEqual(Small.Reserved.reserved, a.reserve(1, 6));
    try testing.expectEqual(Small.Reserved.out_of_memory, a.reserve(2, 1));
    try testing.expectEqual(@as(u32, 0), a.held(2).reserved);
    // a lane's own reservation is replaced, not added to: lane 1 gives two back and lane 2 fits
    try testing.expectEqual(Small.Reserved.reserved, a.reserve(1, 4));
    try testing.expectEqual(Small.Reserved.reserved, a.reserve(2, 2));
    try testing.expectEqual(Small.Reserved.out_of_memory, a.reserve(3, 1));
}

test "a reservation is never fewer than the pages the lane holds" {
    var a: Small = undefined;
    small(&a);
    _ = a.reserve(0, 2);
    _ = try load(&a, 0, 0, 1);
    const filling = a.take(0, 1).fresh;
    try testing.expectEqual(Small.Reserved.below_use, a.reserve(0, 1));
    try testing.expectEqual(@as(u32, 2), a.held(0).reserved);
    // a fill handed back is a page fewer
    _ = a.abandon(filling);
    try testing.expectEqual(Small.Reserved.reserved, a.reserve(0, 1));
}

test "a lane takes pages up to its reservation and no further, every one from the free pages" {
    var a: Small = undefined;
    small(&a);
    _ = a.reserve(0, 3);
    _ = a.reserve(1, 13);
    for (0..3) |t| _ = try load(&a, 0, @intCast(t), 1);
    try testing.expectEqual(@as(Small.Taken, .over_reservation), a.take(0, 3));
    try testing.expectEqual(Small.Held{ .reserved = 3, .held = 3 }, a.held(0));
    // refused, so nothing is being filled and nothing was taken
    try testing.expectEqual(@as(u32, 13), a.free_len);
    try testing.expectEqual(@as(u32, 0), fillsUnderWay(&a));
    // the arena reserved whole: every reserved page is had, and none is given up for another
    for (0..13) |t| _ = try load(&a, 1, @intCast(t), 2);
    try testing.expectEqual(@as(u32, 0), a.free_len);
    for (0..3) |t| try testing.expectEqual(@as(?u8, 1), read(&a, 0, @intCast(t)));
    try expectConsistent(&a);
}

test "a page the lane already holds is said to be held, never handed over to be filled again" {
    var a: Small = undefined;
    small(&a);
    _ = a.reserve(2, 1);
    const page = try load(&a, 2, 5, 4);
    try testing.expectEqual(Small.Taken{ .held = page }, a.take(2, 5));
    try testing.expectEqual(@as(u32, 0), fillsUnderWay(&a));
    try testing.expectEqual(@as(?u8, 4), read(&a, 2, 5));
    try testing.expectEqual(@as(u32, 1), a.held(2).held);
}

test "a page being filled is the lane's and counted, and no reader is given it until it is published" {
    var a: Small = undefined;
    small(&a);
    _ = a.reserve(0, 1);
    const ticket = a.take(0, 3).fresh;
    try testing.expectEqual(Small.Held{ .reserved = 1, .held = 1 }, a.held(0));
    try testing.expectEqual(@as(u32, 15), a.free_len);
    // the lane's table does not name it and its generation is closed
    try testing.expectEqual(@as(?Page, null), a.lookup(0, 3));
    try testing.expectEqual(@as(?u8, null), read(&a, 0, 3));
    try expectConsistent(&a);
    @memset(a.bytes(ticket).?, 0x5A);
    try testing.expectEqual(@as(?u8, null), read(&a, 0, 3));
    // asked for again while it is being filled, it is said to be so, not taken twice
    try testing.expectEqual(@as(Small.Taken, .filling), a.take(0, 3));
    try testing.expectEqual(@as(u32, 15), a.free_len);
    try testing.expectEqual(Small.Given.done, a.publish(ticket));
    try testing.expectEqual(@as(?u8, 0x5A), read(&a, 0, 3));
    try expectConsistent(&a);
}

test "a page handed back unfilled is free again, and the lane holds nothing for it" {
    var a: Small = undefined;
    small(&a);
    _ = a.reserve(0, 1);
    const ticket = a.take(0, 3).fresh;
    try testing.expectEqual(Small.Given.done, a.abandon(ticket));
    try testing.expectEqual(@as(u32, 16), a.free_len);
    try testing.expectEqual(Small.Held{ .reserved = 1, .held = 0 }, a.held(0));
    try testing.expectEqual(@as(?u8, null), read(&a, 0, 3));
    try expectConsistent(&a);
    // the reservation is whole again, and the same page of the track can be taken anew
    _ = try load(&a, 0, 3, 7);
    try testing.expectEqual(@as(?u8, 7), read(&a, 0, 3));
    try expectConsistent(&a);
}

test "a resident page given up is free and unreadable, the lane's load goes on, and the page can be had again within the reservation" {
    var a: Small = undefined;
    small(&a);
    _ = a.reserve(0, 2);
    _ = try load(&a, 0, 3, 0x30);
    _ = try load(&a, 0, 4, 0x40);
    const before = a.loaded(0);
    try testing.expectEqual(@as(Small.Taken, .over_reservation), a.take(0, 5));
    try testing.expect(a.giveUp(0, 3));
    try testing.expectEqual(@as(?u8, null), read(&a, 0, 3));
    try testing.expectEqual(@as(?u8, 0x40), read(&a, 0, 4));
    try testing.expectEqual(before, a.loaded(0));
    try testing.expect(a.isLoaded(before));
    try testing.expectEqual(Small.Held{ .reserved = 2, .held = 1 }, a.held(0));
    try testing.expectEqual(@as(u32, 15), a.free_len);
    try expectConsistent(&a);
    // its room is the lane's again: another page of the track is had in it
    _ = try load(&a, 0, 5, 0x50);
    try testing.expectEqual(@as(?u8, 0x50), read(&a, 0, 5));
    try expectConsistent(&a);
    // a page not resident is not given up: one never held, one being filled, one given up
    try testing.expect(!a.giveUp(0, 9));
    try testing.expect(a.giveUp(0, 5));
    const filling = a.take(0, 6).fresh;
    try testing.expect(!a.giveUp(0, 6));
    try testing.expect(!a.giveUp(0, 5));
    try testing.expectEqual(Small.Given.done, a.abandon(filling));
    try expectConsistent(&a);
    // and the lane is released as any: what it holds is free
    a.release(0);
    try testing.expectEqual(@as(u32, 16), a.free_len);
    try expectConsistent(&a);
}

test "a page given up under a read is a miss, and so is one given up and had again for the same page of the track" {
    var a: Small = undefined;
    small(&a);
    var copy: [Small.page_bytes]u8 = undefined;
    _ = a.reserve(0, 1);
    // given up between the reader's look at the entry and the end
    {
        _ = try load(&a, 0, 2, 0x21);
        const reading = a.begin(0, 2).?;
        for (&copy, a.contents(reading)) |*c, b| c.* = b;
        try testing.expect(a.giveUp(0, 2));
        try testing.expect(!a.end(0, 2, reading));
    }
    // given up and made again, from the same page of the arena, before the end
    {
        const first = try load(&a, 0, 2, 0x22);
        const reading = a.begin(0, 2).?;
        for (&copy, a.contents(reading)) |*c, b| c.* = b;
        try testing.expect(a.giveUp(0, 2));
        try testing.expectEqual(first, try load(&a, 0, 2, 0x23));
        try testing.expectEqual(@as(?Page, reading.page), a.lookup(0, 2));
        try testing.expect(!a.end(0, 2, reading));
        try testing.expectEqual(@as(?u8, 0x23), read(&a, 0, 2));
    }
    try expectConsistent(&a);
}

test "several pages are filled at once, for one lane or more, up to the arena's count; then later" {
    var a: Small = undefined;
    small(&a);
    _ = a.reserve(0, 2);
    _ = a.reserve(1, 1);
    const first = a.take(0, 0).fresh;
    const second = a.take(1, 5).fresh;
    try testing.expect(first.page != second.page);
    try testing.expectEqual(@as(u32, 2), fillsUnderWay(&a));
    try testing.expectEqual(@as(Small.Taken, .later), a.take(0, 1));
    try expectConsistent(&a);
    // they finish in any order
    @memset(a.bytes(second).?, 0x15);
    _ = a.publish(second);
    try testing.expectEqual(@as(?u8, 0x15), read(&a, 1, 5));
    try testing.expectEqual(@as(?u8, null), read(&a, 0, 0));
    const third = a.take(0, 1).fresh;
    @memset(a.bytes(first).?, 0x00);
    _ = a.publish(first);
    @memset(a.bytes(third).?, 0x01);
    _ = a.publish(third);
    try testing.expectEqual(@as(?u8, 0x00), read(&a, 0, 0));
    try testing.expectEqual(@as(?u8, 0x01), read(&a, 0, 1));
    try expectConsistent(&a);
}

test "unloading a lane frees everything it held, the pages being filled for it too, and nothing of another's" {
    var a: Small = undefined;
    small(&a);
    _ = a.reserve(2, 3);
    _ = a.reserve(3, 2);
    _ = try load(&a, 2, 0, 2);
    _ = try load(&a, 2, 40, 2);
    _ = try load(&a, 3, 0, 3);
    _ = a.take(2, 1).fresh;
    const others = a.take(3, 1).fresh;
    a.release(2);
    try testing.expectEqual(@as(u32, 14), a.free_len);
    try testing.expectEqual(Small.Held{ .reserved = 0, .held = 0 }, a.held(2));
    for ([_]u32{ 0, 1, 40 }) |t| try testing.expectEqual(@as(?u8, null), read(&a, 2, t));
    // lane 3's page is read as before, and its fill goes on
    try testing.expectEqual(@as(?u8, 3), read(&a, 3, 0));
    try testing.expectEqual(@as(u32, 1), fillsUnderWay(&a));
    @memset(a.bytes(others).?, 0x31);
    try testing.expectEqual(Small.Given.done, a.publish(others));
    try testing.expectEqual(@as(?u8, 0x31), read(&a, 3, 1));
    try expectConsistent(&a);
    // its reservation is gone: all of the arena but lane 3's two pages can be reserved
    try testing.expectEqual(Small.Reserved.reserved, a.reserve(0, 14));
    // unloading a lane that holds nothing changes nothing
    a.release(1);
    try testing.expectEqual(@as(u32, 14), a.free_len);
}

test "a fill that comes back after its lane was unloaded is stale: nothing of it reaches the arena, even into the lane's next track" {
    var a: Small = undefined;
    small(&a);
    // a read is under way for page 4 of lane 0's track when the deck unloads it
    _ = a.reserve(0, 1);
    const old = a.take(0, 4).fresh;
    a.release(0);
    try testing.expectEqual(@as(u32, 16), a.free_len);
    // the same lane is loaded with another track, and the same page of it is taken: it is
    // the same page of the arena, off the top of the free stack
    _ = a.reserve(0, 1);
    const new = a.take(0, 4).fresh;
    try testing.expectEqual(old.page, new.page);
    try testing.expect(old.load != new.load);
    // the old read comes back. Its ticket gives it no memory to write and publishes nothing
    try testing.expectEqual(@as(?[]u8, null), a.bytes(old));
    try testing.expectEqual(Small.Given.stale, a.publish(old));
    try testing.expectEqual(Small.Given.stale, a.abandon(old));
    try testing.expectEqual(@as(u32, 2), a.stale);
    try testing.expectEqual(@as(?u8, null), read(&a, 0, 4));
    try testing.expectEqual(@as(u32, 1), a.held(0).held);
    try expectConsistent(&a);
    // the new track's fill is untouched by it
    @memset(a.bytes(new).?, 0x44);
    try testing.expectEqual(Small.Given.done, a.publish(new));
    try testing.expectEqual(@as(?u8, 0x44), read(&a, 0, 4));
    // a ticket used twice is stale the second time
    try testing.expectEqual(Small.Given.stale, a.publish(new));
    try expectConsistent(&a);
}

test "the life of a page: free, being filled, resident, its track unloaded, free, and taken for another track" {
    var a: Small = undefined;
    small(&a);
    // Fifteen pages are held by lane 3 for the whole of this, so that one page of the
    // arena, the last free one, is the page every step below is about.
    _ = a.reserve(3, 15);
    for (0..15) |t| _ = try load(&a, 3, @intCast(t), 0x33);

    // FREE: nobody's, and no lane's reader is given anything.
    try testing.expectEqual(@as(u32, 1), a.free_len);
    try testing.expectEqual(@as(?u8, null), read(&a, 0, 9));

    // BEING FILLED: lane 0's track reserves its page; the page is lane 0's, counted, and
    // still not readable.
    _ = a.reserve(0, 1);
    const ticket = a.take(0, 9).fresh;
    const page = ticket.page;
    try testing.expectEqual(@as(u32, 0), a.free_len);
    try testing.expectEqual(Small.Held{ .reserved = 1, .held = 1 }, a.held(0));
    @memset(a.bytes(ticket).?, 0xA0);
    try testing.expectEqual(@as(?u8, null), read(&a, 0, 9));

    // RESIDENT: published, lane 0's reader is given its contents, as often as it asks.
    _ = a.publish(ticket);
    try testing.expectEqual(@as(?Page, page), a.lookup(0, 9));
    try testing.expectEqual(@as(?u8, 0xA0), read(&a, 0, 9));
    try testing.expectEqual(@as(?u8, 0xA0), read(&a, 0, 9));
    try testing.expectEqual(@as(?u8, null), read(&a, 0, 8));
    // nothing is free, and no other lane can reserve
    try testing.expectEqual(Small.Reserved.out_of_memory, a.reserve(1, 1));

    // UNLOADED: lane 0's deck lets its track go. The page is free and unreadable.
    a.release(0);
    try testing.expectEqual(@as(u32, 1), a.free_len);
    try testing.expectEqual(@as(?u8, null), read(&a, 0, 9));

    // TAKEN AGAIN: the same page of the arena, for another track: lane 0's reader is given
    // nothing, and lane 1's only what was filled for it.
    _ = a.reserve(1, 1);
    try testing.expectEqual(page, try load(&a, 1, 2, 0xB1));
    try testing.expectEqual(@as(?u8, 0xB1), read(&a, 1, 2));
    try testing.expectEqual(@as(?u8, null), read(&a, 0, 9));
    try expectConsistent(&a);
}

test "a read that a writer overtakes ends as a miss, wherever the writer comes in" {
    var a: Small = undefined;
    small(&a);
    var copy: [Small.page_bytes]u8 = undefined;
    // the arena is full of lane 0's pages but one
    _ = a.reserve(0, 15);
    for (0..15) |t| _ = try load(&a, 0, @intCast(t), 0x10);

    // Nothing comes between: the read is good.
    {
        const reading = a.begin(0, 14).?;
        for (&copy, a.contents(reading)) |*c, b| c.* = b;
        try testing.expect(a.end(0, 14, reading));
    }
    // The lane is unloaded between the reader's look at the table and its copy, and the
    // page is being filled for another track at the end.
    {
        const reading = a.begin(0, 14).?;
        a.release(0);
        _ = a.reserve(1, 16);
        // the free stack hands back the last page taken back first
        var ticket: Ticket = undefined;
        for (0..16) |t| {
            ticket = a.take(1, @intCast(t)).fresh;
            if (ticket.page == reading.page) break;
            @memset(a.bytes(ticket).?, 0x21);
            _ = a.publish(ticket);
        }
        try testing.expectEqual(reading.page, ticket.page);
        for (&copy, a.contents(reading)) |*c, b| c.* = b;
        try testing.expect(!a.end(0, 14, reading));
        @memset(a.bytes(ticket).?, 0x21);
        _ = a.publish(ticket);
        a.release(1);
    }
    // The lane is unloaded under the read: the page is free at the end.
    {
        _ = a.reserve(0, 1);
        _ = try load(&a, 0, 13, 0x13);
        const reading = a.begin(0, 13).?;
        for (&copy, a.contents(reading)) |*c, b| c.* = b;
        a.release(0);
        try testing.expect(!a.end(0, 13, reading));
    }
    // A page that left the lane and came back to the same page of its track with new
    // contents: the table names it at the end as it did at the start, and the generation
    // alone says the copy is not to be used.
    {
        _ = a.reserve(2, 1);
        const first = try load(&a, 2, 5, 0x51);
        const reading = a.begin(2, 5).?;
        for (&copy, a.contents(reading)) |*c, b| c.* = b;
        a.release(2);
        // the free stack hands the same page of the arena back
        _ = a.reserve(2, 1);
        try testing.expectEqual(first, try load(&a, 2, 5, 0x52));
        try testing.expectEqual(@as(?Page, reading.page), a.lookup(2, 5));
        try testing.expect(!a.end(2, 5, reading));
        a.release(2);
    }
    // A page that was another track's by the time the reader looked at its generation:
    // the generation does not move across the copy, and the table alone says the contents
    // are not this lane's.
    {
        _ = a.reserve(3, 1);
        const mine = try load(&a, 3, 7, 0x71);
        // the reader has the table's entry and has not yet begun on the page
        try testing.expectEqual(@as(?Page, mine), a.lookup(3, 7));
        a.release(3);
        _ = a.reserve(2, 1);
        try testing.expectEqual(mine, try load(&a, 2, 9, 0x29));
        // what its begin would now find: a readable page, holding lane 2's audio
        const reading: Small.Reading = .{ .page = mine, .at = a.generation[mine].begin().? };
        for (&copy, a.contents(reading)) |*c, b| c.* = b;
        try testing.expectEqual(@as(u8, 0x29), copy[0]);
        try testing.expect(!a.end(3, 7, reading));
    }
}

test "a page given to another track and back during one read is a miss, wherever its return falls; a look at the entry after the end would pass it" {
    // The read's five steps, with the writer between them: the lane's entry; the page's
    // generation; the copy; the entry again; the generation again. The writer reuses the
    // page twice: for another lane's track after the reader's first step, and for the
    // reader's own slot again later.
    const Stage = struct {
        /// To the end of the reader's copy: it holds lane 0's entry for page 5 (the page
        /// `p`), the page was then given to lane 1's page 7 and published, and the reader
        /// began on it and copied lane 1's audio.
        fn copied(a: *Small, copy: *[Small.page_bytes]u8) !Small.Reading {
            small(a);
            _ = a.reserve(0, 1);
            const p = try load(a, 0, 5, 0xA1);
            const named = a.lookup(0, 5).?;
            a.release(0);
            _ = a.reserve(1, 1);
            try testing.expectEqual(p, try load(a, 1, 7, 0xBB));
            const reading = a.beginOn(named).?;
            for (copy, a.contents(reading)) |*c, b| c.* = b;
            try testing.expectEqual(@as(u8, 0xBB), copy[0]);
            return reading;
        }

        /// The page comes back: it leaves lane 1 and is published for lane 0's page 5.
        fn back(a: *Small, reading: Small.Reading) !void {
            a.release(1);
            _ = a.reserve(0, 1);
            try testing.expectEqual(reading.page, try load(a, 0, 5, 0xA2));
        }
    };
    var a: Small = undefined;
    var copy: [Small.page_bytes]u8 = undefined;

    // The order that is wrong, by its steps: the generation's end, then the page comes
    // back, then the entry. Both checks pass, on lane 1's audio.
    {
        const reading = try Stage.copied(&a, &copy);
        try testing.expect(a.generation[reading.page].end(reading.at));
        try Stage.back(&a, reading);
        try testing.expectEqual(@as(?Page, reading.page), a.lookup(0, 5));
    }
    // The read as it is, the page not yet back: the entry does not name it.
    {
        const reading = try Stage.copied(&a, &copy);
        try testing.expect(!a.end(0, 5, reading));
    }
    // The read as it is, the page back before the read ends: the entry names it again,
    // and its generation has moved.
    {
        const reading = try Stage.copied(&a, &copy);
        try Stage.back(&a, reading);
        try testing.expectEqual(@as(?Page, reading.page), a.lookup(0, 5));
        try testing.expect(!a.end(0, 5, reading));
    }
    // Between the read's second look at the entry and its end nothing can be placed from
    // here: the look is the argument of the end (zlktr-core's `endNamed`). A page that
    // came back there would have moved the generation, as above.
}

test "unloading a lane looks only at that lane's own table, between the first and last pages it held" {
    var a: Small = undefined;
    small(&a);
    _ = a.reserve(0, 3);
    _ = try load(&a, 0, 10, 1);
    _ = try load(&a, 0, 20, 1);
    _ = try load(&a, 0, 30, 1);
    a.walked = 0;
    a.release(0);
    try testing.expectEqual(@as(u32, 21), a.walked);
    try testing.expectEqual(@as(u32, 16), a.free_len);
    try expectConsistent(&a);
}

test "through a long run of reservations, loads, fills left under way, hand-backs, pages given up and unloads the counts agree with the tables" {
    var a: Small = undefined;
    small(&a);
    var prng = std.Random.DefaultPrng.init(0x61_72_65_6e_61);
    const r = prng.random();
    // The tickets the disk thread holds for reads that have not come back, some of them
    // stale by the time they do. Every draw is 32 bits or fewer, so the host and the deck
    // run the same sequence.
    const Reads = struct {
        /// A fill comes back, finished or failed: whether its ticket was stale by then.
        fn back(arena: *Small, ticket: Ticket, finished: bool) bool {
            if (!finished) return arena.abandon(ticket) == .stale;
            if (arena.bytes(ticket)) |memory| @memset(memory, ticket.lane);
            return arena.publish(ticket) == .stale;
        }
    };
    var held: [8]?Ticket = @splat(null);
    var stale_seen: u32 = 0;
    for (0..20_000) |_| {
        const l = r.uintLessThan(u8, Small.lanes);
        const track_page = r.uintLessThan(u32, Small.max_track_pages);
        switch (r.uintLessThan(u8, 20)) {
            0 => a.release(l),
            1 => _ = a.reserve(l, r.uintLessThan(u32, 8)),
            2 => _ = a.giveUp(l, track_page),
            3, 4, 5, 6, 7 => {
                const slot = &held[r.uintLessThan(u32, held.len)];
                if (slot.*) |ticket| {
                    stale_seen += @intFromBool(Reads.back(&a, ticket, r.uintLessThan(u8, 8) != 0));
                    slot.* = null;
                }
            },
            else => switch (a.take(l, track_page)) {
                .fresh => |ticket| {
                    // kept in the first place free; with none free (the others all stale
                    // by now), the first read held comes back to make room
                    const slot = for (&held) |*h| {
                        if (h.* == null) break h;
                    } else first: {
                        stale_seen += @intFromBool(Reads.back(&a, held[0].?, true));
                        break :first &held[0];
                    };
                    slot.* = ticket;
                },
                .held, .filling, .later, .over_reservation => {},
            },
        }
        try expectConsistent(&a);
    }
    // fills did come back stale in the run, and each was counted
    try testing.expect(stale_seen > 0);
    try testing.expectEqual(stale_seen, a.stale);
    // whatever is resident at the end reads as its own lane's
    for (0..Small.lanes) |i| {
        const l: u8 = @intCast(i);
        for (0..Small.max_track_pages) |t| {
            if (a.lookup(l, @intCast(t)) != null) try testing.expectEqual(@as(?u8, l), read(&a, l, @intCast(t)));
        }
    }
}
