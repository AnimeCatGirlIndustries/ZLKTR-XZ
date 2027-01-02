//! What the decks' outputs and the screen are at, as a file any program can read
//! (`config.heartbeat.counts_path`): written by the main thread at each beat and replaced
//! whole, so a reader never meets part of one. It goes when the program is told to stop
//! and as the next one starts: only one that was killed or has hung leaves what it last said.
//! `tools/health` judges the sound by it, on every kernel: a release has no /proc/asound.
//! Three lines, the screen's once its thread has said something; every count since the
//! program's start but `written`, which starts again with its stream:
//!
//!     draw frames N unread N late N dropped N
//!     deck-1 phase PHASE written N underruns N suspensions N no-room N over-budget N starved N
//!     deck-2 ...
//!
//! PHASE is `engine.report.Phase`'s name. `written` is the frames written to the device, which
//! holds `Output.buffer_frames` at the most: going up by more than that, it is playing. `unread`
//! is the frames that showed a row of a track as not read yet (`Draw.Said.unread_frames`).
const std = @import("std");
const os = @import("os");
const board = @import("board");
const config = @import("config");
const engine = @import("../engine/root.zig");
const deck_thread = @import("../threads/deck.zig");
const Draw = @import("../threads/Draw.zig");

const linux = std.os.linux;
const log = std.log.scoped(.deck);

/// A deck's output as last read.
const Output = struct {
    phase: engine.report.Phase = .opened,
    written: u64 = 0,
    counts: engine.report.Counts = .{},
};

/// What was last read of each: a source met while it is written keeps what it said.
var outputs: [board.decks]Output = @splat(.{});
var drawn: ?Draw.Said = null;
/// Whether the last writing failed, so that a failure is said once.
var failing = false;

/// Read what the decks and the draw thread publish and replace the file with it.
pub fn write(decks: []deck_thread.Shared, draw: *Draw.Shared) void {
    for (decks, &outputs) |*shared, *output| {
        var report: engine.Report = undefined;
        if (shared.report.read(&report) != null) {
            output.phase = report.phase;
            output.written = report.written;
        }
        var counts: engine.report.Counts = undefined;
        if (shared.counts.read(&counts) != null) output.counts = counts;
    }
    var said: Draw.Said = undefined;
    if (draw.said.read(&said) != null) drawn = said;
    var buf: [text_max]u8 = undefined;
    const wrote = replace(format(&buf, &outputs, if (drawn) |*d| d else null));
    // counts that no longer move are worse than none
    if (!wrote) remove();
    if (!wrote and !failing) log.warn("{s} could not be written", .{config.heartbeat.counts_path});
    failing = !wrote;
}

/// Take the file away: nothing says what it said any more.
pub fn remove() void {
    _ = linux.unlink(config.heartbeat.counts_path);
    _ = linux.unlink(next);
}

/// The file as it is written, before it takes the place of the last.
const next = config.heartbeat.counts_path ++ ".next";

fn replace(text: []const u8) bool {
    const fd = os.sys.open(next, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true }, 0o644) orelse return false;
    const whole = switch (os.sys.write(fd, text)) {
        .wrote => |n| n == text.len,
        .err => false,
    };
    os.sys.close(fd);
    return whole and !os.sys.failed(linux.rename(next, config.heartbeat.counts_path));
}

/// The three lines with every number at its longest.
const text_max = 512;

fn format(buf: *[text_max]u8, of: *const [board.decks]Output, screen: ?*const Draw.Said) []const u8 {
    var w: std.Io.Writer = .fixed(buf);
    if (screen) |s| w.print("draw frames {d} unread {d} late {d} dropped {d}\n", .{ s.frames, s.unread_frames, s.late, s.dropped }) catch unreachable;
    for (std.enums.values(board.Deck), of) |which, *output| {
        const c = &output.counts;
        w.print("{s} phase {t} written {d} underruns {d} suspensions {d} no-room {d} over-budget {d} starved {d}\n", .{
            deck_thread.name(which), output.phase, output.written, c.underruns, c.suspensions, c.no_room, c.over_budget, c.starved,
        }) catch unreachable;
    }
    return w.buffered();
}

const testing = std.testing;

test "the file is the screen's line, once it has said something, and a line a deck, each count by its name; the longest of every number fits" {
    var buf: [text_max]u8 = undefined;
    const of: [board.decks]Output = .{
        .{ .phase = .running, .written = 4608, .counts = .{ .underruns = 1, .suspensions = 2, .no_room = 3, .over_budget = 4, .starved = 5 } },
        .{},
    };
    try testing.expectEqualStrings(
        \\draw frames 620 unread 48 late 6 dropped 7
        \\deck-1 phase running written 4608 underruns 1 suspensions 2 no-room 3 over-budget 4 starved 5
        \\deck-2 phase opened written 0 underruns 0 suspensions 0 no-room 0 over-budget 0 starved 0
        \\
    , format(&buf, &of, &.{ .frames = 620, .unread_frames = 48, .late = 6, .dropped = 7 }));

    try testing.expect(std.mem.startsWith(u8, format(&buf, &of, null), "deck-1 "));

    const most = std.math.maxInt(u32);
    const longest: Output = .{ .phase = .suspended, .written = std.math.maxInt(u64), .counts = .{ .underruns = most, .suspensions = most, .no_room = most, .over_budget = most, .starved = most } };
    _ = format(&buf, &@splat(longest), &.{ .frames = most, .unread_frames = most, .late = most, .dropped = most });
}
