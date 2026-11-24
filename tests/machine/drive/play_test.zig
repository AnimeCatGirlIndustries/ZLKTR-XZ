//! A track loaded from a stick and played: the disk thread and a deck's thread, joined as
//! the program's start joins them (the deck's report where the disk thread reads it, both
//! over the one arena), with the test where the controls thread is: it asks the disk thread
//! for a load and sends the deck its commands. The runner plugs the stick and listens at
//! the far end of the deck's link.
//!
//! As the deck's own cases, nothing here waits for a time: each step waits for what a
//! thread says, and a take is judged over a run of blocks the deck's counts say no stall
//! fell in (tests/machine/deck/thread_test.zig).
const std = @import("std");
const os = @import("os");
const board = @import("board");
const deck = @import("deck");
const far = @import("far");
const bench = @import("bench.zig");

const linux = std.os.linux;
const testing = std.testing;
const engine = deck.engine;
const lane = deck.disk.lane;
const Arena = deck.arena.Deck;
const DeckThread = deck.threads.deck.Of(Arena);
const rate = deck.config.arena.rate;

/// The track's tone, as the deck's cases have it: 1 kHz at half of full scale on both
/// channels, ten cycles 441 frames; here as a 16-bit WAV, so half scale is 16,384.
const tone_hertz = 1000;
const tone_level = 4_194_304;
const tone_period = 441;
/// Forty seconds, as the deck's cases have it: longer than this case plays it for on an
/// emulator that stalls, where each of its waits may take twenty seconds and the deck plays
/// on through them. A track that ran out under it fails by name, never as a wrong tone.
const track_frames = 40 * rate;

var file_bytes: [44 + track_frames * 4]u8 = undefined;

/// The tone's WAV: its header a field at a time, then its frames, each the tone's sample
/// rounded to 16 bits.
fn makeTone() []const u8 {
    const buf = &file_bytes;
    @memcpy(buf[0..4], "RIFF");
    std.mem.writeInt(u32, buf[4..8], 36 + track_frames * 4, .little);
    @memcpy(buf[8..16], "WAVEfmt ");
    std.mem.writeInt(u32, buf[16..20], 16, .little);
    std.mem.writeInt(u16, buf[20..22], 1, .little);
    std.mem.writeInt(u16, buf[22..24], 2, .little);
    std.mem.writeInt(u32, buf[24..28], rate, .little);
    std.mem.writeInt(u32, buf[28..32], rate * 4, .little);
    std.mem.writeInt(u16, buf[32..34], 4, .little);
    std.mem.writeInt(u16, buf[34..36], 16, .little);
    @memcpy(buf[36..40], "data");
    std.mem.writeInt(u32, buf[40..44], track_frames * 4, .little);
    var cycle: [tone_period]i16 = undefined;
    for (&cycle, 0..) |*s, n| s.* = @intFromFloat(@round(tone_level / 256 * @sin(2 * std.math.pi * tone_hertz * @as(f64, @floatFromInt(n)) / rate)));
    for (0..track_frames) |i| {
        std.mem.writeInt(i16, buf[44 + i * 4 ..][0..2], cycle[i % tone_period], .little);
        std.mem.writeInt(i16, buf[46 + i * 4 ..][0..2], cycle[i % tone_period], .little);
    }
    return buf;
}

/// Write a file in a mounted drive's root and have the drive hold it.
fn putFile(comptime path: [*:0]const u8, bytes: []const u8) !void {
    const fd = os.sys.open(path, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true }, 0o644) orelse return error.TestUnexpectedResult;
    defer os.sys.close(fd);
    var at: usize = 0;
    while (at < bytes.len) at += os.sys.write(fd, bytes[at..]).wrote;
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.syncfs(fd)));
}

/// The kernel forgets what it holds of every file: the next read is the stick's.
fn forgetFiles() !void {
    const fd = os.sys.open("/proc/sys/vm/drop_caches", .{ .ACCMODE = .WRONLY }, 0) orelse return error.TestUnexpectedResult;
    defer os.sys.close(fd);
    try testing.expectEqual(@as(usize, 1), os.sys.write(fd, "3").wrote);
}

/// The decks' threads' shared values, and the left deck's thread.
var decks: [board.decks]deck.threads.deck.Shared = @splat(.{});
var left: DeckThread = undefined;

/// How long a thread is given to say something: only what a machine that stalls under a
/// busy host needs.
const patience_ns = 20 * std.time.ns_per_s;

/// The left deck as the case sees it: its report and counts as last read whole.
const Deck = struct {
    report: engine.Report = undefined,
    counts: engine.report.Counts = .{},

    fn look(self: *Deck) void {
        var report: engine.Report = undefined;
        if (decks[0].report.read(&report) != null) self.report = report;
        var counts: engine.report.Counts = undefined;
        if (decks[0].counts.read(&counts) != null) self.counts = counts;
    }

    fn send(_: *Deck, command: engine.Command) !void {
        try testing.expect(decks[0].commands.push(&command));
    }

    fn until(self: *Deck, comptime is: fn (*const engine.Report) bool, what: []const u8) !void {
        const limit = os.sys.monotonicNs() + patience_ns;
        while (true) {
            self.look();
            if (decks[0].report.generation() != 0 and is(&self.report)) return;
            if (os.sys.monotonicNs() > limit) {
                std.debug.print("the deck never said {s}: its report is {any}, its counts {any}\n", .{ what, self.report, self.counts });
                return error.TestUnexpectedResult;
            }
            far.sleepMs(2);
        }
    }

    fn stalls(self: *const Deck) u32 {
        return self.counts.underruns +% self.counts.suspensions +% self.counts.no_room;
    }

    /// Wait until the device has been written `frames` frames in one stream with no stall,
    /// the deck running and its transport `transport` throughout.
    fn cleanRun(self: *Deck, frames: u64, transport: engine.deck.Transport) !void {
        const limit = os.sys.monotonicNs() + patience_ns;
        self.look();
        var stream = self.report.clock.stream;
        var from = self.report.written;
        var stalled = self.stalls();
        while (true) {
            far.sleepMs(2);
            self.look();
            if (self.report.of != null and self.report.at.frame >= self.report.frames) {
                std.debug.print("the deck's track ran out before a clean run: its report is {any}\n", .{self.report});
                return error.TestUnexpectedResult;
            }
            if (self.report.clock.stream != stream or self.stalls() != stalled or self.report.phase != .running or !std.meta.eql(self.report.transport, transport) or self.report.written < from) {
                stream = self.report.clock.stream;
                from = self.report.written;
                stalled = self.stalls();
            } else if (self.report.written - from >= frames) return;
            if (os.sys.monotonicNs() > limit) {
                std.debug.print("the deck never wrote {d} frames with no stall: its report is {any}, its counts {any}\n", .{ frames, self.report, self.counts });
                return error.TestUnexpectedResult;
            }
        }
    }
};

fn playing(report: *const engine.Report) bool {
    return report.transport == .playing and report.step != 0 and report.phase == .running;
}

fn stopped(report: *const engine.Report) bool {
    return report.transport == .stopped and report.step == 0;
}

/// Past the pages a track is ready on: what is played from here was loaded while the deck
/// played.
fn pastReady(report: *const engine.Report) bool {
    return report.at.frame > (deck.config.load.ready_pages + 1) * 4096;
}

/// A tenth of a second with no stall, and the half of it the far end judges.
const clean_frames = rate / 10;
const judged_frames = clean_frames / 2;

/// The tone as the far end is to find it at a tempo, as the deck's cases judge it.
fn heard(tempo_ppm: i32) far.Tone {
    return .{
        .millihertz = @intCast(@divTrunc(@as(i64, tone_hertz) * 1000 * (1_000_000 + tempo_ppm), 1_000_000)),
        .within = 500,
        .low = tone_level - tone_level * 3 / 100,
        .high = tone_level + tone_level * 3 / 100,
    };
}

test "a WAV on a stick, loaded as LOAD asks and played: heard at its pitch past the pages it was ready on while the rest is still read, at a tempo 8% up, and PLAY again pauses it; nothing played was missing" {
    // the disk thread reading the decks' reports where their threads publish them, and the
    // left deck's thread over the arena the disk thread fills
    decks = @splat(.{});
    var running: bench.Running = undefined;
    try running.beginWith(.{ .decks = &decks });
    defer running.end();
    left.init(.left, &decks[0], running.arena());
    try left.start();
    var deck_going = true;
    defer if (deck_going) left.stop();
    try testing.expectEqual(deck.Thread.Placed.in_place, left.thread.awaitInPlace(5 * std.time.ns_per_s));
    const shared = &running.shared;
    const l = lane.of(.left, 0);

    far.stickPlug(.usb_1);
    errdefer far.stickPull(.usb_1);
    _ = try bench.awaitState(shared, .usb_1, .present);
    try putFile("/run/stick/1/a tone to play.wav", makeTone());
    // read from the stick at 400,000 bytes a second: a little over twice what the track
    // plays at, so the deck plays while its pages go on arriving
    try forgetFiles();
    far.stickSlow(.usb_1, 400_000, 0);
    far.sleepMs(500);

    // LOAD, as the controls thread asks it; the deck sent its load once its lane is ready
    try testing.expect(shared.requests.push(&.{ .load = .{ .deck = .left, .request = 31 } }));
    os.sys.signal(shared.wake);
    const ready = ready: {
        const limit = os.sys.monotonicNs() + patience_ns;
        while (os.sys.monotonicNs() < limit) : (far.sleepMs(5)) {
            var said: lane.Said = undefined;
            if (shared.lane[l].read(&said) == null) continue;
            if (said == .ready and said.ready.request == 31) break :ready said.ready;
        }
        return error.TestUnexpectedResult;
    };
    try testing.expectEqual(@as(u32, track_frames), ready.frames);
    // ready on its first pages, not on all of them
    try testing.expect(deck.arena.read.run(Arena, running.arena(), ready.loaded, 150 * 4096, &frame_of) != 0);

    var d: Deck = .{};
    try d.send(.{ .load = .{ .of = ready.loaded, .frames = ready.frames } });
    try d.send(.{ .press = .play });
    try d.until(playing, "that it was playing");
    // past the pages it was ready on: heard at the tone's own pitch
    try d.until(pastReady, "that it had played past the pages its track was ready on");
    far.soundTake(.left);
    try d.cleanRun(clean_frames, .playing);
    far.soundTone(.left, judged_frames, heard(0));
    // the tempo 8% up: 1,080 Hz
    try d.send(.{ .tempo = 80_000 });
    far.sleepMs(100);
    far.soundTake(.left);
    try d.cleanRun(clean_frames, .playing);
    try testing.expectEqual(@as(i32, 80_000), d.report.tempo);
    far.soundTone(.left, judged_frames, heard(80_000));
    // PLAY again: paused, silent
    try d.send(.{ .press = .play });
    try d.until(stopped, "that it had stopped");
    far.sleepMs(100);
    far.soundTake(.left);
    try d.cleanRun(clean_frames, .stopped);
    far.soundSilence(.left, judged_frames);

    // every frame the deck played was in the arena when it was wanted, and none clipped
    left.stop();
    deck_going = false;
    d.look();
    try testing.expectEqual(@as(u32, 0), d.counts.starved);
    try testing.expectEqual(@as(u32, 0), d.counts.clipped);

    try testing.expect(shared.requests.push(&.{ .unload = .{ .deck = .left } }));
    os.sys.signal(shared.wake);
    far.stickSlow(.usb_1, 0, 0);
    const limit = os.sys.monotonicNs() + patience_ns;
    while (os.sys.monotonicNs() < limit) : (far.sleepMs(5)) {
        var said: lane.Said = undefined;
        if (shared.lane[l].read(&said) != null and said == .empty) break;
    }
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.unlink("/run/stick/1/a tone to play.wav")));
    linux.sync();
    far.stickPull(.usb_1);
    _ = try bench.awaitState(shared, .usb_1, .absent);
}

var frame_of: [1][2]f32 = undefined;
