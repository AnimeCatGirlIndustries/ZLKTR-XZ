//! The mixer's frame as the link driver last took it from the program, and where it has the
//! decks' channels by it. The controls thread holds this and gives the driver a frame when
//! what it is to say differs from the one last taken: one write, which the driver then
//! repeats. One the driver did not take is tried again at the next tick.
//!
//! The mixer's reply does not say where its channels are, so that is counted from the frame's
//! going out, by the longest a change takes in the mixer's and its sound processor's own
//! programs (`config.mixer`). Each channel changes by itself, beside the other; a change asked of
//! a channel while one of its own runs begins when that one ends. The driver holds a frame
//! until the mixer's ready line lets it go, for as long as that takes, and says nothing of a
//! mixer that never does: a frame that has waited `config.mixer.unanswered_ms` is taken as one
//! that will not go out while it waits.
const std = @import("std");
const board = @import("board");
const config = @import("config");
const devices = @import("devices");
const mixer_frame = devices.links.mixer_frame;

const Mixer = @This();
const log = std.log.scoped(.controls);

pub const Sent = mixer_frame.Sent;

/// Where the mixer has a deck's channel.
pub const Channel = enum {
    /// On the SoC's link.
    link,
    /// Off it: the link is not heard.
    away,
    /// A change asked of it and not known to be done, or nothing known.
    moving,
    /// The mixer does not take the frame that says where it is to be.
    unanswered,
};

/// The frame the driver last took; null until it takes one, and after `forget`.
taken: ?Sent = null,
/// The driver did not take what it was last to be told.
refused: bool = false,
/// Since when a frame the mixer is to have has waited to go out.
waits_ms: ?u64 = null,
channel: [board.decks]Change = @splat(.{}),

const Change = struct {
    /// The place `taken` asks has not gone out to the mixer.
    waits: bool = true,
    /// When the change began, and when it is done.
    began_ms: u64 = 0,
    done_ms: u64 = 0,
};

/// The mixer to be told `want` at `now_ms`. True when the driver has it: taken now, or as it was.
pub fn show(self: *Mixer, link: anytype, want: Sent, now_ms: u64) bool {
    self.refused = false;
    if (self.taken) |taken| if (std.meta.eql(taken, want)) return true;
    if (self.waits_ms == null) self.waits_ms = now_ms;
    switch (link.write(&mixer_frame.of(want))) {
        .wrote => {
            for (&self.channel, want.decks_away, 0..) |*channel, away, d| {
                if (self.taken == null or self.taken.?.decks_away[d] != away) channel.waits = true;
            }
            self.taken = want;
            // the driver takes a frame once the one before it has gone: this one's wait begins
            self.waits_ms = now_ms;
            return true;
        },
        .busy => {},
        .failed => |e| log.err("{s}: the mixer's frame was not written: {t}", .{ board.links.of(.mixer).node, e }),
    }
    self.refused = true;
    return false;
}

/// The node was opened anew: the next frame is given whatever was taken before.
pub fn forget(self: *Mixer) void {
    self.taken = null;
    self.waits_ms = null;
}

/// Where each deck's channel is at `now_ms`; `gone_out` while no frame waits to go out.
pub fn channels(self: *Mixer, gone_out: bool, now_ms: u64) [board.decks]Channel {
    if (gone_out and self.taken != null and !self.refused) {
        self.waits_ms = null;
        for (&self.channel) |*channel| if (channel.waits) {
            const began = @max(now_ms, channel.done_ms);
            channel.* = .{ .waits = false, .began_ms = began, .done_ms = began + config.mixer.source_change_ms };
        };
    }
    const unanswered = if (self.waits_ms) |since| now_ms -| since >= config.mixer.unanswered_ms else false;
    var out: [board.decks]Channel = undefined;
    for (&out, self.channel, 0..) |*at, channel, d| {
        const known = self.taken != null and !channel.waits;
        at.* = if (unanswered and (!known or self.refused))
            .unanswered
        else if (!known)
            .moving
        else if (self.taken.?.decks_away[d])
            (if (now_ms >= channel.began_ms + config.mixer.source_silent_ms) .away else .moving)
        else
            (if (now_ms >= channel.done_ms) .link else .moving);
    }
    return out;
}

const testing = std.testing;
const Link = devices.links.Link;

/// A test's driver: how many frames it took, the last of them, and whether it takes one.
const Driver = struct {
    frames: u32 = 0,
    last: [board.links.of(.mixer).write]u8 = undefined,
    busy: bool = false,

    fn write(self: *Driver, bytes: *const [board.links.of(.mixer).write]u8) Link.Wrote {
        if (self.busy) return .busy;
        self.frames += 1;
        self.last = bytes.*;
        return .wrote;
    }
};

const both: [board.decks]bool = @splat(true);

/// Both channels at `at`.
fn expectBoth(at: Channel, got: [board.decks]Channel) !void {
    try testing.expectEqual(@as([board.decks]Channel, @splat(at)), got);
}

test "a frame is given once while it stands, again when what it says changes, again after the node is opened anew, and again when the driver did not take it" {
    var driver: Driver = .{ .busy = true };
    var mixer: Mixer = .{};
    try testing.expect(!mixer.show(&driver, .{ .buttons = 2 }, 0));
    driver.busy = false;
    for (0..2) |_| try testing.expect(mixer.show(&driver, .{ .buttons = 2 }, 0));
    try testing.expectEqual(1, driver.frames);
    for (0..2) |_| try testing.expect(mixer.show(&driver, .{ .buttons = 2, .attenuator_left = true }, 0));
    try testing.expectEqual(2, driver.frames);
    try testing.expectEqualSlices(u8, &mixer_frame.of(.{ .buttons = 2, .attenuator_left = true }), &driver.last);
    mixer.forget();
    try testing.expect(mixer.show(&driver, .{ .buttons = 2, .attenuator_left = true }, 0));
    try testing.expectEqual(3, driver.frames);
}

test "the channels are off the links once the frame has gone out and the sound processor has had its time, and each back once its whole change has" {
    const silent = config.mixer.source_silent_ms;
    const whole = config.mixer.source_change_ms;
    var driver: Driver = .{};
    var mixer: Mixer = .{};
    try expectBoth(.moving, mixer.channels(true, 1_000));
    _ = mixer.show(&driver, .{ .decks_away = both, .buttons = 2 }, 9_990);
    // taken and not gone out
    try expectBoth(.moving, mixer.channels(false, 9_999));
    try expectBoth(.moving, mixer.channels(true, 10_000));
    try expectBoth(.moving, mixer.channels(true, 10_000 + silent - 1));
    try expectBoth(.away, mixer.channels(true, 10_000 + silent));
    // another setting changed: the channels are where they were
    _ = mixer.show(&driver, .{ .decks_away = both, .attenuator_left = true, .buttons = 2 }, 10_000 + silent);
    try expectBoth(.away, mixer.channels(false, 10_000 + silent + 1));
    // the left back, once the change before has ended too; the right stays away
    _ = mixer.show(&driver, .{ .decks_away = .{ false, true }, .buttons = 2 }, 10_000 + silent + 2);
    const back = 10_000 + 2 * whole;
    try testing.expectEqual([_]Channel{ .moving, .away }, mixer.channels(true, 10_000 + silent + 10));
    try testing.expectEqual([_]Channel{ .moving, .away }, mixer.channels(true, back - 1));
    try testing.expectEqual([_]Channel{ .link, .away }, mixer.channels(true, back));
    // then the right, the left where it was
    _ = mixer.show(&driver, .{ .buttons = 2 }, back);
    try testing.expectEqual([_]Channel{ .link, .moving }, mixer.channels(true, back + 1));
    try expectBoth(.link, mixer.channels(true, back + 1 + whole));
}

test "the two channels change side by side: the one asked later does not wait for the other" {
    const whole = config.mixer.source_change_ms;
    var driver: Driver = .{};
    var mixer: Mixer = .{};
    _ = mixer.show(&driver, .{ .decks_away = both, .buttons = 2 }, 0);
    _ = mixer.channels(true, 0);
    _ = mixer.show(&driver, .{ .decks_away = .{ false, true }, .buttons = 2 }, 1_000);
    _ = mixer.channels(true, 1_000);
    _ = mixer.show(&driver, .{ .buttons = 2 }, 1_010);
    _ = mixer.channels(true, 1_010);
    try testing.expectEqual([_]Channel{ .link, .moving }, mixer.channels(true, 1_000 + whole));
    try expectBoth(.link, mixer.channels(true, 1_010 + whole));
}

test "a frame that does not go out, and one the driver does not take, are said unanswered after their time, and no longer once they have gone" {
    const limit = config.mixer.unanswered_ms;
    // taken, and held by the driver
    var driver: Driver = .{};
    var mixer: Mixer = .{};
    _ = mixer.show(&driver, .{ .decks_away = both, .buttons = 2 }, 100);
    try expectBoth(.moving, mixer.channels(false, 100 + limit - 1));
    try expectBoth(.unanswered, mixer.channels(false, 100 + limit));
    try expectBoth(.moving, mixer.channels(true, 101 + limit));
    try expectBoth(.away, mixer.channels(true, 101 + limit + config.mixer.source_silent_ms));
    // one that goes out late, the next taken before that was seen: the next has its own time
    var late: Mixer = .{};
    _ = late.show(&driver, .{ .decks_away = both, .buttons = 2 }, 100);
    try expectBoth(.moving, late.channels(false, 99 + limit));
    _ = late.show(&driver, .{ .decks_away = both, .attenuator_left = true, .buttons = 2 }, 99 + limit);
    try expectBoth(.moving, late.channels(false, 98 + 2 * limit));
    try expectBoth(.unanswered, late.channels(false, 99 + 2 * limit));
    // a setting's frame that waits leaves the channels known
    _ = mixer.show(&driver, .{ .decks_away = both, .attenuator_left = true, .buttons = 2 }, 5_000);
    try expectBoth(.away, mixer.channels(false, 5_000 + 2 * limit));
    _ = mixer.channels(true, 8_000);
    // the next refused, whatever the driver says of the one before it
    driver.busy = true;
    for (0..3) |n| try testing.expect(!mixer.show(&driver, .{ .buttons = 2 }, 10_000 + n));
    try expectBoth(.away, mixer.channels(true, 10_000 + limit - 1));
    try expectBoth(.unanswered, mixer.channels(true, 10_000 + limit));
    // and one never taken at all
    var fresh: Mixer = .{};
    _ = fresh.show(&driver, .{ .buttons = 2 }, 100);
    try expectBoth(.unanswered, fresh.channels(false, 100 + limit));
}
