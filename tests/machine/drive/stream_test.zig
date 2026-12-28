//! A track longer than its lane's share, streamed: the first pass, then the window kept
//! about the playhead by refills (docs/components/deck/spec/files.md, "A track longer than
//! its lane's share"). A binary of its own: its first pass makes 12,000 pages, and the case
//! takes about a minute and a half on the emulator's machine.
const std = @import("std");
const os = @import("os");
const board = @import("board");
const deck = @import("deck");
const far = @import("far");
const bench = @import("bench.zig");
const desktop = @import("desktop.zig");

const testing = std.testing;
const Disk = deck.threads.Disk;
const lane = deck.disk.lane;
const Arena = deck.arena.Deck;

var heard: [4096][2]f32 = undefined;

/// Wait until a lane holds the track of this request, ready: the track.
fn awaitReady(shared: *Disk.Shared, l: u8, request: u32) !lane.Track {
    const until = os.sys.monotonicNs() + 15 * std.time.ns_per_s;
    while (os.sys.monotonicNs() < until) : (far.sleepMs(5)) {
        var said: lane.Said = undefined;
        if (shared.lane[l].read(&said) == null) continue;
        if (said.held == .ready and said.held.ready.request == request) return said.held.ready;
    }
    std.debug.print("lane {d}: request {d} not ready\n", .{ l, request });
    return error.TestUnexpectedResult;
}

/// Wait until a lane says the track of this request is gone from its source.
fn awaitGone(shared: *Disk.Shared, l: u8, request: u32) !void {
    const until = os.sys.monotonicNs() + 15 * std.time.ns_per_s;
    while (os.sys.monotonicNs() < until) : (far.sleepMs(5)) {
        var said: lane.Said = undefined;
        if (shared.lane[l].read(&said) == null) continue;
        if (said.held == .gone and said.held.gone.request == request) return;
    }
    std.debug.print("lane {d}: request {d} not gone\n", .{ l, request });
    return error.TestUnexpectedResult;
}

/// How long the overview may go without a column filling while a first pass makes it: the
/// pass goes on while its columns keep filling, and is stuck when none has for this long.
const still_ns = 15 * std.time.ns_per_s;

/// Wait until every column of a lane's overview of `of` is finished, for as long as its
/// columns keep filling: an error, said with where it stopped, when none has filled for
/// `still_ns` short of the end. The overview last read.
fn awaitOverview(shared: *Disk.Shared, l: u8, of: deck.arena.Loaded) !deck.waveform.Overview {
    var overview: deck.waveform.Overview = .{};
    var filled: u16 = 0;
    var moved = os.sys.monotonicNs();
    while (true) : (far.sleepMs(20)) {
        if (shared.overview[l].read(&overview) != null and std.meta.eql(overview.of, @as(?deck.arena.Loaded, of))) {
            if (overview.filled == deck.waveform.overview.columns) return overview;
            if (overview.filled != filled) {
                filled = overview.filled;
                moved = os.sys.monotonicNs();
            }
        }
        if (os.sys.monotonicNs() - moved > still_ns) {
            std.debug.print("lane {d}: the overview stopped at {d} of {d} columns\n", .{ l, filled, deck.waveform.overview.columns });
            return error.TestUnexpectedResult;
        }
    }
}

/// A deck's report as its thread publishes it: playing `of`, its playhead at page `page`
/// and its cue point at page `cue`.
fn reportAt(of: deck.arena.Loaded, frames: u32, page: u32, cue: u32) deck.engine.Report {
    return .{ .view = .{ .at = .{ .frame = page * 4096 }, .cue = cue * 4096, .of = of, .frames = frames, .tempo = 0, .transport = .stopped }, .clock = .{}, .written = 0, .step = 0, .starved = 0, .phase = .running };
}

/// Pages of the streamed case's track: more than a lane's share, so it is streamed.
const stream_pages = 12_000;
comptime {
    std.debug.assert(stream_pages > Arena.share);
}

/// The value of every frame of page `p` of the streamed case's track, on the left; the
/// right's is its negative.
fn pageValue(p: usize) i16 {
    return @intCast(@as(i32, @intCast(p % 20_000)) - 10_000);
}

/// A 16-bit stereo FLAC at 44,100 Hz of `pages` blocks of 4,096 samples, a page each, every
/// sample of block p `pageValue(p)` on the left and its negative on the right: FLAC's
/// constant subframes, so an 18-minute track is a few hundred kB on the stick and each page
/// says which it is. `other` is added to each page's number for its value: a file as long
/// that sounds different.
fn makeConstantFlac(buf: []u8, pages: u32, other: u32) []const u8 {
    const block = 4096;
    const frames = pages * block;
    @memcpy(buf[0..4], "fLaC");
    buf[4] = 0x80;
    std.mem.writeInt(u24, buf[5..8], 34, .big);
    std.mem.writeInt(u16, buf[8..10], block, .big);
    std.mem.writeInt(u16, buf[10..12], block, .big);
    std.mem.writeInt(u24, buf[12..15], 0, .big);
    std.mem.writeInt(u24, buf[15..18], 0, .big);
    std.mem.writeInt(u64, buf[18..26], (@as(u64, 44_100) << 44) | (@as(u64, 1) << 41) | (@as(u64, 15) << 36) | frames, .big);
    @memset(buf[26..42], 0);
    var at: usize = 42;
    for (0..pages) |p| {
        const number: u32 = @intCast(p);
        const start = at;
        // the sync code and a fixed block size; the size given at the header's end (7), the
        // rate the stream's (0); independent channels (1), 16 bits (4)
        buf[at..][0..4].* = .{ 0xFF, 0xF8, 0x70, 0x18 };
        at += 4;
        // the frame's number, as UTF-8 writes a character
        if (number < 0x80) {
            buf[at] = @intCast(number);
            at += 1;
        } else if (number < 0x800) {
            buf[at..][0..2].* = .{ @intCast(0xC0 | (number >> 6)), @intCast(0x80 | (number & 0x3F)) };
            at += 2;
        } else {
            buf[at..][0..3].* = .{ @intCast(0xE0 | (number >> 12)), @intCast(0x80 | (number >> 6 & 0x3F)), @intCast(0x80 | (number & 0x3F)) };
            at += 3;
        }
        std.mem.writeInt(u16, buf[at..][0..2], block - 1, .big);
        at += 2;
        buf[at] = bench.crc8(buf[start..at]);
        at += 1;
        // two constant subframes, no wasted bits: the value, 16 bits
        const v = pageValue(p + other);
        buf[at] = 0x00;
        std.mem.writeInt(i16, buf[at + 1 ..][0..2], v, .big);
        buf[at + 3] = 0x00;
        std.mem.writeInt(i16, buf[at + 4 ..][0..2], -v, .big);
        at += 6;
        std.mem.writeInt(u16, buf[at..][0..2], bench.crc16(buf[start..at]), .big);
        at += 2;
    }
    return buf[0..at];
}

var stream_file: [42 + stream_pages * 20]u8 = undefined;

/// Whether page `p` of the streamed track is resident and is its own: its first frame's left
/// and its last frame's right the page's value, at 24-bit scale.
fn pageIs(arena: *Arena, of: deck.arena.Loaded, p: u32) !bool {
    if (deck.arena.read.run(Arena, arena, of, p * 4096, &heard) != 0) return false;
    const v: f32 = @floatFromInt(@as(i32, pageValue(p)) * 256);
    try testing.expectEqual(v * deck.arena.sample.scale, heard[0][0]);
    try testing.expectEqual(-v * deck.arena.sample.scale, heard[4095][1]);
    return true;
}

/// How many pages of the streamed track are resident, each its own.
fn pagesHeld(arena: *Arena, of: deck.arena.Loaded) !u32 {
    var held: u32 = 0;
    for (0..stream_pages) |p| held += @intFromBool(try pageIs(arena, of, @intCast(p)));
    return held;
}

/// Wait until every page from `first` up to `end` is resident and its own.
fn awaitPages(arena: *Arena, of: deck.arena.Loaded, first: u32, end: u32, within: u64) !void {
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

test "a track longer than its lane's share is streamed: its first pass keeps the share and makes the whole overview; the window follows the playhead forwards and back, the cue's pages kept wherever the cue is and the pages round each point the deck says, each page its own; its file replaced, nothing of the other is made and what is held stays" {
    var running: bench.Running = undefined;
    try running.begin();
    defer running.end();
    const shared = &running.shared;
    const left = lane.of(.left);
    const arena = running.arena();
    const path = "/run/stick/1/a long set.flac";
    const cue_pages = deck.config.load.stream_cue_pages;
    const window = deck.disk.Loader.window_pages;
    const point_pages = deck.config.load.stream_point_pages;
    const lead = deck.config.load.stream_point_lead_pages;
    const behind = deck.config.load.stream_behind_pages;
    const wait = 60 * std.time.ns_per_s;

    far.stickPlug(.usb_1);
    errdefer far.stickPull(.usb_1);
    _ = try bench.awaitState(shared, .usb_1, .present);
    try bench.clearRoot("/run/stick/1");
    try bench.putFile(path, makeConstantFlac(&stream_file, stream_pages, 0));
    try bench.forgetFiles();
    const began = os.sys.monotonicNs();
    try bench.loadNamed(shared, .left, 71, .{ .drive = .usb_1 }, path["/run/stick/1/".len..]);
    const ready = try awaitReady(shared, left, 71);
    try testing.expectEqual(@as(u32, stream_pages * 4096), ready.frames);

    // the first pass: the whole overview made, the share kept and nothing past it. It goes on
    // while its columns keep filling, however slow the machine
    const overview = try awaitOverview(shared, left, ready.loaded);
    std.debug.print("the streamed track's first pass: {d} ms\n", .{(os.sys.monotonicNs() - began) / std.time.ns_per_ms});
    // the last column holds the last page's value: the pages past the share were made for it
    try testing.expect(overview.columns[deck.waveform.overview.columns - 1].peak != 0);
    for ([_]u32{ 0, cue_pages, Arena.share - 1 }) |p| try testing.expect(try pageIs(arena, ready.loaded, p));
    try testing.expect(!try pageIs(arena, ready.loaded, Arena.share));
    try testing.expect(!try pageIs(arena, ready.loaded, stream_pages - 1));

    // the playhead near the end, the cue at the track's start: the window is the track's
    // last pages, made from the playhead on and then behind it; the pages before the window
    // are given up, the cue's kept
    const far_page = stream_pages - 500;
    running.reports[0].publish(&reportAt(ready.loaded, ready.frames, far_page, 0));
    const last_window = stream_pages - window;
    try awaitPages(arena, ready.loaded, far_page, stream_pages, wait);
    try awaitPages(arena, ready.loaded, last_window, stream_pages, wait);
    try testing.expect(!try pageIs(arena, ready.loaded, last_window - 1));
    try testing.expect(!try pageIs(arena, ready.loaded, cue_pages));
    try awaitPages(arena, ready.loaded, 0, cue_pages, 0);

    // a jump back into what was given up: the window from the track's start again
    const back_page = cue_pages + behind / 2;
    running.reports[0].publish(&reportAt(ready.loaded, ready.frames, back_page, 0));
    try awaitPages(arena, ready.loaded, back_page, back_page + 1, wait);
    try awaitPages(arena, ready.loaded, 0, window, wait);
    try testing.expect(!try pageIs(arena, ready.loaded, window));
    try testing.expect(!try pageIs(arena, ready.loaded, stream_pages - 1));

    // the cue marked at page 700, where the deck stands; the playhead then near the end:
    // the cue's pages stay, outside the window, and the track's start goes
    const cue_page = 700;
    running.reports[0].publish(&reportAt(ready.loaded, ready.frames, cue_page, cue_page));
    far.sleepMs(200);
    running.reports[0].publish(&reportAt(ready.loaded, ready.frames, far_page, cue_page));
    try awaitPages(arena, ready.loaded, last_window, stream_pages, wait);
    try awaitPages(arena, ready.loaded, cue_page, cue_page + cue_pages, 0);
    for ([_]u32{ 0, cue_page - 1, cue_page + cue_pages, last_window - 1 }) |p| try testing.expect(!try pageIs(arena, ready.loaded, p));
    // CUE: the deck back on its cue finds it resident at once
    running.reports[0].publish(&reportAt(ready.loaded, ready.frames, cue_page, cue_page));
    try testing.expect(try pageIs(arena, ready.loaded, cue_page));

    // the deck on its cue still, its window the track's start again (to page 8,060 or so):
    // the refill for it has begun once the page after the cue's, given up before, is made
    // again, and has given up what the last window held past this one. The deck then says a
    // hot cue at page 9,000 and a stored loop from page 10,500, both past the window: each
    // one's pages are made and kept, from a second before the point for fifteen, and
    // nothing beside them
    try awaitPages(arena, ready.loaded, cue_page + cue_pages, cue_page + cue_pages + 1, wait);
    const hot_page = 9_000;
    const loop_page = 10_500;
    comptime {
        std.debug.assert(cue_page + window < hot_page - lead);
    }
    var marked: deck.engine.report.Points = .{ .of = ready.loaded };
    marked.hot[2] = hot_page * 4096;
    marked.loops[0] = .{ .in = loop_page * 4096, .out = (loop_page + 10) * 4096 };
    running.points[0].publish(&marked);
    try awaitPages(arena, ready.loaded, hot_page - lead, hot_page - lead + point_pages, 2 * wait);
    try awaitPages(arena, ready.loaded, loop_page - lead, loop_page - lead + point_pages, wait);
    for ([_]u32{ hot_page - lead - 1, hot_page - lead + point_pages, loop_page - lead - 1, loop_page - lead + point_pages, stream_pages - 1 }) |p| try testing.expect(!try pageIs(arena, ready.loaded, p));
    // the hot cue cleared and another set, at page 11,000: the new one's pages are made, the
    // cleared one's given up, the stored loop's kept
    const moved_page = 11_000;
    marked.hot[2] = null;
    marked.hot[5] = moved_page * 4096;
    running.points[0].publish(&marked);
    try awaitPages(arena, ready.loaded, moved_page - lead, moved_page - lead + point_pages, wait);
    try testing.expect(!try pageIs(arena, ready.loaded, hot_page));
    try awaitPages(arena, ready.loaded, loop_page - lead, loop_page - lead + point_pages, 0);
    // another load's points are none of this track's: its pages go at the next refill, here
    // the one the playhead's jump back to the track's start asks
    marked.of = .{ .lane = ready.loaded.lane, .load = ready.loaded.load +% 1 };
    running.points[0].publish(&marked);
    running.reports[0].publish(&reportAt(ready.loaded, ready.frames, 0, cue_page));
    try awaitPages(arena, ready.loaded, 0, cue_page, wait);
    for ([_]u32{ moved_page, loop_page }) |p| try testing.expect(!try pageIs(arena, ready.loaded, p));
    // still the load the deck was given, and ready
    try testing.expect(arena.isLoaded(ready.loaded));
    _ = try awaitReady(shared, left, 71);

    // the window whole, so nothing of the file is being read; the file then replaced by one
    // as long that sounds different, and the playhead near the end, which asks a refill: the
    // lane says its track is gone, none of the other file is made, and every page held is
    // still the track's
    try awaitPages(arena, ready.loaded, 0, window, wait);
    try bench.putFile(path, makeConstantFlac(&stream_file, stream_pages, 1));
    // 1 December 2026, in seconds since 1970
    try bench.stampFile(path, 1_796_083_200);
    running.reports[0].publish(&reportAt(ready.loaded, ready.frames, far_page, cue_page));
    try awaitGone(shared, left, 71);
    try testing.expect(arena.isLoaded(ready.loaded));
    try awaitPages(arena, ready.loaded, 0, window, 0);
    const held = try pagesHeld(arena, ready.loaded);
    // and the playhead moved again asks nothing more of it
    running.reports[0].publish(&reportAt(ready.loaded, ready.frames, window + behind, cue_page));
    far.sleepMs(500);
    try testing.expectEqual(held, try pagesHeld(arena, ready.loaded));
    try testing.expect(!try pageIs(arena, ready.loaded, far_page));

    try bench.takeFile(path);
    far.stickPull(.usb_1);
    _ = try bench.awaitState(shared, .usb_1, .absent);
}

/// Pages of the desktop's streamed track: more than a lane's share, by fewer than the
/// stick's, since every one of its bytes crosses the link.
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
    try desktop.load(shared, .left, 81, &page, 0);
    const ready = try awaitReady(shared, left, 81);
    try testing.expectEqual(@as(u32, form_pages * 4096), ready.frames);
    const overview = try awaitOverview(shared, left, ready.loaded);
    std.debug.print("the desktop's streamed track's first pass: {d} ms\n", .{(os.sys.monotonicNs() - began) / std.time.ns_per_ms});
    try testing.expect(overview.columns[deck.waveform.overview.columns - 1].peak != 0);
    try awaitPages(arena, ready.loaded, 0, Arena.share, 0);
    try testing.expect(!try pageIs(arena, ready.loaded, Arena.share));

    // the playhead near the end: the pages past the share are made from the file's middle,
    // no more of it read than they and one read past them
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
    try awaitGone(shared, left, 81);
    try testing.expect(!try pageIs(arena, ready.loaded, far_page));
    try awaitPages(arena, ready.loaded, 0, cue_pages, 0);
}
