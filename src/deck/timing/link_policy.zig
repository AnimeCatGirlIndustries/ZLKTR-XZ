//! The Link session as a clock among the others, and when it is set from one of ours. Pure:
//! the SDK is the adapter's; here the session read this turn goes in as a value, and what
//! the session is to be set to comes out as one.
const std = @import("std");
const units = @import("zlktr_core").units;
const Timeline = @import("timeline.zig").Timeline;

const Beats = units.Beats;

/// The Link session as the SDK's capture gave it this turn.
pub const Session = struct {
    beat_ns: units.BeatNs,
    /// The session's beat at the turn's time.
    beat: Beats,
    playing: bool,
    peers: u32,
};

/// A clock for the Link session to be set from. `force` the first time since it was chosen:
/// the session's beat is forced to the clock's once and requested after.
pub const Commit = struct {
    clock: Timeline,
    force: bool,
};

/// How far the session's beat may lie from what was last taken of it before it is taken
/// again: a thousandth of a beat.
const beat_slack: Beats = units.beat / 1000;

/// Link, off or on.
pub const Link = union(enum) {
    off,
    on: On,

    pub const On = struct {
        /// The session as a clock, once the SDK has given one.
        clock: ?Timeline = null,
        peers: u32 = 0,
        /// The session's beat has been forced to our clock's since that clock was chosen.
        forced: bool = false,
        /// The generation of our clock the session was last set from.
        committed: ?u32 = null,
    };

    /// Link turned on or off, as the settings say. Off: the session's clock goes.
    pub fn set(link: *Link, on: bool) void {
        if (on == (link.* == .on)) return;
        link.* = if (on) .{ .on = .{} } else .off;
    }

    /// The session's clock, while Link is on and the SDK has given a session.
    pub fn clock(link: Link) ?Timeline {
        return switch (link) {
            .off => null,
            .on => |on| on.clock,
        };
    }

    pub fn peers(link: Link) u32 {
        return switch (link) {
            .off => 0,
            .on => |on| on.peers,
        };
    }

    /// The session as it is this turn, taken as a clock. It is the same clock while its
    /// tempo, its transport and its beat (within the slack) are what was last taken; else a
    /// new generation of it from this moment. `quantum` is the machine's beats a bar.
    pub fn take(link: *Link, session: Session, now_ns: u64, quantum: u8) void {
        const on = switch (link.*) {
            .off => return,
            .on => |*on| on,
        };
        on.peers = session.peers;
        const held = units.hold(session.beat_ns).beat_ns;
        var next: Timeline = .{ .source = .link, .quantum = quantum, .playing = session.playing, .beat_ns = held, .origin_ns = now_ns, .origin_beat = session.beat };
        if (on.clock) |last| {
            const apart = last.beatAt(now_ns) - session.beat;
            if (last.beat_ns == held and last.playing == session.playing and @abs(apart) <= beat_slack) return;
            next.gen = last.gen +% 1;
        }
        on.clock = next;
    }

    /// One quantum for every clock: the session's takes the machine's.
    pub fn requantize(link: *Link, quantum: u8) void {
        switch (link.*) {
            .off => {},
            .on => |*on| if (on.clock) |*c| {
                c.quantum = quantum;
                c.gen +%= 1;
            },
        }
    }

    /// The clock the session is set from has been chosen anew: its beat is forced again.
    pub fn refollowed(link: *Link) void {
        switch (link.*) {
            .off => {},
            .on => |*on| {
                on.forced = false;
                on.committed = null;
            },
        }
    }

    /// What the session is to be set to this turn from `ours`, the clock it follows: a
    /// change of ours, or a peer's change of the session's tempo, which is answered with
    /// ours. Null when Link is off or nothing has moved.
    pub fn commit(link: *Link, ours: Timeline, session: ?Session) ?Commit {
        const on = switch (link.*) {
            .off => return null,
            .on => |*on| on,
        };
        const peers_moved = if (session) |s| s.beat_ns != ours.beat_ns else false;
        if (on.committed == ours.gen and !peers_moved) return null;
        defer {
            on.forced = true;
            on.committed = ours.gen;
        }
        return .{ .clock = ours, .force = !on.forced };
    }
};

const testing = std.testing;

const global_clock: Timeline = .{ .source = .global, .quantum = 4, .beat_ns = 500_000_000, .origin_ns = 0 };

test "the session is a clock: taken when the SDK gives one, the same clock while it has not moved, a new generation when it has" {
    var link: Link = .off;
    var session: Session = .{ .beat_ns = 480_000_000, .beat = 16 * units.beat, .playing = true, .peers = 1 };
    // off: no session is taken
    link.take(session, 2_000_000_000, 4);
    try testing.expectEqual(@as(?Timeline, null), link.clock());
    link.set(true);
    try testing.expectEqual(@as(?Timeline, null), link.clock());
    link.take(session, 2_000_000_000, 4);
    const first = link.clock().?;
    try testing.expectEqual(@as(units.BeatNs, 480_000_000), first.beat_ns);
    try testing.expectEqual(16 * units.beat, first.beatAt(2_000_000_000));
    try testing.expect(first.playing);
    try testing.expectEqual(@as(u32, 1), link.peers());
    // the same session a moment later is the same clock
    session.beat = first.beatAt(2_100_000_000);
    link.take(session, 2_100_000_000, 4);
    try testing.expectEqual(first.gen, link.clock().?.gen);
    // its beat a hundredth of a beat away is a new generation, from that moment
    session.beat += units.beat / 100;
    session.peers = 2;
    link.take(session, 2_200_000_000, 4);
    try testing.expectEqual(first.gen +% 1, link.clock().?.gen);
    try testing.expectEqual(session.beat, link.clock().?.beatAt(2_200_000_000));
    try testing.expectEqual(@as(u32, 2), link.peers());
    // a tempo outside the limits is held to them
    session.beat_ns = 1;
    link.take(session, 2_300_000_000, 4);
    try testing.expectEqual(units.fastest, link.clock().?.beat_ns);
    // off: the clock goes, and its peers with it
    link.set(false);
    try testing.expectEqual(@as(?Timeline, null), link.clock());
    try testing.expectEqual(@as(u32, 0), link.peers());
}

test "the session set from a clock of ours: forced once, then only when ours moves; a peer's change is answered with ours" {
    var link: Link = .off;
    var session: Session = .{ .beat_ns = 480_000_000, .beat = 0, .playing = false, .peers = 1 };
    // off: nothing is committed
    try testing.expectEqual(@as(?Commit, null), link.commit(global_clock, session));
    link.set(true);
    const first = link.commit(global_clock, session).?;
    try testing.expect(first.force);
    try testing.expectEqual(@as(units.BeatNs, 500_000_000), first.clock.beat_ns);
    // the session now at our tempo: nothing more to say
    session.beat_ns = 500_000_000;
    try testing.expectEqual(@as(?Commit, null), link.commit(global_clock, session));
    // ours moves: committed again, requested and not forced
    var moved = global_clock;
    moved.beat_ns = 510_000_000;
    moved.gen +%= 1;
    session.beat_ns = 510_000_000;
    try testing.expect(!link.commit(moved, session).?.force);
    try testing.expectEqual(@as(?Commit, null), link.commit(moved, session));
    // a peer changes the session's tempo: answered with ours
    session.beat_ns = 400_000_000;
    try testing.expectEqual(@as(units.BeatNs, 510_000_000), link.commit(moved, session).?.clock.beat_ns);
    // the clock it follows chosen anew: forced again
    link.refollowed();
    session.beat_ns = 510_000_000;
    try testing.expect(link.commit(moved, session).?.force);
    // with no session read this turn, a commit still goes when ours has moved
    moved.gen +%= 1;
    try testing.expect(link.commit(moved, null) != null);
}

test "one quantum for every clock: the session's clock takes it as a new generation" {
    var link: Link = .{ .on = .{} };
    link.requantize(3); // no session yet: nothing to change
    link.take(.{ .beat_ns = 500_000_000, .beat = 0, .playing = false, .peers = 0 }, 0, 4);
    const before = link.clock().?;
    link.requantize(3);
    try testing.expectEqual(@as(u8, 3), link.clock().?.quantum);
    try testing.expectEqual(before.gen +% 1, link.clock().?.gen);
}
