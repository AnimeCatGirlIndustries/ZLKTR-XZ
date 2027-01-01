//! A track loaded: a file the test writes to the runner's stick, chosen in the browser and
//! asked for as LOAD asks, read and made into the arena by the disk thread, and said to be
//! ready; its frames read back from the arena as a deck reads them.
const std = @import("std");
const os = @import("os");
const board = @import("board");
const deck = @import("deck");
const far = @import("far");
const bench = @import("bench.zig");
const tracks = @import("tracks.zig");
const lanes = @import("lanes.zig");

const linux = std.os.linux;
const testing = std.testing;
const Disk = deck.threads.Disk;
const lane = deck.disk.lane;
const Arena = deck.arena.Deck;
const Said = lanes.Said;
const stateOf = lanes.stateOf;
const saidOf = lanes.saidOf;
const awaitLane = lanes.awaitLane;
const awaitOverview = lanes.awaitOverview;
const awaitMarks = lanes.awaitMarks;
const within_ns = lanes.within_ns;
const sampleOf = tracks.sampleOf;
const makeWav = tracks.makeWav;
const makeAiff = tracks.makeAiff;
const makeFlac = tracks.makeFlac;
const makeMp3 = tracks.makeMp3;
const makeMpeg2 = tracks.makeMpeg2;

/// Ask the disk thread, as the controls thread will: a request pushed, then its wake.
fn ask(shared: *Disk.Shared, request: deck.disk.Request) !void {
    try testing.expect(shared.requests.push(&request));
    os.sys.signal(shared.wake);
}

/// Whether every frame of a track's page is resident.
fn resident(arena: *Arena, of: deck.arena.Loaded, page: u32) bool {
    return deck.arena.read.run(Arena, arena, of, page * 4096, &heard) == 0;
}

/// A deck's report as its thread publishes it: playing `of`, its playhead at `frame`.
fn reportAt(of: deck.arena.Loaded, frames: u32, frame: u32) deck.engine.Report {
    return .{ .view = .{ .at = .{ .frame = frame }, .of = of, .frames = frames, .tempo = 0, .transport = .stopped }, .clock = .{}, .written = 0, .step = 0, .starved = 0, .phase = .running };
}

const Rows = struct {
    const View = deck.waveform.Detail;
    const count = View.count;
    const row_frames = deck.waveform.detail.row_frames;
};

/// Wait until a lane's detail window is of this load, starts at `first` and has every row
/// made; the window last read.
fn awaitRows(shared: *Disk.Shared, l: u8, of: deck.arena.Loaded, first: u32) !Rows.View {
    const until = os.sys.monotonicNs() + within_ns;
    var view: Rows.View = undefined;
    var seen = false;
    while (os.sys.monotonicNs() < until) {
        if (shared.detail[l].read(&view) != null) {
            seen = true;
            if (view.of != null and @as(u32, @bitCast(view.of.?)) == @as(u32, @bitCast(of)) and view.first == first and view.made.count() == Rows.count) return view;
        }
        far.sleepMs(5);
    }
    if (seen) std.debug.print("detail of lane {d}: wanted from row {d} all made, last from {d} with {d} made\n", .{ l, first, view.first, view.made.count() });
    return error.TestUnexpectedResult;
}

/// Every row of a window before the track's `track_rows`
/// says the largest sample of the tone's frames in it, as the arena holds them; past the
/// track's end, silence.
fn expectRows(view: *const Rows.View, track_rows: u32) !void {
    for (0..Rows.count) |i| {
        const row: u32 = view.first + @as(u32, @intCast(i));
        var peak: f32 = 0;
        if (row < track_rows) for (row * Rows.row_frames..(row + 1) * Rows.row_frames) |f| {
            peak = @max(peak, @abs(@as(f32, @floatFromInt(@as(i32, sampleOf(f)) * 256)) * deck.arena.sample.scale));
        };
        const level: u8 = @intFromFloat(@min(255.0, peak * 256.0));
        try testing.expectEqual(level, view.columns[i].peak);
    }
}

/// Three seconds at the arena's rate: 33 pages, more than a track is ready on.
const tone_frames = 3 * 44_100;
/// Eight seconds: 87 pages, which a slowed stick takes seconds to give.
const long_frames = 8 * 44_100;
var file_bytes: [44 + long_frames * 4]u8 = undefined;
var heard: [4096][2]f32 = undefined;

test "LOAD of a WAV chosen on the stick: exactly that file is loaded and ready; its frames in the arena are the file's, its overview fills, and unloaded its lane is empty" {
    var running: bench.Running = undefined;
    try running.begin();
    defer running.end();
    const shared = &running.shared;
    const left = lane.of(.left);

    try testing.expectEqual(Said.empty, stateOf(saidOf(shared, left).?));
    far.stickPlug(.usb_1);
    // a case that fails leaves no stick in for the next
    errdefer far.stickPull(.usb_1);
    _ = try bench.awaitState(shared, .usb_1, .present);
    // the drive's root, made in the other order than its names': the tone; a file that is
    // no audio, whose name comes before it; and a directory whose name comes before both.
    // The tone is chosen: nothing else of the root is tried
    try bench.putFile("/run/stick/1/a tone.wav", makeWav(&file_bytes, 44_100, tone_frames));
    try bench.putFile("/run/stick/1/0 notes.txt", "not a wave file");
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.mkdir("/run/stick/1/+ folder.wav", 0o755)));

    try bench.loadNamed(shared, .left, 2, .{ .drive = .usb_1 }, "a tone.wav");
    const ready = (try awaitLane(shared, left, .ready, 2)).held.ready;
    try testing.expectEqual(@as(u32, 2), ready.request);
    try testing.expectEqual(@as(u32, tone_frames), ready.frames);
    try testing.expectEqualStrings("a tone.wav", ready.name.slice());
    // the other deck's lane is untouched
    try testing.expectEqual(Said.empty, stateOf(saidOf(shared, lane.of(.right)).?));

    // ready: the track's first two seconds are resident, read as a deck reads them
    const arena = running.arena();
    try testing.expectEqual(@as(u32, 0), deck.arena.read.run(Arena, arena, ready.loaded, 0, &heard));
    for (heard[0..4096], 0..) |frame, i| {
        const want: f32 = @as(f32, @floatFromInt(@as(i32, sampleOf(i)) * 256)) * deck.arena.sample.scale;
        try testing.expectEqual(want, frame[0]);
        try testing.expectEqual(-want, frame[1]);
    }

    // and the rest follows: the overview's columns fill to the track's end
    const overview = try awaitOverview(shared, left, null);
    try testing.expectEqual(@as(?deck.arena.Loaded, ready.loaded), overview.of);
    // a column is 129 of the tone's frames, and says the largest of them: the first begins
    // at the saw's bottom, -10,000 of 32,768; the middle one at frame 66,150, where the saw
    // is at -3,850
    try testing.expectEqual(@as(u8, 78), overview.columns[0].peak);
    try testing.expectEqual(@as(u8, 30), overview.columns[deck.waveform.overview.columns / 2].peak);
    // every frame of it is resident now, to its last
    const last_page = (tone_frames - 1) / 4096 * 4096;
    try testing.expectEqual(@as(u32, 0), deck.arena.read.run(Arena, arena, ready.loaded, last_page, heard[0 .. tone_frames - last_page]));
    const last = tone_frames - 1;
    try testing.expectEqual(@as(f32, @floatFromInt(@as(i32, sampleOf(last)) * 256)) * deck.arena.sample.scale, heard[last - last_page][0]);

    // the stick is left as it was found
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.rmdir("/run/stick/1/+ folder.wav")));
    try bench.takeFile("/run/stick/1/0 notes.txt");
    try bench.takeFile("/run/stick/1/a tone.wav");

    // ejected as asked: let go and unmounted, still in its socket, the browser's first page
    // saying so; then pulled
    try ask(shared, .{ .eject = .{ .socket = .usb_1 } });
    _ = try bench.awaitState(shared, .usb_1, .ejected);
    try testing.expect(!bench.mountedAt("/run/stick/1"));
    const said_by = os.sys.monotonicNs() + within_ns;
    var first = try bench.awaitPage(shared, null);
    while ((first.place != null or first.rows[0].what.drive != .ejected) and os.sys.monotonicNs() < said_by) : (far.sleepMs(5)) first = try bench.awaitPage(shared, null);
    try testing.expect(first.place == null and first.rows[0].what.drive == .ejected);
    far.stickPull(.usb_1);
    _ = try bench.awaitState(shared, .usb_1, .absent);
}

test "a file at 48,000 Hz is converted as it is loaded: its length is in the arena's frames; a file that is no audio is refused with why; a drive pulled under a loaded track leaves it gone" {
    var running: bench.Running = undefined;
    try running.begin();
    defer running.end();
    const shared = &running.shared;
    const right = lane.of(.right);

    far.stickPlug(.usb_2);
    errdefer far.stickPull(.usb_2);
    _ = try bench.awaitState(shared, .usb_2, .present);
    try bench.clearRoot("/run/stick/2");

    // a file that is no container the loader takes, chosen: nothing is loaded, and why is said
    try bench.putFile("/run/stick/2/readme.txt", "no audio here");
    try bench.loadNamed(shared, .right, 5, .{ .drive = .usb_2 }, "readme.txt");
    const refused = (try awaitLane(shared, right, .refused, 5)).asked.refused;
    try testing.expectEqual(@as(u32, 5), refused.request);
    try testing.expectEqual(deck.core.Refusal.unknown_format, refused.why);

    // a second of the tone at 48,000 Hz: 44,100 of the arena's frames
    try bench.putFile("/run/stick/2/b at 48.wav", makeWav(&file_bytes, 48_000, 48_000));
    try bench.loadNamed(shared, .right, 6, .{ .drive = .usb_2 }, "b at 48.wav");
    const ready = (try awaitLane(shared, right, .ready, 6)).held.ready;
    try testing.expectEqual(@as(u32, 6), ready.request);
    try testing.expectEqual(@as(u32, 44_100), ready.frames);
    try testing.expectEqualStrings("b at 48.wav", ready.name.slice());
    // resident from its start, and not silence
    try testing.expectEqual(@as(u32, 0), deck.arena.read.run(Arena, running.arena(), ready.loaded, 0, &heard));
    var loudest: f32 = 0;
    for (heard) |frame| loudest = @max(loudest, @abs(frame[0]));
    try testing.expect(loudest > 0.25 and loudest < 0.35);

    // a LOAD of a file that is refused over it: the lane says why and still holds the
    // track, which still reads
    try bench.loadNamed(shared, .right, 7, .{ .drive = .usb_2 }, "readme.txt");
    const kept = try awaitLane(shared, right, .refused, 7);
    try testing.expectEqual(deck.core.Refusal.unknown_format, kept.asked.refused.why);
    try testing.expectEqual(@as(u32, 6), kept.held.ready.request);
    try testing.expectEqual(@as(?deck.arena.Loaded, ready.loaded), kept.held.ready.loaded);
    try testing.expectEqual(@as(u32, 0), deck.arena.read.run(Arena, running.arena(), ready.loaded, 0, &heard));

    // pulled, with no word: the lane says its track is gone, and what is resident still reads
    far.stickPull(.usb_2);
    const gone = (try awaitLane(shared, right, .gone, 6)).held.gone;
    try testing.expectEqual(@as(u32, 6), gone.request);
    try testing.expectEqual(@as(u32, 0), deck.arena.read.run(Arena, running.arena(), gone.loaded, 0, heard[0..1024]));
    _ = try bench.awaitState(shared, .usb_2, .absent);
}

test "a drive ejected with a change owed it while a slow load reads it: the change is saved, and the load is let go unfinished, not waited for" {
    var held: deck.core.rt.Published(deck.disk.preferences.Preferences) = .{};
    held.publish(&.{});
    var running: bench.Running = undefined;
    try running.beginWith(.{ .held = &held });
    defer running.end();
    const shared = &running.shared;
    const left = lane.of(.left);

    far.stickPlug(.usb_1);
    errdefer far.stickPull(.usb_1);
    _ = try bench.awaitState(shared, .usb_1, .present);
    try bench.putFile("/run/stick/1/a long tone.wav", makeWav(&file_bytes, 44_100, long_frames));
    try bench.slowStick(.usb_1, "/run/stick/1/a long tone.wav", 200_000);
    try bench.loadNamed(shared, .left, 12, .{ .drive = .usb_1 }, "a long tone.wav");
    const ready = (try awaitLane(shared, left, .ready, 12)).held.ready;

    var changed: deck.disk.preferences.Preferences = .{};
    changed.deck[1].brake_ms = 700;
    held.publish(&changed);
    try ask(shared, .{ .eject = .{ .socket = .usb_1 } });
    _ = try bench.awaitState(shared, .usb_1, .ejected);
    _ = try awaitLane(shared, left, .gone, 12);
    try testing.expect(!resident(running.arena(), ready.loaded, (long_frames - 1) / 4096));

    // in again: the change is on it
    far.stickSlow(.usb_1, 0, 0);
    far.stickPull(.usb_1);
    _ = try bench.awaitState(shared, .usb_1, .absent);
    far.stickPlug(.usb_1);
    _ = try bench.awaitState(shared, .usb_1, .present);
    var buf: [64]u8 = undefined;
    try testing.expectEqualStrings("deck2.vinyl.brake_ms = 700\n", os.sys.readFile("/run/stick/1/deck.conf", &buf).whole);
    try bench.takeFile("/run/stick/1/a long tone.wav");
    try bench.takeFile("/run/stick/1/deck.conf");
    far.stickPull(.usb_1);
    _ = try bench.awaitState(shared, .usb_1, .absent);
}

test "a stick that is write-protected is a drive: its settings are read, a track on it loads whole, a setting changed is not written to it, and an eject lets it go" {
    var held: deck.core.rt.Published(deck.disk.preferences.Preferences) = .{};
    held.publish(&.{});
    var running: bench.Running = undefined;
    try running.beginWith(.{ .held = &held });
    var going = true;
    defer if (going) running.end();
    const shared = &running.shared;
    const left = lane.of(.left);

    // a track and settings put on it while it could be written
    far.stickPlug(.usb_1);
    errdefer far.stickPull(.usb_1);
    _ = try bench.awaitState(shared, .usb_1, .present);
    try bench.putFile("/run/stick/1/a tone.wav", makeWav(&file_bytes, 44_100, tone_frames));
    try bench.putFile("/run/stick/1/deck.conf", "deck2.vinyl.brake_ms = 700\n");
    far.stickPull(.usb_1);
    _ = try bench.awaitState(shared, .usb_1, .absent);
    const before = shared.read.generation();

    far.stickPlugProtected(.usb_1);
    // said with the state, in one value
    try testing.expectEqual(deck.disk.preferences.Saving.read_only, (try bench.awaitDrive(shared, .usb_1, .present)).saving);
    var read: deck.disk.preferences.Preferences = undefined;
    const read_by = os.sys.monotonicNs() + within_ns;
    while ((shared.read.read(&read) orelse before) == before) : (far.sleepMs(5)) {
        if (os.sys.monotonicNs() >= read_by) return error.TestUnexpectedResult;
    }
    try testing.expectEqual(@as(u16, 700), read.deck[1].brake_ms);
    try bench.loadNamed(shared, .left, 13, .{ .drive = .usb_1 }, "a tone.wav");
    const ready = (try awaitLane(shared, left, .ready, 13)).held.ready;
    _ = try awaitOverview(shared, left, ready.loaded);
    try testing.expect(resident(running.arena(), ready.loaded, (tone_frames - 1) / 4096));

    // an eject with a change owed: there is nowhere to write it, and nothing waits for it
    var changed = read;
    changed.deck[1].brake_ms = 900;
    held.publish(&changed);
    try ask(shared, .{ .eject = .{ .socket = .usb_1 } });
    _ = try bench.awaitState(shared, .usb_1, .ejected);
    far.stickPull(.usb_1);
    _ = try bench.awaitState(shared, .usb_1, .absent);

    // writable again, met by a program with nothing owed: what it said it says still
    running.end();
    going = false;
    try running.begin();
    going = true;
    far.stickPlug(.usb_1);
    _ = try bench.awaitState(shared, .usb_1, .present);
    var buf: [64]u8 = undefined;
    try testing.expectEqualStrings("deck2.vinyl.brake_ms = 700\n", os.sys.readFile("/run/stick/1/deck.conf", &buf).whole);
    try bench.takeFile("/run/stick/1/a tone.wav");
    try bench.takeFile("/run/stick/1/deck.conf");
    far.stickPull(.usb_1);
    _ = try bench.awaitState(shared, .usb_1, .absent);
}

test "a setting changed with a write-protected stick in USB 1 and one that takes writes in USB 2, no settings on either: saved to USB 2" {
    var held: deck.core.rt.Published(deck.disk.preferences.Preferences) = .{};
    held.publish(&.{});
    var running: bench.Running = undefined;
    try running.beginWith(.{ .held = &held });
    defer running.end();
    const shared = &running.shared;

    // neither holds settings, whatever a case before left
    far.stickPlug(.usb_1);
    errdefer far.stickPull(.usb_1);
    _ = try bench.awaitState(shared, .usb_1, .present);
    try bench.clearRoot("/run/stick/1");
    linux.sync();
    far.stickPull(.usb_1);
    _ = try bench.awaitState(shared, .usb_1, .absent);
    far.stickPlug(.usb_2);
    errdefer far.stickPull(.usb_2);
    _ = try bench.awaitState(shared, .usb_2, .present);
    try bench.clearRoot("/run/stick/2");
    linux.sync();
    far.stickPull(.usb_2);
    _ = try bench.awaitState(shared, .usb_2, .absent);

    far.stickPlugProtected(.usb_1);
    _ = try bench.awaitState(shared, .usb_1, .present);
    far.stickPlug(.usb_2);
    _ = try bench.awaitState(shared, .usb_2, .present);
    var changed: deck.disk.preferences.Preferences = .{};
    changed.deck[1].brake_ms = 700;
    held.publish(&changed);
    os.sys.signal(shared.wake);
    const until = os.sys.monotonicNs() + deck.config.preferences.write_after_ms * std.time.ns_per_ms + 2 * within_ns;
    var buf: [64]u8 = undefined;
    while (true) : (far.sleepMs(20)) {
        switch (os.sys.readFile("/run/stick/2/deck.conf", &buf)) {
            .whole => |text| if (std.mem.eql(u8, text, "deck2.vinyl.brake_ms = 700\n")) break,
            else => {},
        }
        if (os.sys.monotonicNs() < until) continue;
        std.debug.print("the change was not saved to the stick that takes writes\n", .{});
        return error.TestUnexpectedResult;
    }
    // let go once the save is over
    try ask(shared, .{ .eject = .{ .socket = .usb_2 } });
    _ = try bench.awaitState(shared, .usb_2, .ejected);
    far.stickPull(.usb_2);
    _ = try bench.awaitState(shared, .usb_2, .absent);
    far.stickPull(.usb_1);
    _ = try bench.awaitState(shared, .usb_1, .absent);
}

test "a track is made from its start whatever its deck's playhead: moved far into a track a slow stick is still giving, the pages before it are made first; the detail rows follow the playhead" {
    var running: bench.Running = undefined;
    try running.begin();
    defer running.end();
    const shared = &running.shared;
    const left = lane.of(.left);
    const arena = running.arena();

    far.stickPlug(.usb_1);
    errdefer far.stickPull(.usb_1);
    _ = try bench.awaitState(shared, .usb_1, .present);
    try bench.putFile("/run/stick/1/a long tone.wav", makeWav(&file_bytes, 44_100, long_frames));
    // read from the stick, not from what the kernel kept of the writing; and the stick slow:
    // 200,000 bytes a second, 12 of this file's pages
    try bench.slowStick(.usb_1, "/run/stick/1/a long tone.wav", 200_000);

    try bench.loadNamed(shared, .left, 9, .{ .drive = .usb_1 }, "a long tone.wav");
    const ready = (try awaitLane(shared, left, .ready, 9)).held.ready;
    try testing.expectEqual(@as(u32, long_frames), ready.frames);
    try testing.expect(resident(arena, ready.loaded, 0));
    try testing.expect(!resident(arena, ready.loaded, 70));

    // the playhead moved to page 70: the track is still made in the file's order, so when
    // page 70 is there every page before it is: a track is converted whole from
    // the start
    running.reports[0].publish(&reportAt(ready.loaded, long_frames, 70 * 4096 + 17));
    const until = os.sys.monotonicNs() + within_ns;
    while (os.sys.monotonicNs() < until and !resident(arena, ready.loaded, 70)) far.sleepMs(5);
    try testing.expect(resident(arena, ready.loaded, 70));
    for (0..70) |page| try testing.expect(resident(arena, ready.loaded, @intCast(page)));
    // what is there is the file's: the page's first frame is the tone's at its place
    try testing.expectEqual(@as(u32, 0), deck.arena.read.run(Arena, arena, ready.loaded, 70 * 4096, &heard));
    try testing.expectEqual(@as(f32, @floatFromInt(@as(i32, sampleOf(70 * 4096)) * 256)) * deck.arena.sample.scale, heard[0][0]);

    // the stick at its own rate again: on to the track's end, until every column of the
    // overview is finished
    far.stickSlow(.usb_1, 0, 0);
    _ = try awaitOverview(shared, left, null);
    try testing.expect(resident(arena, ready.loaded, 50));
    try testing.expect(resident(arena, ready.loaded, 86));

    // the detail rows: page 70's row, 650, is in the middle half of the window from row 0,
    // which stayed; its rows were made as the pages were, and those past the track's end,
    // row 800, are made and silent
    var rows = try awaitRows(shared, left, ready.loaded, 0);
    try expectRows(&rows, 800);
    // the playhead at row 790: the window moves to have it at its middle, and the rows it
    // gains are made at once from the pages already resident
    running.reports[0].publish(&reportAt(ready.loaded, long_frames, 790 * Rows.row_frames));
    rows = try awaitRows(shared, left, ready.loaded, 790 - Rows.count / 2);
    try expectRows(&rows, 800);
    // and back at the start
    running.reports[0].publish(&reportAt(ready.loaded, long_frames, 0));
    rows = try awaitRows(shared, left, ready.loaded, 0);
    try expectRows(&rows, 800);

    try bench.takeFile("/run/stick/1/a long tone.wav");
    far.stickPull(.usb_1);
    _ = try bench.awaitState(shared, .usb_1, .absent);
}

/// How far into the tone the other file of two begins: another sample at every frame.
const other_from = 5_000;

/// A 16-bit stereo WAV as `makeWav`'s, whose frame i is the tone's `other_from` later.
fn makeOther(buf: []u8, frames: u32) []const u8 {
    const made = makeWav(buf, 44_100, frames);
    for (0..frames) |i| {
        std.mem.writeInt(i16, buf[44 + i * 4 ..][0..2], sampleOf(i + other_from), .little);
        std.mem.writeInt(i16, buf[46 + i * 4 ..][0..2], -sampleOf(i + other_from), .little);
    }
    return made;
}

/// Every page of a track of `makeOther`'s, by its first frame.
fn expectOther(arena: *Arena, of: deck.arena.Loaded, frames: u32) !void {
    var first: u32 = 0;
    while (first < frames) : (first += 4096) {
        try testing.expectEqual(@as(u32, 0), deck.arena.read.run(Arena, arena, of, first, heard[0..1]));
        try testing.expectEqual(@as(f32, @floatFromInt(@as(i32, sampleOf(first + other_from)) * 256)) * deck.arena.sample.scale, heard[0][0]);
    }
}

/// Twelve seconds, for the case where much is asked beside it: nine reads, so that several are
/// still to come at each thing the case asks.
const beside_frames = 12 * 44_100;

test "two decks load side by side from one stick, the navigator used meanwhile: the second is ready while the first is still being made, each of its own file; of files asked one on another the last is loaded; a file refused takes nothing from the track held; the stick pulled, a track held is gone and a file asked is refused" {
    var running: bench.Running = undefined;
    try running.begin();
    defer running.end();
    const shared = &running.shared;
    const left = lane.of(.left);
    const right = lane.of(.right);
    const arena = running.arena();

    far.stickPlug(.usb_1);
    errdefer far.stickPull(.usb_1);
    _ = try bench.awaitState(shared, .usb_1, .present);
    try bench.clearRoot("/run/stick/1");
    // the first is compressed: its decoding goes on across the other's pages
    const long = "/run/stick/1/a long tone.flac";
    try bench.putFile(long, makeFlac(&long_file, beside_frames, 0));
    try bench.putFile("/run/stick/1/b other.wav", makeOther(&file_bytes, tone_frames));
    try bench.putFile("/run/stick/1/notes.txt", "not a wave file");
    const view = try bench.browseTo(shared, .{ .drive = .usb_1 });
    try testing.expectEqualStrings("a long tone.flac", view.rows[0].name.slice());
    try testing.expectEqualStrings("b other.wav", view.rows[1].name.slice());
    // the long tone takes 21 s at this rate, and what is asked beside it a few
    const rate = 100_000;
    const last = (beside_frames - 1) / 4096;
    try bench.slowStick(.usb_1, long, rate);

    // three asked of one deck, more than it has places: the last is the one loaded
    // (each begun before the next, the first's read in flight through them all)
    for ([_]u8{ 1, 1, 0 }, 19..) |row, request| {
        try ask(shared, .{ .load = .{ .deck = .left, .request = @intCast(request), .choice = .{ .generation = view.generation, .row = row } } });
        far.sleepMs(100);
    }
    const first = (try awaitLane(shared, left, .ready, 21)).held.ready;
    try testing.expectEqualStrings("a long tone.flac", first.name.slice());

    // the stick's root listed again and a file chosen, with the first's reads still to come
    try bench.loadNamed(shared, .right, 22, .{ .drive = .usb_1 }, "b other.wav");
    try testing.expect(!resident(arena, first.loaded, last));
    const second = (try awaitLane(shared, right, .ready, 22)).held.ready;
    try testing.expect(!resident(arena, first.loaded, last));

    // (from the page shown: listing again would wait for the first's reads, until its last)
    const shown = try bench.awaitPage(shared, null);
    try testing.expectEqualStrings("notes.txt", shown.rows[2].name.slice());
    try ask(shared, .{ .load = .{ .deck = .left, .request = 23, .choice = .{ .generation = shown.generation, .row = 2 } } });
    _ = try awaitLane(shared, left, .refused, 23);
    try testing.expectEqual(first.loaded, saidOf(shared, left).?.held.ready.loaded);
    try testing.expect(!resident(arena, first.loaded, last));

    // both are made to their ends
    try bench.freeStick(.usb_1, long, rate);
    _ = try awaitOverview(shared, left, null);
    _ = try awaitOverview(shared, right, null);
    try testing.expectEqual(first.loaded, saidOf(shared, left).?.held.ready.loaded);
    try expectToneThenSilence(arena, first.loaded, beside_frames, beside_frames);
    try expectOther(arena, second.loaded, tone_frames);

    // the stick pulled with the long tone still being made on the right and asked of the left
    try bench.slowStick(.usb_1, long, rate);
    const again = try bench.browseTo(shared, .{ .drive = .usb_1 });
    try ask(shared, .{ .load = .{ .deck = .right, .request = 24, .choice = .{ .generation = again.generation, .row = 0 } } });
    _ = try awaitLane(shared, right, .ready, 24);
    try ask(shared, .{ .load = .{ .deck = .left, .request = 25, .choice = .{ .generation = again.generation, .row = 1 } } });
    _ = try awaitLane(shared, left, .loading, 25);
    far.stickPull(.usb_1);
    // a read or an open can fail before the drive's removal is heard
    switch ((try awaitLane(shared, left, .refused, 25)).asked.refused.why) {
        .no_stick, .open_failed, .read_failed => {},
        else => return error.TestUnexpectedResult,
    }
    _ = try awaitLane(shared, right, .gone, 24);
    try expectToneThenSilence(arena, first.loaded, beside_frames, beside_frames);
    _ = try bench.awaitState(shared, .usb_1, .absent);

    // put back to be left empty: its limit went with the pull
    far.stickPlug(.usb_1);
    _ = try bench.awaitState(shared, .usb_1, .present);
    try bench.clearRoot("/run/stick/1");
    far.stickPull(.usb_1);
    _ = try bench.awaitState(shared, .usb_1, .absent);
}

/// The sector of a mounted drive's disk, from the disk's start, that holds a file's byte at
/// `offset`: the file system's block for it (the kernel's FIBMAP), in the partition the
/// drive is, whose start the kernel says.
fn sectorOf(drive: []const u8, comptime path: [*:0]const u8, offset: u64) !u64 {
    const fd = os.sys.open(path, .{ .ACCMODE = .RDONLY }, 0) orelse return error.TestUnexpectedResult;
    defer os.sys.close(fd);
    var block_bytes: c_int = 0;
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.ioctl(fd, 2, @intFromPtr(&block_bytes))));
    const size: u64 = @intCast(block_bytes);
    var block: c_int = @intCast(offset / size);
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.ioctl(fd, 1, @intFromPtr(&block))));
    try testing.expect(block != 0);
    var where: [64]u8 = undefined;
    const start_path = try std.fmt.bufPrintSentinel(&where, "/sys/class/block/{s}/start", .{drive}, 0);
    var text: [32]u8 = undefined;
    const start = try std.fmt.parseInt(u64, std.mem.trim(u8, os.sys.readFile(start_path, &text).whole, "\n"), 10);
    return start + (@as(u64, @intCast(block)) * size + offset % size) / 512;
}

/// Where a 16-bit stereo WAV of `makeWav`'s keeps a page's first frame.
fn pageAt(page: u64) u64 {
    return 44 + page * 4096 * 4;
}

/// Failed reads of the disk at one sector that make exactly one of the loader's reads fail.
/// A loader's read of 256 KiB that meets the sector part of the way comes back short and is
/// asked on by `Files` from there; the kernel reads ahead, which it does not ask again, and
/// asks the page's own read again five times, the emulator's disk answering a failed read
/// as an aborted command (the emulator project's word). Measured on the emulator,
/// a load from the stick each: 8 and 12 failed reads made no failure the loader
/// saw, 14 to 24 made one, 26 to 36 two, and 40 three. The middle of the one-failure band.
const one_failure = 18;

/// The limit the failing stick is given and freed of, in bytes a second: the long tone is
/// read under it within the time a load is given.
const stick_limit = 400_000;

/// The first page not whole in the loader's reads before the one that holds page 70's start.
const failing_from = (pageAt(70) / deck.config.load.read_bytes * deck.config.load.read_bytes - pageAt(0)) / (4096 * 4);

test "a page's read that fails is asked again, and the load goes on; reads that fail every time a page is asked leave the track gone, what is resident still reading" {
    var running: bench.Running = undefined;
    try running.begin();
    defer running.end();
    const shared = &running.shared;
    const right = lane.of(.right);
    const arena = running.arena();
    const path = "/run/stick/2/a long tone.wav";

    far.stickPlug(.usb_2);
    errdefer far.stickPull(.usb_2);
    const drive = (try bench.awaitState(shared, .usb_2, .present)).present;
    try bench.putFile(path, makeWav(&file_bytes, 44_100, long_frames));
    const at_70 = try sectorOf(drive.slice(), path, pageAt(70));

    // page 70's first sector fails enough reads for its read to fail once and not twice. The
    // failure is asked for before the stick's pace is changed, and the pace is seen to have
    // changed before the load: the failure is in place when the load begins. Seeing the pace
    // reads the file's start, far short of page 70
    const none_failed = try bench.failedCommands(drive.slice());
    far.stickFail(.usb_2, at_70, one_failure);
    try bench.slowStick(.usb_2, path, stick_limit);
    try testing.expectEqual(none_failed, try bench.failedCommands(drive.slice()));

    // the read is asked again, and the load goes on to the track's end
    try bench.loadNamed(shared, .right, 11, .{ .drive = .usb_2 }, "a long tone.wav");
    const ready = (try awaitLane(shared, right, .ready, 11)).held.ready;
    _ = try awaitOverview(shared, right, null);
    try testing.expectEqual(Said.ready, stateOf(saidOf(shared, right).?));
    for (0..87) |page| {
        try testing.expectEqual(@as(u32, 0), deck.arena.read.run(Arena, arena, ready.loaded, @intCast(page * 4096), heard[0..1]));
        try testing.expectEqual(@as(f32, @floatFromInt(@as(i32, sampleOf(page * 4096)) * 256)) * deck.arena.sample.scale, heard[0][0]);
    }
    // and every failure asked for was met: by the measure above, one of the loader's reads
    // and no more
    try testing.expectEqual(none_failed + one_failure, try bench.failedCommands(drive.slice()));

    // the same sector fails every read the loader's tries make, in place before the load as
    // before: the lane says its track is gone, and what was resident still reads
    far.stickFail(.usb_2, at_70, 64);
    try bench.freeStick(.usb_2, path, stick_limit);
    try bench.loadNamed(shared, .right, 12, .{ .drive = .usb_2 }, "a long tone.wav");
    const gone = (try awaitLane(shared, right, .gone, 12)).held.gone;
    // the reads before the one that holds page 70 were whole, and their pages are the track's
    for (0..failing_from) |page| {
        try testing.expectEqual(@as(u32, 0), deck.arena.read.run(Arena, arena, gone.loaded, @intCast(page * 4096), heard[0..1]));
        try testing.expectEqual(@as(f32, @floatFromInt(@as(i32, sampleOf(page * 4096)) * 256)) * deck.arena.sample.scale, heard[0][0]);
    }
    try testing.expect(!resident(arena, gone.loaded, 70));
    // the drive itself is still there: it is the track that is not read from
    try testing.expectEqual(std.meta.Tag(deck.disk.volume.State).present, std.meta.activeTag(bench.said(shared, .usb_2).?));

    // the stick put back as it was: pulled, which takes its failing reads with it, plugged
    // again, the file taken away
    far.stickPull(.usb_2);
    _ = try bench.awaitState(shared, .usb_2, .absent);
    far.stickPlug(.usb_2);
    _ = try bench.awaitState(shared, .usb_2, .present);
    try bench.takeFile(path);
    far.stickPull(.usb_2);
    _ = try bench.awaitState(shared, .usb_2, .absent);
}

/// Where the tests' initramfs has the measuring program (zbuild/emulator.zig).
const measure = "/fixtures/measure";

/// The measuring program run with these arguments, and how it ended; null when it was still
/// running at the limit, and was ended.
fn ran(argv: [*:null]const ?[*:0]const u8) ?os.process.Ended.How {
    const envp = [_:null]?[*:0]const u8{};
    const pid = os.process.spawn(measure, argv, &envp, null).?;
    const began = os.sys.monotonicNs();
    while (os.sys.monotonicNs() - began < within_ns) {
        if (os.process.reap()) |child| {
            if (child.pid == pid) return child.how;
        }
        far.sleepMs(20);
    }
    _ = os.process.signal(pid, .KILL);
    return null;
}

test "the loader's reading (measure load), with the program's own disk thread: a stick whose root holds no WAV is refused, status 1; with one, it is loaded whole and read, status 0" {
    const load = [_:null]?[*:0]const u8{ measure, "load" };
    // the stick's root made by a disk thread of this case's: no file but one that is no
    // audio; then let go, so that the program's own thread finds it already in
    {
        var running: bench.Running = undefined;
        try running.begin();
        defer running.end();
        far.stickPlug(.usb_1);
        _ = try bench.awaitState(&running.shared, .usb_1, .present);
        try bench.clearRoot("/run/stick/1");
        try bench.putFile("/run/stick/1/readme.txt", "no audio here");
    }
    errdefer far.stickPull(.usb_1);
    try testing.expectEqual(@as(?os.process.Ended.How, .{ .exited = 1 }), ran(&load));
    {
        var running: bench.Running = undefined;
        try running.begin();
        defer running.end();
        _ = try bench.awaitState(&running.shared, .usb_1, .present);
        try bench.putFile("/run/stick/1/a tone.wav", makeWav(&file_bytes, 44_100, long_frames));
    }
    try testing.expectEqual(@as(?os.process.Ended.How, .{ .exited = 0 }), ran(&load));
    // the stick put back as it was
    var running: bench.Running = undefined;
    try running.begin();
    defer running.end();
    _ = try bench.awaitState(&running.shared, .usb_1, .present);
    try bench.takeFile("/run/stick/1/a tone.wav");
    try bench.takeFile("/run/stick/1/readme.txt");
    far.stickPull(.usb_1);
    _ = try bench.awaitState(&running.shared, .usb_1, .absent);
}

/// Thirty-two seconds: 5.6 MB, more than the load window holds, so the bytes a page still
/// needs are moved to the window's start as the file is read.
const window_frames = 32 * 44_100;
/// Room for the tone as a WAV, or as a FLAC of verbatim frames: their headers and checks, a
/// few kB, beyond the samples.
var long_file: [64 * 1024 + window_frames * 4]u8 = undefined;

test "a file bigger than the load window is read through it: every page of its track is the file's, at its place" {
    comptime std.debug.assert(long_file.len > deck.config.load.window_bytes);
    var running: bench.Running = undefined;
    try running.begin();
    defer running.end();
    const shared = &running.shared;
    const left = lane.of(.left);
    const path = "/run/stick/1/a window's tone.wav";

    far.stickPlug(.usb_1);
    errdefer far.stickPull(.usb_1);
    _ = try bench.awaitState(shared, .usb_1, .present);
    try bench.putFile(path, makeWav(&long_file, 44_100, window_frames));
    try bench.forgetFiles();
    try bench.loadNamed(shared, .left, 41, .{ .drive = .usb_1 }, path["/run/stick/1/".len..]);
    const ready = (try awaitLane(shared, left, .ready, 41)).held.ready;
    try testing.expectEqual(@as(u32, window_frames), ready.frames);
    // whole: every column of its overview finished
    _ = try awaitOverview(shared, left, null);
    // each page's first frame and its last are the file's, at their places
    const pages = (window_frames + 4095) / 4096;
    for (0..pages) |page| {
        const first = page * 4096;
        const last = @min(first + 4095, window_frames - 1);
        try testing.expectEqual(@as(u32, 0), deck.arena.read.run(Arena, running.arena(), ready.loaded, @intCast(first), heard[0 .. last - first + 1]));
        try testing.expectEqual(@as(f32, @floatFromInt(@as(i32, sampleOf(first)) * 256)) * deck.arena.sample.scale, heard[0][0]);
        try testing.expectEqual(@as(f32, @floatFromInt(@as(i32, -sampleOf(last)) * 256)) * deck.arena.sample.scale, heard[last - first][1]);
    }

    try bench.takeFile(path);
    far.stickPull(.usb_1);
    _ = try bench.awaitState(shared, .usb_1, .absent);
}

test "an AIFF on the stick is loaded as a WAV is: its big-endian frames are the arena's, at their places, and its track whole" {
    var running: bench.Running = undefined;
    try running.begin();
    defer running.end();
    const shared = &running.shared;
    const left = lane.of(.left);
    const path = "/run/stick/1/an aiff tone.aif";

    far.stickPlug(.usb_1);
    errdefer far.stickPull(.usb_1);
    _ = try bench.awaitState(shared, .usb_1, .present);
    try bench.clearRoot("/run/stick/1");
    try bench.putFile(path, makeAiff(&file_bytes, 44_100, tone_frames));
    try bench.forgetFiles();
    try bench.loadNamed(shared, .left, 51, .{ .drive = .usb_1 }, path["/run/stick/1/".len..]);
    const ready = (try awaitLane(shared, left, .ready, 51)).held.ready;
    try testing.expectEqual(@as(u32, tone_frames), ready.frames);
    try testing.expectEqualStrings("an aiff tone.aif", ready.name.slice());
    _ = try awaitOverview(shared, left, null);
    const pages = (tone_frames + 4095) / 4096;
    for (0..pages) |page| {
        const first = page * 4096;
        const last = @min(first + 4095, tone_frames - 1);
        try testing.expectEqual(@as(u32, 0), deck.arena.read.run(Arena, running.arena(), ready.loaded, @intCast(first), heard[0 .. last - first + 1]));
        try testing.expectEqual(@as(f32, @floatFromInt(@as(i32, sampleOf(first)) * 256)) * deck.arena.sample.scale, heard[0][0]);
        try testing.expectEqual(@as(f32, @floatFromInt(@as(i32, -sampleOf(last)) * 256)) * deck.arena.sample.scale, heard[last - first][1]);
    }

    try bench.takeFile(path);
    far.stickPull(.usb_1);
    _ = try bench.awaitState(shared, .usb_1, .absent);
}

test "a FLAC on the stick, bigger than the load window, is decoded as it is read: every page of its track is the file's, at its place" {
    var running: bench.Running = undefined;
    try running.begin();
    defer running.end();
    const shared = &running.shared;
    const left = lane.of(.left);
    const path = "/run/stick/1/a flac tone.flac";

    far.stickPlug(.usb_1);
    errdefer far.stickPull(.usb_1);
    _ = try bench.awaitState(shared, .usb_1, .present);
    try bench.clearRoot("/run/stick/1");
    const flac = makeFlac(&long_file, window_frames, 0);
    try testing.expect(flac.len > deck.config.load.window_bytes);
    try bench.putFile(path, flac);
    try bench.forgetFiles();
    try bench.loadNamed(shared, .left, 61, .{ .drive = .usb_1 }, path["/run/stick/1/".len..]);
    const ready = (try awaitLane(shared, left, .ready, 61)).held.ready;
    try testing.expectEqual(@as(u32, window_frames), ready.frames);
    _ = try awaitOverview(shared, left, null);
    const pages = (window_frames + 4095) / 4096;
    for (0..pages) |page| {
        const first = page * 4096;
        const last = @min(first + 4095, window_frames - 1);
        try testing.expectEqual(@as(u32, 0), deck.arena.read.run(Arena, running.arena(), ready.loaded, @intCast(first), heard[0 .. last - first + 1]));
        try testing.expectEqual(@as(f32, @floatFromInt(@as(i32, sampleOf(first)) * 256)) * deck.arena.sample.scale, heard[0][0]);
        try testing.expectEqual(@as(f32, @floatFromInt(@as(i32, -sampleOf(last)) * 256)) * deck.arena.sample.scale, heard[last - first][1]);
    }

    try bench.takeFile(path);
    far.stickPull(.usb_1);
    _ = try bench.awaitState(shared, .usb_1, .absent);
}

test "an MP3 on the stick is decoded as it is read: its length is what its tags say less the encoder's delay and padding, and every page of it is made; one of MPEG-2 at 22,050 Hz is converted" {
    var running: bench.Running = undefined;
    try running.begin();
    defer running.end();
    const shared = &running.shared;
    const left = lane.of(.left);
    const path = "/run/stick/1/a silent mp3.mp3";
    const count = 100;
    const frames = count * 1152 - 576 - 1000;

    far.stickPlug(.usb_1);
    errdefer far.stickPull(.usb_1);
    _ = try bench.awaitState(shared, .usb_1, .present);
    try bench.clearRoot("/run/stick/1");
    try bench.putFile(path, makeMp3(&file_bytes, count, 576, 1000));
    try bench.forgetFiles();
    try bench.loadNamed(shared, .left, 71, .{ .drive = .usb_1 }, path["/run/stick/1/".len..]);
    const ready = (try awaitLane(shared, left, .ready, 71)).held.ready;
    try testing.expectEqual(@as(u32, frames), ready.frames);
    try testing.expectEqualStrings("a silent mp3.mp3", ready.name.slice());
    _ = try awaitOverview(shared, left, null);
    // every frame of it resident, and silence: nothing of the decoder's but the track
    const pages = (frames + 4095) / 4096;
    for (0..pages) |page| {
        const first = page * 4096;
        const n = @min(4096, frames - first);
        try testing.expectEqual(@as(u32, 0), deck.arena.read.run(Arena, running.arena(), ready.loaded, @intCast(first), heard[0..n]));
        for (heard[0..n]) |frame| try testing.expectEqual([2]f32{ 0, 0 }, frame);
    }
    try bench.takeFile(path);

    // MPEG-2 at 22,050 Hz: half the arena's rate, so its track is twice its frames, made
    // whole, and silence
    const half_path = "/run/stick/1/a silent mpeg-2.mp3";
    const half_frames = count * 576 - 576;
    try bench.putFile(half_path, makeMpeg2(&file_bytes, count, 576, 0));
    try bench.loadNamed(shared, .left, 72, .{ .drive = .usb_1 }, half_path["/run/stick/1/".len..]);
    const half = (try awaitLane(shared, left, .ready, 72)).held.ready;
    try testing.expectEqual(@as(u32, 2 * half_frames), half.frames);
    _ = try awaitOverview(shared, left, half.loaded);
    try testing.expectEqual(@as(u32, 0), deck.arena.read.run(Arena, running.arena(), half.loaded, 0, &heard));
    for (heard) |frame| try testing.expectEqual([2]f32{ 0, 0 }, frame);
    try bench.takeFile(half_path);

    far.stickPull(.usb_1);
    _ = try bench.awaitState(shared, .usb_1, .absent);
}

/// Whether the first frame of each of a track's pages before `file_frames` is the tone's,
/// and each page from there to the track's end silence.
fn expectToneThenSilence(arena: *Arena, of: deck.arena.Loaded, track_frames: u32, file_frames: u32) !void {
    const pages = (track_frames + 4095) / 4096;
    for (0..pages) |page| {
        const first: u32 = @intCast(page * 4096);
        try testing.expectEqual(@as(u32, 0), deck.arena.read.run(Arena, arena, of, first, heard[0..1]));
        const want: f32 = if (first < file_frames) @as(f32, @floatFromInt(@as(i32, sampleOf(first)) * 256)) * deck.arena.sample.scale else 0;
        try testing.expectEqual(want, heard[0][0]);
    }
}

test "files whose bytes end where the loader did not look for them: an empty file is refused at once and the other deck's load goes on; audio that begins past the first read is read to; a WAV that ends long before its header says is the file's frames, then silence" {
    var running: bench.Running = undefined;
    try running.begin();
    defer running.end();
    const shared = &running.shared;
    const left = lane.of(.left);
    const right = lane.of(.right);
    const arena = running.arena();
    const first_read = deck.config.load.read_bytes;

    far.stickPlug(.usb_1);
    errdefer far.stickPull(.usb_1);
    _ = try bench.awaitState(shared, .usb_1, .present);
    try bench.clearRoot("/run/stick/1");

    // an empty file and the tone, both decks asked at once: the empty file is refused with
    // nothing to read, and the tone loads
    try bench.putFile("/run/stick/1/0-empty", "");
    try bench.putFile("/run/stick/1/a tone.wav", makeWav(&file_bytes, 44_100, tone_frames));
    const view = try bench.browseTo(shared, .{ .drive = .usb_1 });
    try testing.expectEqualStrings("0-empty", view.rows[0].name.slice());
    try testing.expectEqualStrings("a tone.wav", view.rows[1].name.slice());
    try ask(shared, .{ .load = .{ .deck = .left, .request = 81, .choice = .{ .generation = view.generation, .row = 0 } } });
    try ask(shared, .{ .load = .{ .deck = .right, .request = 82, .choice = .{ .generation = view.generation, .row = 1 } } });
    const empty = (try awaitLane(shared, left, .refused, 81)).asked.refused;
    try testing.expectEqual(deck.core.Refusal.empty, empty.why);
    const on_right = (try awaitLane(shared, right, .ready, 82)).held.ready;
    try testing.expectEqualStrings("a tone.wav", on_right.name.slice());
    try bench.takeFile("/run/stick/1/a tone.wav");
    try bench.takeFile("/run/stick/1/0-empty");

    // a FLAC whose last metadata block, padding, has its header in the first read and its
    // bytes past it: the audio begins at byte 524,334, half a MiB after what has arrived when
    // the header is known
    const padding = 512 * 1024;
    const flac = makeFlac(&long_file, tone_frames, padding);
    try testing.expect(4 + 38 + 4 < first_read and 4 + 38 + 4 + padding > first_read);
    try bench.putFile("/run/stick/1/a padded flac.flac", flac);
    try bench.loadNamed(shared, .left, 83, .{ .drive = .usb_1 }, "a padded flac.flac");
    const padded = (try awaitLane(shared, left, .ready, 83)).held.ready;
    try testing.expectEqual(@as(u32, tone_frames), padded.frames);
    _ = try awaitOverview(shared, left, null);
    try expectToneThenSilence(arena, padded.loaded, tone_frames, tone_frames);
    try bench.takeFile("/run/stick/1/a padded flac.flac");

    // an MP3 after an ID3 tag of nothing but padding, the tag's length putting the encoder's
    // frame's tags inside the first read and the frame's end past it: its audio, the next
    // frame, begins after what has arrived
    const info_at = first_read - 36 - 156 - 52;
    const tag_size: u32 = info_at - 10;
    @memset(long_file[0..info_at], 0);
    @memcpy(long_file[0..5], "ID3\x03\x00");
    for (0..4) |i| long_file[6 + i] = @intCast(tag_size >> @intCast(21 - 7 * i) & 0x7F);
    const count = 100;
    const mp3 = makeMp3(long_file[info_at..], count, 576, 1000);
    try testing.expect(info_at + 417 > first_read);
    try bench.putFile("/run/stick/1/a tagged mp3.mp3", long_file[0 .. info_at + mp3.len]);
    try bench.loadNamed(shared, .left, 84, .{ .drive = .usb_1 }, "a tagged mp3.mp3");
    const tagged = (try awaitLane(shared, left, .ready, 84)).held.ready;
    try testing.expectEqual(@as(u32, count * 1152 - 576 - 1000), tagged.frames);
    _ = try awaitOverview(shared, left, null);
    try expectToneThenSilence(arena, tagged.loaded, tagged.frames, 0);
    try bench.takeFile("/run/stick/1/a tagged mp3.mp3");

    // the tone's WAV whose data chunk says half a minute: its track is that, the tone's three
    // seconds then silence, the pages past the file's end made though the window holds none
    // of their bytes
    const said_frames = 30 * 44_100;
    const short = makeWav(&file_bytes, 44_100, tone_frames);
    std.mem.writeInt(u32, file_bytes[40..44], said_frames * 4, .little);
    try testing.expect((said_frames - tone_frames) * 4 > deck.config.load.window_bytes);
    try bench.putFile("/run/stick/1/a cut wav.wav", short);
    try bench.loadNamed(shared, .left, 85, .{ .drive = .usb_1 }, "a cut wav.wav");
    const cut = (try awaitLane(shared, left, .ready, 85)).held.ready;
    try testing.expectEqual(@as(u32, said_frames), cut.frames);
    _ = try awaitOverview(shared, left, null);
    try expectToneThenSilence(arena, cut.loaded, said_frames, tone_frames);
    try bench.takeFile("/run/stick/1/a cut wav.wav");

    far.stickPull(.usb_1);
    _ = try bench.awaitState(shared, .usb_1, .absent);
}

/// A picture's bytes that say they are this one: never decoded, only compared.
const cover = "\xFF\xD8a front cover\xFF\xD9";

/// The tone's WAV with an `id3 ` chunk after its audio: an ID3v2.3 tag of one `APIC` frame,
/// a front cover, its MIME image/jpeg.
fn wavWithCover(buf: []u8, frames: u32, junk: u32) []const u8 {
    const wav = makeWav(buf, 44_100, frames);
    var n = wav.len;
    // a padding chunk of `junk` bytes between the audio and the tag, when not 0
    if (junk != 0) {
        @memcpy(buf[n..][0..4], "JUNK");
        std.mem.writeInt(u32, buf[n + 4 ..][0..4], junk, .little);
        @memset(buf[n + 8 ..][0..junk], 0);
        n += 8 + junk;
    }
    const frame_len: u32 = @intCast(1 + "image/jpeg".len + 1 + 1 + 1 + cover.len);
    const tag_len: u32 = 10 + 10 + frame_len;
    @memcpy(buf[n..][0..4], "id3 ");
    std.mem.writeInt(u32, buf[n + 4 ..][0..4], tag_len, .little);
    n += 8;
    @memcpy(buf[n..][0..6], "ID3\x03\x00\x00");
    const body: u32 = 10 + frame_len;
    buf[n + 6] = @intCast(body >> 21 & 0x7F);
    buf[n + 7] = @intCast(body >> 14 & 0x7F);
    buf[n + 8] = @intCast(body >> 7 & 0x7F);
    buf[n + 9] = @intCast(body & 0x7F);
    n += 10;
    @memcpy(buf[n..][0..4], "APIC");
    std.mem.writeInt(u32, buf[n + 4 ..][0..4], frame_len, .big);
    buf[n + 8] = 0;
    buf[n + 9] = 0;
    n += 10;
    buf[n] = 0;
    @memcpy(buf[n + 1 ..][0.."image/jpeg".len], "image/jpeg");
    n += 1 + "image/jpeg".len;
    buf[n] = 0; // the MIME's end
    buf[n + 1] = 3; // a front cover
    buf[n + 2] = 0; // an empty description
    n += 3;
    @memcpy(buf[n..][0..cover.len], cover);
    n += cover.len;
    if (tag_len & 1 == 1) {
        buf[n] = 0;
        n += 1;
    }
    std.mem.writeInt(u32, buf[4..8], @intCast(n - 8), .little);
    return buf[0..n];
}

test "a picture in a chunk after a WAV's audio: found as the file's end arrives, and published as the picture of the lane's load, the cover's bytes as they lie; a WAV with none publishes none for its load" {
    var running: bench.Running = undefined;
    try running.begin();
    defer running.end();
    const shared = &running.shared;
    const left = lane.of(.left);
    far.stickPlug(.usb_1);
    errdefer far.stickPull(.usb_1);
    _ = try bench.awaitState(shared, .usb_1, .present);
    try bench.clearRoot("/run/stick/1");
    try bench.putFile("/run/stick/1/a tone.wav", wavWithCover(&file_bytes, tone_frames, 0));

    try bench.loadNamed(shared, .left, 40, .{ .drive = .usb_1 }, "a tone.wav");
    const ready = (try awaitLane(shared, left, .ready, 40)).held.ready;
    // the slot of this load, with the cover's bytes once the file's end has arrived
    const until = os.sys.monotonicNs() + within_ns;
    var art: deck.disk.lane.Artwork = undefined;
    while (os.sys.monotonicNs() < until) {
        if (shared.artwork[left].read(&art) != null and art.len != 0) break;
        far.sleepMs(5);
    }
    try testing.expectEqual(@as(?deck.arena.Loaded, ready.loaded), art.of);
    try testing.expectEqualStrings(cover, art.jpeg());

    // 768 KiB of padding between the audio and the tag, read slowly from the stick: every
    // page is made seconds before the tag arrives. The load waits for it, keeping the bytes
    // from the audio's end, and the picture is found
    try bench.takeFile("/run/stick/1/a tone.wav");
    try bench.putFile("/run/stick/1/a tone.wav", wavWithCover(&file_bytes, tone_frames, 768 * 1024));
    const view = try bench.browseTo(shared, .{ .drive = .usb_1 });
    try bench.slowStick(.usb_1, "/run/stick/1/a tone.wav", 200_000);
    const row: u8 = for (view.rows[0..view.count], 0..) |r, i| {
        if (std.mem.eql(u8, r.name.slice(), "a tone.wav")) break @intCast(i);
    } else return error.TestUnexpectedResult;
    try ask(shared, .{ .load = .{ .deck = .left, .request = 42, .choice = .{ .generation = view.generation, .row = row } } });
    const late = (try awaitLane(shared, left, .ready, 42)).held.ready;
    const late_until = os.sys.monotonicNs() + within_ns;
    while (os.sys.monotonicNs() < late_until) : (far.sleepMs(5)) {
        if (shared.artwork[left].read(&art) != null and art.len != 0 and std.meta.eql(art.of, @as(?deck.arena.Loaded, late.loaded))) break;
    }
    try testing.expectEqual(@as(?deck.arena.Loaded, late.loaded), art.of);
    try testing.expectEqualStrings(cover, art.jpeg());
    far.stickSlow(.usb_1, 0, 0);

    // the same tone with no chunk after it: the slot of its load says none
    try bench.takeFile("/run/stick/1/a tone.wav");
    try bench.putFile("/run/stick/1/a tone.wav", makeWav(&file_bytes, 44_100, tone_frames));
    try bench.loadNamed(shared, .left, 43, .{ .drive = .usb_1 }, "a tone.wav");
    const plain = (try awaitLane(shared, left, .ready, 43)).held.ready;
    try testing.expect(shared.artwork[left].read(&art) != null);
    try testing.expectEqual(@as(?deck.arena.Loaded, plain.loaded), art.of);
    try testing.expectEqual(@as(u16, 0), art.len);

    try bench.takeFile("/run/stick/1/a tone.wav");
    far.stickPull(.usb_1);
    _ = try bench.awaitState(shared, .usb_1, .absent);
}

const Made = bench.Made;
const seratoMarkers = bench.seratoMarkers;
const seratoGrid = bench.seratoGrid;
const geobFrame = bench.geobFrame;
const id3Tag = bench.id3Tag;

/// One of Serato's objects as a FLAC's comment holds it: `KEY=`, then base64 of the type, an
/// empty file name, the object's name and the object.
fn flacComment(out: *Made, key: []const u8, name: []const u8, data: []const u8) void {
    var raw_bytes: [192]u8 = undefined;
    var raw: Made = .{ .buf = &raw_bytes };
    raw.add("application/octet-stream\x00\x00");
    raw.add(name);
    raw.add(&.{0});
    raw.add(data);
    var value_bytes: [256]u8 = undefined;
    var value: Made = .{ .buf = &value_bytes };
    value.base64(raw.slice());
    out.word(@intCast(key.len + 1 + value.len), .little);
    out.add(key);
    out.add("=");
    out.add(value.slice());
}

var marks_bytes: [1024]u8 = undefined;
var markers_bytes: [128]u8 = undefined;
var grid_bytes: [32]u8 = undefined;
var tag_bytes: [1024]u8 = undefined;

test "a track's marks at a load: Serato's hot cue, loop and grid read from the tag after a WAV's audio, in the arena's frames; from an MP3's tag at its start, with the tag's tempo; from a FLAC's comments; a file with no tag has none" {
    var running: bench.Running = undefined;
    try running.begin();
    defer running.end();
    const shared = &running.shared;
    const left = lane.of(.left);
    const units = deck.core.units;
    const Loop = deck.core.model.points.Loop;
    far.stickPlug(.usb_1);
    errdefer far.stickPull(.usb_1);
    _ = try bench.awaitState(shared, .usb_1, .present);
    try bench.clearRoot("/run/stick/1");

    // hot cue 2 at one second, loop 0 from half a second to a second and a half, and a grid
    // whose first beat is at half a second, at 120 beats a minute
    var markers: Made = .{ .buf = &markers_bytes };
    seratoMarkers(&markers, 2, 1000, 0, 500, 1500);
    var grid: Made = .{ .buf = &grid_bytes };
    seratoGrid(&grid, 0.5, 120.0);
    var frames: Made = .{ .buf = &marks_bytes };
    geobFrame(&frames, "Serato Markers2", markers.slice());
    geobFrame(&frames, "Serato BeatGrid", grid.slice());
    // and a tempo the grid is taken over
    frames.add("TBPM");
    frames.word(4, .big);
    frames.add(&.{ 0, 0, 0, '9', '9', '9' });
    var tag: Made = .{ .buf = &tag_bytes };
    id3Tag(&tag, frames.slice());

    // a WAV at 48,000 Hz, its tag in a chunk after the audio: the marks come once the file's
    // end has arrived, in the arena's frames
    const wav = makeWav(&file_bytes, 48_000, 3 * 48_000);
    var file: Made = .{ .buf = &file_bytes, .len = wav.len };
    file.add("id3 ");
    file.word(@intCast(tag.len), .little);
    file.add(tag.slice());
    if (tag.len & 1 == 1) file.add(&.{0});
    std.mem.writeInt(u32, file_bytes[4..8], @intCast(file.len - 8), .little);
    try bench.putFile("/run/stick/1/marked.wav", file.slice());
    try bench.loadNamed(shared, .left, 80, .{ .drive = .usb_1 }, "marked.wav");
    const wav_ready = (try awaitLane(shared, left, .ready, 80)).held.ready;
    try testing.expectEqual(@as(u32, 3 * 44_100), wav_ready.frames);
    var marks = try awaitMarks(shared, left, wav_ready.loaded);
    try testing.expectEqual(@as(?units.Frames, 44_100), marks.points.hotCue(2));
    try testing.expectEqual(@as(?Loop, .{ .in = 22_050, .out = 66_150 }), marks.points.loopAt(0));
    try testing.expectEqual(@as(?units.Frames, null), marks.points.cuePoint());
    try testing.expectEqual(@as(u16, 1), marks.grid.grid.count);
    try testing.expectEqual(@as(units.Frames, 22_050), marks.grid.grid.frames[0]);
    try testing.expectEqual(units.beatFramesFromMicroBpm(44_100, 120_000_000), marks.grid.grid.tail);
    try bench.takeFile("/run/stick/1/marked.wav");

    // an MP3: its tag at its first byte, holding the markers and a tempo and no grid
    frames.len = 0;
    geobFrame(&frames, "Serato Markers2", markers.slice());
    frames.add("TBPM");
    frames.word(4, .big);
    frames.add(&.{ 0, 0, 0, '1', '2', '8' });
    tag.len = 0;
    id3Tag(&tag, frames.slice());
    @memcpy(file_bytes[0..tag.len], tag.slice());
    const mp3 = makeMp3(file_bytes[tag.len..], 100, 576, 0);
    try bench.putFile("/run/stick/1/marked.mp3", file_bytes[0 .. tag.len + mp3.len]);
    try bench.loadNamed(shared, .left, 81, .{ .drive = .usb_1 }, "marked.mp3");
    const mp3_ready = (try awaitLane(shared, left, .ready, 81)).held.ready;
    try testing.expectEqual(@as(u32, 100 * 1152 - 576), mp3_ready.frames);
    marks = try awaitMarks(shared, left, mp3_ready.loaded);
    try testing.expectEqual(@as(?units.Frames, 44_100), marks.points.hotCue(2));
    try testing.expectEqual(@as(?Loop, .{ .in = 22_050, .out = 66_150 }), marks.points.loopAt(0));
    try testing.expectEqual(deck.core.model.grid.Grid{ .tempo = units.beatFramesFromMicroBpm(44_100, 128_000_000) }, marks.grid);
    try bench.takeFile("/run/stick/1/marked.mp3");

    // a FLAC: the same two objects as comments, in base64
    var comments: Made = .{ .buf = &marks_bytes };
    comments.word(6, .little);
    comments.add("vendor");
    comments.word(2, .little);
    flacComment(&comments, "SERATO_MARKERS_V2", "Serato Markers2", markers.slice());
    flacComment(&comments, "SERATO_BEATGRID", "Serato BeatGrid", grid.slice());
    // the comments in place of the padding block the builder writes, as the last block
    // before the audio
    const flac = makeFlac(&file_bytes, 3 * 44_100, @intCast(comments.len));
    file_bytes[42] = 0x84;
    @memcpy(file_bytes[46..][0..comments.len], comments.slice());
    try bench.putFile("/run/stick/1/marked.flac", flac);
    try bench.loadNamed(shared, .left, 82, .{ .drive = .usb_1 }, "marked.flac");
    const flac_ready = (try awaitLane(shared, left, .ready, 82)).held.ready;
    marks = try awaitMarks(shared, left, flac_ready.loaded);
    try testing.expectEqual(@as(?units.Frames, 44_100), marks.points.hotCue(2));
    try testing.expectEqual(@as(?Loop, .{ .in = 22_050, .out = 66_150 }), marks.points.loopAt(0));
    try testing.expectEqual(@as(units.Frames, 22_050), marks.grid.grid.frames[0]);
    try bench.takeFile("/run/stick/1/marked.flac");

    // the tone with no tag: the marks of its load are none
    try bench.putFile("/run/stick/1/a tone.wav", makeWav(&file_bytes, 44_100, tone_frames));
    try bench.loadNamed(shared, .left, 83, .{ .drive = .usb_1 }, "a tone.wav");
    const plain = (try awaitLane(shared, left, .ready, 83)).held.ready;
    marks = try awaitMarks(shared, left, plain.loaded);
    try testing.expectEqual(deck.core.model.points.Points{}, marks.points);
    try testing.expectEqual(deck.core.model.grid.Grid{ .none = .no_source }, marks.grid);

    try bench.takeFile("/run/stick/1/a tone.wav");
    far.stickPull(.usb_1);
    _ = try bench.awaitState(shared, .usb_1, .absent);
}
