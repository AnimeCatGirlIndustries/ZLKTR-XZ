//! A deck's turn with its device: both decks' threads as the program runs them, on the
//! card, each playing a tone at a tempo that matters, and what each counted of its turns.
//! A reading is the two threads started afresh, each deck's lane said to hold a track, as
//! the disk thread says it, and the tempo sent as the controls thread sends it (the slider's
//! event), PLAY pressed on each deck's jog by a hand at the unit, BLOCKS
//! turns of each waited for, and the threads stopped, so that each line's counts are its own.
//!
//! PLAY is a deck's own, an edge of its jog's reply (spec/controls.md): nothing else starts a
//! deck. So a reading asks, in the log, for PLAY on both decks, and waits for both to say
//! they play: this program is a sitting's tool, with someone at the deck.
//!
//! The audio is a tone this program places in an arena of its own: a lane a deck, only as
//! many pages as a reading at the fastest tempo walks. No drive. The card is the deck
//! program's, which is stopped for the sitting.
const std = @import("std");
const os = @import("os");
const board = @import("board");
const deck = @import("deck");
const devices = @import("devices");

const arena = deck.arena;
const engine = deck.engine;
const config = deck.config;

const log = std.log.scoped(.measure);

/// The most turns a reading takes: 20,000 is 58 s of audio at a period of 128 frames, what
/// a sitting asks. A reading asked for more takes this many, and says so.
pub const turns_most = 20_000;

/// Pages a track holds beyond what a reading walks: the turns a deck makes while the
/// reading's own thread is late to see it has made enough, up to 120 of them.
const margin_pages = 8;

/// The arena: the deck's pages, a lane a deck, each lane's track as long as a reading of
/// `turns_most` at twice its speed, the tempo's limit, walks and `margin_pages` more: 60 MiB, locked with the
/// rest of the program.
const pages = board.decks * ((std.math.divCeil(u32, turns_most * config.audio.block_frames * 2, config.arena.page_frames) catch unreachable) + margin_pages);
const Cache = arena.Arena(.{
    .pages = pages,
    .page_bytes = arena.Deck.page_bytes,
    .lanes = board.decks,
    .max_track_pages = pages / board.decks,
    .filling = 1,
});
const page_frames = arena.read.pageFrames(Cache);
const DeckThread = deck.threads.deck.Of(Cache);

/// The tone: 1 kHz at half of full scale, both channels, made as ten whole cycles at the
/// arena's rate and repeated.
const tone_hz = 1000;
const tone_cycles = 10;
const tone_period = config.arena.rate * tone_cycles / tone_hz;
const tone_level: f64 = 0.5 / deck.core.audio.sample.scale;

comptime {
    std.debug.assert(config.arena.rate * tone_cycles % tone_hz == 0);
}

var memory: [Cache.memory_bytes]u8 align(4096) = undefined;
var cache: Cache = undefined;
var shared: [board.decks]deck.threads.deck.Shared = undefined;
var threads: [board.decks]DeckThread = undefined;
/// What the disk thread would say of each deck's lane.
var lanes: [board.decks]deck.core.rt.Published(deck.disk.lane.Said) = @splat(.{});
/// The tracks' marks, as the loader would publish them: none is.
var marks: [board.decks]deck.core.rt.Published(deck.disk.lane.Marks) = @splat(.{});

/// The tempos a reading is made at, as a deck is brought to each: TEMPO RANGE pressed
/// `ranges` times from the range a deck begins at, a tenth, then the slider at `slider`,
/// parts a million of its travel; with what each is for.
const tempos = [_]struct { ranges: u8 = 0, slider: i32, what: []const u8 }{
    .{ .slider = 0, .what = "its own speed, a copy of the track's frames" },
    .{ .slider = 800_000, .what = "+8%, the sinc engine between frames" },
    .{ .slider = -800_000, .what = "-8%" },
    .{ .ranges = 2, .slider = 1_000_000, .what = "+50%, the widest range's stop: the fastest a slider asks" },
};
comptime {
    // the last reading is at the widest range, its presses on from where a deck begins
    const tempo = deck.core.control.tempo;
    var range = tempo.range_default;
    for (0..tempos[tempos.len - 1].ranges) |_| range = tempo.next(range);
    std.debug.assert(tempo.ranges_ppm[range] == std.mem.max(u32, &tempo.ranges_ppm));
}

/// How long a thread of this program's may take to come into place: a deck's, its device
/// opened and prepared; the block's readings', placed as a deck's.
pub const place_limit_ns = 5 * std.time.ns_per_s;

/// How long a reading waits for a hand to press PLAY on both decks.
const press_limit_ns = 60 * std.time.ns_per_s;

/// Each deck's track: as many pages as a reading of `blocks` at twice its speed walks, and
/// no more than a lane's share. Its length in frames.
fn place(blocks: u32) u32 {
    var cycle: [tone_period][2]i32 = undefined;
    for (&cycle, 0..) |*f, n| {
        const value: i32 = @intFromFloat(@round(tone_level * @sin(2 * std.math.pi * tone_hz * @as(f64, @floatFromInt(n)) / config.arena.rate)));
        f.* = .{ value, value };
    }
    const walked = @as(u64, blocks) * engine.block.block_frames * 2;
    const track_pages: u32 = @intCast(@min(Cache.max_track_pages, (std.math.divCeil(u64, walked, page_frames) catch unreachable) + margin_pages));
    var frames: [page_frames][2]i32 = undefined;
    for (0..board.decks) |lane| {
        std.debug.assert(cache.reserve(@intCast(lane), track_pages) == .reserved);
        for (0..track_pages) |page| {
            for (&frames, 0..) |*f, i| f.* = cycle[(page * page_frames + i) % tone_period];
            const ticket = cache.take(@intCast(lane), @intCast(page)).fresh;
            arena.sample.store(cache.bytes(ticket).?, &frames);
            std.debug.assert(cache.publish(ticket) == .done);
        }
    }
    return track_pages * page_frames;
}

/// Both decks say they play.
fn bothPlaying() bool {
    for (&shared) |*s| {
        var report: engine.Report = undefined;
        if (s.report.read(&report) == null or report.view.transport != .playing) return false;
    }
    return true;
}

/// Every reading, a line a deck each. False when one could not be made.
pub fn run(asked: u32) bool {
    const blocks = @min(asked, turns_most);
    cache.init(&memory);
    const frames = place(blocks);
    log.info("turn: both decks' threads as the program runs them, on the card, {d} periods of {d} frames; a tone in an arena of this program's own, {d} frames a deck; {d} turns a reading{s}", .{ config.audio.periods, engine.block.block_frames, frames, blocks, if (asked > blocks) ", the most a reading takes" else "" });
    var whole = true;
    for (tempos) |tempo| whole = reading(blocks, frames, tempo.ranges, tempo.slider, tempo.what) and whole;
    return whole;
}

/// One reading: both decks' threads started, sent the track, the tempo and PLAY, `blocks`
/// turns of each waited for, stopped; each deck's counts said.
fn reading(blocks: u32, frames: u32, ranges: u8, slider: i32, what: []const u8) bool {
    var started: usize = 0;
    defer for (threads[0..started]) |*t| t.stop();
    for (std.enums.values(board.Deck), &threads, &shared, &lanes, &marks) |which, *t, *s, *said, *m| {
        s.* = .{};
        t.init(which, s, &cache, said, m);
        t.start() catch |e| {
            log.err("turn: {s}'s thread could not be started: {t}", .{ deck.threads.deck.name(which), e });
            return false;
        };
        started += 1;
        if (t.thread.awaitInPlace(place_limit_ns) != .in_place) {
            log.err("turn: {s}'s thread did not come into place: its device", .{deck.threads.deck.name(which)});
            return false;
        }
        const lane: u8 = @backingInt(which);
        said.publish(&.{ .held = .{ .ready = .{ .loaded = cache.loaded(lane), .frames = frames, .name = .cut("measured") } } });
        // its stream begun: the program's owner of the machine's state does it there
        s.told.start();
        for (0..ranges) |_| std.debug.assert(s.commands.push(&.at(os.sys.monotonicNs(), .tempo_range)));
        std.debug.assert(s.commands.push(&.at(os.sys.monotonicNs(), .{ .slide = slider })));
    }
    // each jog written its display's first frame, as the controls thread writes it in the
    // program: a jog takes its platter's inputs only while it is written frames (xz-linux,
    // jog.md, "No frames at all"), so with none no press of PLAY reaches its deck. Refused
    // as busy, a frame written before still waits to go out, which is a display's frame too
    var displays: [board.decks]devices.links.Link = undefined;
    for (std.enums.values(board.Deck), &displays) |which, *d| d.* = .init(board.links.jogOf(which), .write);
    defer for (&displays) |*d| d.close();
    for (std.enums.values(board.Deck), &displays) |which, *d| {
        var shown: [devices.links.jog_display.frame_len]u8 = undefined;
        devices.links.jog_display.frame(.{ .number = 0, .body = .{ .status = .{} } }, which, .simple, (deck.lights.Lights{}).jogAt(which, 0), &shown);
        const wrote = d.open() and switch (d.write(&shown)) {
            .wrote, .busy => true,
            .failed => false,
        };
        if (!wrote) {
            log.err("turn: {s}'s jog could not be written its display: its presses would not reach the deck", .{deck.threads.deck.name(which)});
            return false;
        }
    }
    // PLAY, by a hand at each deck's jog
    log.info("turn, {s}: press PLAY on deck 1 and deck 2", .{what});
    const pressed_by = os.sys.monotonicNs() + press_limit_ns;
    while (!bothPlaying()) {
        if (os.sys.monotonicNs() > pressed_by) {
            log.err("turn, {s}: PLAY was not pressed on both decks within {d} s", .{ what, press_limit_ns / std.time.ns_per_s });
            return false;
        }
        os.sys.sleepNs(10 * std.time.ns_per_ms);
    }
    // every deck's `blocks` turns from PLAY, waited for; a turn is a period, so the wait is
    // the reading's own length, and a reading that never ends is a deck's thread that stopped.
    // What was counted before PLAY, the silence while the hand came, is taken off
    var from: [board.decks]engine.report.Counts = @splat(.{});
    for (&shared, &from) |*s, *f| _ = s.counts.read(f);
    const limit = os.sys.monotonicNs() + 4 * @as(u64, blocks) * deck.config.audio.block_frames * std.time.ns_per_s / config.arena.rate + place_limit_ns;
    var counts: [board.decks]engine.report.Counts = from;
    while (true) {
        var done = true;
        for (&shared, &counts, from) |*s, *c, f| {
            var now: engine.report.Counts = undefined;
            if (s.counts.read(&now) != null) c.* = now;
            if (c.turns -% f.turns < blocks) done = false;
        }
        if (done) break;
        if (os.sys.monotonicNs() > limit) {
            log.err("turn, {s}: the decks did not make {d} turns in time", .{ what, blocks });
            return false;
        }
        os.sys.sleepNs(10 * std.time.ns_per_ms);
    }
    for (std.enums.values(board.Deck), counts, from) |which, c, f| {
        const turns = c.turns -% f.turns;
        log.info("turn, {s}, {s}: {d} turns, mean {d} us, longest {d} us, over {d} us {d}; underruns {d}, suspensions {d}, blocks with no room {d}, starved {d}, the track ended {d}", .{
            deck.threads.deck.name(which), what,                           turns,                      (c.turn_us_total -% f.turn_us_total) / turns, c.turn_us_most,
            config.audio.turn_budget_us,   c.over_budget -% f.over_budget, c.underruns -% f.underruns, c.suspensions -% f.suspensions,               c.no_room -% f.no_room,
            c.starved -% f.starved,        c.ended -% f.ended,
        });
    }
    return true;
}
