//! The network as a test changes it: an interface's addresses and its route to the multicast
//! groups, asked of the kernel's routing socket as the image's scripts ask it; an interface
//! taken down; and the loopback made the network of a case, and put back after it.
const std = @import("std");
const os = @import("os");

const linux = std.os.linux;

/// IPv4 multicast, as the scripts route it.
const multicast = [4]u8{ 224, 0, 0, 0 };
const multicast_bits = 4;

// rtnetlink's numbers (include/uapi/linux/rtnetlink.h, if_addr.h)
const rtm_newaddr = 20;
const rtm_deladdr = 21;
const rtm_newroute = 24;
const rtm_delroute = 25;
const nlmsg_error = 2;
const nlm_request = 0x01;
const nlm_ack = 0x04;
const nlm_replace = 0x100;
const nlm_excl = 0x200;
const nlm_create = 0x400;
const ifa_address = 1;
const ifa_local = 2;
const rta_dst = 1;
const rta_oif = 4;
const rta_prefsrc = 7;
const rt_table_main = 254;
const rtprot_boot = 3;
const rtn_unicast = 1;

/// How far an address or a route reaches (RT_SCOPE_UNIVERSE, RT_SCOPE_LINK).
pub const Scope = enum(u8) { universe = 0, link = 253 };

const Header = extern struct { len: u32, kind: u16, flags: u16, seq: u32 = 0, pid: u32 = 0 };
const AddressBody = extern struct { family: u8 = linux.AF.INET, prefix: u8, flags: u8 = 0, scope: Scope, index: u32 };
const RouteBody = extern struct {
    family: u8 = linux.AF.INET,
    dst_bits: u8,
    src_bits: u8 = 0,
    tos: u8 = 0,
    table: u8 = rt_table_main,
    protocol: u8 = rtprot_boot,
    scope: Scope = .link,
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

/// An interface's addresses and its route to the multicast groups, set as `ip` sets them,
/// each answered by the kernel: `SUCCESS`, or why it refused.
pub const Wire = struct {
    fd: i32,
    index: u32,

    pub const Address = struct { is: [4]u8, bits: u8, scope: Scope };

    pub fn open(index: i32) !Wire {
        const rc = linux.socket(linux.AF.NETLINK, linux.SOCK.RAW | linux.SOCK.CLOEXEC, 0);
        if (os.sys.failed(rc)) return error.NoRoutingSocket;
        return .{ .fd = @intCast(rc), .index = @intCast(index) };
    }

    pub fn close(self: Wire) void {
        os.sys.close(self.fd);
    }

    /// `ip -4 addr add ADDRESS/BITS dev IF`, or its `del`.
    pub fn address(self: Wire, how: enum { add, remove }, which: Address) !linux.E {
        const body: AddressBody = .{ .prefix = which.bits, .scope = which.scope, .index = self.index };
        var r: Request = switch (how) {
            .add => .begin(rtm_newaddr, nlm_create | nlm_excl, body),
            .remove => .begin(rtm_deladdr, 0, body),
        };
        r.attribute(ifa_local, which.is);
        r.attribute(ifa_address, which.is);
        return r.send(self.fd);
    }

    /// `ip -4 route replace 224.0.0.0/4 dev IF [src ADDRESS]`.
    pub fn group(self: Wire, from: ?[4]u8) !linux.E {
        var r: Request = .begin(rtm_newroute, nlm_create | nlm_replace, RouteBody{ .dst_bits = multicast_bits });
        r.attribute(rta_dst, multicast);
        r.attribute(rta_oif, @bitCast(self.index));
        if (from) |src| r.attribute(rta_prefsrc, src);
        return r.send(self.fd);
    }

    /// The route to the group taken away.
    pub fn groupGone(self: Wire) !linux.E {
        var r: Request = .begin(rtm_delroute, 0, RouteBody{ .dst_bits = multicast_bits });
        r.attribute(rta_dst, multicast);
        r.attribute(rta_oif, @bitCast(self.index));
        return r.send(self.fd);
    }
};

/// Whether the interface is up, and it taken down: what `os.net.bringUp` is undone by.
pub fn isUp(name: [:0]const u8) !bool {
    var buf: [16]u8 = undefined;
    var path: [64]u8 = undefined;
    const flags_path = try std.fmt.bufPrintSentinel(&path, "/sys/class/net/{s}/flags", .{name}, 0);
    const flags = switch (os.sys.readFile(flags_path, &buf)) {
        .whole => |bytes| std.mem.trimEnd(u8, bytes, "\n"),
        .too_long, .err => return error.NoFlags,
    };
    if (flags.len < 3) return error.NoFlags;
    return try std.fmt.parseInt(u32, flags[2..], 16) & 1 != 0;
}

pub fn takeDown(name: [:0]const u8) void {
    const rc = linux.socket(linux.AF.INET, linux.SOCK.DGRAM | linux.SOCK.CLOEXEC, 0);
    if (os.sys.failed(rc)) return;
    const fd: i32 = @intCast(rc);
    defer os.sys.close(fd);
    var request = std.mem.zeroes(linux.ifreq);
    @memcpy(request.ifrn.name[0..name.len], name);
    if (os.sys.ioctl(fd, linux.SIOCGIFFLAGS, @intFromPtr(&request)) != .SUCCESS) return;
    request.ifru.flags.UP = false;
    _ = os.sys.ioctl(fd, linux.SIOCSIFFLAGS, @intFromPtr(&request));
}

/// The loopback as a case's network: up, and with `groups` the multicast groups routed over it
/// from its own address, as the Ethernet's are on the unit. The emulator's test machine starts
/// with it down and with no such route, as the kernel makes it, and other cases are about
/// that: what was not there before is taken away by `end`. Elsewhere both are there already,
/// and nothing changes.
pub const Loopback = struct {
    brought: bool,
    /// The routing socket the groups' route was added by, when this added it.
    routed: ?Wire = null,

    pub const address = [4]u8{ 127, 0, 0, 1 };

    /// Whether a case needs the multicast groups routed too.
    pub const Needs = enum { alone, groups };

    pub fn begin(needs: Needs) !Loopback {
        var self: Loopback = .{ .brought = !try isUp("lo") };
        if (self.brought and os.net.bringUp("lo") != .SUCCESS) return error.NoLoopback;
        errdefer self.end();
        if (needs == .groups and os.net.sourceTo(multicast, 1) == .none) {
            const lo = switch (os.net.find(.{ .name = "lo" }, address, 1)) {
                .found => |found| found,
                .none, .failed => return error.NoLoopback,
            };
            const wire: Wire = try .open(lo.index);
            errdefer wire.close();
            if (try wire.group(address) != .SUCCESS) return error.NoRoute;
            self.routed = wire;
        }
        return self;
    }

    pub fn end(self: Loopback) void {
        if (self.routed) |wire| {
            _ = wire.groupGone() catch {};
            wire.close();
        }
        if (self.brought) takeDown("lo");
    }
};
