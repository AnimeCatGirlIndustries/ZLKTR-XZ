//! What a jog's display is to show of a deck, made from the deck's report: the one place
//! the report's frames and parts a million become the jog's milliseconds and hundredths
//! (docs/components/deck/spec/jog-display.md). Pure; the controls thread makes a view on
//! its tick from the report it reads there, and hands it to the jog's sender
//! (`links/jog_display.zig`).
//!
//! A deck stopped where its cue is, is `cued`; stopped elsewhere, `paused`. Its loop is
//! shown once it has both ends, set or looping: a start alone (IN with no OUT yet) shows
//! nothing. The track's tempo is its grid's where the deck is heard, and none with no grid.
//!
//! The jog's PLAY, CUE, LOOP IN and LOOP OUT lights show the deck's state in the stock
//! program's patterns (spec/links.md, "The patterns"), and its loop's in the patterns
//! proposed for it ("Proposed: the loop's lights"): `litOf` says the state, `lightsOf` the
//! lights a time into it and into the loop's state, as the controls thread asks at each
//! frame it writes.
const std = @import("std");
const config = @import("config");
const engine = @import("../engine/root.zig");
const jog_display = @import("../links/jog_display.zig");
const core = @import("zlktr_core");
const Position = core.sinc.position.Position;
const Grid = core.model.grid.Grid;
const Loaded = @import("../arena/arena.zig").Loaded;
const overview = @import("../waveform/overview.zig");

const View = jog_display.View;
const Ms = jog_display.Ms;
const Lights = jog_display.Lights;

/// Parts a million in a hundredth of a percent: the report's tempo is the first, the jog's
/// the second.
const ppm_a_hundredth = 100;

/// An overview column's greatest peak (`overview`'s level is a byte).
const peak_most: u32 = std.math.maxInt(u8);

/// The milliseconds of `frames` of the arena's, rounded down.
fn msOf(frames: u32) Ms {
    return @intCast(@as(u64, frames) * 1000 / config.arena.rate);
}

/// The track's own tempo where the deck is heard, in hundredths of a beat a minute: its
/// grid's there, a tempo alone the whole track's. Null with no grid, and past what the
/// view's number holds.
fn bpmOf(grid: *const Grid, at: u32) ?u16 {
    const beat_frames = grid.beatFramesAt(at) orelse return null;
    return std.math.cast(u16, core.units.microBpmFromBeatFrames(config.arena.rate, beat_frames) / micro_bpm_a_hundredth);
}

/// Millionths of a beat a minute in a hundredth of one.
const micro_bpm_a_hundredth = 10_000;

/// The view of the deck `report` describes, its playhead where the deck is heard at `t_ns`
/// (`engine.Report.heardFrame`, as the main screen draws it); `grid` its track's grid, null
/// when none is known of the report's load.
pub fn of(report: engine.Report, grid: ?*const Grid, t_ns: u64) View {
    // a tempo is held to the deck's limit, 100%: in hundredths of a percent it fits
    const tempo: i16 = @intCast(std.math.clamp(@divTrunc(report.view.tempo, ppm_a_hundredth), std.math.minInt(i16), std.math.maxInt(i16)));
    const loaded = report.view.of orelse return .{ .tempo = tempo };
    // where it is heard: before the first frame is the start, past the end the end
    const at = if (report.view.at.frame == Position.before_start.frame) 0 else report.heardFrame(t_ns);
    return .{ .tempo = tempo, .track = .{ .loaded = .{
        .id = @bitCast(loaded),
        .transport = switch (report.view.transport) {
            .playing => .playing,
            .stopped => if (report.view.on_cue) .cued else .paused,
        },
        .playhead = msOf(at),
        .length = msOf(report.view.frames),
        .cue = msOf(report.view.cue),
        .loop = switch (report.view.loop.state) {
            .set, .looping => .{ .start = msOf(report.view.loop.in), .end = msOf(report.view.loop.out) },
            .none, .started => null,
        },
        .bpm = if (grid) |g| bpmOf(g, at) else null,
        .slip = if (report.view.slip) |under| msOf(@min(under, report.view.frames)) else null,
    } } };
}

/// A deck's hot cues as its jog is told them: each one's place in milliseconds.
pub fn hotCuesOf(points: *const engine.report.Points) jog_display.HotCues {
    var out: jog_display.HotCues = undefined;
    for (&out, points.hot) |*ms, hot| ms.* = if (hot) |frame| msOf(frame) else null;
    return out;
}

/// What a deck's lights show: its track, whether it plays, and where it stands.
pub const Lit = enum { empty, loading, cued, playing, stopped };

/// The deck's state for its lights: a lane loading is `loading` whatever the deck holds.
pub fn litOf(view: View, loading: bool) Lit {
    if (loading) return .loading;
    return switch (view.track) {
        .empty => .empty,
        .loaded => |l| switch (l.transport) {
            .cued => .cued,
            .playing => .playing,
            .paused => .stopped,
        },
    };
}

/// The lights `lit` shows `in_ms` after it began, `marked_ms` after a cue was last set or
/// returned to (null when none was), with the deck's loop `loop_ms` into `loop`: each blink
/// lit first. On a deck that holds a track, a loop started blinks LOOP IN, and a loop played
/// round blinks LOOP IN and LOOP OUT together; else LOOP OUT is lit in every state.
pub fn lightsOf(lit: Lit, in_ms: u64, marked_ms: ?u64, loop: engine.deck.LoopView.State, loop_ms: u64) Lights {
    const c = config.control.lights;
    var lights: Lights = switch (lit) {
        .empty => .{ .loop_in = true, .loop_out = true },
        .loading => .{ .play = true, .loop_in = blink(in_ms, c.loop_in_ms), .loop_out = true },
        .cued => .{ .play = blink(in_ms, c.play_at_cue_ms), .cue = true, .loop_in = true, .loop_out = true },
        .playing => .{ .play = true, .cue = true, .loop_in = true, .loop_out = true },
        .stopped => .{ .play = blink(in_ms, c.play_stopped_ms), .cue = blink(in_ms, c.cue_stopped_ms), .loop_in = true, .loop_out = true },
    };
    switch (lit) {
        .empty, .loading => {},
        .cued, .playing, .stopped => {
            if (marked_ms) |since| if (since < c.marked_for_ms) {
                lights.loop_in = blink(since, c.loop_in_ms);
            };
            switch (loop) {
                .none, .set => {},
                .started => lights.loop_in = blink(loop_ms, c.loop_in_ms),
                .looping => {
                    lights.loop_in = blink(loop_ms, c.looping_ms);
                    lights.loop_out = lights.loop_in;
                },
            }
        },
    }
    return lights;
}

/// A light blinking `half_ms` on, then `half_ms` off, `ms` after it began: on first.
fn blink(ms: u64, half_ms: u64) bool {
    return (ms / half_ms) % 2 == 0;
}

/// Whether a cue was set or returned to between `was` and `now`: the deck stopped at its cue
/// from playing or from elsewhere, or the same track's cue moved.
pub fn cueMarked(was: View, was_lit: Lit, now: View, now_lit: Lit) bool {
    if (now_lit == .cued and (was_lit == .playing or was_lit == .stopped)) return true;
    const before = switch (was.track) {
        .loaded => |l| l,
        .empty => return false,
    };
    const after = switch (now.track) {
        .loaded => |l| l,
        .empty => return false,
    };
    return before.id == after.id and !std.meta.eql(before.cue, after.cue);
}

/// The jog's strip made from a lane's overview, once every column of it is finished: each
/// of the strip's 600 columns the largest peak of the overview's columns it covers, scaled
/// from a peak's 255 to the tallest column the stock program sent. False, `out` untouched,
/// while the overview is of no load or not whole.
pub fn stripOf(made: *const overview.Overview, out: *jog_display.Strip) bool {
    const load = made.of orelse return false;
    if (made.filled < overview.columns) return false;
    var heights: [jog_display.strip_columns]u8 = undefined;
    for (&heights, 0..) |*h, i| {
        const first = i * overview.columns / jog_display.strip_columns;
        const end = (i + 1) * overview.columns / jog_display.strip_columns;
        var peak: u8 = 0;
        for (made.columns[first..end]) |c| peak = @max(peak, c.peak);
        h.* = @intCast((@as(u32, peak) * jog_display.strip_height_most + peak_most / 2) / peak_most);
    }
    out.init(@bitCast(load), &heights);
    return true;
}

const testing = std.testing;

fn reportOf(of_load: ?Loaded, at: u32, frames: u32, tempo: i32, transport: engine.deck.Transport) engine.Report {
    return .{ .view = .{ .at = .{ .frame = at }, .of = of_load, .frames = frames, .tempo = tempo, .transport = transport }, .clock = .{}, .written = 0, .step = 0, .starved = 0, .phase = .running };
}

test "an empty deck: no track, its tempo still shown, in hundredths of a percent" {
    const v = of(reportOf(null, 0, 0, 25_000, .stopped), null, 0);
    try testing.expectEqual(@as(i16, 250), v.tempo);
    try testing.expect(v.track == .empty);
}

test "a loaded deck: its load as the view's number, the playhead, the length and the cue in milliseconds, its transport" {
    const load: Loaded = .{ .lane = 1, .load = 7 };
    const v = of(reportOf(load, 44_100 * 10 + 441, 44_100 * 319 + 31_444, -8_000, .playing), null, 0);
    const l = v.track.loaded;
    try testing.expectEqual(@as(u32, @bitCast(load)), l.id);
    try testing.expectEqual(jog_display.Transport.playing, l.transport);
    try testing.expectEqual(@as(Ms, 10_010), l.playhead);
    try testing.expectEqual(@as(Ms, 319_713), l.length);
    try testing.expectEqual(@as(i16, -80), v.tempo);
    try testing.expectEqual(@as(?Ms, 0), l.cue);
    try testing.expectEqual(@as(?u16, null), l.bpm);
    // stopped on its cue point, as the deck says: cued; stopped elsewhere: paused
    var r = reportOf(load, 44_100, 44_100 * 60, 0, .stopped);
    r.view.cue = 44_100;
    r.view.on_cue = true;
    try testing.expectEqual(jog_display.Transport.cued, of(r, null, 0).track.loaded.transport);
    try testing.expectEqual(@as(?Ms, 1000), of(r, null, 0).track.loaded.cue);
    r.view.on_cue = false;
    try testing.expectEqual(jog_display.Transport.paused, of(r, null, 0).track.loaded.transport);
}

test "a deck slip holds away: the place its motor has gone on to, in milliseconds, held to the track; none while nothing holds it away" {
    var r = reportOf(.{ .lane = 0, .load = 3 }, 44_100, 44_100 * 60, 0, .playing);
    try testing.expectEqual(@as(?Ms, null), of(r, null, 0).track.loaded.slip);
    r.view.slip = 44_100 * 5 + 441;
    try testing.expectEqual(@as(?Ms, 5_010), of(r, null, 0).track.loaded.slip);
    try testing.expectEqual(@as(Ms, 1_000), of(r, null, 0).track.loaded.playhead);
    r.view.slip = 44_100 * 61;
    try testing.expectEqual(@as(?Ms, 60_000), of(r, null, 0).track.loaded.slip);
}

test "a deck's hot cues for its jog: each one's frame in milliseconds, rounded down; one not set none" {
    try testing.expectEqual(@as(jog_display.HotCues, @splat(null)), hotCuesOf(&.{}));
    var points: engine.report.Points = .{};
    points.hot[0] = 0;
    points.hot[3] = config.arena.rate * 3 / 2;
    // one frame short of two seconds is 1,999 ms and a part: 1,999
    points.hot[7] = 2 * config.arena.rate - 1;
    var want: jog_display.HotCues = @splat(null);
    want[0] = 0;
    want[3] = 1500;
    want[7] = 1999;
    try testing.expectEqual(want, hotCuesOf(&points));
}

test "a deck's loop in milliseconds once it has both ends, set or looping; a start alone shows none" {
    var r = reportOf(.{ .lane = 0, .load = 3 }, 0, 44_100 * 60, 0, .playing);
    try testing.expectEqual(@as(?jog_display.Loop, null), of(r, null, 0).track.loaded.loop);
    r.view.loop = .{ .state = .started, .in = 44_100 };
    try testing.expectEqual(@as(?jog_display.Loop, null), of(r, null, 0).track.loaded.loop);
    r.view.loop = .{ .state = .looping, .in = 44_100, .out = 44_100 * 2 + 441 };
    try testing.expectEqual(@as(?jog_display.Loop, .{ .start = 1_000, .end = 2_010 }), of(r, null, 0).track.loaded.loop);
    r.view.loop.state = .set;
    try testing.expectEqual(@as(?jog_display.Loop, .{ .start = 1_000, .end = 2_010 }), of(r, null, 0).track.loaded.loop);
}

test "the lights' state: no track, loading whatever is held, cued, playing, stopped elsewhere" {
    const loaded = struct {
        fn of(transport: jog_display.Transport) View {
            return .{ .track = .{ .loaded = .{ .id = 1, .transport = transport, .playhead = 0, .length = 1000 } } };
        }
    }.of;
    try testing.expectEqual(Lit.empty, litOf(.{}, false));
    try testing.expectEqual(Lit.loading, litOf(.{}, true));
    try testing.expectEqual(Lit.loading, litOf(loaded(.playing), true));
    try testing.expectEqual(Lit.cued, litOf(loaded(.cued), false));
    try testing.expectEqual(Lit.playing, litOf(loaded(.playing), false));
    try testing.expectEqual(Lit.stopped, litOf(loaded(.paused), false));
}

fn fourOf(lights: Lights) [4]bool {
    return .{ lights.play, lights.cue, lights.loop_in, lights.loop_out };
}

test "the patterns: steady with no track and playing; PLAY lit through a load, LOOP IN blinking; at the cue PLAY blinking; stopped elsewhere PLAY at 1 Hz and CUE at 2 Hz; LOOP OUT always lit" {
    const c = config.control.lights;
    for ([_]u64{ 0, 333, 10_000 }) |t| {
        try testing.expectEqual([4]bool{ false, false, true, true }, fourOf(lightsOf(.empty, t, null, .none, 0)));
        try testing.expectEqual([4]bool{ true, true, true, true }, fourOf(lightsOf(.playing, t, null, .none, 0)));
    }
    // a load: PLAY lit, LOOP IN on then off every 0.3 s
    try testing.expectEqual([4]bool{ true, false, true, true }, fourOf(lightsOf(.loading, 0, null, .none, 0)));
    try testing.expectEqual([4]bool{ true, false, false, true }, fourOf(lightsOf(.loading, c.loop_in_ms, null, .none, 0)));
    try testing.expectEqual([4]bool{ true, false, true, true }, fourOf(lightsOf(.loading, 2 * c.loop_in_ms, null, .none, 0)));
    // at the cue: PLAY 0.5 s on, 0.5 s off; CUE lit
    try testing.expectEqual([4]bool{ true, true, true, true }, fourOf(lightsOf(.cued, c.play_at_cue_ms - 1, null, .none, 0)));
    try testing.expectEqual([4]bool{ false, true, true, true }, fourOf(lightsOf(.cued, c.play_at_cue_ms, null, .none, 0)));
    // stopped elsewhere: CUE turns twice as often as PLAY
    try testing.expectEqual([4]bool{ true, true, true, true }, fourOf(lightsOf(.stopped, 0, null, .none, 0)));
    try testing.expectEqual([4]bool{ true, false, true, true }, fourOf(lightsOf(.stopped, c.cue_stopped_ms, null, .none, 0)));
    try testing.expectEqual([4]bool{ false, true, true, true }, fourOf(lightsOf(.stopped, c.play_stopped_ms, null, .none, 0)));
    try testing.expectEqual([4]bool{ false, false, true, true }, fourOf(lightsOf(.stopped, c.play_stopped_ms + c.cue_stopped_ms, null, .none, 0)));
}

test "a cue set or returned to blinks LOOP IN for 1.5 s, then it is steady again; not while loading or empty" {
    const c = config.control.lights;
    try testing.expect(!lightsOf(.cued, 0, c.loop_in_ms, .none, 0).loop_in);
    try testing.expect(lightsOf(.cued, 0, 2 * c.loop_in_ms, .none, 0).loop_in);
    try testing.expect(!lightsOf(.playing, 0, c.loop_in_ms, .none, 0).loop_in);
    try testing.expect(lightsOf(.cued, 0, c.marked_for_ms + c.loop_in_ms, .none, 0).loop_in);
    try testing.expect(lightsOf(.empty, 0, c.loop_in_ms, .none, 0).loop_in);
}

test "the loop's lights: a loop started blinks LOOP IN; one played round blinks LOOP IN and LOOP OUT together; one set and not played, as with none; none of it on an empty or loading deck" {
    const c = config.control.lights;
    // started: LOOP IN at 0.3 s, LOOP OUT lit
    try testing.expectEqual([4]bool{ true, true, true, true }, fourOf(lightsOf(.playing, 0, null, .started, 0)));
    try testing.expectEqual([4]bool{ true, true, false, true }, fourOf(lightsOf(.playing, 0, null, .started, c.loop_in_ms)));
    // looping: both together
    try testing.expectEqual([4]bool{ true, true, true, true }, fourOf(lightsOf(.playing, 0, null, .looping, 0)));
    try testing.expectEqual([4]bool{ true, true, false, false }, fourOf(lightsOf(.playing, 0, null, .looping, c.looping_ms)));
    try testing.expectEqual([4]bool{ true, true, true, true }, fourOf(lightsOf(.playing, 0, null, .looping, 2 * c.looping_ms)));
    // stopped on a loop: the loop's blink beside PLAY's and CUE's own
    try testing.expectEqual([4]bool{ false, true, false, false }, fourOf(lightsOf(.stopped, c.play_stopped_ms, null, .looping, c.looping_ms)));
    // set and not played: as with none
    try testing.expectEqual(lightsOf(.playing, 0, null, .none, 0), lightsOf(.playing, 0, null, .set, c.looping_ms));
    // an empty or loading deck has no loop to show
    try testing.expectEqual(lightsOf(.empty, 0, null, .none, 0), lightsOf(.empty, 0, null, .looping, c.looping_ms));
    try testing.expectEqual(lightsOf(.loading, 0, null, .none, 0), lightsOf(.loading, 0, null, .looping, c.looping_ms));
}

test "a cue marked: stopped at the cue from playing or from elsewhere, or the same track's cue moved; not a new track, not a load's arrival" {
    const at = struct {
        fn of(id: u32, cue: Ms, transport: jog_display.Transport) View {
            return .{ .track = .{ .loaded = .{ .id = id, .transport = transport, .playhead = 0, .length = 9000, .cue = cue } } };
        }
    }.of;
    try testing.expect(cueMarked(at(1, 0, .playing), .playing, at(1, 0, .cued), .cued));
    try testing.expect(cueMarked(at(1, 0, .paused), .stopped, at(1, 0, .cued), .cued));
    try testing.expect(cueMarked(at(1, 0, .paused), .stopped, at(1, 500, .paused), .stopped));
    try testing.expect(!cueMarked(at(1, 0, .cued), .cued, at(1, 0, .cued), .cued));
    try testing.expect(!cueMarked(at(1, 0, .paused), .stopped, at(2, 500, .paused), .stopped));
    try testing.expect(!cueMarked(.{}, .loading, at(2, 0, .cued), .cued));
}

test "a playing deck's playhead is where it is heard: behind its next block by what is queued and not yet played" {
    const load: Loaded = .{ .lane = 0, .load = 1 };
    var r = reportOf(load, 44_100, 44_100 * 60, 0, .playing);
    r.step = @import("zlktr_core").sinc.position.unit;
    // 4,608 frames of the stream written, 4,096 of them taken at the fifth second: at that
    // second 512 frames are queued, so the deck is heard 512 frames, 11 ms, behind its block
    r.written = 4_608;
    r.clock = .{ .stream = 1, .edge_frames = 4_096, .edge_ns = 5 * std.time.ns_per_s };
    try testing.expectEqual(@as(Ms, msOf(44_100 - 512)), of(r, null, 5 * std.time.ns_per_s).track.loaded.playhead);
    try testing.expect(of(r, null, 5 * std.time.ns_per_s).track.loaded.playhead < 1000);
}

test "a playhead run off either end is shown at that end" {
    const load: Loaded = .{ .lane = 0, .load = 1 };
    var r = reportOf(load, 0, 44_100, 0, .stopped);
    r.view.at = Position.before_start;
    try testing.expectEqual(@as(Ms, 0), of(r, null, 0).track.loaded.playhead);
    r.view.at = .{ .frame = 88_200 };
    try testing.expectEqual(@as(Ms, 1000), of(r, null, 0).track.loaded.playhead);
}

test "a strip from a whole overview: each column the largest peak it covers, a full peak the tallest column; none from one not whole or of no load" {
    var o: overview.Overview = .{ .of = .{ .lane = 1, .load = 3 }, .filled = overview.columns };
    o.columns[0].peak = 255;
    o.columns[1].peak = 10;
    o.columns[overview.columns - 1].peak = 128;
    var strip: jog_display.Strip = undefined;
    try testing.expect(stripOf(&o, &strip));
    try testing.expectEqual(@as(u32, @bitCast(Loaded{ .lane = 1, .load = 3 })), strip.of);
    // the strip's first column covers the overview's first one or two: 255 is the tallest
    try testing.expectEqual(@as(u8, 39), strip.bytes[1 + 4]);
    try testing.expectEqual(@as(u8, 0), strip.bytes[1 + 7 * 300 + 4]);
    try testing.expectEqual(@as(u8, 20), strip.bytes[1 + 7 * 599 + 4]);
    // every overview column is in exactly one strip column
    var covered: usize = 0;
    for (0..jog_display.strip_columns) |i| covered += (i + 1) * overview.columns / jog_display.strip_columns - i * overview.columns / jog_display.strip_columns;
    try testing.expectEqual(@as(usize, overview.columns), covered);

    o.filled -= 1;
    try testing.expect(!stripOf(&o, &strip));
    o.filled = overview.columns;
    o.of = null;
    try testing.expect(!stripOf(&o, &strip));
}

test "a deck's tempo is its track's grid's where it is heard, in hundredths of a beat a minute: a tempo alone the whole track's; none with no grid, with no beats, or past what the number holds" {
    const load: Loaded = .{ .lane = 0, .load = 4 };
    const r = reportOf(load, 44_100 * 10, 44_100 * 60, 0, .stopped);
    // 128 beats a minute the whole track
    var grid: Grid = .{ .tempo = core.units.beatFramesFromMicroBpm(config.arena.rate, 128_000_000) };
    try testing.expectEqual(@as(?u16, 12_800), of(r, &grid, 0).track.loaded.bpm);
    // four beats at 120, then 150: the deck, ten seconds in, is in the second stretch
    grid = .{ .grid = try .of(&.{ 0, 88_200 }, &.{ 0, 4 }, core.units.beatFramesFromMicroBpm(config.arena.rate, 150_000_000), 0) };
    try testing.expectEqual(@as(?u16, 15_000), of(r, &grid, 0).track.loaded.bpm);
    try testing.expectEqual(@as(?u16, 12_000), of(reportOf(load, 44_100, 44_100 * 60, 0, .stopped), &grid, 0).track.loaded.bpm);
    // the deck's own tempo is not in it: the jog is told that apart
    try testing.expectEqual(@as(?u16, 15_000), of(reportOf(load, 44_100 * 10, 44_100 * 60, 80_000, .stopped), &grid, 0).track.loaded.bpm);
    // no beats, no grid known, and a tempo of more than 655.35 beats a minute
    grid = .{ .none = .no_source };
    try testing.expectEqual(@as(?u16, null), of(r, &grid, 0).track.loaded.bpm);
    try testing.expectEqual(@as(?u16, null), of(r, null, 0).track.loaded.bpm);
    grid = .{ .tempo = core.units.beatFramesFromMicroBpm(config.arena.rate, 700_000_000) };
    try testing.expectEqual(@as(?u16, null), of(r, &grid, 0).track.loaded.bpm);
}

test "a deck's own word reaches the jog: loaded and stopped on its cue point it is cued; a part of a frame off, paused; playing, playing" {
    const limits = &@import("../jog/root.zig").limits;
    const idle: @import("../jog/root.zig").Tracker = .{};
    const device: engine.report.Device = .{ .clock = .{}, .written = 0, .phase = .running };
    var marks: engine.deck.TrackMarks = .{};
    var d = engine.deck.next(.{}, &marks, &idle, limits, .{ .command = .{ .load = .{ .of = .{ .lane = 0, .load = 1 }, .frames = 44_100 } } }, 0).deck;
    try testing.expectEqual(jog_display.Transport.cued, of(engine.report.of(&d, .{}, device, false), null, 0).track.loaded.transport);
    var off = d;
    off.track.loaded.at.part = 1;
    try testing.expectEqual(jog_display.Transport.paused, of(engine.report.of(&off, .{}, device, false), null, 0).track.loaded.transport);
    d = engine.deck.next(d, &marks, &idle, limits, .{ .reply = .{ .pressed = .{ .play = true }, .ns = 0 } }, 0).deck;
    try testing.expectEqual(jog_display.Transport.playing, of(engine.report.of(&d, .{}, device, false), null, 0).track.loaded.transport);
}
