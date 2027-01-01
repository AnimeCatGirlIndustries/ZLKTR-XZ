//! The deck's IPv4 address as its address changes under it, on the emulator's machine: what
//! INFO shows and discovery announces is the address the mDNS group's route leaves from
//! (`os.net.find`), and the kernel says each change to a watch (`os.net.watch`): every
//! route's change is heard by itself, an address's with the routes the kernel makes for it.
//! The case sets the board's Ethernet interface by rtnetlink to each state
//! the image's scripts leave it in (image/net/zcip.script, udhcpc.script), in both orders: a
//! link-local address and then a lease, the lease lost, and a lease that was there before the
//! link-local address. It runs neither script: that they leave these states, in the unit's
//! order, is asked of the root image's start (zbuild/emulator.zig, `root_asks`). The tests'
//! start runs no supervisor and no client, so the interface is the case's to set; at its end
//! the interface has no IPv4 address and no route to the group, and is down again if it was.
//! A case ended at its budget leaves what it had set.
//! The addresses are documentation's and the link-local range's: no host's is written here.
const std = @import("std");
const os = @import("os");
const board = @import("board");
const deck = @import("deck");
const far = @import("far");

const linux = std.os.linux;
const testing = std.testing;
const mdns = deck.core.constants.mdns;
const Wire = far.network.Wire;

/// What `zcip` would have claimed.
const link_local = [4]u8{ 169, 254, 7, 9 };
const zcips: Wire.Address = .{ .is = link_local, .bits = 16, .scope = .link };
/// What a DHCP server would have leased: TEST-NET-1 (RFC 5737).
const leased = [4]u8{ 192, 0, 2, 10 };
const lease: Wire.Address = .{ .is = leased, .bits = 24, .scope = .universe };
/// How long the kernel's word of a change may take to reach a watch, in milliseconds.
const heard_within_ms = 1_000;

/// Every address and the route this case may have left: what is not there is no fault.
fn clear(wire: Wire) void {
    _ = wire.groupGone() catch {};
    _ = wire.address(.remove, lease) catch {};
    _ = wire.address(.remove, zcips) catch {};
}

/// The deck's address as INFO shows it and as discovery finds it: the two are one question.
fn shown() !?[4]u8 {
    const found = switch (os.net.find(.{ .drivers = &board.ethernet_drivers }, mdns.group, mdns.port)) {
        .found => |found| found,
        .none => return error.NoInterface,
        .failed => return error.NotFound,
    };
    const network = deck.info.readNetwork() orelse return error.NoInterface;
    try testing.expectEqual(found.address, network.address);
    return found.address;
}

/// The kernel said the network changed since the watch was last emptied; then emptied. Asked
/// after an address's change and again after the route's, so that the route's is heard by
/// itself.
fn heard(watch: i32) !void {
    try testing.expect(os.sys.poll(watch, linux.POLL.IN, heard_within_ms));
    var buf: [4096]u8 = undefined;
    while (!os.sys.failed(linux.read(watch, &buf, buf.len))) {}
}

test "the deck's address follows the group's route: link-local, then the lease, the lease lost, and a lease that came first" {
    const found = switch (os.net.find(.{ .drivers = &board.ethernet_drivers }, mdns.group, mdns.port)) {
        .found => |found| found,
        .none, .failed => return error.NoInterface,
    };
    const was_up = try far.network.isUp(found.name());
    try testing.expectEqual(linux.E.SUCCESS, os.net.bringUp(found.name()));
    defer if (!was_up) far.network.takeDown(found.name());
    const wire: Wire = try .open(found.index);
    defer wire.close();
    clear(wire);
    defer clear(wire);
    const watch = switch (os.net.watch()) {
        .fd => |fd| fd,
        .failed => return error.NoWatch,
    };
    defer os.sys.close(watch);

    // no address: the deck has none to show
    try testing.expectEqual(@as(?[4]u8, null), try shown());

    // zcip claims its address, with no lease: the group leaves from it
    try testing.expectEqual(linux.E.SUCCESS, try wire.address(.add, zcips));
    try heard(watch);
    try testing.expectEqual(linux.E.SUCCESS, try wire.group(null));
    try heard(watch);
    try testing.expectEqual(@as(?[4]u8, link_local), try shown());

    // the lease comes after it, the unit's order: the group leaves from the lease, and the
    // link-local address stands beside it
    try testing.expectEqual(linux.E.SUCCESS, try wire.address(.add, lease));
    try heard(watch);
    try testing.expectEqual(linux.E.SUCCESS, try wire.group(leased));
    try heard(watch);
    try testing.expectEqual(@as(?[4]u8, leased), try shown());

    // the lease is lost: its address goes, the kernel takes the route that left from it, and
    // the script's route leaves from the link-local address again
    try testing.expectEqual(linux.E.SUCCESS, try wire.address(.remove, lease));
    try heard(watch);
    try testing.expectEqual(linux.E.SUCCESS, try wire.group(null));
    try heard(watch);
    try testing.expectEqual(@as(?[4]u8, link_local), try shown());

    // the other order: nothing, then a lease, then zcip's address beside it, whose script
    // writes the route again as it was (which the kernel says nothing of): the group stays
    // on the lease
    clear(wire);
    try heard(watch);
    try testing.expectEqual(@as(?[4]u8, null), try shown());
    try testing.expectEqual(linux.E.SUCCESS, try wire.address(.add, lease));
    try heard(watch);
    try testing.expectEqual(linux.E.SUCCESS, try wire.group(leased));
    try heard(watch);
    try testing.expectEqual(@as(?[4]u8, leased), try shown());
    try testing.expectEqual(linux.E.SUCCESS, try wire.address(.add, zcips));
    try heard(watch);
    try testing.expectEqual(linux.E.SUCCESS, try wire.group(leased));
    try testing.expectEqual(@as(?[4]u8, leased), try shown());

    // left as it was found: the route and both addresses taken away, each of them there
    try testing.expectEqual(linux.E.SUCCESS, try wire.groupGone());
    try testing.expectEqual(linux.E.SUCCESS, try wire.address(.remove, lease));
    try testing.expectEqual(linux.E.SUCCESS, try wire.address(.remove, zcips));
    try testing.expectEqual(@as(?[4]u8, null), try shown());
}
