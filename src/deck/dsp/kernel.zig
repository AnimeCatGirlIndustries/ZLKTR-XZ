//! A windowed sinc as one table, and the one output frame it makes from the source frames
//! around a place. Pure: no state, no allocation; the table is a constant of the program,
//! made at compile time, one copy however many callers there are.
//!
//! The kernel is a sinc whose zeros are on the whole frames, under a Kaiser window. So at
//! its centre it is exactly 1 and on every other whole frame exactly 0: a place on a frame
//! gives that frame as it is. Its cutoff is half the source's rate.
//!
//! To play faster than recorded without folding, the kernel is stretched by the step: its
//! cutoff falls to half the output's rate, and it reaches that many times as far. A
//! stretched kernel is this same table walked in smaller steps, so there is one table and
//! one loop for every speed.
const std = @import("std");
const config = @import("../config.zig");
const window = @import("window.zig");

/// The kernel's numbers: the deck's, in its configuration.
const numbers = config.sinc;

comptime {
    std.debug.assert(numbers.taps >= 2 and numbers.taps % 2 == 0);
    std.debug.assert(std.math.isPowerOfTwo(numbers.table_entries_per_frame));
    std.debug.assert(numbers.narrowing >= 1);
}

/// Frames either side of a place at a step up to 1.
pub const half: u32 = numbers.taps / 2;

/// A place in the table: an entry, and `place_bits` bits of the way to the next.
const place_bits = 16;
const entry: u32 = 1 << place_bits;
/// The table's far edge as a place: where the window ends.
const edge: u32 = blk: {
    const e: u64 = @as(u64, half) * numbers.table_entries_per_frame << place_bits;
    std.debug.assert(e <= std.math.maxInt(u32) / 2);
    break :blk @intCast(e);
};
/// A step of 1 as `Stretch.of` takes it: source frames an output frame, in 2^-32.
const unit: u64 = 1 << 32;

/// One wing of the kernel, from its centre to its edge: the other is its mirror.
pub const table: [half * numbers.table_entries_per_frame + 1]f32 = blk: {
    @setEvalBranchQuota(200 * (half * numbers.table_entries_per_frame + 1));
    var t: [half * numbers.table_entries_per_frame + 1]f32 = undefined;
    const beta = window.kaiserBeta(@floatFromInt(numbers.stop_band_db));
    const last: f64 = @floatFromInt(t.len - 1);
    for (&t, 0..) |*v, i| {
        // the whole frames, exactly: a frame is given as it is
        if (i % numbers.table_entries_per_frame == 0) {
            v.* = if (i == 0) 1 else 0;
            continue;
        }
        const at: f64 = @floatFromInt(i);
        const x = std.math.pi * at / @as(f64, @floatFromInt(numbers.table_entries_per_frame));
        v.* = @floatCast(@sin(x) / x * window.kaiser(at / last, beta));
    }
    break :blk t;
};

/// How the kernel is stretched for a step: made once a block, from the block's step.
pub const Stretch = struct {
    /// The table's places a source frame.
    places_per_frame: u32,
    /// Source frames read at and below a place's frame, and above it: round frame n,
    /// the frames `frame` reads are n - below + 1 to n + above. The kernel's reach, which
    /// is the same both ways for a kernel laid between frames.
    below: u32,
    above: u32,
    /// What the sum is scaled by, so that a stretched kernel still passes a level
    /// as it is.
    gain: f32,

    /// The kernel laid on a whole frame, for a walk that stays on whole frames (a step of
    /// one frame either way): it is 1 on the frame and 0 on every other, so every tap but
    /// the frame's own is one of its zeros and the frame is all it need read. What it
    /// gives is what the kernel unstretched gives there, value for value.
    pub const whole: Stretch = .{ .places_per_frame = numbers.table_entries_per_frame << place_bits, .below = 1, .above = 0, .gain = 1 };

    /// `step` is its size, either way: source frames an output frame, in 2^-32.
    pub fn of(step: u64) Stretch {
        const by = std.math.clamp(step, unit, @as(u64, numbers.narrowing) << 32);
        const places: u32 = @intCast((@as(u64, numbers.table_entries_per_frame) << (place_bits + 32)) / by);
        const reach = (edge + places - 1) / places;
        return .{
            .places_per_frame = places,
            .below = reach,
            .above = reach,
            .gain = if (by == unit) 1 else @as(f32, @floatFromInt(places)) / @as(f32, @floatFromInt(numbers.table_entries_per_frame << place_bits)),
        };
    }
};

/// The furthest the kernel reaches either side of a place, at any step.
pub const reach_max: u32 = Stretch.of(@as(u64, numbers.narrowing) << 32).below;

/// The kernel's value at a place of the table before its edge.
fn value(place: u32) f32 {
    const i = place >> place_bits;
    const along: f32 = @as(f32, @floatFromInt(place & (entry - 1))) * (1.0 / @as(f32, entry));
    return table[i] + (table[i + 1] - table[i]) * along;
}

/// One output frame: the kernel, stretched as `stretch` says, laid on `source` at
/// frame `centre` and `part` of the way to the next (in 2^-32 of a frame). A frame
/// the kernel reaches that `source` does not hold is silence. At most
/// `stretch.below + stretch.above` frames are read.
pub fn frame(source: []const [2]f32, centre: usize, part: u32, stretch: Stretch) [2]f32 {
    var left: f32 = 0;
    var right: f32 = 0;
    // the centre frame's place in the table: `part` frames from the kernel's centre
    const first: u32 = @intCast((@as(u64, part) * stretch.places_per_frame) >> 32);
    // the centre frame and those below it
    var place = first;
    var i = centre;
    var taps = stretch.below;
    while (taps != 0 and place < edge) : (taps -= 1) {
        if (i < source.len) {
            const k = value(place);
            left += k * source[i][0];
            right += k * source[i][1];
        }
        if (i == 0) break;
        i -= 1;
        place += stretch.places_per_frame;
    }
    // the frames above it
    place = stretch.places_per_frame - first;
    i = centre +| 1;
    taps = stretch.above;
    while (taps != 0 and place < edge and i < source.len) : (taps -= 1) {
        const k = value(place);
        left += k * source[i][0];
        right += k * source[i][1];
        i += 1;
        place += stretch.places_per_frame;
    }
    return .{ left * stretch.gain, right * stretch.gain };
}

const testing = std.testing;

fn stepOf(x: f64) u64 {
    return @intFromFloat(@round(x * 4294967296.0));
}

test "the kernel is 1 at its centre and 0 on every other whole frame" {
    try testing.expectEqual(@as(usize, 16 * 128 + 1), table.len);
    try testing.expectEqual(@as(f32, 1), table[0]);
    for (1..17) |whole| try testing.expectEqual(@as(f32, 0), table[whole * 128]);
    // and between frames it is the sinc under its window: the first lobe falls, the second is below zero
    try testing.expect(table[64] > 0.6 and table[64] < 0.64);
    try testing.expect(table[128 + 64] < -0.19 and table[128 + 64] > -0.22);
}

test "how far the kernel reaches: 16 frames at a step up to 1, growing with the step to its limit" {
    for ([_]f64{ 0, 0.25, 1 }) |s| {
        const st = Stretch.of(stepOf(s));
        try testing.expectEqual(@as(u32, 128 << 16), st.places_per_frame);
        try testing.expectEqual(@as(u32, 16), st.below);
        try testing.expectEqual(@as(u32, 16), st.above);
        try testing.expectEqual(@as(f32, 1), st.gain);
    }
    try testing.expectEqual(@as(u32, 32), Stretch.of(stepOf(2)).below);
    try testing.expectEqual(@as(f32, 0.5), Stretch.of(stepOf(2)).gain);
    try testing.expectEqual(@as(u32, 18), Stretch.of(stepOf(48000.0 / 44100.0)).below);
    try testing.expectEqual(@as(u32, 64), Stretch.of(stepOf(4)).below);
    // past the limit it stays as it is at the limit
    try testing.expectEqual(Stretch.of(stepOf(4)), Stretch.of(stepOf(8)));
    try testing.expectEqual(@as(u32, 64), reach_max);
}

test "a place on a whole frame gives that frame as it is" {
    var prng = std.Random.DefaultPrng.init(1);
    const r = prng.random();
    var source: [64][2]f32 = undefined;
    for (&source) |*f| f.* = .{ r.float(f32) * 2 - 1, r.float(f32) * 2 - 1 };
    const st = Stretch.of(stepOf(1));
    for (0..source.len) |i| try testing.expectEqual(source[i], frame(&source, i, 0, st));
}

test "a level passes as it is, at any place between two frames and at any stretch" {
    const ones: [512][2]f32 = @splat(.{ 1, -1 });
    for ([_]f64{ 1, 1.0884, 1.5, 2, 3.3, 4, 8 }) |s| {
        const st = Stretch.of(stepOf(s));
        var part: u64 = 0;
        while (part < 1 << 32) : (part += (1 << 32) / 61) {
            const f = frame(&ones, 256, @intCast(part), st);
            try testing.expectApproxEqAbs(@as(f32, 1), f[0], 2e-4);
            try testing.expectApproxEqAbs(@as(f32, -1), f[1], 2e-4);
        }
    }
}

test "frames the source does not hold are silence: at its ends the kernel reads what there is" {
    const ones: [8][2]f32 = @splat(.{ 1, 1 });
    const st = Stretch.of(stepOf(1));
    // on a frame, the frame; between two frames near an end, less than the whole level and no fault
    try testing.expectEqual([2]f32{ 1, 1 }, frame(&ones, 0, 0, st));
    try testing.expectEqual([2]f32{ 1, 1 }, frame(&ones, 7, 0, st));
    const f = frame(&ones, 7, 1 << 31, st);
    try testing.expect(f[0] > 0.4 and f[0] < 0.7);
    // a centre past the source reads only what is below it
    const g = frame(&ones, 9, 0, st);
    try testing.expectEqual([2]f32{ 0, 0 }, g);
}

test "on whole frames the kernel reaching one frame gives what the whole kernel gives" {
    var prng = std.Random.DefaultPrng.init(2);
    const r = prng.random();
    var source: [64][2]f32 = undefined;
    for (&source) |*f| f.* = .{ r.float(f32) * 2 - 1, r.float(f32) * 2 - 1 };
    try testing.expectEqual(@as(u32, 1), Stretch.whole.below + Stretch.whole.above);
    for (0..source.len) |i| {
        try testing.expectEqual(frame(&source, i, 0, Stretch.of(stepOf(1))), frame(&source, i, 0, Stretch.whole));
        try testing.expectEqual(source[i], frame(&source, i, 0, Stretch.whole));
    }
}
