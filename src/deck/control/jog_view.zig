//! What a jog's display is to show of a deck, made from the deck's report: the one place
//! the report's frames and parts a million become the jog's milliseconds and hundredths
//! (docs/components/deck/notes/jog-display-plan.md, JD4). Pure; the controls thread
//! makes a view on its tick from the report it reads there, and hands it to the jog's
//! sender (`links/jog_display.zig`).
//!
//! What the report does not hold yet reads as none: the cue, the loop and the track's
//! tempo arrive with CUE, loops and a grid. With no cue, a stopped deck is `paused`.
const std = @import("std");
const config = @import("../config.zig");
const engine = @import("../engine/root.zig");
const jog_display = @import("../links/jog_display.zig");
const Position = @import("zlktr_core").sinc.position.Position;
const Loaded = @import("../arena/arena.zig").Loaded;
const overview = @import("../waveform/overview.zig");

const View = jog_display.View;
const Ms = jog_display.Ms;

/// Parts a million in a hundredth of a percent: the report's tempo is the first, the jog's
/// the second.
const ppm_a_hundredth = 100;

/// An overview column's greatest peak (`overview`'s level is a byte).
const peak_most: u32 = std.math.maxInt(u8);

/// The milliseconds of `frames` of the arena's, rounded down.
fn msOf(frames: u32) Ms {
    return @intCast(@as(u64, frames) * 1000 / config.arena.rate);
}

/// The view of the deck `report` describes.
pub fn of(report: engine.Report) View {
    // a tempo is held to the deck's limit, 100%: in hundredths of a percent it fits
    const tempo: i16 = @intCast(std.math.clamp(@divTrunc(report.tempo, ppm_a_hundredth), std.math.minInt(i16), std.math.maxInt(i16)));
    const loaded = report.of orelse return .{ .tempo = tempo };
    // where the next block starts: before the first frame is the start, past the end the end
    const at = if (report.at.frame == Position.before_start.frame) 0 else @min(report.at.frame, report.frames);
    return .{ .tempo = tempo, .track = .{ .loaded = .{
        .id = @bitCast(loaded),
        .transport = switch (report.transport) {
            .playing => .playing,
            .stopped => .paused,
        },
        .playhead = msOf(at),
        .length = msOf(report.frames),
    } } };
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
    return .{
        .clock = .{},
        .written = 0,
        .at = .{ .frame = at },
        .step = 0,
        .of = of_load,
        .frames = frames,
        .tempo = tempo,
        .transport = transport,
        .starved = 0,
        .phase = .running,
    };
}

test "an empty deck: no track, its tempo still shown, in hundredths of a percent" {
    const v = of(reportOf(null, 0, 0, 25_000, .stopped));
    try testing.expectEqual(@as(i16, 250), v.tempo);
    try testing.expect(v.track == .empty);
}

test "a loaded deck: its load as the view's number, the playhead and the length in milliseconds, its transport" {
    const load: Loaded = .{ .lane = 1, .load = 7 };
    const v = of(reportOf(load, 44_100 * 10 + 441, 44_100 * 319 + 31_444, -8_000, .playing));
    const l = v.track.loaded;
    try testing.expectEqual(@as(u32, @bitCast(load)), l.id);
    try testing.expectEqual(jog_display.Transport.playing, l.transport);
    try testing.expectEqual(@as(Ms, 10_010), l.playhead);
    try testing.expectEqual(@as(Ms, 319_713), l.length);
    try testing.expectEqual(@as(i16, -80), v.tempo);
    try testing.expectEqual(@as(?Ms, null), l.cue);
    try testing.expectEqual(@as(?u16, null), l.bpm);
    // stopped, with no cue yet: paused
    try testing.expectEqual(jog_display.Transport.paused, of(reportOf(load, 0, 100, 0, .stopped)).track.loaded.transport);
}

test "a playhead run off either end is shown at that end" {
    const load: Loaded = .{ .lane = 0, .load = 1 };
    var r = reportOf(load, 0, 44_100, 0, .stopped);
    r.at = Position.before_start;
    try testing.expectEqual(@as(Ms, 0), of(r).track.loaded.playhead);
    r.at = .{ .frame = 88_200 };
    try testing.expectEqual(@as(Ms, 1000), of(r).track.loaded.playhead);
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
