//! A desktop's converted track longer than its lane's share, streamed
//! (docs/components/deck/spec/files.md, "A file already in the page form"). An area of its
//! own: its first pass brings every byte of 275 MB over the loopback, sealed at one end and
//! opened at the other, which takes the emulator's machine minutes.
const std = @import("std");
const os = @import("os");
const deck = @import("deck");
const desktop = @import("desktop.zig");
const lanes = @import("lanes.zig");
const streaming = @import("streaming.zig");

const testing = std.testing;
const lane = deck.disk.lane;
const Arena = deck.arena.Deck;
const reportAt = streaming.reportAt;
const pageValue = streaming.pageValue;
const pageIs = streaming.pageIs;
const awaitPages = streaming.awaitPages;

/// Pages of the desktop's streamed track: more than a lane's share, by few, since every
/// one of its bytes crosses the link.
const form_pages = Arena.share + 300;
const form_layout: deck.core.audio.form.Layout = .{ .frames = form_pages * 4096, .waveform = false };

/// The bytes of a page-form file of `form_pages` pages, each frame its page's `pageValue`: made
/// as they are read, 275 MB being more than the machine holds.
fn formBytes(offset: u64, into: []u8) void {
    const audio_offset = comptime form_layout.audioOffset();
    const head = comptime form_layout.head(.{ .converter = 1, .version = 1, .rate = 44_100, .frames = form_layout.frames }) ++ form_layout.dataHead();
    comptime std.debug.assert(head.len == audio_offset);
    var i: usize = 0;
    while (i < into.len and offset + i < audio_offset) : (i += 1) into[i] = head[@intCast(offset + i)];
    while (i < into.len) {
        const at = offset + i - audio_offset;
        const v = @as(i24, pageValue(@intCast(at / Arena.page_bytes))) * 256;
        var frame: [6]u8 = undefined;
        std.mem.writeInt(i24, frame[0..3], v, .little);
        std.mem.writeInt(i24, frame[3..6], -v, .little);
        const end = @min(into.len, i + @as(usize, @intCast(Arena.page_bytes - at % Arena.page_bytes)));
        for (into[i..end], @as(usize, @intCast(at % 6))..) |*b, k| b.* = frame[k % 6];
        i = end;
    }
}

var session: desktop.Session = undefined;

test "a desktop's converted track longer than its lane's share: streamed as any other, a refill reading its pages' own bytes and nothing before them; its file grown, nothing more of it is made and what is held stays" {
    const cue_pages = deck.config.load.stream_cue_pages;
    const window = deck.disk.Loader.window_pages;
    const wait = 60 * std.time.ns_per_s;
    var files = [_]desktop.File{.{ .name = "a long set.wav", .bytes = .{ .made = .{ .len = form_layout.size(), .at = formBytes } } }};
    try session.begin(&files);
    defer session.finish();
    const shared = &session.running.shared;
    const left = lane.of(.left);
    const arena = session.running.arena();
    const given = &session.end.far.given;

    const page = try desktop.enterAudio(shared);
    const began = os.sys.monotonicNs();
    try desktop.load(shared, .left, &page, 0);
    const ready = (try lanes.awaitLane(shared, left, .ready)).held.ready;
    try testing.expectEqual(@as(u32, form_pages * 4096), ready.frames);
    const overview = try lanes.awaitOverview(shared, left, ready.loaded);
    std.debug.print("the desktop's streamed track's first pass: {d} ms\n", .{(os.sys.monotonicNs() - began) / std.time.ns_per_ms});
    try testing.expect(overview.columns[deck.core.constants.waveform.overview_columns - 1].peak != 0);
    try awaitPages(arena, ready.loaded, 0, Arena.share, 0);
    try testing.expect(!try pageIs(arena, ready.loaded, Arena.share));

    // the playhead near the end: the pages past the share are made from the file's middle
    // and nothing before it is read
    const far_page = form_pages - 100;
    const last_window = form_pages - window;
    const before = given.load(.acquire);
    session.running.reports[0].publish(&reportAt(ready.loaded, ready.frames, far_page, 0));
    try awaitPages(arena, ready.loaded, last_window, form_pages, wait);
    try awaitPages(arena, ready.loaded, 0, cue_pages, 0);
    try testing.expect(!try pageIs(arena, ready.loaded, last_window - 1));
    // two runs: from the playhead on, then the rest of what was past the share, whose reads
    // may be a window ahead of the pages they end with
    try testing.expect(given.load(.acquire) - before <= 300 * Arena.page_bytes + 2 * deck.config.load.window_bytes);

    // back at the start, then the file grown and the playhead at the end again: the refill's
    // open finds it is not the file loaded
    session.running.reports[0].publish(&reportAt(ready.loaded, ready.frames, cue_pages, 0));
    try awaitPages(arena, ready.loaded, 0, window, wait);
    files[0].grown.store(1, .release);
    session.running.reports[0].publish(&reportAt(ready.loaded, ready.frames, far_page, 0));
    _ = try lanes.awaitLane(shared, left, .gone);
    try testing.expect(!try pageIs(arena, ready.loaded, far_page));
    try awaitPages(arena, ready.loaded, 0, cue_pages, 0);
}
