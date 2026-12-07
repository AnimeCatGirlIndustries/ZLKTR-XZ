//! The mDNS group's socket and its membership on the network's interface. The network
//! thread owns both; a membership is remembered only once the kernel has taken it. Every
//! call to the kernel is `os.net`'s.
const std = @import("std");
const os = @import("os");
const mdns = @import("zlktr_core").mdns;
const linux = std.os.linux;

/// Where the group is joined: the interface's address the group's route leaves from, and
/// the interface's index. A change of either is a rejoin.
pub const Interface = struct {
    address: [4]u8,
    index: i32,
};

pub const Selected = union(enum) {
    /// Running, with an address the group's route leaves from.
    interface: Interface,
    /// None of that driver's or name, not running, or no route to the group by it.
    none,
    /// The kernel refused a question: what is joined is kept, and it is looked at again.
    failed: linux.E,
};

/// The network's interface as the group is joined on it, found the one way every caller
/// finds it (`os.net.find`).
pub fn current(which: os.net.Which) Selected {
    return switch (os.net.find(which, mdns.group, mdns.port)) {
        .found => |found| if (found.running and found.address != null) .{ .interface = .{ .address = found.address.?, .index = found.index } } else .none,
        .none => .none,
        .failed => |e| .{ .failed = e },
    };
}

/// The group's time to live: RFC 6762's, so a datagram that came from beyond the link can
/// be told by its count.
const ttl = 255;

pub const Socket = struct {
    fd: i32,
    joined: ?Interface = null,
    failure: linux.E = .SUCCESS,

    pub fn open() !Socket {
        return switch (os.net.groupSocket(mdns.port, ttl)) {
            .fd => |fd| .{ .fd = fd },
            .failed => |f| switch (f.at) {
                .socket => error.NoSocket,
                .option => error.NoOption,
                .bind, .listen => error.NoGroupPort,
            },
        };
    }

    pub fn close(self: *Socket) void {
        os.sys.close(self.fd);
    }

    /// The membership moved to `selected`, or left with none. A failure leaves `joined`
    /// null, so the same selection is tried again at the next look.
    pub fn select(self: *Socket, selected: ?Interface) !void {
        if (std.meta.eql(self.joined, selected)) return;
        self.leave();
        const next = selected orelse return;
        const membership: os.net.Membership = .{ .group = mdns.group, .address = next.address, .index = next.index };
        self.failure = os.net.join(self.fd, &membership);
        if (self.failure != .SUCCESS) return error.NoMembership;
        self.joined = next;
    }

    pub fn leave(self: *Socket) void {
        const old = self.joined orelse return;
        self.joined = null;
        os.net.leave(self.fd, &.{ .group = mdns.group, .address = old.address, .index = old.index });
    }

    pub fn send(self: *const Socket, bytes: []const u8) linux.E {
        return os.net.sendTo(self.fd, bytes, mdns.group, mdns.port);
    }
};
