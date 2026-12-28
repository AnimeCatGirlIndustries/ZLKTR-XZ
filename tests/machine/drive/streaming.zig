//! What the cases of a streamed track share: a deck's report that moves its window, and its
//! pages, each of which holds one value that says which page it is.
const std = @import("std");
const os = @import("os");
const deck = @import("deck");
const far = @import("far");

const testing = std.testing;
const Arena = deck.arena.Deck;

var heard: [4096][2]f32 = undefined;

/// A deck's report as its thread publishes it: playing `of`, its playhead at page `page`
/// and its cue point at page `cue`.
pub fn reportAt(of: deck.arena.Loaded, frames: u32, page: u32, cue: u32) deck.engine.Report {
    return .{ .view = .{ .at = .{ .frame = page * 4096 }, .cue = cue * 4096, .of = of, .frames = frames, .tempo = 0, .transport = .stopped }, .clock = .{}, .written = 0, .step = 0, .starved = 0, .phase = .running };
}

/// The value of every frame of page `p` of a streamed case's track, on the left; the
/// right's is its negative.
pub fn pageValue(p: usize) i16 {
    return @intCast(@as(i32, @intCast(p % 20_000)) - 10_000);
}

/// Whether page `p` of the streamed track is resident and is its own: its first frame's left
/// and its last frame's right the page's value, at 24-bit scale.
pub fn pageIs(arena: *Arena, of: deck.arena.Loaded, p: u32) !bool {
    if (deck.arena.read.run(Arena, arena, of, p * 4096, &heard) != 0) return false;
    const v: f32 = @floatFromInt(@as(i32, pageValue(p)) * 256);
    try testing.expectEqual(v * deck.arena.sample.scale, heard[0][0]);
    try testing.expectEqual(-v * deck.arena.sample.scale, heard[4095][1]);
    return true;
}

/// Wait until every page from `first` up to `end` is resident and its own.
pub fn awaitPages(arena: *Arena, of: deck.arena.Loaded, first: u32, end: u32, within: u64) !void {
    const until = os.sys.monotonicNs() + within;
    var p = first;
    while (p < end) {
        if (try pageIs(arena, of, p)) {
            p += 1;
            continue;
        }
        if (os.sys.monotonicNs() >= until) {
            std.debug.print("page {d} of {d} to {d} is not resident\n", .{ p, first, end });
            return error.TestUnexpectedResult;
        }
        far.sleepMs(5);
    }
}
