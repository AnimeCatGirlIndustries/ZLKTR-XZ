//! A track loaded: a WAV the test writes to the runner's stick, asked for as LOAD asks,
//! found, read and made into the arena by the disk thread, and said to be ready; its frames
//! read back from the arena as a deck reads them.
const std = @import("std");
const os = @import("os");
const board = @import("board");
const deck = @import("deck");
const far = @import("far");
const bench = @import("bench.zig");

const linux = std.os.linux;
const testing = std.testing;
const Disk = deck.threads.Disk;
const lane = deck.disk.lane;
const Arena = deck.arena.Deck;
const Said = std.meta.Tag(lane.Said);

/// How long a load may take to come to a state.
const within_ns = 15 * std.time.ns_per_s;

/// What a lane says, one attempt as any reader makes; null when the read met a write.
fn saidOf(shared: *Disk.Shared, l: u8) ?lane.Said {
    var said: lane.Said = undefined;
    return if (shared.lane[l].read(&said) != null) said else null;
}

/// The request a lane's state is of; none for an empty lane.
fn requestOf(said: lane.Said) ?u32 {
    return switch (said) {
        .empty => null,
        .loading => |of| of.request,
        .ready, .gone => |track| track.request,
        .refused => |of| of.request,
    };
}

/// Wait until a lane says it is in this state, for this request: what it said of the
/// request before is not an answer.
fn awaitLane(shared: *Disk.Shared, l: u8, want: Said, request: ?u32) !lane.Said {
    const until = os.sys.monotonicNs() + within_ns;
    var last: ?Said = null;
    while (os.sys.monotonicNs() < until) {
        if (saidOf(shared, l)) |said| {
            if (said == want and requestOf(said) == request) return said;
            last = said;
        }
        far.sleepMs(5);
    }
    std.debug.print("lane {d}: wanted {t} of request {?d}, last said {?t}\n", .{ l, want, request, last });
    return error.TestUnexpectedResult;
}

/// Ask the disk thread, as the controls thread will: a request pushed, then its wake.
fn ask(shared: *Disk.Shared, request: deck.disk.Request) !void {
    try testing.expect(shared.requests.push(&request));
    os.sys.signal(shared.wake);
}

/// The left channel's sample of frame `i` of the test's tone, and the right's its
/// negative: a saw that says where it is, never full scale.
fn sampleOf(i: usize) i16 {
    return @intCast(@as(i32, @intCast(i % 20_000)) - 10_000);
}

/// Write a file in a mounted drive's root by plain calls, and have the drive hold it: a
/// test's own preparation, which leaves the volume one that may be pulled.
fn putFile(comptime path: [*:0]const u8, bytes: []const u8) !void {
    const fd = os.sys.open(path, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true }, 0o644) orelse return error.TestUnexpectedResult;
    defer os.sys.close(fd);
    var at: usize = 0;
    while (at < bytes.len) at += os.sys.write(fd, bytes[at..]).wrote;
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.syncfs(fd)));
}

/// Take away every file of a mounted drive's root, whatever case left it: the kernel's own
/// records of a directory's entries, a file's kind 8, its name after 19 bytes.
fn clearRoot(comptime path: [*:0]const u8) !void {
    const dir = os.sys.open(path, .{ .ACCMODE = .RDONLY, .DIRECTORY = true }, 0) orelse return error.TestUnexpectedResult;
    defer os.sys.close(dir);
    var buf: [4096]u8 align(8) = undefined;
    while (true) {
        const got = linux.getdents64(dir, &buf, buf.len);
        try testing.expect(!os.sys.failed(got));
        if (got == 0) break;
        var at: usize = 0;
        while (at < got) {
            const len = std.mem.readInt(u16, buf[at + 16 ..][0..2], .little);
            const name: [*:0]const u8 = @ptrCast(buf[at + 19 ..].ptr);
            if (buf[at + 18] == 8) try testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.unlinkat(dir, name, 0)));
            at += len;
        }
    }
    linux.sync();
}

/// Have the kernel forget what it holds of every file: the next read of one is the stick's.
fn forgetFiles() !void {
    const fd = os.sys.open("/proc/sys/vm/drop_caches", .{ .ACCMODE = .WRONLY }, 0) orelse return error.TestUnexpectedResult;
    defer os.sys.close(fd);
    try testing.expectEqual(@as(usize, 1), os.sys.write(fd, "3").wrote);
}

/// Whether every frame of a track's page is resident.
fn resident(arena: *Arena, of: deck.arena.Loaded, page: u32) bool {
    return deck.arena.read.run(Arena, arena, of, page * 4096, &heard) == 0;
}

/// A deck's report as its thread publishes it: playing `of`, its playhead at `frame`.
fn reportAt(of: deck.arena.Loaded, frames: u32, frame: u32) deck.engine.Report {
    return .{ .clock = .{}, .written = 0, .at = .{ .frame = frame }, .step = 0, .of = of, .frames = frames, .tempo = 0, .transport = .stopped, .starved = 0, .phase = .running };
}

/// Take a file the test put away again, and have the drive hold that.
fn takeFile(comptime path: [*:0]const u8) !void {
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.unlink(path)));
    linux.sync();
}

/// A 16-bit stereo WAV at `rate` whose frame i is (sampleOf(i), -sampleOf(i)): its header
/// made a field at a time, then its frames.
fn makeWav(buf: []u8, rate: u32, frames: u32) []const u8 {
    @memcpy(buf[0..4], "RIFF");
    std.mem.writeInt(u32, buf[4..8], 36 + frames * 4, .little);
    @memcpy(buf[8..16], "WAVEfmt ");
    std.mem.writeInt(u32, buf[16..20], 16, .little);
    // integer PCM, two channels
    std.mem.writeInt(u16, buf[20..22], 1, .little);
    std.mem.writeInt(u16, buf[22..24], 2, .little);
    std.mem.writeInt(u32, buf[24..28], rate, .little);
    std.mem.writeInt(u32, buf[28..32], rate * 4, .little);
    std.mem.writeInt(u16, buf[32..34], 4, .little);
    std.mem.writeInt(u16, buf[34..36], 16, .little);
    @memcpy(buf[36..40], "data");
    std.mem.writeInt(u32, buf[40..44], frames * 4, .little);
    for (0..frames) |i| {
        std.mem.writeInt(i16, buf[44 + i * 4 ..][0..2], sampleOf(i), .little);
        std.mem.writeInt(i16, buf[46 + i * 4 ..][0..2], -sampleOf(i), .little);
    }
    return buf[0 .. 44 + frames * 4];
}

/// Three seconds at the arena's rate: 33 pages, more than a track is ready on.
const tone_frames = 3 * 44_100;
/// Eight seconds: 87 pages, which a slowed stick takes seconds to give.
const long_frames = 8 * 44_100;
var file_bytes: [44 + long_frames * 4]u8 = undefined;
var heard: [4096][2]f32 = undefined;

test "LOAD with a WAV on the stick: the first file the loader takes is found, loaded and ready; its frames in the arena are the file's, its overview fills, and unloaded its lane is empty" {
    var running: bench.Running = undefined;
    try running.begin();
    defer running.end();
    const shared = &running.shared;
    const left = lane.of(.left, 0);

    // with no drive in, a load is refused, and says why
    try testing.expectEqual(Said.empty, std.meta.activeTag(saidOf(shared, left).?));
    try ask(shared, .{ .load = .{ .deck = .left, .request = 1 } });
    const no_stick = try awaitLane(shared, left, .refused, 1);
    try testing.expectEqual(@as(u32, 1), no_stick.refused.request);
    try testing.expectEqual(deck.core.Refusal.no_stick, no_stick.refused.why);

    far.stickPlug(.port_1);
    // a case that fails leaves no stick in for the next
    errdefer far.stickPull(.port_1);
    _ = try bench.awaitState(shared, .port_1, .present);
    // the drive's root, made in the other order than its names': the tone; a file that is
    // no audio, whose name comes before it; and a directory whose name comes before both
    try putFile("/run/stick/1/a tone.wav", makeWav(&file_bytes, 44_100, tone_frames));
    try putFile("/run/stick/1/0 notes.txt", "not a wave file");
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.mkdir("/run/stick/1/+ folder.wav", 0o755)));

    try ask(shared, .{ .load = .{ .deck = .left, .request = 2 } });
    const ready = (try awaitLane(shared, left, .ready, 2)).ready;
    try testing.expectEqual(@as(u32, 2), ready.request);
    try testing.expectEqual(@as(u32, tone_frames), ready.frames);
    try testing.expectEqualStrings("a tone.wav", ready.name.slice());
    // the other deck's lane is untouched
    try testing.expectEqual(Said.empty, std.meta.activeTag(saidOf(shared, lane.of(.right, 0)).?));

    // ready: the track's first two seconds are resident, read as a deck reads them
    const arena = running.arena();
    try testing.expectEqual(@as(u32, 0), deck.arena.read.run(Arena, arena, ready.loaded, 0, &heard));
    for (heard[0..4096], 0..) |frame, i| {
        const want: f32 = @as(f32, @floatFromInt(@as(i32, sampleOf(i)) * 256)) * deck.arena.sample.scale;
        try testing.expectEqual(want, frame[0]);
        try testing.expectEqual(-want, frame[1]);
    }

    // and the rest follows: the overview's columns fill to the track's end
    const until = os.sys.monotonicNs() + within_ns;
    var overview: deck.waveform.Overview = undefined;
    while (os.sys.monotonicNs() < until) {
        if (shared.overview[left].read(&overview) != null and overview.filled == deck.waveform.overview.columns) break;
        far.sleepMs(5);
    }
    try testing.expectEqual(@as(u16, deck.waveform.overview.columns), overview.filled);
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

    // unloaded: the lane is empty, its pages are free, and its handle reads nothing
    try ask(shared, .{ .unload = .{ .deck = .left } });
    _ = try awaitLane(shared, left, .empty, null);
    try testing.expectEqual(@as(u32, 4096), deck.arena.read.run(Arena, arena, ready.loaded, 0, &heard));

    // the stick is left as it was found
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.rmdir("/run/stick/1/+ folder.wav")));
    try takeFile("/run/stick/1/0 notes.txt");
    try takeFile("/run/stick/1/a tone.wav");
    far.stickPull(.port_1);
    _ = try bench.awaitState(shared, .port_1, .absent);
}

test "a file at 48,000 Hz is converted as it is loaded: its length is in the arena's frames; a drive with no file the loader takes refuses with why; a drive pulled under a loaded track leaves it gone" {
    var running: bench.Running = undefined;
    try running.begin();
    defer running.end();
    const shared = &running.shared;
    const right = lane.of(.right, 0);

    far.stickPlug(.port_2);
    errdefer far.stickPull(.port_2);
    _ = try bench.awaitState(shared, .port_2, .present);
    // a root that holds no file, only a directory: what LOAD names is not there
    try clearRoot("/run/stick/2");
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.mkdir("/run/stick/2/a folder", 0o755)));
    try ask(shared, .{ .load = .{ .deck = .right, .request = 4 } });
    const nothing = (try awaitLane(shared, right, .refused, 4)).refused;
    try testing.expectEqual(@as(u32, 4), nothing.request);
    try testing.expectEqual(deck.core.Refusal.unknown_item, nothing.why);

    // one file that is not a WAV: nothing is loaded, and why is said
    try putFile("/run/stick/2/readme.txt", "no audio here");
    try ask(shared, .{ .load = .{ .deck = .right, .request = 5 } });
    const refused = (try awaitLane(shared, right, .refused, 5)).refused;
    try testing.expectEqual(@as(u32, 5), refused.request);
    try testing.expectEqual(deck.core.Refusal.not_wav, refused.why);

    // a second of the tone at 48,000 Hz: 44,100 of the arena's frames
    try putFile("/run/stick/2/b at 48.wav", makeWav(&file_bytes, 48_000, 48_000));
    try ask(shared, .{ .load = .{ .deck = .right, .request = 6 } });
    const ready = (try awaitLane(shared, right, .ready, 6)).ready;
    try testing.expectEqual(@as(u32, 6), ready.request);
    try testing.expectEqual(@as(u32, 44_100), ready.frames);
    try testing.expectEqualStrings("b at 48.wav", ready.name.slice());
    // resident from its start, and not silence
    try testing.expectEqual(@as(u32, 0), deck.arena.read.run(Arena, running.arena(), ready.loaded, 0, &heard));
    var loudest: f32 = 0;
    for (heard) |frame| loudest = @max(loudest, @abs(frame[0]));
    try testing.expect(loudest > 0.25 and loudest < 0.35);

    // pulled, with no word: the lane says its track is gone, and what is resident still reads
    far.stickPull(.port_2);
    const gone = (try awaitLane(shared, right, .gone, 6)).gone;
    try testing.expectEqual(@as(u32, 6), gone.request);
    try testing.expectEqual(@as(u32, 0), deck.arena.read.run(Arena, running.arena(), gone.loaded, 0, heard[0..1024]));
    _ = try bench.awaitState(shared, .port_2, .absent);
}

test "pages are made from where the deck's report says its playhead is: moved far into a track a slow stick is still giving, the pages there are resident long before those between; then from the track's start" {
    var running: bench.Running = undefined;
    try running.begin();
    defer running.end();
    const shared = &running.shared;
    const left = lane.of(.left, 0);
    const arena = running.arena();

    far.stickPlug(.port_1);
    errdefer far.stickPull(.port_1);
    _ = try bench.awaitState(shared, .port_1, .present);
    try putFile("/run/stick/1/a long tone.wav", makeWav(&file_bytes, 44_100, long_frames));
    // read from the stick, not from what the kernel kept of the writing; and the stick slow:
    // 200,000 bytes a second, 12 of this file's pages
    try forgetFiles();
    far.stickSlow(.port_1, 200_000, 0);
    far.sleepMs(500);

    try ask(shared, .{ .load = .{ .deck = .left, .request = 9 } });
    const ready = (try awaitLane(shared, left, .ready, 9)).ready;
    try testing.expectEqual(@as(u32, long_frames), ready.frames);
    try testing.expect(resident(arena, ready.loaded, 0));
    try testing.expect(!resident(arena, ready.loaded, 70));

    // a report of another load is not this lane's playhead; this load's is
    var other = ready.loaded;
    other.load +%= 1;
    running.reports[0].publish(&reportAt(other, long_frames, 80 * 4096));
    far.sleepMs(200);
    try testing.expect(!resident(arena, ready.loaded, 80));
    running.reports[0].publish(&reportAt(ready.loaded, long_frames, 70 * 4096 + 17));
    const until = os.sys.monotonicNs() + 5 * std.time.ns_per_s;
    while (os.sys.monotonicNs() < until and !resident(arena, ready.loaded, 70)) far.sleepMs(5);
    try testing.expect(resident(arena, ready.loaded, 70));
    // the pages between were not waited for: in the file's order the playhead's page is
    // some four seconds' reading at the stick's rate, and page 50 two of them
    try testing.expect(!resident(arena, ready.loaded, 50));
    // what is there is the file's: the page's first frame is the tone's at its place
    try testing.expectEqual(@as(u32, 0), deck.arena.read.run(Arena, arena, ready.loaded, 70 * 4096, &heard));
    try testing.expectEqual(@as(f32, @floatFromInt(@as(i32, sampleOf(70 * 4096)) * 256)) * deck.arena.sample.scale, heard[0][0]);

    // the stick at its own rate again: on to the track's end, then from its start to what
    // was left out, until every column of the overview is finished
    far.stickSlow(.port_1, 0, 0);
    const by = os.sys.monotonicNs() + within_ns;
    var overview: deck.waveform.Overview = undefined;
    while (os.sys.monotonicNs() < by) {
        if (shared.overview[left].read(&overview) != null and overview.filled == deck.waveform.overview.columns) break;
        far.sleepMs(5);
    }
    try testing.expectEqual(@as(u16, deck.waveform.overview.columns), overview.filled);
    try testing.expect(resident(arena, ready.loaded, 50));
    try testing.expect(resident(arena, ready.loaded, 86));

    try ask(shared, .{ .unload = .{ .deck = .left } });
    _ = try awaitLane(shared, left, .empty, null);
    try takeFile("/run/stick/1/a long tone.wav");
    far.stickPull(.port_1);
    _ = try bench.awaitState(shared, .port_1, .absent);
}
