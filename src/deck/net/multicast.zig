//! The Linux IPv4 multicast interface and socket. The network thread owns the
//! socket and polls the route; no membership is remembered until the kernel accepts it.
const std = @import("std");
const os = @import("os");
const config = @import("../config.zig");
const mdns = @import("zlktr_core").mdns;
const linux = std.os.linux;

pub const Interface = struct {
    address: [4]u8,
    index: i32,
    /// Linux's carrier transition count: a down/up between polls is still a change.
    carrier_changes: u64,
};

/// The route's source address, resolved to one up, running interface. Multiple
/// interfaces with that address are ambiguous, and refused. Every operation is local
/// to the kernel; connecting this UDP socket sends no packet.
pub fn current() !?Interface {
    const rc = linux.socket(linux.AF.INET, linux.SOCK.DGRAM | linux.SOCK.CLOEXEC, 0);
    if (linux.errno(rc) != .SUCCESS) return error.NoSocket;
    const fd: i32 = @intCast(rc);
    defer os.sys.close(fd);
    const to = destination();
    switch (linux.errno(linux.connect(fd, @ptrCast(&to), @sizeOf(linux.sockaddr.in)))) {
        .SUCCESS => {},
        .NETUNREACH, .HOSTUNREACH, .ADDRNOTAVAIL => return null,
        else => return error.NoRoute,
    }
    var from: linux.sockaddr.in = undefined;
    var len: linux.socklen_t = @sizeOf(linux.sockaddr.in);
    if (linux.errno(linux.getsockname(fd, @ptrCast(&from), &len)) != .SUCCESS) return error.NoSource;
    if (from.addr == 0) return null;

    var entries: [config.net.interfaces_most]linux.ifreq = undefined;
    var conf: extern struct { len: c_int, entries: [*]linux.ifreq } = .{
        .len = @sizeOf(@TypeOf(entries)),
        .entries = &entries,
    };
    if (os.sys.ioctl(fd, linux.SIOCGIFCONF, @intFromPtr(&conf)) != .SUCCESS) return error.NoInterfaces;
    // A full buffer may hide another matching address. Do not choose from a partial list.
    if (conf.len < 0 or conf.len >= @sizeOf(@TypeOf(entries)) or @mod(conf.len, @sizeOf(linux.ifreq)) != 0) return error.TooManyInterfaces;
    const address: [4]u8 = @bitCast(from.addr);
    var found: ?linux.ifreq = null;
    for (entries[0 .. @as(usize, @intCast(conf.len)) / @sizeOf(linux.ifreq)]) |entry| {
        if (entry.ifru.addr.family != linux.AF.INET) continue;
        const bytes = std.mem.asBytes(&entry.ifru.addr);
        if (!std.mem.eql(u8, bytes[4..8], &address)) continue;
        if (found != null) return error.AmbiguousInterface;
        found = entry;
    }
    var request = found orelse return error.NoInterface;
    if (os.sys.ioctl(fd, linux.SIOCGIFFLAGS, @intFromPtr(&request)) != .SUCCESS) return error.NoFlags;
    if (!request.ifru.flags.UP or !request.ifru.flags.RUNNING) return null;
    if (os.sys.ioctl(fd, linux.SIOCGIFINDEX, @intFromPtr(&request)) != .SUCCESS) return error.NoIndex;
    const name = std.mem.sliceTo(&request.ifrn.name, 0);
    var path: ["/sys/class/net/".len + linux.IFNAMESIZE + "/carrier_changes".len + 1]u8 = undefined;
    const changes_path = try std.fmt.bufPrintSentinel(&path, "/sys/class/net/{s}/carrier_changes", .{name}, 0);
    var text: [21]u8 = undefined; // decimal u64 and its newline
    const read = os.sys.readFile(changes_path, &text);
    const changes = std.fmt.parseInt(u64, std.mem.trimEnd(u8, read.whole, "\n"), 10) catch return error.NoCarrierState;
    return .{ .address = address, .index = request.ifru.ivalue, .carrier_changes = changes };
}

fn destination() linux.sockaddr.in {
    return .{ .port = std.mem.nativeToBig(u16, mdns.port), .addr = @bitCast(mdns.group) };
}

const Membership = extern struct { group: [4]u8 = mdns.group, address: [4]u8, index: i32 };

pub const Socket = struct {
    fd: i32,
    joined: ?Interface = null,
    failure: linux.E = .SUCCESS,

    pub fn open() !Socket {
        const rc = linux.socket(linux.AF.INET, linux.SOCK.DGRAM | linux.SOCK.CLOEXEC | linux.SOCK.NONBLOCK, 0);
        if (linux.errno(rc) != .SUCCESS) return error.NoSocket;
        const fd: i32 = @intCast(rc);
        errdefer os.sys.close(fd);
        const one: c_int = 1;
        if (linux.errno(linux.setsockopt(fd, linux.SOL.SOCKET, linux.SO.REUSEADDR, std.mem.asBytes(&one), @sizeOf(c_int))) != .SUCCESS) return error.NoSharing;
        if (linux.errno(linux.setsockopt(fd, linux.SOL.SOCKET, linux.SO.REUSEPORT, std.mem.asBytes(&one), @sizeOf(c_int))) != .SUCCESS) return error.NoSharing;
        const ttl: u8 = 255;
        if (linux.errno(linux.setsockopt(fd, linux.IPPROTO.IP, linux.IP.MULTICAST_TTL, std.mem.asBytes(&ttl), 1)) != .SUCCESS) return error.NoTtl;
        const address: linux.sockaddr.in = .{ .port = std.mem.nativeToBig(u16, mdns.port), .addr = 0 };
        if (linux.errno(linux.bind(fd, @ptrCast(&address), @sizeOf(linux.sockaddr.in))) != .SUCCESS) return error.NoGroupPort;
        return .{ .fd = fd };
    }

    pub fn close(self: *Socket) void {
        os.sys.close(self.fd);
    }

    /// Change the membership, including a carrier cycle with the same address.
    /// Failure leaves `joined` null, so the same selection is retried next poll.
    pub fn select(self: *Socket, selected: ?Interface) !void {
        if (std.meta.eql(self.joined, selected)) return;
        self.leave();
        const next = selected orelse return;
        const membership: Membership = .{ .address = next.address, .index = next.index };
        self.failure = linux.errno(linux.setsockopt(self.fd, linux.IPPROTO.IP, linux.IP.MULTICAST_IF, std.mem.asBytes(&membership), @sizeOf(Membership)));
        if (self.failure != .SUCCESS) return error.NoSendingInterface;
        self.failure = linux.errno(linux.setsockopt(self.fd, linux.IPPROTO.IP, linux.IP.ADD_MEMBERSHIP, std.mem.asBytes(&membership), @sizeOf(Membership)));
        if (self.failure != .SUCCESS) return error.NoMembership;
        self.joined = next;
    }

    pub fn leave(self: *Socket) void {
        const old = self.joined orelse return;
        self.joined = null;
        const membership: Membership = .{ .address = old.address, .index = old.index };
        _ = linux.setsockopt(self.fd, linux.IPPROTO.IP, linux.IP.DROP_MEMBERSHIP, std.mem.asBytes(&membership), @sizeOf(Membership));
    }

    pub fn send(self: *const Socket, bytes: []const u8) linux.E {
        const to = destination();
        const rc = linux.sendto(self.fd, bytes.ptr, bytes.len, 0, @ptrCast(&to), @sizeOf(linux.sockaddr.in));
        const err = linux.errno(rc);
        return if (err != .SUCCESS) err else if (rc == bytes.len) .SUCCESS else .IO;
    }
};
