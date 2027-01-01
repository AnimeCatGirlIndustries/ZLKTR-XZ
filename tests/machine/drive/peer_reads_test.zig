//! A desktop's files read with several requests in flight, their replies in an order the case
//! gives (spec/files.md, "Several reads in flight from a peer"). The far end keeps the reads
//! of one file, so each step waits for what the deck has asked and never for a time.
const std = @import("std");
const os = @import("os");
const deck = @import("deck");
const far = @import("far");
const bench = @import("bench.zig");
const desktop = @import("desktop.zig");
const lanes = @import("lanes.zig");
const tracks = @import("tracks.zig");

const linux = std.os.linux;
const testing = std.testing;
const lane = deck.disk.lane;
const awaitLane = lanes.awaitLane;
const peer_reads = deck.config.load.peer_reads;

/// Longer than the load window, so that the window is moved on the way, and a track's first
/// two seconds are well before its middle.
const long_frames = 30 * 44_100;
const other_frames = 4 * 44_100;
/// What lies before the third file's audio: more than the first read and the four after it, so
/// that its header is not whole with them kept.
const before_audio = 8 * 65_536;

var long_bytes: [tracks.wavBytes(long_frames)]u8 = undefined;
var other_bytes: [tracks.wavBytes(other_frames)]u8 = undefined;
var late_bytes: [tracks.wavBytes(44_100) + before_audio]u8 = undefined;

const long = 0;
const other = 1;
const late = 2;

/// A WAV whose `fmt ` and `data` chunks come after one of `before_audio` bytes.
fn makeLate() []const u8 {
    const wav = tracks.makeWav(late_bytes[before_audio..], 44_100, 44_100);
    var head: [12]u8 = wav[0..12].*;
    std.mem.writeInt(u32, head[4..8], @intCast(late_bytes.len - 8), .little);
    @memset(late_bytes[0 .. before_audio + 12], 0);
    late_bytes[0..12].* = head;
    late_bytes[12..16].* = "JUNK".*;
    std.mem.writeInt(u32, late_bytes[16..20], before_audio - 8, .little);
    return &late_bytes;
}

var session: desktop.Session = undefined;

/// Wait until the far end keeps as many reads as a load has in flight.
fn awaitHeld() !void {
    const until = os.sys.monotonicNs() + lanes.within_ns;
    while (session.end.far.holding.load(.acquire) != peer_reads) : (far.sleepMs(2)) {
        if (os.sys.monotonicNs() < until) continue;
        std.debug.print("{d} reads are kept, not {d}\n", .{ session.end.far.holding.load(.acquire), peer_reads });
        return error.TestUnexpectedResult;
    }
}

test "a desktop's file is read with four requests in flight: answered in no order, it is whole and right; a second deck's file is then asked for first; one let go of with its replies already sent, none is taken for the next's; the desktop gone with four in flight before a header is whole, the load is refused and the track held stays" {
    const files = [_]desktop.File{
        .{ .name = "a long.wav", .bytes = .{ .held = tracks.makeWav(&long_bytes, 44_100, long_frames) } },
        .{ .name = "b other.wav", .bytes = .{ .held = tracks.makeOther(&other_bytes, other_frames) } },
        .{ .name = "c late.wav", .bytes = .{ .held = makeLate() } },
    };
    try session.begin(&files);
    defer session.finish();
    const shared = &session.running.shared;
    const arena = session.running.arena();
    const end = &session.end.far;
    const left = lane.of(.left);
    const right = lane.of(.right);

    // the first ready, and its reads from its second megabyte on kept
    end.held_file = long;
    end.hold_from = 1024 * 1024;
    end.hold.store(true, .release);
    var page = try desktop.enterAudio(shared);
    try testing.expectEqualStrings("a long.wav", page.rows[long].name.slice());
    try testing.expectEqualStrings("c late.wav", page.rows[late].name.slice());
    try desktop.load(shared, .left, 1, &page, long);
    const first = (try awaitLane(shared, left, .ready, 1)).held.ready;
    try awaitHeld();

    // a folder is listed beside them
    page = try bench.browse(shared, .{ .refresh = page.generation }, page.generation);
    try testing.expectEqual(@as(u8, files.len), page.count);

    // the second asked, and the first's let go of, the last asked answered first: from the
    // second's first read until its two seconds are there, the far end is asked for the
    // first's no more than are in flight at once
    try desktop.load(shared, .right, 2, &page, other);
    _ = try awaitLane(shared, right, .loading, 2);
    end.hold.store(false, .release);
    const second = (try awaitLane(shared, right, .ready, 2)).held.ready;
    const ready_bytes = tracks.wavBytes(deck.config.load.ready_pages * 4096);
    const needed = (ready_bytes + deck.config.load.peer_read_bytes - 1) / deck.config.load.peer_read_bytes;
    const reads = end.reads[0..end.read_count.load(.acquire)];
    var of_second: usize = 0;
    var of_first: usize = 0;
    for (reads[std.mem.indexOfScalar(u8, reads, other).?..]) |file| {
        if (file == other) of_second += 1 else of_first += 1;
        if (of_second == needed) break;
    }
    try testing.expectEqual(needed, of_second);
    try testing.expect(of_first <= peer_reads);
    _ = try lanes.awaitOverview(shared, left, first.loaded);
    _ = try lanes.awaitOverview(shared, right, second.loaded);
    try lanes.expectTone(arena, first.loaded, 0, long_frames, long_frames);
    try lanes.expectTone(arena, second.loaded, tracks.other_from, other_frames, other_frames);

    // one committed and not ready, let go of: its four replies are sent as the deck gives
    // them up. The next two take its place and the one beside it, and each is its own file's
    end.hold_from = 1;
    end.answer_at_flush = true;
    end.hold.store(true, .release);
    try desktop.load(shared, .left, 3, &page, long);
    try awaitHeld();
    try desktop.load(shared, .left, 4, &page, other);
    const after = (try awaitLane(shared, left, .ready, 4)).held.ready;
    _ = try lanes.awaitOverview(shared, left, after.loaded);
    try lanes.expectTone(arena, after.loaded, tracks.other_from, other_frames, other_frames);
    end.hold.store(false, .release);
    try desktop.load(shared, .left, 5, &page, long);
    const again = (try awaitLane(shared, left, .ready, 5)).held.ready;
    _ = try lanes.awaitOverview(shared, left, again.loaded);
    try lanes.expectTone(arena, again.loaded, 0, long_frames, long_frames);

    // the header not whole with four in flight, and the desktop goes
    end.held_file = late;
    end.answer_at_flush = false;
    end.hold.store(true, .release);
    try desktop.load(shared, .left, 6, &page, late);
    try awaitHeld();
    _ = linux.shutdown(session.end.connection.load(.acquire), linux.SHUT.RDWR);
    const refused = try awaitLane(shared, left, .refused, 6);
    try testing.expectEqual(deck.core.Refusal.no_stick, refused.asked.refused.why);
    _ = try awaitLane(shared, left, .gone, 5);
    try lanes.expectTone(arena, again.loaded, 0, long_frames, long_frames);
}

test "the desktop gone with four reads in flight after a file's header, its track not yet ready: the load is refused and the lane holds none" {
    const files = [_]desktop.File{.{ .name = "a long.wav", .bytes = .{ .held = tracks.makeWav(&long_bytes, 44_100, long_frames) } }};
    try session.begin(&files);
    defer session.finish();
    const shared = &session.running.shared;
    const end = &session.end.far;
    // the first read answered, which the header is in, and no other
    end.held_file = long;
    end.hold.store(true, .release);
    const page = try desktop.enterAudio(shared);
    try desktop.load(shared, .left, 1, &page, long);
    try awaitHeld();
    _ = linux.shutdown(session.end.connection.load(.acquire), linux.SHUT.RDWR);
    const refused = try awaitLane(shared, lane.of(.left), .refused, 1);
    try testing.expectEqual(deck.core.Refusal.no_stick, refused.asked.refused.why);
    try testing.expectEqual(lane.Held.none, refused.held);
}
