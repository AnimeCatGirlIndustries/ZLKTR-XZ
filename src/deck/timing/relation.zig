//! The audio clock against the host clock. The mixer DSP's sample clock drives the deck
//! links; the host clock is the SoC's. They are two oscillators, so the line between them
//! is measured, all the time, from what each deck reports: the frame count at its device's
//! last period edge and the kernel's stamp for that edge.
//!
//! One rate for every stream (they share the DSP's clock), a place on the host clock for
//! each (a stream starts when its deck starts it). Pure: no clock or device is read here.
//! The fit works in floating point and none of it leaves: what is said of the line is the
//! audio clock's rate as a whole number, and whether each stream's place is known.
const std = @import("std");
const Shape = @import("shape.zig").Shape;

/// A period edge of a stream: the frames the device had played, and when, on the host clock.
pub const Edge = struct {
    frames: u64,
    ns: u64,
};

/// What became of an edge.
pub const Outcome = enum {
    /// The same edge as the last: the device's pointer has not moved.
    same,
    /// Taken into the fit.
    added,
    /// The stream began again (its device was prepared): its place is forgotten and this
    /// edge is the first of the new one.
    restarted,
    /// Too far from the line: left out.
    rejected,
};

pub fn Relation(comptime shape: Shape) type {
    comptime std.debug.assert(shape.streams >= 1 and shape.clock_lock_edges >= 2 and shape.clock_window >= shape.clock_lock_edges);
    return struct {
        const Self = @This();

        streams: [shape.streams]Stream = @splat(.{}),

        const Stream = struct {
            /// The count of prepares of the device these edges belong to.
            prepares: u32 = 0,
            edges: [shape.clock_window]Edge = undefined,
            /// The oldest edge's place in `edges`, and how many are held.
            first: usize = 0,
            len: usize = 0,
            /// The stream's first edge since it began: sums are of differences from it, so
            /// they stay small however long the stream runs.
            base: Edge = .{ .frames = 0, .ns = 0 },
            sx: i128 = 0,
            sy: i128 = 0,
            sxx: i128 = 0,
            sxy: i128 = 0,
            /// Edges left out one after another.
            rejected_run: usize = 0,

            fn last(self: *const Stream) Edge {
                return self.edges[(self.first + self.len - 1) % shape.clock_window];
            }

            fn sum(self: *Stream, edge: Edge, sign: i128) void {
                const x: i128 = @as(i128, edge.frames) - self.base.frames;
                const y: i128 = @as(i128, edge.ns) - self.base.ns;
                self.sx += sign * x;
                self.sy += sign * y;
                self.sxx += sign * x * x;
                self.sxy += sign * x * y;
            }

            fn push(self: *Stream, edge: Edge) void {
                if (self.len == shape.clock_window) {
                    self.sum(self.edges[self.first], -1);
                    self.first = (self.first + 1) % shape.clock_window;
                    self.len -= 1;
                }
                self.edges[(self.first + self.len) % shape.clock_window] = edge;
                self.len += 1;
                self.sum(edge, 1);
            }

            fn begin(self: *Stream, prepares: u32, edge: Edge) void {
                self.* = .{ .prepares = prepares, .base = edge };
                self.push(edge);
            }
        };

        /// One deck's report of its device's last edge. `prepares` is how many times the
        /// device has been prepared: a new count is a new stream.
        pub fn update(self: *Self, stream: usize, prepares: u32, edge: Edge) Outcome {
            const st = &self.streams[stream];
            if (st.len == 0 or prepares != st.prepares or edge.frames < st.last().frames) {
                st.begin(prepares, edge);
                return .restarted;
            }
            if (edge.frames == st.last().frames) return .same;
            if (self.timeOf(stream, edge.frames)) |on_the_line| {
                const apart = @abs(@as(i128, edge.ns) - on_the_line);
                if (apart > shape.clock_reject_ns) {
                    st.rejected_run += 1;
                    // a line that every new edge is off is no longer the stream's
                    if (st.rejected_run < shape.clock_lock_edges) return .rejected;
                    st.begin(prepares, edge);
                    return .restarted;
                }
            }
            st.rejected_run = 0;
            st.push(edge);
            return .added;
        }

        /// Whether a stream's place on the host clock is known.
        pub fn locked(self: *const Self, stream: usize) bool {
            return self.streams[stream].len >= shape.clock_lock_edges and self.frameNs() != null;
        }

        /// The audio clock's rate by the host clock, in thousandths of a frame a second: the
        /// unit's reads about 44,100,400. Null until some stream has two edges.
        pub fn millihertz(self: *const Self) ?u64 {
            const frame_ns = self.frameNs() orelse return null;
            return @intFromFloat(@round(1e12 / frame_ns));
        }

        /// How long a frame lasts on the host clock, in nanoseconds: the line's slope, over
        /// every stream. Null until some stream has two edges.
        fn frameNs(self: *const Self) ?f64 {
            var num: f64 = 0;
            var den: f64 = 0;
            for (&self.streams) |*st| {
                if (st.len < 2) continue;
                const n: i128 = @intCast(st.len);
                num += @as(f64, @floatFromInt(n * st.sxy - st.sx * st.sy)) / @as(f64, @floatFromInt(n));
                den += @as(f64, @floatFromInt(n * st.sxx - st.sx * st.sx)) / @as(f64, @floatFromInt(n));
            }
            return if (den > 0) num / den else null;
        }

        /// The host time at which a stream's device played `frame`, by the line. Null until
        /// the stream is locked.
        fn timeOf(self: *const Self, stream: usize, frame: u64) ?u64 {
            if (!self.locked(stream)) return null;
            const st = &self.streams[stream];
            const rate = self.frameNs().?;
            const n: f64 = @floatFromInt(st.len);
            const x: f64 = @floatFromInt(@as(i128, frame) - st.base.frames);
            const mean_x = @as(f64, @floatFromInt(st.sx)) / n;
            const mean_y = @as(f64, @floatFromInt(st.sy)) / n;
            const y = mean_y + rate * (x - mean_x);
            return @intCast(@as(i128, st.base.ns) + @as(i128, @intFromFloat(@round(y))));
        }
    };
}

const testing = std.testing;

/// A shape for a test of the relation: the fit's four numbers, and the rest as any deck's.
fn testShape(streams: usize, window: usize) Shape {
    return .{ .streams = streams, .clock_window = window, .clock_lock_edges = 64, .clock_reject_ns = 500_000, .midi_ports = 1, .tempo_default = 120_000_000, .quantum_default = 4, .quantum_max = 16 };
}

const TestRelation = Relation(testShape(2, 2048));

/// A stream of the unit's kind: 44,100.4 frames a second by the host clock, a period of
/// 128 frames, each edge stamped up to 100 us late by a fixed sequence.
const TestStream = struct {
    start_ns: u64,
    seed: u64,
    frames: u64 = 0,
    const hz = 44_100.4;
    const period = 128;

    fn next(self: *TestStream) Edge {
        self.frames += period;
        self.seed = self.seed *% 6364136223846793005 +% 1442695040888963407;
        const late = (self.seed >> 33) % 100_000;
        const exact: u64 = @intFromFloat(@as(f64, @floatFromInt(self.frames)) * 1e9 / hz);
        return .{ .frames = self.frames, .ns = self.start_ns + exact + late };
    }

    fn exactNs(self: *const TestStream, frame: u64) f64 {
        return @as(f64, @floatFromInt(self.start_ns)) + @as(f64, @floatFromInt(frame)) * 1e9 / hz;
    }
};

test "the rate is found from jittered edges of two streams, and each stream's place" {
    const r = try testing.allocator.create(TestRelation);
    defer testing.allocator.destroy(r);
    r.* = .{};
    var a: TestStream = .{ .start_ns = 5_000_000_000, .seed = 1 };
    var b: TestStream = .{ .start_ns = 5_037_000_000, .seed = 2 };
    try testing.expectEqual(@as(?u64, null), r.millihertz());
    try testing.expectEqual(Outcome.restarted, r.update(0, 1, a.next()));
    try testing.expect(!r.locked(0));
    for (0..4_000) |_| {
        _ = r.update(0, 1, a.next());
        _ = r.update(1, 1, b.next());
    }
    try testing.expect(r.locked(0) and r.locked(1));
    // 44,100.4 frames a second, to a part in a million (44 millihertz)
    const rate = r.millihertz().?;
    try testing.expect(rate > 44_100_400 - 44 and rate < 44_100_400 + 44);
    // a stream's place, which an edge is held against: the line through edges stamped 0 to
    // 100 us late sits 50 us late
    for ([_]*TestStream{ &a, &b }, 0..) |s, i| {
        const got: f64 = @floatFromInt(r.timeOf(i, s.frames).?);
        try testing.expectApproxEqAbs(s.exactNs(s.frames) + 50_000.0, got, 10_000.0);
        // and a frame not yet played, a period ahead
        const ahead: f64 = @floatFromInt(r.timeOf(i, s.frames + 128).?);
        try testing.expectApproxEqAbs(s.exactNs(s.frames + 128) + 50_000.0, ahead, 10_000.0);
    }
}

test "the same edge again is nothing; a prepare begins the stream again" {
    const r = try testing.allocator.create(TestRelation);
    defer testing.allocator.destroy(r);
    r.* = .{};
    var a: TestStream = .{ .start_ns = 1_000_000_000, .seed = 3 };
    var edge = a.next();
    try testing.expectEqual(Outcome.restarted, r.update(0, 1, edge));
    try testing.expectEqual(Outcome.same, r.update(0, 1, edge));
    for (0..100) |_| {
        edge = a.next();
        try testing.expectEqual(Outcome.added, r.update(0, 1, edge));
    }
    try testing.expect(r.locked(0));
    // the device prepared again: its pointer starts from 0 and the count of prepares moved
    var again: TestStream = .{ .start_ns = edge.ns + 20_000_000, .seed = 4 };
    try testing.expectEqual(Outcome.restarted, r.update(0, 2, again.next()));
    try testing.expect(!r.locked(0));
    // a pointer that went back with no word of a prepare is a new stream too
    for (0..10) |_| _ = r.update(0, 2, again.next());
    var back: TestStream = .{ .start_ns = edge.ns + 90_000_000, .seed = 5 };
    try testing.expectEqual(Outcome.restarted, r.update(0, 2, back.next()));
}

test "an edge stamped a period late is left out; a line every edge is off is begun again" {
    const r = try testing.allocator.create(TestRelation);
    defer testing.allocator.destroy(r);
    r.* = .{};
    var a: TestStream = .{ .start_ns = 1_000_000_000, .seed = 6 };
    for (0..200) |_| _ = r.update(0, 1, a.next());
    const before = r.millihertz().?;
    var late = a.next();
    late.ns += 2_900_000;
    try testing.expectEqual(Outcome.rejected, r.update(0, 1, late));
    try testing.expectEqual(before, r.millihertz().?);
    try testing.expectEqual(Outcome.added, r.update(0, 1, a.next()));
    // the stream's clock stood for 50 ms: every edge after is off the old line
    a.start_ns += 50_000_000;
    var outcome: Outcome = .added;
    var left_out: usize = 0;
    while (outcome != .restarted) : (left_out += 1) {
        outcome = r.update(0, 1, a.next());
        try testing.expect(left_out < 64);
    }
    try testing.expect(!r.locked(0));
}

/// What was measured of one deck's audio link on the unit, which the test below is made
/// from. The measurement itself is not here: its numbers are.
///
/// 1,536 period edges of 128 frames, 4.46 s, from the middle of a ten-minute run, each a
/// kernel stamp of the device's pointer having moved by exactly one period. Measured on
/// 2026-11-21 by xzii's own probe (`ring-probe --edges=0,600`, built from xzii 73a800e8 and
/// run from RAM), with the deck program held and the kernel's command line isolating core 3.
/// By xzii's record it ran under image 183fea8d80d0, whose kernel is the kernel store's build
/// a6b8afad8f40 (variant utility, from xz-linux 6a5842ffffff); that the unit was running
/// that image rests on xzii's record alone. xzii keeps the whole of it as
/// docs/components/bench/reference/audio-clock-edges-2026-11-21.json.
///
/// Not shown by it: the stamps' scatter with the decks rendering and a stick being read;
/// the unit warm and steady (the SoC cooled through the runs, and the rate fell with it).
const measured = struct {
    const period_frames = 128;
    const periods = 1_536;
    /// The audio clock's rate by the host clock over the whole run, and over each third of
    /// it, lowest and highest, in thousandths of a frame a second: it wandered by a fifth
    /// of a hertz in four seconds.
    const rate_mhz = 44_100_370;
    const rate_mhz_lowest = 44_100_290;
    const rate_mhz_highest = 44_100_500;
    /// How far the worst edge's stamp was from the one line through all of them (18,899
    /// ns), rounded up; the root mean square was 2,578 ns. One stamp's error did not carry
    /// to the next: the periods' lengths were correlated -0.48 one to the next, which is
    /// what stamps in error each by itself give (-0.5).
    const worst_stamp_ns = 19_000;
};

/// A stream made to what was measured, and harsher: its rate moves from the lowest measured
/// to the highest across the run, and every edge's stamp is in error by anything up to the
/// worst that was measured, early or late, each by itself.
const MeasuredLike = struct {
    seed: u64 = 7,
    frames: u64 = 12_800_128,
    exact_ns: f64 = 35_701_019_704_589,
    edge: usize = 0,

    fn next(self: *MeasuredLike) Edge {
        const along = @as(f64, @floatFromInt(self.edge)) / measured.periods;
        const mhz = measured.rate_mhz_lowest + along * (measured.rate_mhz_highest - measured.rate_mhz_lowest);
        self.exact_ns += measured.period_frames * 1e12 / mhz;
        self.frames += measured.period_frames;
        self.edge += 1;
        self.seed = self.seed *% 6364136223846793005 +% 1442695040888963407;
        const off: i64 = @as(i64, @intCast((self.seed >> 33) % (2 * measured.worst_stamp_ns + 1))) - measured.worst_stamp_ns;
        return .{ .frames = self.frames, .ns = @intCast(@as(i64, @intFromFloat(self.exact_ns)) + off) };
    }
};

test "edges as the unit's were measured: none left out, the rate inside what was measured, each next edge near the line" {
    var r: Relation(testShape(1, 512)) = .{};
    var stream: MeasuredLike = .{};
    try testing.expectEqual(Outcome.restarted, r.update(0, 1, stream.next()));
    var worst_ns: u64 = 0;
    for (1..measured.periods) |_| {
        const edge = stream.next();
        // where the line through the edges before it says this edge would be
        if (r.timeOf(0, edge.frames)) |said| worst_ns = @max(worst_ns, @as(u64, @intCast(@abs(@as(i128, edge.ns) - said))));
        try testing.expectEqual(Outcome.added, r.update(0, 1, edge));
    }
    // an edge is no further from the line than its own stamp's error and the line's, which
    // is fitted to 512 stamps in error and carried one period on
    try testing.expect(worst_ns > measured.worst_stamp_ns / 2);
    try testing.expect(worst_ns < measured.worst_stamp_ns + 6_000);
    // the rate is the last 512 edges', the run's last third, where it was nearest the highest
    const rate = r.millihertz().?;
    try testing.expect(rate > measured.rate_mhz and rate < measured.rate_mhz_highest + 50);
}
