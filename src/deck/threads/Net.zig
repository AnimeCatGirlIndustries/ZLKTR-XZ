//! The network thread (`deck-net`): the deck's own 9P server (docs/components/deck/notes/
//! peer-plan.md). It waits in its own ring and nowhere else. On that ring: the listening
//! socket's accept, each connection's receive and send, its wake, and a tick while a
//! pairing code is shown.
//!
//! Each connection is one of zlktr-core's server machines over the deck's tree
//! (`net/tree.zig`), which every connection shares: a message is taken whole, answered,
//! and its reply sent before the next is taken. A code is shown when the controls thread
//! asks (`net/request.zig`), never because of anything on the network, and what the screen
//! draws of it is published (`Shared.pairing`).
//!
//! Nothing here waits on a drive or on another thread: every answer is the tree's, at once.
//! The thread is not one the program ends for: a deck that cannot serve still plays.
const std = @import("std");
const os = @import("os");
const board = @import("board");
const rt = @import("zlktr_core").rt;
const config = @import("../config.zig");
const Thread = @import("../app/Thread.zig");
const net = @import("../net/root.zig");

const linux = std.os.linux;
const log = std.log.scoped(.net);
const tree = net.tree;
const Server = tree.Server;
const msize = config.net.msize;
const mdns = net.mdns;
const Discovery = net.discovery.Discovery(config.net.peers);

const Net = @This();

/// The thread's name, as the kernel shows it.
pub const name = "deck-net";

/// What every other thread reaches of the network thread. Placed once, by the program's
/// start.
pub const Shared = struct {
    /// What the screen draws of pairing: published when it changes.
    pairing: rt.Published(net.pairing.Pairing) = .{},
    /// What the thread is asked: the controls thread pushes, then adds to `wake`.
    /// The devices found on the network, while their announcements live: published when
    /// they change.
    peers: rt.PublishedList(net.discovery.Peer, config.net.peers) = .{},
    requests: net.request.Ring = .{},
    /// The counter the thread's ring wakes on.
    wake: i32,

    pub fn init(self: *Shared) error{NoCounter}!void {
        self.* = .{ .wake = os.sys.eventfd() orelse return error.NoCounter };
    }

    pub fn deinit(self: *Shared) void {
        os.sys.close(self.wake);
    }
};

/// The ring's own requests; a connection's are `connection_base` and up, two a connection.
const Tag = enum(u64) { accept = 1, wake = 2, tick = 3, mdns = 4 };
const connection_base: u64 = 0x100;
const Op = enum(u1) { receive, send };

fn tagOf(index: usize, op: Op) u64 {
    return connection_base + index * 2 + @backingInt(op);
}

/// The ring's size: the accept, the wake, the tick, mDNS's receive, and a receive or a send
/// a connection.
const ring_entries = 16;

comptime {
    std.debug.assert(std.math.isPowerOfTwo(ring_entries));
    std.debug.assert(ring_entries >= 4 + 2 * config.net.connections);
}

/// One client's connection.
const Connection = struct {
    fd: ?i32 = null,
    machine: Server = .init(msize),
    /// What has arrived: `in[0..have]`, whole messages and the start of the next.
    in: [msize]u8 = undefined,
    have: usize = 0,
    /// The reply being sent: `reply[sent..]`.
    out: [Server.outBytes(msize)]u8 = undefined,
    reply: []const u8 = &.{},
    sent: usize = 0,
    receiving: bool = false,
    sending: bool = false,
    /// The connection is over: closed once nothing of it is in flight.
    closing: bool = false,
    shut: bool = false,
};

shared: *Shared,
thread: Thread = .init(.{ .name = name, .cpu = board.cores.program, .class = .default, .stack_bytes = config.net.stack_bytes }),
host: tree.Host,
connections: [config.net.connections]Connection = @splat(.{}),
/// The port served, for the log and for a test's far end.
port: u16,
/// The deck announced, and the devices found.
discovery: Discovery,
/// The address mDNS is joined on, and when it is next looked at.
joined: ?[4]u8 = null,
look_ns: u64 = 0,
/// A datagram received, and one to send.
datagram_in: [mdns.datagram_most]u8 = undefined,
datagram_out: [mdns.datagram_most]u8 = undefined,
/// The pairing as last published: its peer's name is filled in when discovery hears it.
pairing: net.pairing.Pairing = .{},
/// The tick's time, kept while its request is queued.
wait_for: linux.kernel_timespec = .{ .sec = 0, .nsec = 0 },

/// Make the thread's value, in place: `uid` is the deck's (`net/identity.zig`), `program`
/// the build `device` names. Nothing runs until `start`.
pub fn init(self: *Net, shared: *Shared, uid: tree.Uid, program: []const u8) void {
    self.* = .{ .shared = shared, .host = .init(uid, program), .port = config.net.port, .discovery = .init(uid, config.net.port, config.net.name) };
}

pub fn start(self: *Net) std.Thread.SpawnError!void {
    try self.thread.start(Net, self, null, body);
}

/// Ask the thread to stop and wait for it: its connections are closed.
pub fn stop(self: *Net) void {
    self.thread.askToStop();
    os.sys.signal(self.shared.wake);
    self.thread.join();
}

fn body(self: *Net, thread: *Thread) Thread.Ended {
    self.run(thread) catch |e| {
        log.err("the thread cannot go on ({t}): the deck serves nothing now", .{e});
        return .failed;
    };
    return .requested;
}

fn run(self: *Net, thread: *Thread) !void {
    var io = try linux.IoUring.init(ring_entries, 0);
    defer io.deinit();
    const listener = try listen(self.port);
    defer os.sys.close(listener);
    defer for (&self.connections) |*c| if (c.fd) |fd| os.sys.close(fd);
    const group = try groupSocket();
    defer os.sys.close(group);
    thread.inPlace();
    log.info("serving 9P on port {d}", .{self.port});

    var armed: struct { accept: bool = false, wake: bool = false, tick: bool = false, mdns: bool = false } = .{};
    while (!thread.stopAsked()) {
        const now = os.sys.monotonicNs();
        self.host.pairs.settle(now);
        if (self.host.pairs.take()) |taken| {
            var view = taken;
            self.namePaired(&view);
            self.pairing = view;
            self.shared.pairing.publish(&view);
            // a key kept: the devices are published again with it
            if (view.ended == .paired and view.code == null) self.discovery.changed = true;
            if (view.ended) |why| if (view.code == null) log.info("the pairing code is gone: {t}", .{why});
        }
        self.discover(group, now);

        if (!armed.accept and self.free() != null) {
            _ = try io.accept(@backingInt(Tag.accept), listener, null, null, linux.SOCK.CLOEXEC);
            armed.accept = true;
        }
        if (!armed.wake) {
            _ = try io.poll_add(@backingInt(Tag.wake), self.shared.wake, linux.POLL.IN);
            armed.wake = true;
        }
        // looked at again by the soonest of: a code shown, whose minute is watched; what
        // discovery has to send; the deck's address, looked at on a period
        if (!armed.tick) {
            var wait = self.look_ns -| now;
            if (self.host.pairs.showing()) wait = @min(wait, config.net.tick_ms * std.time.ns_per_ms);
            if (self.discovery.due()) |at| wait = @min(wait, at -| now);
            self.wait_for = .{ .sec = @intCast(wait / std.time.ns_per_s), .nsec = @intCast(wait % std.time.ns_per_s) };
            _ = try io.timeout(@backingInt(Tag.tick), &self.wait_for, 0, 0);
            armed.tick = true;
        }
        if (!armed.mdns) {
            _ = try io.recv(@backingInt(Tag.mdns), group, .{ .buffer = &self.datagram_in }, 0);
            armed.mdns = true;
        }
        for (&self.connections, 0..) |*c, i| try arm(&io, c, i);

        var cqes: [ring_entries]linux.io_uring_cqe = undefined;
        const n = try os.uring.wait(&io, &cqes);
        for (cqes[0..n]) |cqe| {
            if (cqe.user_data >= connection_base) {
                const index: usize = @intCast((cqe.user_data - connection_base) / 2);
                const op: Op = @fromBackingInt(@intCast((cqe.user_data - connection_base) % 2));
                self.completed(&self.connections[index], op, cqe.res);
                continue;
            }
            switch (@as(Tag, @fromBackingInt(@intCast(cqe.user_data)))) {
                .accept => {
                    armed.accept = false;
                    self.accepted(cqe.res);
                },
                .wake => {
                    armed.wake = false;
                    _ = os.sys.taken(self.shared.wake);
                    var asked: net.Request = undefined;
                    while (self.shared.requests.pop(&asked)) switch (asked) {
                        .pair => {
                            var random: u64 = undefined;
                            fill(std.mem.asBytes(&random));
                            self.host.pairs.pair(random, os.sys.monotonicNs());
                            log.info("a pairing code is shown", .{});
                        },
                        .cancel => self.host.pairs.cancel(os.sys.monotonicNs()),
                    };
                },
                .tick => armed.tick = false,
                .mdns => {
                    armed.mdns = false;
                    if (cqe.res > 0) self.discovery.heard(self.datagram_in[0..@intCast(cqe.res)], os.sys.monotonicNs());
                },
            }
        }
    }

    // what is in flight on a socket is ended and waited for, so that every socket is let go
    // before the thread ends: a request still queued holds its socket past its close until
    // the ring's teardown, which the kernel finishes later, and a start straight after would
    // find the port held
    _ = linux.shutdown(listener, linux.SHUT.RDWR);
    _ = linux.shutdown(group, linux.SHUT.RDWR);
    for (&self.connections) |*c| if (c.fd) |fd| {
        _ = linux.shutdown(fd, linux.SHUT.RDWR);
    };
    const until = os.sys.monotonicNs() + config.net.stop_within_ms * std.time.ns_per_ms;
    while (armed.accept or armed.mdns or self.inFlight()) {
        if (os.sys.monotonicNs() >= until) {
            log.warn("what was in flight did not end within {d} ms of the stop", .{config.net.stop_within_ms});
            break;
        }
        var cqes: [ring_entries]linux.io_uring_cqe = undefined;
        const n = try os.uring.wait(&io, &cqes);
        for (cqes[0..n]) |cqe| {
            if (cqe.user_data >= connection_base) {
                const c = &self.connections[@intCast((cqe.user_data - connection_base) / 2)];
                switch (@as(Op, @fromBackingInt(@intCast((cqe.user_data - connection_base) % 2)))) {
                    .receive => c.receiving = false,
                    .send => c.sending = false,
                }
                continue;
            }
            switch (@as(Tag, @fromBackingInt(@intCast(cqe.user_data)))) {
                .accept => {
                    armed.accept = false;
                    if (cqe.res >= 0) os.sys.close(cqe.res);
                },
                .mdns => armed.mdns = false,
                .wake, .tick => {},
            }
        }
    }
    log.info("stopped", .{});
}

/// The listening socket on `port`, on every address the deck has.
fn listen(port: u16) !i32 {
    const rc = linux.socket(linux.AF.INET, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0);
    if (linux.errno(rc) != .SUCCESS) return error.NoSocket;
    const fd: i32 = @intCast(rc);
    errdefer os.sys.close(fd);
    const one: c_int = 1;
    _ = linux.setsockopt(fd, linux.SOL.SOCKET, linux.SO.REUSEADDR, std.mem.asBytes(&one), @sizeOf(c_int));
    const address: linux.sockaddr.in = .{ .port = std.mem.nativeToBig(u16, port), .addr = 0 };
    switch (linux.errno(linux.bind(fd, @ptrCast(&address), @sizeOf(linux.sockaddr.in)))) {
        .SUCCESS => {},
        else => |e| {
            log.err("port {d} cannot be had ({t})", .{ port, e });
            return error.NoPort;
        },
    }
    if (linux.errno(linux.listen(fd, config.net.backlog)) != .SUCCESS) return error.NoListen;
    return fd;
}

/// The connection to take a new client, if one is free.
fn free(self: *Net) ?*Connection {
    for (&self.connections) |*c| if (c.fd == null) return c;
    return null;
}

fn freeCount(self: *const Net) u8 {
    var n: u8 = 0;
    for (&self.connections) |*c| {
        if (c.fd == null) n += 1;
    }
    return n;
}

fn accepted(self: *Net, res: i32) void {
    if (res < 0) {
        log.warn("a connection could not be accepted ({t})", .{@as(linux.E, @fromBackingInt(@intCast(-res)))});
        return;
    }
    const c = self.free() orelse {
        // armed only with one free
        os.sys.close(res);
        return;
    };
    const one: c_int = 1;
    _ = linux.setsockopt(res, linux.IPPROTO.TCP, linux.TCP.NODELAY, std.mem.asBytes(&one), @sizeOf(c_int));
    c.* = .{ .fd = res };
}

/// Hand over what a connection waits for: its reply's send, the next receive, or, once it
/// is over, the shutdown that ends what it has in flight.
fn arm(io: *linux.IoUring, c: *Connection, index: usize) !void {
    const fd = c.fd orelse return;
    if (c.closing) {
        if ((c.receiving or c.sending) and !c.shut) {
            _ = linux.shutdown(fd, linux.SHUT.RDWR);
            c.shut = true;
        }
        return;
    }
    if (c.sent < c.reply.len) {
        if (!c.sending) {
            _ = try io.send(tagOf(index, .send), fd, c.reply[c.sent..], linux.MSG.NOSIGNAL);
            c.sending = true;
        }
        return;
    }
    if (!c.receiving and c.have < c.in.len) {
        _ = try io.recv(tagOf(index, .receive), fd, .{ .buffer = c.in[c.have..] }, 0);
        c.receiving = true;
    }
}

fn completed(self: *Net, c: *Connection, op: Op, res: i32) void {
    switch (op) {
        .receive => {
            c.receiving = false;
            if (res <= 0) {
                c.closing = true;
            } else {
                c.have += @intCast(res);
            }
        },
        .send => {
            c.sending = false;
            if (res < 0) {
                c.closing = true;
            } else {
                c.sent += @intCast(res);
            }
        },
    }
    if (!c.closing) self.pump(c);
    if (c.closing and !c.receiving and !c.sending) {
        c.machine.reset(&self.host);
        os.sys.close(c.fd.?);
        c.* = .{};
    }
}

/// The next whole message answered, when the last reply is sent.
fn pump(self: *Net, c: *Connection) void {
    if (c.sent < c.reply.len) return;
    c.reply = &.{};
    c.sent = 0;
    if (c.have < 4) return;
    const size = std.mem.readInt(u32, c.in[0..4], .little);
    if (size < 7 or size > msize) {
        c.closing = true;
        return;
    }
    if (c.have < size) return;
    self.host.now_ns = os.sys.monotonicNs();
    fill(&self.host.random);
    self.host.connections_free = self.freeCount();
    const outcome = c.machine.answer(&self.host, c.in[0..size], &c.out);
    std.mem.copyForwards(u8, c.in[0 .. c.have - size], c.in[size..c.have]);
    c.have -= size;
    switch (outcome) {
        .reply => |bytes| c.reply = bytes,
        // the tree answers at once; a machine that would wait, or a message that is not
        // 9P, ends the connection
        .pending, .drop => c.closing = true,
    }
}

/// Fresh random bytes from the kernel.
fn fill(bytes: []u8) void {
    var got: usize = 0;
    while (got < bytes.len) {
        const rc = linux.getrandom(bytes[got..].ptr, bytes.len - got, 0);
        if (linux.errno(rc) != .SUCCESS) continue;
        got += rc;
    }
}

/// mDNS's socket: the group's port bound on every address, shared with any other listener
/// there. Datagrams are sent from it straight, which never waits.
fn groupSocket() !i32 {
    const rc = linux.socket(linux.AF.INET, linux.SOCK.DGRAM | linux.SOCK.CLOEXEC | linux.SOCK.NONBLOCK, 0);
    if (linux.errno(rc) != .SUCCESS) return error.NoSocket;
    const fd: i32 = @intCast(rc);
    errdefer os.sys.close(fd);
    const one: c_int = 1;
    _ = linux.setsockopt(fd, linux.SOL.SOCKET, linux.SO.REUSEADDR, std.mem.asBytes(&one), @sizeOf(c_int));
    _ = linux.setsockopt(fd, linux.SOL.SOCKET, linux.SO.REUSEPORT, std.mem.asBytes(&one), @sizeOf(c_int));
    // RFC 6762's: every mDNS datagram is sent with a TTL of 255 (11)
    const ttl: u8 = 255;
    _ = linux.setsockopt(fd, linux.IPPROTO.IP, linux.IP.MULTICAST_TTL, std.mem.asBytes(&ttl), 1);
    const address: linux.sockaddr.in = .{ .port = std.mem.nativeToBig(u16, mdns.port), .addr = 0 };
    if (linux.errno(linux.bind(fd, @ptrCast(&address), @sizeOf(linux.sockaddr.in))) != .SUCCESS) return error.NoGroupPort;
    return fd;
}

/// The address the kernel sends to the mDNS group from, by the route it takes there: the
/// Ethernet's, by DHCP or link-local, where the supervisor's network has put the route for
/// IPv4 multicast. None while there is no route.
fn multicastAddress() ?[4]u8 {
    const rc = linux.socket(linux.AF.INET, linux.SOCK.DGRAM | linux.SOCK.CLOEXEC, 0);
    if (linux.errno(rc) != .SUCCESS) return null;
    const fd: i32 = @intCast(rc);
    defer os.sys.close(fd);
    const to: linux.sockaddr.in = .{ .port = std.mem.nativeToBig(u16, mdns.port), .addr = @bitCast(mdns.group) };
    if (linux.errno(linux.connect(fd, @ptrCast(&to), @sizeOf(linux.sockaddr.in))) != .SUCCESS) return null;
    var from: linux.sockaddr.in = undefined;
    var len: linux.socklen_t = @sizeOf(linux.sockaddr.in);
    if (linux.errno(linux.getsockname(fd, @ptrCast(&from), &len)) != .SUCCESS) return null;
    const bytes: [4]u8 = @bitCast(from.addr);
    return if (from.addr == 0) null else bytes;
}

/// The group joined on `address`'s interface, and sent to from it; left on the one before.
fn join(group: i32, before: ?[4]u8, address: ?[4]u8) void {
    const Membership = extern struct { multiaddr: [4]u8, interface: [4]u8 };
    if (before) |old| {
        const leave: Membership = .{ .multiaddr = mdns.group, .interface = old };
        _ = linux.setsockopt(group, linux.IPPROTO.IP, linux.IP.DROP_MEMBERSHIP, std.mem.asBytes(&leave), @sizeOf(Membership));
    }
    const new = address orelse return;
    const membership: Membership = .{ .multiaddr = mdns.group, .interface = new };
    if (linux.errno(linux.setsockopt(group, linux.IPPROTO.IP, linux.IP.ADD_MEMBERSHIP, std.mem.asBytes(&membership), @sizeOf(Membership))) != .SUCCESS)
        log.warn("the mDNS group cannot be joined", .{});
    _ = linux.setsockopt(group, linux.IPPROTO.IP, linux.IP.MULTICAST_IF, &new, 4);
}

/// Discovery's turn: the deck's address looked at on its period, devices past their time
/// let go, every datagram due sent, the devices published when they changed.
fn discover(self: *Net, group: i32, now: u64) void {
    if (now >= self.look_ns) {
        self.look_ns = now + config.net.address_every_ms * std.time.ns_per_ms;
        const address = multicastAddress();
        if (!std.meta.eql(address, self.joined)) {
            join(group, self.joined, address);
            self.joined = address;
            if (address != null) log.info("announced on the network: its address is new", .{}) else log.info("no route to the mDNS group: not announced", .{});
        }
        self.discovery.addressIs(address, now);
    }
    self.discovery.expire(now);
    const to: linux.sockaddr.in = .{ .port = std.mem.nativeToBig(u16, mdns.port), .addr = @bitCast(mdns.group) };
    while (self.discovery.send(now, &self.datagram_out)) |bytes| {
        _ = linux.sendto(group, bytes.ptr, bytes.len, 0, @ptrCast(&to), @sizeOf(linux.sockaddr.in));
    }
    if (self.discovery.changed) {
        self.discovery.changed = false;
        // a paired peer heard of only now: the pairing is published again with its name
        if (self.pairing.paired != null and self.pairing.paired_name_len == 0) {
            var view = self.pairing;
            self.namePaired(&view);
            if (view.paired_name_len != 0) {
                self.pairing = view;
                self.shared.pairing.publish(&view);
            }
        }
        var list: [config.net.peers]net.discovery.Peer = undefined;
        var n: usize = 0;
        for (self.discovery.peers) |p| if (p) |held| {
            list[n] = held;
            list[n].key = self.host.pairs.keyFor(held.uid);
            n += 1;
        };
        _ = self.shared.peers.publish(list[0..n]);
    }
}

/// Whether a connection has a receive or a send in flight.
fn inFlight(self: *const Net) bool {
    for (&self.connections) |*c| if (c.receiving or c.sending) return true;
    return false;
}

/// The paired peer's name, from what discovery heard of it, when it has.
fn namePaired(self: *const Net, view: *net.pairing.Pairing) void {
    const uid = view.paired orelse return;
    const found = self.discovery.peer(uid) orelse return;
    view.paired_name_len = found.name_len;
    @memcpy(view.paired_name[0..found.name_len], found.nameText());
}
