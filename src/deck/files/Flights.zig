//! What is in flight: every op handed over and not yet answered, in a table of a fixed
//! size, placed once. An entry holds who asked, so that a result is routed by one look; the
//! volume, so that one source can be held to a count and all of a leaving volume's found;
//! and the deadline. No call is made here: whoever hands an op to the kernel or to another
//! device keeps its entry here and takes it out when the result comes.
//!
//! An entry is named by its place and the count it was begun under (`Id`), which travels
//! with the op and comes back with its result: a result that names an entry since ended,
//! and perhaps begun again for something else, reaches nothing.
const std = @import("std");
const op = @import("op.zig");

pub const Shape = struct {
    /// Ops in flight at once, of every volume.
    flights: u16,
    volumes: u8,
};

/// An entry's name: 32 bits, so that it rides in a ring request's own word.
pub const Id = packed struct(u32) {
    slot: u16,
    generation: u16,
};

pub fn Flights(comptime Who: type, comptime shape: Shape) type {
    return struct {
        const Self = @This();
        pub const capacity = shape.flights;
        pub const volumes = shape.volumes;

        pub const Flight = struct {
            who: Who,
            op: op.Op,
            volume: op.Volume,
            /// The monotonic clock's time past which it is late.
            deadline_ns: u64,
            /// Bytes of a read or a write moved so far: an op may take several of the
            /// kernel's own.
            moved: u32 = 0,
            /// Which of its own steps an op of several is at; whoever performs it says
            /// what each is.
            step: u8 = 0,
            /// Why it will fail, once known, while a step that clears up after it is made.
            fault: ?op.Fault = null,
            /// It was found late and given up; its result is still to come.
            given_up: bool = false,
        };

        const Slot = struct {
            generation: u16 = 0,
            flight: ?Flight = null,
        };

        slot: [capacity]Slot = @splat(.{}),
        /// How many are in flight, in all and for each volume.
        in_all: u16 = 0,
        in_volume: [volumes]u16 = @splat(0),
        /// The most each volume may have in flight.
        limit: [volumes]u16 = @splat(0),

        pub const Begun = union(enum) {
            flying: Id,
            /// No entry is free, or the volume has as many in flight as it may. Nothing
            /// waits here for room: whoever asked asks again.
            full,
        };

        pub fn begin(self: *Self, flight: Flight) Begun {
            const v = flight.volume.index();
            std.debug.assert(v < volumes);
            if (self.in_volume[v] >= self.limit[v]) return .full;
            for (&self.slot, 0..) |*s, i| {
                if (s.flight != null) continue;
                s.flight = flight;
                self.in_all += 1;
                self.in_volume[v] += 1;
                return .{ .flying = .{ .slot = @intCast(i), .generation = s.generation } };
            }
            return .full;
        }

        /// The entry an id names, while it is in flight.
        pub fn get(self: *Self, id: Id) ?*Flight {
            if (id.slot >= capacity) return null;
            const s = &self.slot[id.slot];
            if (s.generation != id.generation) return null;
            return if (s.flight) |*flight| flight else null;
        }

        /// The op is answered: its entry, taken out. Null when the id names nothing in flight.
        pub fn end(self: *Self, id: Id) ?Flight {
            const flight = (self.get(id) orelse return null).*;
            const s = &self.slot[id.slot];
            s.flight = null;
            s.generation +%= 1;
            self.in_all -= 1;
            self.in_volume[flight.volume.index()] -= 1;
            return flight;
        }

        /// The next op past its deadline that has not been given up, marked as given up:
        /// asked until null, each is named once.
        pub fn overdue(self: *Self, now_ns: u64) ?Id {
            for (&self.slot, 0..) |*s, i| {
                const flight = if (s.flight) |*f| f else continue;
                if (flight.given_up or now_ns < flight.deadline_ns) continue;
                flight.given_up = true;
                return .{ .slot = @intCast(i), .generation = s.generation };
            }
            return null;
        }

        /// The next op of a volume that has not been given up, marked as given up: asked
        /// until null when a volume leaves.
        pub fn leaving(self: *Self, volume: op.Volume) ?Id {
            for (&self.slot, 0..) |*s, i| {
                const flight = if (s.flight) |*f| f else continue;
                if (flight.given_up or flight.volume != volume) continue;
                flight.given_up = true;
                return .{ .slot = @intCast(i), .generation = s.generation };
            }
            return null;
        }

        /// The soonest deadline of what has not been given up, or null with nothing to wait out.
        pub fn soonest(self: *const Self) ?u64 {
            var at: ?u64 = null;
            for (&self.slot) |*s| {
                const flight = if (s.flight) |*f| f else continue;
                if (flight.given_up) continue;
                at = if (at) |so_far| @min(so_far, flight.deadline_ns) else flight.deadline_ns;
            }
            return at;
        }
    };
}

const testing = std.testing;

const Asker = enum { header, page, write };
const Small = Flights(Asker, .{ .flights = 4, .volumes = 2 });
const stick = op.Volume.of(0);
const peer = op.Volume.of(1);

fn asking(who: Asker, volume: op.Volume, deadline_ns: u64) Small.Flight {
    return .{ .who = who, .op = .{ .sync = .{ .slot = 0, .generation = 0 } }, .volume = volume, .deadline_ns = deadline_ns };
}

fn table(stick_limit: u16, peer_limit: u16) Small {
    var t: Small = .{};
    t.limit = .{ stick_limit, peer_limit };
    return t;
}

test "an op in flight is found by its id, and its result is routed to who asked" {
    var t = table(4, 4);
    const header = t.begin(asking(.header, stick, 100)).flying;
    const page = t.begin(asking(.page, stick, 100)).flying;
    try testing.expectEqual(@as(u16, 2), t.in_all);
    // answered in the other order
    try testing.expectEqual(Asker.page, t.end(page).?.who);
    try testing.expectEqual(Asker.header, t.end(header).?.who);
    try testing.expectEqual(@as(u16, 0), t.in_all);
    try testing.expectEqual(@as(u16, 0), t.in_volume[0]);
}

test "a result for an op since answered reaches nothing, though its entry is in use again" {
    var t = table(4, 4);
    const first = t.begin(asking(.header, stick, 100)).flying;
    try testing.expect(t.end(first) != null);
    // the same entry, begun again for something else
    const second = t.begin(asking(.write, stick, 100)).flying;
    try testing.expectEqual(first.slot, second.slot);
    try testing.expect(first.generation != second.generation);
    try testing.expectEqual(@as(?Small.Flight, null), t.end(first));
    try testing.expect(t.get(first) == null);
    try testing.expectEqual(Asker.write, t.get(second).?.who);
    // an id of no entry at all
    try testing.expect(t.get(.{ .slot = 9, .generation = 0 }) == null);
}

test "a volume has no more in flight than it may; the table no more than it holds" {
    var t = table(1, 4);
    const one = t.begin(asking(.page, stick, 100)).flying;
    // the stick takes one at a time: a second waits with its asker, not here
    try testing.expectEqual(Small.Begun.full, t.begin(asking(.page, stick, 100)));
    // which does not hold the other volume back
    for (0..3) |_| try testing.expect(t.begin(asking(.page, peer, 100)) == .flying);
    // every entry is in use
    try testing.expectEqual(Small.Begun.full, t.begin(asking(.page, peer, 100)));
    // one answered makes room for one
    try testing.expect(t.end(one) != null);
    try testing.expect(t.begin(asking(.page, stick, 100)) == .flying);
}

test "an op past its deadline is named once, and still awaits its result" {
    var t = table(4, 4);
    const soon = t.begin(asking(.page, stick, 100)).flying;
    const later = t.begin(asking(.page, peer, 500)).flying;
    try testing.expectEqual(@as(?u64, 100), t.soonest());
    try testing.expectEqual(@as(?Id, null), t.overdue(99));
    try testing.expectEqual(@as(?Id, soon), t.overdue(100));
    // named once; the other is not late yet
    try testing.expectEqual(@as(?Id, null), t.overdue(499));
    try testing.expectEqual(@as(?u64, 500), t.soonest());
    // it is still in flight: its buffer is the kernel's until its result comes
    try testing.expect(t.get(soon).?.given_up);
    try testing.expectEqual(@as(u16, 2), t.in_all);
    try testing.expectEqual(@as(?Id, later), t.overdue(500));
    try testing.expectEqual(@as(?u64, null), t.soonest());
}

test "a leaving volume's ops are each named once; another volume's are left" {
    var t = table(4, 4);
    const a = t.begin(asking(.page, stick, 100)).flying;
    const b = t.begin(asking(.header, stick, 100)).flying;
    const other = t.begin(asking(.page, peer, 100)).flying;
    try testing.expectEqual(@as(?Id, a), t.leaving(stick));
    try testing.expectEqual(@as(?Id, b), t.leaving(stick));
    try testing.expectEqual(@as(?Id, null), t.leaving(stick));
    try testing.expect(!t.get(other).?.given_up);
}
