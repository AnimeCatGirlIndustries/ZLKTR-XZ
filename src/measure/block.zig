//! The block's readings: `engine.block.make` at each step that matters, every block timed
//! alone; the stack one call uses; the clock's own cost; and
//! a page converted from 48,000 Hz by the disk thread's converter (`deck.disk.convert`),
//! which is the same kernel.
//!
//! The audio is noise this program makes and places in an arena of its own: the deck's
//! pages and its longest track, one lane, and only as many pages as the readings walk. No drive, no device.
const std = @import("std");
const os = @import("os");
const deck = @import("deck");

const engine = deck.engine.block;
const sinc = deck.core.sinc;
const arena = deck.arena;
const Position = sinc.position.Position;
const Step = sinc.position.Step;
const unit = sinc.position.unit;

const log = std.log.scoped(.measure);

/// The readings' thread's stack: the block's 28 KiB, the stack reading's 64, and room.
pub const stack_bytes = 512 * 1024;

const Cache = arena.Arena(.{
    .pages = 512,
    .page_bytes = arena.Deck.page_bytes,
    .lanes = 1,
    .max_track_pages = arena.Deck.max_track_pages,
    .filling = 4,
});
const page_frames = arena.read.pageFrames(Cache);

/// Each lane's track: 48 pages, 4.5 s.
const track_pages = 48;
const track_frames = track_pages * page_frames;

/// Where the readings play: a page inside each end of what is resident, so that a block at
/// any step has its audio and never runs off the track.
const first_frame = page_frames;
const last_frame = track_frames - page_frames;

/// `at`, or the other end of where the readings play when the next block heading `way`
/// could leave it. The deck program's blocks hold no loop, so the readings hold none: a
/// reading goes back as a cue does, by a cut between two blocks.
fn kept(at: Position, way: Step) Position {
    const margin = engine.span_frames;
    if (way >= 0 and at.frame + margin >= last_frame) return .{ .frame = first_frame };
    if (way < 0 and at.frame < first_frame + margin) return .{ .frame = last_frame };
    return at;
}

/// A block's length, in nanoseconds: what a reading is against.
pub const block_ns: u64 = @as(u64, engine.block_frames) * std.time.ns_per_s / deck.config.arena.rate;

var memory: [Cache.memory_bytes]u8 align(4096) = undefined;
var cache: Cache = undefined;
var of: arena.Loaded = undefined;
var noise: [page_frames][2]i32 = undefined;

/// Place and fill the arena: every lane's track, noise at a quarter of full scale. On the
/// starting thread, before the readings' thread is made. False when a page was not had.
pub fn prepare() bool {
    cache.init(&memory);
    var prng = std.Random.DefaultPrng.init(1);
    const r = prng.random();
    {
        const lane: u8 = 0;
        if (cache.reserve(lane, track_pages) != .reserved) return false;
        for (0..track_pages) |page| {
            for (&noise) |*frame| frame.* = .{ r.intRangeAtMost(i32, -noise_most, noise_most - 1), r.intRangeAtMost(i32, -noise_most, noise_most - 1) };
            switch (cache.take(lane, @intCast(page))) {
                .fresh => |ticket| {
                    arena.sample.store(cache.bytes(ticket) orelse return false, &noise);
                    if (cache.publish(ticket) != .done) return false;
                },
                else => return false,
            }
        }
        of = cache.loaded(lane);
    }
    return true;
}

/// A step, or a step that moves, to read a block at.
const Case = struct {
    name: []const u8,
    from: Step,
    to: Step,
    /// A deck holds a steady step from block to block; one that is moving begins each
    /// block of the reading at `from` again, so every block is the same move.
    steady: bool = true,
};

/// The noise's bound either way: a quarter of full scale.
const noise_most: i32 = @intFromFloat(0.25 / deck.arena.sample.scale);

/// A semitone up as a step: 2^(1/12) of the track's own speed.
const semitone: Step = @intFromFloat(@round(@as(f64, @floatFromInt(unit)) * std.math.pow(f64, 2.0, 1.0 / 12.0)));

const cases = [_]Case{
    .{ .name = "a step of exactly 1 from a whole frame (the frames copied)", .from = unit, .to = unit },
    .{ .name = "a step one part in 2^32 over 1 (the kernel, unstretched)", .from = unit + 1, .to = unit + 1 },
    .{ .name = "a step of 1.0595, a semitone up", .from = semitone, .to = semitone },
    .{ .name = "a step of 2", .from = 2 * unit, .to = 2 * unit },
    .{ .name = "a step of 4", .from = 4 * unit, .to = 4 * unit },
    .{ .name = "a step of 8, the greatest", .from = 8 * unit, .to = 8 * unit },
    .{ .name = "a step of 1.0595 in reverse", .from = -semitone, .to = -semitone },
    .{ .name = "a spin down, a step from 1 to rest in the block", .from = unit, .to = 0, .steady = false },
};

/// Every reading, a line each, each over `blocks` blocks timed alone. On the readings'
/// thread. False when one could not be made.
pub fn run(blocks: u32) bool {
    log.info("the audio is noise in an arena of this program's own: the deck's page of {d} frames and its longest track, one lane, {d} pages ({d} KiB), not the deck's {d} MiB", .{
        page_frames, Cache.pages, Cache.memory_bytes / 1024, deck.config.arena.bytes / (1024 * 1024),
    });
    log.info("each reading walks its track with no loop, as the deck program does, and goes back to the far end of the {d} resident frames before a block could leave them, by a cut", .{last_frame - first_frame});
    // the whole stack touched once, before anything is timed
    paint(stack_bytes - 96 * 1024);
    log.info("the thread's stack of {d} bytes touched before the first timed block", .{stack_bytes});
    clock(blocks);
    var whole = true;
    for (cases) |case| whole = reading(case, blocks) and whole;
    whole = stack() and whole;
    // a page is 32 blocks: about as much audio converted as each reading plays
    conversion(@max(1, blocks / (page_frames / engine.block_frames)));
    return whole;
}

/// What the clock's own two reads cost, which every timed block includes.
fn clock(blocks: u32) void {
    var worst: u64 = 0;
    var sum: u64 = 0;
    for (0..blocks) |_| {
        const before = os.sys.monotonicNs();
        const taken = os.sys.monotonicNs() - before;
        sum += taken;
        worst = @max(worst, taken);
    }
    log.info("the clock read twice: mean {d} ns, worst {d} ns; in every time below", .{ sum / blocks, worst });
}

/// One case: every block timed alone. False when audio was
/// missing: the times are then not of a block's whole work.
fn reading(case: Case, blocks: u32) bool {
    var out: [engine.block_frames][2]f32 = undefined;
    var at: Position = .{ .frame = 2 * page_frames };
    var worst: u64 = 0;
    var sum: u64 = 0;
    var missing: u64 = 0;
    const way = if (case.from != 0) case.from else case.to;
    for (0..blocks) |_| {
        at = kept(at, way);
        const before = os.sys.monotonicNs();
        const made = engine.make(Cache, &cache, &out, of, at, case.from, case.to, null, track_frames);
        const taken = os.sys.monotonicNs() - before;
        sum += taken;
        worst = @max(worst, taken);
        missing += made.missing;
        at = made.at;
    }
    std.mem.doNotOptimizeAway(out);
    const mean = sum / blocks;
    log.info("block, {s}: mean {d}.{d} us, worst {d}.{d} us, of the block's {d} us; {d} frames missing", .{
        case.name,
        mean / 1000,
        mean % 1000 / 100,
        worst / 1000,
        worst % 1000 / 100,
        block_ns / 1000,
        missing,
    });
    return missing == 0;
}

/// The bytes of stack the readings look into for one call's use.
const looked = 64 * 1024;

/// Where the stack below a call of these two begins: a little below a local of the call,
/// clear of the call's own frame.
inline fn below(marker: *const volatile u8) usize {
    return @intFromPtr(marker) - 512;
}

/// Fill `n` bytes of the stack below here with a pattern. It is written through an address
/// and not a local array, because a local left undefined is filled by the compiler's own
/// pattern in this build, and so is its reader's.
noinline fn paint(n: usize) void {
    var marker: u8 = 0;
    const bytes: [*]volatile u8 = @ptrFromInt(below(&marker) - n);
    for (0..n) |i| bytes[i] = 0xa5;
}

/// How many of the `looked` bytes below here no longer hold the pattern: what was called
/// since `paint(looked)` used. The stack grows down, so what a call used is the top of the
/// region and what it left is the bottom. This call's frame need not lie exactly where
/// `paint`'s did, so the pattern is looked for from a little above the bottom. Null when
/// the pattern is not found: the reading could not be made.
noinline fn used() ?usize {
    var marker: u8 = 0;
    const bytes: [*]const volatile u8 = @ptrFromInt(below(&marker) - looked);
    var bottom: usize = 0;
    while (bottom < slack and bytes[bottom] != 0xa5) bottom += 1;
    if (bottom == slack) return null;
    var left: usize = bottom;
    while (left < looked and bytes[left] == 0xa5) left += 1;
    return looked - left;
}

/// How far two calls' regions of the stack may lie apart.
const slack = 4096;

/// The stack one block uses, at the greatest step with every stem: its two spans at their
/// longest. False when it could not be read.
fn stack() bool {
    var out: [engine.block_frames][2]f32 = undefined;
    paint(looked);
    const made = engine.make(Cache, &cache, &out, of, .{ .frame = 2 * page_frames, .part = 1 }, 8 * unit, 8 * unit, null, track_frames);
    const bytes = used();
    std.mem.doNotOptimizeAway(made);
    if (bytes) |n| {
        log.info("block, the stack one call uses at the greatest step: {d} bytes, to within 512; {d} looked at", .{ n, looked });
    } else log.info("block, the stack one call uses: not read, the pattern was not found", .{});
    return bytes != null;
}

/// The file's frames a page converted from 48,000 Hz needs, and the page.
var file: [page_frames * 2][2]i32 = undefined;
var made_page: [Cache.page_bytes]u8 = undefined;
var made_frames: [page_frames][2]f32 = undefined;

/// The deck's conversion, at the measured arena's page.
const Convert = deck.disk.Convert;
comptime {
    std.debug.assert(page_frames == arena.read.pageFrames(arena.Deck));
}

/// A page of the arena made from a file at 48,000 Hz: the disk thread's work, read here on
/// the audio core at its class, so it is the kernel's cost and not that thread's place.
fn conversion(pages: u32) void {
    const file_rate = 48_000;
    const file_frames = 10_000_000;
    var prng = std.Random.DefaultPrng.init(2);
    const r = prng.random();
    for (&file) |*frame| frame.* = .{ r.intRangeAtMost(i32, -noise_most, noise_most - 1), r.intRangeAtMost(i32, -noise_most, noise_most - 1) };
    var worst: u64 = 0;
    var sum: u64 = 0;
    var clipped: u64 = 0;
    for (0..pages) |index| {
        const track_page: u32 = @intCast(10 + index % 1000);
        // the page as the loader makes it: its plan, then each of its blocks
        const before = os.sys.monotonicNs();
        const named = Convert.needs(track_page, file_rate, file_frames);
        const blocks = Convert.blocksOf(file_rate);
        for (0..blocks) |b| {
            Convert.make(track_page, @intCast(b), file[0..named.count], named, file_rate, file_frames, &made_frames);
            const from = b * deck.core.audio.convert.block;
            clipped += arena.sample.putFloats(&made_page, from, made_frames[from..][0..deck.core.audio.convert.block]);
        }
        const taken = os.sys.monotonicNs() - before;
        sum += taken;
        worst = @max(worst, taken);
    }
    std.mem.doNotOptimizeAway(made_page);
    const mean = sum / pages;
    log.info("a page of {d} frames converted from {d} Hz: mean {d} us, worst {d} us, which is {d} us of converting for a second of audio; {d} samples held to full scale", .{
        page_frames,                                        file_rate, mean / 1000, worst / 1000,
        mean / 1000 * deck.config.arena.rate / page_frames, clipped,
    });
}
