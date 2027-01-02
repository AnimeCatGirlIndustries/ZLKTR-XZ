//! The erp controller's state as the link driver last took it from the program: both decks'
//! light blocks and whether the mute's release is asked (`Link.ErpState`, the argument of
//! the driver's state call). The controls thread holds this and gives the driver a state
//! when it differs from the one last taken: one call, which returns at once, and none while
//! nothing changes. A state the driver refuses is said once and tried again the next time.
//!
//! The release is the machine's owner's to ask (`ask`): it stands as the driver last took it,
//! so one the driver refused is not sent later with the lights. It is not taken back: that
//! would close nothing, and the driver drops it when the node is closed.
const std = @import("std");
const board = @import("board");
const Link = @import("../links/Link.zig");
const deck_block = @import("deck_block.zig");

const Erp = @This();
const log = std.log.scoped(.controls);

pub const State = Link.ErpState;
pub const Blocks = [board.decks][deck_block.len]u8;

/// The state the driver last took; null until it takes one, and after `forget`.
taken: ?State = null,
found: ?Blocks = null,
/// The mute's release asked, as the driver last took it.
release: bool = false,
/// The driver refused a state: said once until it takes one.
refused_said: bool = false,

/// The lights as they are to stand, with the release as it stands. False when the driver
/// refused it.
pub fn show(self: *Erp, link: anytype, lights: Blocks) bool {
    return self.give(link, lights, self.release);
}

/// Both blocks as the driver held them when this was first asked, before any state was given it:
/// what the lights rise from. Where the driver does not answer they are taken as dark, which is
/// a guess: lights that stand then step down at the first state given.
pub fn foundBlocks(self: *Erp, link: anytype) *const Blocks {
    if (self.found == null) self.found = if (link.erpHeld()) |held| held.lights else @splat(deck_block.dark);
    return &self.found.?;
}

/// The release asked, with the lights as they are to stand. False when the driver refused it:
/// the release then stands as it did.
pub fn ask(self: *Erp, link: anytype, lights: Blocks) bool {
    if (!self.give(link, lights, true)) return false;
    self.release = true;
    return true;
}

/// Whether the driver already holds these lights: as it last took them, or, given none yet, as it
/// was found.
pub fn holds(self: *Erp, link: anytype, lights: *const Blocks) bool {
    return std.meta.eql(if (self.taken) |taken| taken.lights else self.foundBlocks(link).*, lights.*);
}

/// The node was opened anew: the driver holds no state of a program's, so the next is given
/// whatever was taken before, and what it is found to hold is asked again.
pub fn forget(self: *Erp) void {
    self.taken = null;
    self.found = null;
}

fn give(self: *Erp, link: anytype, lights: Blocks, release: bool) bool {
    const state: State = .{ .lights = lights, .mute_off = @intFromBool(release), .standby_light = 0 };
    if (self.taken) |taken| if (std.meta.eql(taken, state)) return true;
    const e = link.erpSet(&state);
    if (e != .SUCCESS) {
        if (!self.refused_said) log.warn("{s}: the lights and the mute's release were not taken: {t}", .{ board.links.of(.erp).node, e });
        self.refused_said = true;
        return false;
    }
    self.refused_said = false;
    self.taken = state;
    return true;
}

const testing = std.testing;

/// A test's driver: the states it was given, in order, and whether it refuses.
const Driver = struct {
    given: [8]State = undefined,
    len: usize = 0,
    refuse: bool = false,
    held: ?State = null,

    fn erpHeld(self: *const Driver) ?State {
        return self.held;
    }

    fn erpSet(self: *Driver, state: *const State) std.os.linux.E {
        self.given[self.len] = state.*;
        self.len += 1;
        return if (self.refuse) .NODEV else .SUCCESS;
    }
};

const dark: Blocks = @splat(deck_block.dark);
const lit: Blocks = made: {
    var blocks = dark;
    deck_block.setKey(&blocks[0], .slip, true);
    break :made blocks;
};

test "a state is given once while it stands, again when a light changes, and again after the node is opened anew" {
    var driver: Driver = .{};
    var erp: Erp = .{};
    try testing.expect(erp.show(&driver, dark));
    try testing.expect(erp.show(&driver, dark));
    try testing.expectEqual(1, driver.len);
    try testing.expect(erp.show(&driver, lit));
    try testing.expect(erp.show(&driver, lit));
    try testing.expectEqual(2, driver.len);
    try testing.expectEqual(State{ .lights = lit, .mute_off = 0, .standby_light = 0 }, driver.given[1]);
    erp.forget();
    try testing.expect(erp.show(&driver, lit));
    try testing.expect(erp.show(&driver, lit));
    try testing.expectEqual(3, driver.len);
    try testing.expectEqual(driver.given[1], driver.given[2]);
}

test "what the driver holds: what it was found with until it takes a state, that state then, and what it is found with again once its node is opened anew" {
    var driver: Driver = .{ .held = .{ .lights = lit, .mute_off = 0, .standby_light = 0 } };
    var erp: Erp = .{};
    try testing.expect(erp.holds(&driver, &lit));
    try testing.expect(!erp.holds(&driver, &dark));
    try testing.expect(erp.show(&driver, dark));
    try testing.expect(erp.holds(&driver, &dark));
    try testing.expect(!erp.holds(&driver, &lit));
    erp.forget();
    driver.held = null;
    try testing.expect(erp.holds(&driver, &dark));
    try testing.expect(!erp.holds(&driver, &lit));
}

test "the release asked goes with the lights from then, and an ask already taken calls nothing" {
    var driver: Driver = .{};
    var erp: Erp = .{};
    try testing.expect(erp.ask(&driver, lit));
    try testing.expectEqual(State{ .lights = lit, .mute_off = 1, .standby_light = 0 }, driver.given[0]);
    try testing.expect(erp.ask(&driver, lit));
    try testing.expectEqual(1, driver.len);
    // a light changes: the release still asked
    try testing.expect(erp.show(&driver, dark));
    try testing.expectEqual(State{ .lights = dark, .mute_off = 1, .standby_light = 0 }, driver.given[1]);
    // the node opened anew: the state again, with the release as it stood
    erp.forget();
    try testing.expect(erp.show(&driver, dark));
    try testing.expectEqual(driver.given[1], driver.given[2]);
    try testing.expectEqual(3, driver.len);
}

test "an ask the driver refuses leaves the release as it stood: the lights shown after carry no release nobody took" {
    var driver: Driver = .{ .refuse = true };
    var erp: Erp = .{};
    try testing.expect(!erp.ask(&driver, lit));
    try testing.expect(!erp.release);
    try testing.expect(erp.refused_said);
    // refused again at the next showing: tried each time, and the release not in it
    try testing.expect(!erp.show(&driver, lit));
    try testing.expectEqual(2, driver.len);
    try testing.expectEqual(@as(u8, 0), driver.given[1].mute_off);
    driver.refuse = false;
    try testing.expect(erp.show(&driver, lit));
    try testing.expectEqual(@as(u8, 0), driver.given[2].mute_off);
    try testing.expect(!erp.refused_said);
}
