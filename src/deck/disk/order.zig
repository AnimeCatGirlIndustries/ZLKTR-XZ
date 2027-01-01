//! Which of the loads under way goes first: for its source's next request, and for the disk
//! thread's turn (docs/components/deck/spec/files.md, "Loads side by side"). Pure: what each
//! load stands at, in, and an order of them, out.
const std = @import("std");

/// What a load stands at, as far as the order goes.
pub const Standing = struct {
    /// Its deck plays with less than `config.load.ready_pages` resident from its playhead on,
    /// and the page missing next is the one this load makes next.
    short: bool = false,
    /// No page of it can be made until more of its file arrives.
    stalled: bool = false,
    /// Its track cannot be played yet; or, a refill's, its deck stands on a page that is not
    /// resident.
    unheard: bool = false,
    /// When it was asked; a refill's, when its first run was.
    asked_ns: u64 = 0,

    pub const For = enum { request, page };

    fn rank(self: Standing, what: For) u2 {
        // with the next page's bytes there, a deck short of pages has no use for a request
        if (self.short and (what == .page or self.stalled)) return 0;
        if (self.unheard) return 1;
        return 2;
    }
};

/// The places of `standing`, null ones left out, first to last: by rank, and in one rank the
/// one asked first. Written to `out`.
pub fn of(standing: []const ?Standing, what: Standing.For, out: []u8) []const u8 {
    var n: usize = 0;
    for (standing, 0..) |maybe, i| {
        const this = maybe orelse continue;
        var at = n;
        while (at > 0) : (at -= 1) {
            const before = standing[out[at - 1]].?;
            const a = before.rank(what);
            const b = this.rank(what);
            if (a < b or (a == b and before.asked_ns <= this.asked_ns)) break;
            out[at] = out[at - 1];
        }
        out[at] = @intCast(i);
        n += 1;
    }
    return out[0..n];
}

fn expectOrder(want: []const u8, standing: []const ?Standing, what: Standing.For) !void {
    var out: [4]u8 = undefined;
    try std.testing.expectEqualSlices(u8, want, of(standing, what, &out));
}

test "a deck about to run out goes first, then a track that cannot be played yet, then what fills behind one that can" {
    const filling: Standing = .{ .asked_ns = 1 };
    const unheard: Standing = .{ .unheard = true, .asked_ns = 2 };
    const short: Standing = .{ .short = true, .stalled = true, .asked_ns = 3 };
    for (std.enums.values(Standing.For)) |what| {
        try expectOrder(&.{ 2, 1, 0 }, &.{ filling, unheard, short }, what);
        try expectOrder(&.{ 0, 2, 3 }, &.{ short, null, unheard, filling }, what);
    }
}

test "a deck about to run out asks for nothing while the next page's bytes are there, and makes that page first" {
    const unheard: Standing = .{ .unheard = true, .asked_ns = 2 };
    const held: Standing = .{ .short = true, .asked_ns = 3 };
    try expectOrder(&.{ 0, 1 }, &.{ unheard, held }, .request);
    try expectOrder(&.{ 1, 0 }, &.{ unheard, held }, .page);
}

test "of two alike the one asked first goes first, wherever it lies; a load that becomes ready goes behind one asked before it" {
    const first: Standing = .{ .asked_ns = 1 };
    const second: Standing = .{ .asked_ns = 2 };
    try expectOrder(&.{ 1, 0 }, &.{ second, first }, .request);
    try expectOrder(&.{ 0, 1 }, &.{ first, second }, .request);
    try expectOrder(&.{ 0, 1 }, &.{ .{ .unheard = true, .asked_ns = 2 }, first }, .request);
    try expectOrder(&.{}, &.{ null, null }, .page);
}
