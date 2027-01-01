//! A load asked of a lane and what the lane says, waited for: its state since the load, and its overview made to the end.
const std = @import("std");
const os = @import("os");
const board = @import("board");
const deck = @import("deck");
const far = @import("far");
const tracks = @import("tracks.zig");

const testing = std.testing;
const Disk = deck.threads.Disk;
const lane = deck.disk.lane;

/// A lane's state as these cases look for it: the track it holds, when it holds one a deck
/// can play; else the load asked; else empty.
pub const Said = enum { empty, loading, ready, gone, refused };

pub fn stateOf(said: lane.Said) Said {
    return switch (said.held) {
        .ready => .ready,
        .gone => .gone,
        .none => switch (said.asked) {
            .loading => .loading,
            .refused => .refused,
            .none => .empty,
        },
    };
}

/// How long a load may take to come to a state.
pub const within_ns = 15 * std.time.ns_per_s;

/// What a lane says, one attempt as any reader makes; null when the read met a write.
pub fn saidOf(shared: *Disk.Shared, l: u8) ?lane.Said {
    var said: lane.Said = undefined;
    return if (shared.lane[l].read(&said) != null) said else null;
}

/// What each lane said, by its generation, as the load last asked of it was asked.
var before: [std.enums.values(board.Deck).len]?u32 = @splat(null);

/// LOAD of a row of the browser's page into a deck, asked as the controls thread asks it.
/// `awaitLane` then waits for what the lane says after it: a case that asks over a load still
/// under way holds that one's reads, so that it cannot end before this one is taken.
pub fn load(shared: *Disk.Shared, of: board.Deck, choice: deck.disk.browser.Selection) !void {
    before[lane.of(of)] = shared.lane[lane.of(of)].generation();
    try testing.expect(shared.requests.push(&.{ .load = .{ .deck = of, .choice = choice } }));
    os.sys.signal(shared.wake);
}

/// Whether a lane says this with the load last asked of it answered: `loading` and `refused`
/// of that load, `ready` the track it became, `gone` the track held with no load under way.
fn says(said: lane.Said, want: Said) bool {
    return switch (want) {
        .empty => said.held == .none and said.asked == .none,
        .loading => said.asked == .loading,
        .ready => said.held == .ready and said.asked == .none,
        .gone => said.held == .gone and said.asked != .loading,
        .refused => said.asked == .refused,
    };
}

/// Wait until a lane says this since a load was last asked of it (`load`): what it said
/// before that is not an answer.
pub fn awaitLane(shared: *Disk.Shared, l: u8, want: Said) !lane.Said {
    const until = os.sys.monotonicNs() + within_ns;
    var said: lane.Said = undefined;
    var last: ?lane.Said = null;
    while (os.sys.monotonicNs() < until) : (far.sleepMs(5)) {
        const at = shared.lane[l].read(&said) orelse continue;
        if (at != before[l] and says(said, want)) return said;
        last = said;
    }
    if (last) |held| std.debug.print("lane {d}: wanted {t}, last held {t} and asked {t}\n", .{ l, want, held.held, held.asked }) else std.debug.print("lane {d}: wanted {t}, nothing said\n", .{ l, want });
    return error.TestUnexpectedResult;
}

/// How long a lane's overview may go without a column filling while it is made: a load goes
/// on while its columns keep filling, however slow the machine, and is stuck when none has
/// for this long.
pub const still_ns = within_ns;

/// Wait until every column of a lane's overview is finished, of the load `of` when it is
/// given, for as long as its columns keep filling: an error, said with where it stopped, when
/// none has filled for `still_ns` short of the end. The overview last read.
pub fn awaitOverview(shared: *Disk.Shared, l: u8, of: ?deck.arena.Loaded) !deck.waveform.Overview {
    var overview: deck.waveform.Overview = .{};
    var filled: u16 = 0;
    var moved = os.sys.monotonicNs();
    while (true) : (far.sleepMs(5)) {
        if (shared.overview[l].read(&overview) != null and (of == null or std.meta.eql(overview.of, of))) {
            if (overview.filled == deck.core.constants.waveform.overview_columns) return overview;
            if (overview.filled != filled) {
                filled = overview.filled;
                moved = os.sys.monotonicNs();
            }
        }
        if (os.sys.monotonicNs() - moved > still_ns) {
            std.debug.print("lane {d}: the overview stopped at {d} of {d} columns\n", .{ l, filled, deck.core.constants.waveform.overview_columns });
            return error.TestUnexpectedResult;
        }
    }
}

var marks_seen: lane.Marks = .{};

/// The marks the loader published of the load `of`. They stay as they are until the next are waited for.
pub fn awaitMarks(shared: *Disk.Shared, l: u8, of: deck.arena.Loaded) !*const deck.core.model.marks.Marks {
    const until = os.sys.monotonicNs() + within_ns;
    while (os.sys.monotonicNs() < until) : (far.sleepMs(5)) {
        if (shared.marks[l].read(&marks_seen) != null and std.meta.eql(marks_seen.of, @as(?deck.arena.Loaded, of))) return &marks_seen.marks;
    }
    return error.TestUnexpectedResult;
}

/// Whether each page of a track before `file_frames` begins on the left and ends on the right
/// with the tone's frames, `from` of them on, and each page from there to the track's end is
/// silence at both.
pub fn expectTone(arena: *deck.arena.Deck, of: deck.arena.Loaded, from: u32, track_frames: u32, file_frames: u32) !void {
    var first: u32 = 0;
    while (first < track_frames) : (first += 4096) {
        const last = @min(first + 4095, track_frames - 1);
        var frame: [1][2]f32 = undefined;
        for ([_]u32{ first, last }, 0..) |at, channel| {
            try testing.expectEqual(@as(u32, 0), deck.arena.read.run(deck.arena.Deck, arena, of, at, &frame));
            const level: f32 = if (at < file_frames) tracks.levelOf(from + at) else 0;
            try testing.expectEqual(if (channel == 0) level else -level, frame[0][channel]);
        }
    }
}
