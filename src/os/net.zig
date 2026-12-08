//! The network as the programs reach it: an interface brought up and found, the address the
//! machine's packets leave from, the sockets the deck's threads use (a listener, a stream
//! out, the mDNS group's datagram socket), and the kernel's word that an interface, an
//! address or a route changed. Every socket call a program makes is here.
const std = @import("std");
const sys = @import("sys.zig");
const Dir = @import("dir.zig");

const linux = std.os.linux;

/// The kernel's requests for an interface's flags (SIOCGIFFLAGS, SIOCSIFFLAGS), and the flag
/// that says it is up (IFF_UP).
const get_flags = 0x8913;
const set_flags = 0x8914;
const flag_up = 0x1;

/// Bring the interface named `interface` up: what `ip link set dev NAME up` does. The
/// kernel's error: SUCCESS when it is up, as it also is for one that was up already; NODEV
/// when there is none of that name; NAMETOOLONG for a name no interface can have.
pub fn bringUp(interface: []const u8) linux.E {
    // struct ifreq: the name, then the flags
    var request: extern struct { name: [16]u8, flags: u16, pad: [22]u8 } = undefined;
    @memset(std.mem.asBytes(&request), 0);
    if (interface.len >= request.name.len) return .NAMETOOLONG;
    @memcpy(request.name[0..interface.len], interface);
    const sock = linux.socket(linux.AF.INET, linux.SOCK.DGRAM | linux.SOCK.CLOEXEC, 0);
    if (sys.failed(sock)) return linux.errno(sock);
    defer sys.close(@intCast(sock));
    const got = sys.ioctl(@intCast(sock), get_flags, @intFromPtr(&request));
    if (got != .SUCCESS) return got;
    request.flags |= flag_up;
    return sys.ioctl(@intCast(sock), set_flags, @intFromPtr(&request));
}

/// The network interfaces, as the kernel lists them.
const interfaces_dir = "/sys/class/net";

/// The longest path read under `interfaces_dir`.
const path_max = 192;

/// The name of the interface the kernel's driver named `driver` runs
/// (`/sys/class/net/<name>/device/driver`), written into `name`; null when it runs none or
/// the interfaces cannot be read. An interface that is no device's (the loopback) has no
/// driver and is never it.
pub fn runBy(driver: []const u8, name: *[16:0]u8) ?[:0]const u8 {
    var interfaces = Dir.open(interfaces_dir) orelse return null;
    defer interfaces.close();
    while (interfaces.next()) |each| {
        if (each.len == 0 or each[0] == '.' or each.len >= name.len) continue;
        var path: [path_max]u8 = undefined;
        const link = std.fmt.bufPrintSentinel(&path, interfaces_dir ++ "/{s}/device/driver", .{each}, 0) catch continue;
        var target: [path_max]u8 = undefined;
        const len = linux.readlinkat(linux.AT.FDCWD, link, &target, target.len);
        if (sys.failed(len)) continue;
        if (!std.mem.eql(u8, std.fs.path.basename(target[0..len]), driver)) continue;
        @memcpy(name[0..each.len], each);
        name[each.len] = 0;
        return name[0..each.len :0];
    }
    return null;
}

/// Where a packet to an address would leave from.
pub const Source = union(enum) {
    /// The local address the kernel's routes give it.
    from: [4]u8,
    /// No route reaches it, or the route has no address yet.
    none,
    /// The kernel refused the question.
    failed: linux.E,
};

/// The local IPv4 address a packet to `to` would leave from, by the kernel's routes. A UDP
/// socket is connected and asked its name: nothing is sent. This is the one way the deck's
/// own address is found: the image's scripts route IPv4 multicast from the DHCP address
/// while there is a lease, and from the link-local one when there is none.
pub fn sourceTo(to: [4]u8, port: u16) Source {
    const sock = linux.socket(linux.AF.INET, linux.SOCK.DGRAM | linux.SOCK.CLOEXEC, 0);
    if (sys.failed(sock)) return .{ .failed = linux.errno(sock) };
    const fd: i32 = @intCast(sock);
    defer sys.close(fd);
    const dest: linux.sockaddr.in = .{ .port = std.mem.nativeToBig(u16, port), .addr = @bitCast(to) };
    switch (linux.errno(linux.connect(fd, @ptrCast(&dest), @sizeOf(linux.sockaddr.in)))) {
        .SUCCESS => {},
        .NETUNREACH, .HOSTUNREACH, .ADDRNOTAVAIL => return .none,
        else => |e| return .{ .failed = e },
    }
    var from: linux.sockaddr.in = undefined;
    var len: linux.socklen_t = @sizeOf(linux.sockaddr.in);
    const named = linux.errno(linux.getsockname(fd, @ptrCast(&from), &len));
    if (named != .SUCCESS) return .{ .failed = named };
    if (from.addr == 0) return .none;
    return .{ .from = @bitCast(from.addr) };
}

// ---- an interface, one way for every caller

/// Which interface is the network's: the one the first of these drivers runs, as the
/// board's Ethernet is found; or one named, for a test on a machine with none of them.
pub const Which = union(enum) {
    drivers: []const []const u8,
    name: []const u8,
};

/// The network's interface as it stands.
pub const Interface = struct {
    name_bytes: [16:0]u8 = undefined,
    name_len: u8 = 0,
    index: i32,
    /// Up, and with a link: packets can leave by it.
    running: bool,
    /// The IPv4 address packets to the address asked about leave from, when it is this
    /// interface's: the DHCP lease while there is one, else the link-local address, as the
    /// image's scripts route the group. Null with no route, or a route by another interface.
    address: ?[4]u8,

    pub fn name(self: *const Interface) [:0]const u8 {
        return self.name_bytes[0..self.name_len :0];
    }
};

pub const Found = union(enum) {
    found: Interface,
    /// No interface is that driver's, or of that name.
    none,
    /// The kernel refused a question about it.
    failed: linux.E,
};

/// Address rows read to find which interface an address is on: more than one interface's
/// worth, and a full read is refused rather than chosen from.
const address_rows = 16;

/// The interface `which` names, its index, whether it is running, and the address packets
/// to `toward`:`port` leave it from. Every question is local to the kernel: nothing is sent.
pub fn find(which: Which, toward: [4]u8, port: u16) Found {
    var interface: Interface = .{ .index = 0, .running = false, .address = null };
    const named: []const u8 = switch (which) {
        .drivers => |drivers| for (drivers) |driver| {
            if (runBy(driver, &interface.name_bytes)) |n| break n;
        } else return .none,
        .name => |n| n,
    };
    if (named.len >= interface.name_bytes.len) return .none;
    std.mem.copyForwards(u8, interface.name_bytes[0..named.len], named);
    interface.name_bytes[named.len] = 0;
    interface.name_len = @intCast(named.len);

    const sock = linux.socket(linux.AF.INET, linux.SOCK.DGRAM | linux.SOCK.CLOEXEC, 0);
    if (sys.failed(sock)) return .{ .failed = linux.errno(sock) };
    const fd: i32 = @intCast(sock);
    defer sys.close(fd);
    var request = std.mem.zeroes(linux.ifreq);
    @memcpy(request.ifrn.name[0..named.len], interface.name_bytes[0..named.len]);
    switch (sys.ioctl(fd, linux.SIOCGIFINDEX, @intFromPtr(&request))) {
        .SUCCESS => {},
        .NODEV => return .none,
        else => |e| return .{ .failed = e },
    }
    interface.index = request.ifru.ivalue;
    const flagged = sys.ioctl(fd, linux.SIOCGIFFLAGS, @intFromPtr(&request));
    if (flagged != .SUCCESS) return .{ .failed = flagged };
    interface.running = request.ifru.flags.UP and request.ifru.flags.RUNNING;

    const source = switch (sourceTo(toward, port)) {
        .from => |from| from,
        .none => return .{ .found = interface },
        .failed => |e| return .{ .failed = e },
    };
    // the address is this interface's when a row of it names this interface's index: an
    // address a script added under a label of its own (`eth0:1`) is the interface's too
    var rows: [address_rows]linux.ifreq = undefined;
    var conf: extern struct { len: c_int, entries: [*]linux.ifreq } = .{ .len = @sizeOf(@TypeOf(rows)), .entries = &rows };
    const listed = sys.ioctl(fd, linux.SIOCGIFCONF, @intFromPtr(&conf));
    if (listed != .SUCCESS) return .{ .failed = listed };
    if (conf.len < 0 or conf.len >= @sizeOf(@TypeOf(rows)) or @mod(conf.len, @sizeOf(linux.ifreq)) != 0) return .{ .failed = .OVERFLOW };
    for (rows[0 .. @as(usize, @intCast(conf.len)) / @sizeOf(linux.ifreq)]) |row| {
        if (row.ifru.addr.family != linux.AF.INET) continue;
        if (!std.mem.eql(u8, std.mem.asBytes(&row.ifru.addr)[4..8], &source)) continue;
        var of = row;
        if (sys.ioctl(fd, linux.SIOCGIFINDEX, @intFromPtr(&of)) != .SUCCESS) continue;
        if (of.ifru.ivalue == interface.index) {
            interface.address = source;
            break;
        }
    }
    return .{ .found = interface };
}

// ---- the kernel's word that the network changed

/// The groups a watch hears: an interface's link, an IPv4 address, an IPv4 route.
const groups_watched = 0x1 | 0x10 | 0x40; // RTMGRP_LINK, RTMGRP_IPV4_IFADDR, RTMGRP_IPV4_ROUTE

/// A netlink socket that receives a message whenever an interface's link, an IPv4 address
/// or an IPv4 route changes; non-blocking. Each message says only that it is time to look
/// again (`find`): nothing in it need be read. A receive that fails `NOBUFS` says messages
/// were lost, which means the same.
pub fn watch() Made {
    const rc = linux.socket(linux.AF.NETLINK, linux.SOCK.RAW | linux.SOCK.CLOEXEC | linux.SOCK.NONBLOCK, 0); // NETLINK_ROUTE
    if (sys.failed(rc)) return .{ .failed = .{ .at = .socket, .err = linux.errno(rc) } };
    const fd: i32 = @intCast(rc);
    const local: linux.sockaddr.nl = .{ .pid = 0, .groups = groups_watched };
    const bound = linux.errno(linux.bind(fd, @ptrCast(&local), @sizeOf(linux.sockaddr.nl)));
    if (bound != .SUCCESS) return closed(fd, .bind, bound);
    return .{ .fd = fd };
}

// ---- sockets

/// A socket made, or the step it failed at and the kernel's word.
pub const Made = union(enum) {
    fd: i32,
    failed: Failure,

    pub const Failure = struct { at: Step, err: linux.E };
    pub const Step = enum { socket, option, bind, listen };
};

/// A TCP listener on `port` of every IPv4 address the machine has, taking `backlog`
/// connections waiting; its address may be had again at once after a stop.
pub fn listen(port: u16, backlog: u31) Made {
    const rc = linux.socket(linux.AF.INET, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0);
    if (sys.failed(rc)) return .{ .failed = .{ .at = .socket, .err = linux.errno(rc) } };
    const fd: i32 = @intCast(rc);
    const one: c_int = 1;
    const shared = linux.errno(linux.setsockopt(fd, linux.SOL.SOCKET, linux.SO.REUSEADDR, std.mem.asBytes(&one), @sizeOf(c_int)));
    if (shared != .SUCCESS) return closed(fd, .option, shared);
    const address: linux.sockaddr.in = .{ .port = std.mem.nativeToBig(u16, port), .addr = 0 };
    const bound = linux.errno(linux.bind(fd, @ptrCast(&address), @sizeOf(linux.sockaddr.in)));
    if (bound != .SUCCESS) return closed(fd, .bind, bound);
    const listening = linux.errno(linux.listen(fd, backlog));
    if (listening != .SUCCESS) return closed(fd, .listen, listening);
    return .{ .fd = fd };
}

/// A TCP socket to connect out with, non-blocking, its messages sent as they are written.
pub fn stream() Made {
    const rc = linux.socket(linux.AF.INET, linux.SOCK.STREAM | linux.SOCK.CLOEXEC | linux.SOCK.NONBLOCK, 0);
    if (sys.failed(rc)) return .{ .failed = .{ .at = .socket, .err = linux.errno(rc) } };
    const fd: i32 = @intCast(rc);
    const set = noDelay(fd);
    if (set != .SUCCESS) return closed(fd, .option, set);
    return .{ .fd = fd };
}

/// A connected stream's messages sent as they are written, not held to be joined.
pub fn noDelay(fd: i32) linux.E {
    const one: c_int = 1;
    return linux.errno(linux.setsockopt(fd, linux.IPPROTO.TCP, linux.TCP.NODELAY, std.mem.asBytes(&one), @sizeOf(c_int)));
}

/// An IPv4 address and port as a socket call takes them.
pub fn endpoint(address: [4]u8, port: u16) linux.sockaddr.in {
    return .{ .port = std.mem.nativeToBig(u16, port), .addr = @bitCast(address) };
}

/// A socket's both directions ended: what is in flight on it completes, and nothing more
/// is sent or received. The descriptor stays the caller's to close.
pub fn shutdown(fd: i32) void {
    _ = linux.shutdown(fd, linux.SHUT.RDWR);
}

fn closed(fd: i32, at: Made.Step, err: linux.E) Made {
    sys.close(fd);
    return .{ .failed = .{ .at = at, .err = err } };
}

// ---- a multicast group's datagrams

/// The group's membership on one interface: the interface's address and its index.
pub const Membership = extern struct { group: [4]u8, address: [4]u8, index: i32 };

/// A datagram socket on `port` of every address, shared with any other socket on that port,
/// non-blocking, its multicast sent with a time to live of `ttl`.
pub fn groupSocket(port: u16, ttl: u8) Made {
    const rc = linux.socket(linux.AF.INET, linux.SOCK.DGRAM | linux.SOCK.CLOEXEC | linux.SOCK.NONBLOCK, 0);
    if (sys.failed(rc)) return .{ .failed = .{ .at = .socket, .err = linux.errno(rc) } };
    const fd: i32 = @intCast(rc);
    const one: c_int = 1;
    for ([_]u32{ linux.SO.REUSEADDR, linux.SO.REUSEPORT }) |option| {
        const set = linux.errno(linux.setsockopt(fd, linux.SOL.SOCKET, option, std.mem.asBytes(&one), @sizeOf(c_int)));
        if (set != .SUCCESS) return closed(fd, .option, set);
    }
    const lived = linux.errno(linux.setsockopt(fd, linux.IPPROTO.IP, linux.IP.MULTICAST_TTL, std.mem.asBytes(&ttl), 1));
    if (lived != .SUCCESS) return closed(fd, .option, lived);
    // each datagram received says the interface it came in on and where it was sent
    const told = linux.errno(linux.setsockopt(fd, linux.IPPROTO.IP, linux.IP.PKTINFO, std.mem.asBytes(&one), @sizeOf(c_int)));
    if (told != .SUCCESS) return closed(fd, .option, told);
    const address: linux.sockaddr.in = .{ .port = std.mem.nativeToBig(u16, port), .addr = 0 };
    const bound = linux.errno(linux.bind(fd, @ptrCast(&address), @sizeOf(linux.sockaddr.in)));
    if (bound != .SUCCESS) return closed(fd, .bind, bound);
    return .{ .fd = fd };
}

/// Where a datagram a group socket received came from: the interface it arrived on and the
/// address it was sent to, as the kernel says with each one (`IP_PKTINFO`).
pub const Arrival = struct { index: i32, destination: [4]u8 };

/// Room for what the kernel says with a datagram: its packet information, aligned.
pub const arrival_bytes = 64;

/// A received message's header made ready for the next receive into `into`, its control
/// room `control`: what the kernel wrote in it the last time is set back.
pub fn receiving(message: *linux.msghdr, vector: *std.posix.iovec, into: []u8, control: []align(@alignOf(linux.cmsghdr)) u8) void {
    vector.* = .{ .base = into.ptr, .len = into.len };
    message.* = .{ .name = null, .namelen = 0, .iov = @ptrCast(vector), .iovlen = 1, .control = control.ptr, .controllen = control.len, .flags = 0 };
}

/// Where the datagram just received into `message` came from; null when the kernel said
/// nothing of it, or cut what it said short.
pub fn arrival(message: *const linux.msghdr) ?Arrival {
    if (message.flags & linux.MSG.CTRUNC != 0) return null;
    const control: [*]align(@alignOf(linux.cmsghdr)) const u8 = @ptrCast(@alignCast(message.control orelse return null));
    const header_bytes = std.mem.alignForward(usize, @sizeOf(linux.cmsghdr), @sizeOf(usize));
    var at: usize = 0;
    while (at + @sizeOf(linux.cmsghdr) <= message.controllen) {
        const header: *const linux.cmsghdr = @ptrCast(@alignCast(control + at));
        if (header.len < @sizeOf(linux.cmsghdr) or at + header.len > message.controllen) return null;
        if (header.level == linux.IPPROTO.IP and header.type == linux.IP.PKTINFO and header.len >= header_bytes + @sizeOf(linux.in_pktinfo)) {
            const info: *align(1) const linux.in_pktinfo = @ptrCast(control + at + header_bytes);
            return .{ .index = info.ifindex, .destination = @bitCast(info.addr) };
        }
        at += std.mem.alignForward(usize, header.len, @sizeOf(usize));
    }
    return null;
}

/// The group joined on the membership's interface, which its multicast then leaves by: the
/// kernel's word, SUCCESS when both are done.
pub fn join(fd: i32, membership: *const Membership) linux.E {
    const sending = linux.errno(linux.setsockopt(fd, linux.IPPROTO.IP, linux.IP.MULTICAST_IF, std.mem.asBytes(membership), @sizeOf(Membership)));
    if (sending != .SUCCESS) return sending;
    return linux.errno(linux.setsockopt(fd, linux.IPPROTO.IP, linux.IP.ADD_MEMBERSHIP, std.mem.asBytes(membership), @sizeOf(Membership)));
}

/// The group left on the membership's interface; what the kernel says is not needed.
pub fn leave(fd: i32, membership: *const Membership) void {
    _ = linux.setsockopt(fd, linux.IPPROTO.IP, linux.IP.DROP_MEMBERSHIP, std.mem.asBytes(membership), @sizeOf(Membership));
}

/// One datagram to `address`:`port`, whole or not at all: the kernel's word, `IO` for a
/// datagram sent short.
pub fn sendTo(fd: i32, bytes: []const u8, address: [4]u8, port: u16) linux.E {
    const dest = endpoint(address, port);
    const rc = linux.sendto(fd, bytes.ptr, bytes.len, 0, @ptrCast(&dest), @sizeOf(linux.sockaddr.in));
    const err = linux.errno(rc);
    return if (err != .SUCCESS) err else if (rc == bytes.len) .SUCCESS else .IO;
}
