//! What a lane says, waited for: its state for a request, and its overview made to the end.
const std = @import("std");
const os = @import("os");
const deck = @import("deck");
const far = @import("far");
const sampleOf = @import("tracks.zig").sampleOf;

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

/// Whether a lane says this of this request: `ready` and `gone` of the track it holds,
/// `loading` and `refused` of the load asked, `empty` holding and asking nothing. Of any
/// request, when none is named.
pub fn says(said: lane.Said, want: Said, request: ?u32) bool {
    return switch (want) {
        .empty => said.held == .none and said.asked == .none,
        .loading => said.asked == .loading and (request == null or said.asked.loading.request == request.?),
        .ready => said.held == .ready and (request == null or said.held.ready.request == request.?),
        .gone => said.held == .gone and (request == null or said.held.gone.request == request.?),
        .refused => said.asked == .refused and (request == null or said.asked.refused.request == request.?),
    };
}

/// Wait until a lane says this, of this request: what it said of the request before is not
/// an answer.
pub fn awaitLane(shared: *Disk.Shared, l: u8, want: Said, request: ?u32) !lane.Said {
    const until = os.sys.monotonicNs() + within_ns;
    var last: ?lane.Said = null;
    while (os.sys.monotonicNs() < until) {
        if (saidOf(shared, l)) |said| {
            if (says(said, want, request)) return said;
            last = said;
        }
        far.sleepMs(5);
    }
    if (last) |said| std.debug.print("lane {d}: wanted {t} of request {?d}, last held {t} and asked {t}\n", .{ l, want, request, said.held, said.asked }) else std.debug.print("lane {d}: wanted {t} of request {?d}, nothing said\n", .{ l, want, request });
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

var marks_seen: lane.Marks = .{};

/// The marks the loader published of the load `of`. They stay as they are until the next are waited for.
pub fn awaitMarks(shared: *Disk.Shared, l: u8, of: deck.arena.Loaded) !*const deck.core.model.marks.Marks {
    const until = os.sys.monotonicNs() + within_ns;
    while (os.sys.monotonicNs() < until) : (far.sleepMs(5)) {
        if (shared.marks[l].read(&marks_seen) != null and std.meta.eql(marks_seen.of, @as(?deck.arena.Loaded, of))) return &marks_seen.marks;
    }
    return error.TestUnexpectedResult;
}

/// Whether each page of a track before `file_frames` begins with the tone's frame, `from` of
/// them on, and each page from there to the track's end with silence.
pub fn expectTone(arena: *deck.arena.Deck, of: deck.arena.Loaded, from: u32, track_frames: u32, file_frames: u32) !void {
    var first: u32 = 0;
    while (first < track_frames) : (first += 4096) {
        var frame: [1][2]f32 = undefined;
        try testing.expectEqual(@as(u32, 0), deck.arena.read.run(deck.arena.Deck, arena, of, first, &frame));
        const want: f32 = if (first < file_frames) @as(f32, @floatFromInt(@as(i32, sampleOf(from + first)) * 256)) * deck.arena.sample.scale else 0;
        try testing.expectEqual(want, frame[0][0]);
    }
}
