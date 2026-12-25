//! The deck's IPv4 address as its address changes under it, on the emulator's machine: what
//! INFO shows and discovery announces is the address the mDNS group's route leaves from
//! (`os.net.find`), and the kernel says each change to a watch (`os.net.watch`). The case
//! does to the board's Ethernet interface what the image's scripts do (image/net/
//! zcip.script, udhcpc.script), in both orders: a link-local address and then a lease, the
//! lease lost, and a lease that was there before the link-local address. The tests' start
//! runs no supervisor and no client, so the interface is the case's to set; it leaves the
//! interface with no IPv4 address and no route to the group, as it found it.
//! The addresses are documentation's and the link-local range's: no host's is written here.
const std = @import("std");
const os = @import("os");
const board = @import("board");
const deck = @import("deck");

const linux = std.os.linux;
const testing = std.testing;
const mdns = deck.core.mdns;

/// What `zcip` would have claimed, and its prefix's length.
const link_local = [4]u8{ 169, 254, 7, 9 };
const link_local_bits = 16;
/// What a DHCP server would have leased: TEST-NET-1 (RFC 5737).
const leased = [4]u8{ 192, 0, 2, 10 };
const leased_bits = 24;
/// IPv4 multicast, as the scripts route it.
const multicast = [4]u8{ 224, 0, 0, 0 };
const multicast_bits = 4;

/// How long the kernel's word of a change may take to reach a watch, in milliseconds.
const heard_within_ms = 1_000;

// rtnetlink's numbers (include/uapi/linux/rtnetlink.h, if_addr.h), as this case uses them
const rtm_newaddr = 20;
const rtm_deladdr = 21;
const rtm_newroute = 24;
const rtm_delroute = 25;
const nlmsg_error = 2;
const nlm_request = 0x01;
const nlm_ack = 0x04;
const nlm_replace = 0x100;
const nlm_create = 0x400;
const ifa_address = 1;
const ifa_local = 2;
const rta_dst = 1;
const rta_oif = 4;
const rta_prefsrc = 7;
const rt_table_main = 254;
const rtprot_boot = 3;
const rt_scope_universe = 0;
const rt_scope_link = 253;
const rtn_unicast = 1;

const Header = extern struct { len: u32, kind: u16, flags: u16, seq: u32 = 0, pid: u32 = 0 };
const AddressBody = extern struct { family: u8 = linux.AF.INET, prefix: u8, flags: u8 = 0, scope: u8, index: u32 };
const RouteBody = extern struct {
    family: u8 = linux.AF.INET,
    dst_bits: u8,
    src_bits: u8 = 0,
    tos: u8 = 0,
    table: u8 = rt_table_main,
    protocol: u8 = rtprot_boot,
    scope: u8 = rt_scope_link,
    kind: u8 = rtn_unicast,
    flags: u32 = 0,
};

/// One request to the kernel's routing socket, built in place.
const Request = struct {
    bytes: [96]u8 align(4) = undefined,
    len: usize = 0,

    fn begin(kind: u16, flags: u16, body: anytype) Request {
        var r: Request = .{};
        const header: Header = .{ .len = 0, .kind = kind, .flags = nlm_request | nlm_ack | flags };
        @memcpy(r.bytes[0..@sizeOf(Header)], std.mem.asBytes(&header));
        @memcpy(r.bytes[@sizeOf(Header)..][0..@sizeOf(@TypeOf(body))], std.mem.asBytes(&body));
        r.len = @sizeOf(Header) + @sizeOf(@TypeOf(body));
        return r;
    }

    /// An attribute of four bytes: an address, or an interface's index.
    fn attribute(self: *Request, kind: u16, value: [4]u8) void {
        const head = [2]u16{ 8, kind };
        @memcpy(self.bytes[self.len..][0..4], std.mem.asBytes(&head));
        @memcpy(self.bytes[self.len + 4 ..][0..4], &value);
        self.len += 8;
    }

    /// Sent, and the kernel's answer to it: `SUCCESS`, or why it refused.
    fn send(self: *Request, fd: i32) !linux.E {
        std.mem.writeInt(u32, self.bytes[0..4], @intCast(self.len), .native);
        if (os.sys.failed(linux.sendto(fd, &self.bytes, self.len, 0, null, 0))) return error.NotSent;
        var answer: [128]u8 align(4) = undefined;
        const got = linux.read(fd, &answer, answer.len);
        if (os.sys.failed(got) or got < @sizeOf(Header) + 4) return error.NoAnswer;
        if (std.mem.readInt(u16, answer[4..6], .native) != nlmsg_error) return error.NoAnswer;
        const code = std.mem.readInt(i32, answer[@sizeOf(Header)..][0..4], .native);
        return @fromBackingInt(@intCast(@as(u16, @intCast(-code))));
    }
};

/// The interface's addresses and its route to the group, set as the scripts set them.
const Wire = struct {
    fd: i32,
    index: u32,

    fn open(index: i32) !Wire {
        const rc = linux.socket(linux.AF.NETLINK, linux.SOCK.RAW | linux.SOCK.CLOEXEC, 0);
        if (os.sys.failed(rc)) return error.NoRoutingSocket;
        return .{ .fd = @intCast(rc), .index = @intCast(index) };
    }

    fn address(self: Wire, kind: u16, addr: [4]u8, bits: u8, scope: u8) !linux.E {
        var r: Request = .begin(kind, if (kind == rtm_newaddr) nlm_create | nlm_replace else 0, AddressBody{ .prefix = bits, .scope = scope, .index = self.index });
        r.attribute(ifa_local, addr);
        r.attribute(ifa_address, addr);
        return r.send(self.fd);
    }

    /// `ip -4 route replace 224.0.0.0/4 dev IF [src ADDRESS]`.
    fn group(self: Wire, from: ?[4]u8) !linux.E {
        var r: Request = .begin(rtm_newroute, nlm_create | nlm_replace, RouteBody{ .dst_bits = multicast_bits });
        r.attribute(rta_dst, multicast);
        r.attribute(rta_oif, @bitCast(self.index));
        if (from) |src| r.attribute(rta_prefsrc, src);
        return r.send(self.fd);
    }

    /// Every address and the route this case may have left: what is not there is no fault.
    fn clear(self: Wire) void {
        var route: Request = .begin(rtm_delroute, 0, RouteBody{ .dst_bits = multicast_bits });
        route.attribute(rta_dst, multicast);
        route.attribute(rta_oif, @bitCast(self.index));
        _ = route.send(self.fd) catch {};
        _ = self.address(rtm_deladdr, leased, leased_bits, rt_scope_universe) catch {};
        _ = self.address(rtm_deladdr, link_local, link_local_bits, rt_scope_link) catch {};
    }
};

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

/// The kernel said the network changed since the watch was last emptied; then emptied.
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
    try testing.expectEqual(linux.E.SUCCESS, os.net.bringUp(found.name()));
    const wire: Wire = try .open(found.index);
    defer os.sys.close(wire.fd);
    wire.clear();
    defer wire.clear();
    const watch = switch (os.net.watch()) {
        .fd => |fd| fd,
        .failed => return error.NoWatch,
    };
    defer os.sys.close(watch);

    // no address: the deck has none to show
    try testing.expectEqual(@as(?[4]u8, null), try shown());

    // zcip claims its address, with no lease: the group leaves from it
    try testing.expectEqual(linux.E.SUCCESS, try wire.address(rtm_newaddr, link_local, link_local_bits, rt_scope_link));
    try testing.expectEqual(linux.E.SUCCESS, try wire.group(null));
    try heard(watch);
    try testing.expectEqual(@as(?[4]u8, link_local), try shown());

    // the lease comes after it, the unit's order: the group leaves from the lease, and the
    // link-local address stands beside it
    try testing.expectEqual(linux.E.SUCCESS, try wire.address(rtm_newaddr, leased, leased_bits, rt_scope_universe));
    try testing.expectEqual(linux.E.SUCCESS, try wire.group(leased));
    try heard(watch);
    try testing.expectEqual(@as(?[4]u8, leased), try shown());

    // the lease is lost: its address goes, and the group leaves from the link-local one again
    try testing.expectEqual(linux.E.SUCCESS, try wire.address(rtm_deladdr, leased, leased_bits, rt_scope_universe));
    try testing.expectEqual(linux.E.SUCCESS, try wire.group(null));
    try heard(watch);
    try testing.expectEqual(@as(?[4]u8, link_local), try shown());

    // the other order: nothing, then a lease, then zcip's address beside it, which leaves
    // the group on the lease
    wire.clear();
    try heard(watch);
    try testing.expectEqual(@as(?[4]u8, null), try shown());
    try testing.expectEqual(linux.E.SUCCESS, try wire.address(rtm_newaddr, leased, leased_bits, rt_scope_universe));
    try testing.expectEqual(linux.E.SUCCESS, try wire.group(leased));
    try heard(watch);
    try testing.expectEqual(@as(?[4]u8, leased), try shown());
    try testing.expectEqual(linux.E.SUCCESS, try wire.address(rtm_newaddr, link_local, link_local_bits, rt_scope_link));
    try testing.expectEqual(linux.E.SUCCESS, try wire.group(leased));
    try heard(watch);
    try testing.expectEqual(@as(?[4]u8, leased), try shown());
}
