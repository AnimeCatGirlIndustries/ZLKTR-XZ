//! The arena read by one thread while another gives its pages new contents: what a deck
//! thread and the disk thread do to it at once. The pool's own tests, on one thread, are
//! beside its code (src/deck/arena/arena.zig).
const std = @import("std");
const deck = @import("deck");

const testing = std.testing;

/// Sixteen pages of 8 bytes for four lanes; a track is at most 64 pages.
const Small = deck.arena.Arena(.{ .pages = 16, .page_bytes = 8, .lanes = 4, .max_track_pages = 64, .filling = 2 });

var memory: [Small.memory_bytes]u8 = undefined;

test "while pages change hands on one thread, every read another thread is given is one page's one contents" {
    // A page of lane l's page t of its track is filled, every byte, with a value made from
    // l and t. One thread keeps loading pages into an arena too small for them, so lanes
    // are unloaded and their pages refilled all the time; the other reads and checks that whatever it
    // is given whole is what it asked for. What this cannot show is that the fences are
    // needed: neither a host nor the emulator's machine reorders as the deck's processor
    // does.
    const Sides = struct {
        var arena: Small = undefined;
        var stop: std.atomic.Value(bool) = .init(false);
        var good: std.atomic.Value(u32) = .init(0);
        var wrong: std.atomic.Value(u32) = .init(0);

        fn stamp(l: u8, t: u32) u8 {
            return @intCast(@as(u32, l) * 64 + t);
        }

        fn deck() void {
            var copy: [Small.page_bytes]u8 = undefined;
            var n: u32 = 0;
            while (!stop.load(.acquire)) : (n +%= 1) {
                const l: u8 = @intCast(n % 2);
                const t = (n / 2) % 20;
                const reading = arena.begin(l, t) orelse continue;
                for (&copy, arena.contents(reading)) |*c, b| c.* = b;
                if (!arena.end(l, t, reading)) continue;
                var whole = true;
                for (copy) |b| whole = whole and b == stamp(l, t);
                _ = (if (whole) &good else &wrong).fetchAdd(1, .monotonic);
            }
        }
    };
    const a = &Sides.arena;
    a.init(&memory);
    Sides.stop.store(false, .release);
    Sides.good.store(0, .release);
    Sides.wrong.store(0, .release);
    const thread = try std.Thread.spawn(.{}, Sides.deck, .{});
    // two lanes reserving eight pages each, over twenty pages of a track each: constant
    // turnover,
    // for at least 20,000 loads and until the other thread has had a read succeed (on a
    // loaded host it may not have run at all in that many)
    for (0..2) |l| _ = a.reserve(@intCast(l), 8);
    var round: u32 = 0;
    while (round < 20_000 or (Sides.good.load(.acquire) == 0 and round < 20_000_000)) : (round += 1) {
        const l: u8 = @intCast(round % 2);
        const t = (round / 2) % 20;
        const taken = switch (a.take(l, t)) {
            // the lane holds all it reserved: its track is unloaded, its pages free, and
            // the next track reserves its eight
            .over_reservation => blk: {
                a.release(l);
                _ = a.reserve(l, 8);
                break :blk a.take(l, t);
            },
            else => |got| got,
        };
        switch (taken) {
            .fresh => |ticket| {
                @memset(a.bytes(ticket).?, Sides.stamp(l, t));
                _ = a.publish(ticket);
            },
            .held => {},
            .filling, .later, .over_reservation => unreachable,
        }
    }
    Sides.stop.store(true, .release);
    thread.join();
    try testing.expectEqual(@as(u32, 0), Sides.wrong.load(.acquire));
    try testing.expect(Sides.good.load(.acquire) > 0);
}
