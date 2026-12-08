//! The network thread (`deck-net`): the deck's own 9P server (docs/components/deck/spec/
//! net.md, "The thread"). It waits in its own ring and nowhere else. On that ring: the
//! listening socket's accept, each connection's receive and send, its wake, the mDNS group's
//! receive, the kernel's word that the network changed, and a tick while something is due.
//!
//! Each connection is one of zlktr-core's server links over the deck's tree
//! (`net/tree.zig`), which every connection shares: the link gathers the bytes received
//! into messages, hands each to the machine, and holds each reply until it is sent. A code
//! is shown when the controls thread asks (`net/request.zig`), never because of anything on
//! the network, and what the screen draws of it is published (`Shared.pairing`).
//!
//! Nothing here waits on a drive or on another thread: every answer is the tree's, at once.
//! The thread is not one the program ends for: a deck that cannot serve still plays.
const std = @import("std");
const os = @import("os");
const board = @import("board");
const rt = @import("zlktr_core").rt;
const config = @import("config");
const Thread = @import("../app/Thread.zig");
const net = @import("../net/root.zig");

const linux = std.os.linux;
const log = std.log.scoped(.net);
const tree = net.tree;
const Link = tree.Link;
const msize = config.net.msize;
const mdns = @import("zlktr_core").mdns;
const multicast = net.multicast;
const Discovery = @import("zlktr_core").discovery.Discovery(.{ .peers = config.net.peers, .browse_every_s = config.net.browse_every_s });

const Net = @This();

/// The thread's name, as the kernel shows it.
pub const name = "deck-net";

/// What every other thread reaches of the network thread. Placed once, by the program's
/// start.
pub const Shared = struct {
    /// What the screen draws of pairing: published when it changes.
    pairing: rt.Published(net.pairing.Pairing) = .{},
    /// The devices found on the network, while their announcements live: published when
    /// they change.
    peers: rt.PublishedList(net.Found, config.net.peers) = .{},
    /// The disk thread's counter, when it consumes peers. The program wires it
    /// before Net starts; no request is pushed on the controls-owned disk ring.
    peer_wake: ?i32 = null,
    /// What the thread is asked: the controls thread pushes, then adds to `wake`.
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
const Tag = enum(u64) { accept = 1, wake = 2, tick = 3, mdns = 4, changed = 5 };
const connection_base: u64 = 0x100;
const Op = enum(u1) { receive, send };

fn tagOf(index: usize, op: Op) u64 {
    return connection_base + index * 2 + @backingInt(op);
}

const ring_entries = config.net.ring_entries;

comptime {
    std.debug.assert(std.math.isPowerOfTwo(ring_entries));
    // the accept, the wake, the tick, mDNS's receive, the watch's, and a receive or a send
    // a connection
    std.debug.assert(ring_entries >= std.enums.values(Tag).len + 2 * config.net.connections);
    // what `init` gives discovery is a name and a port it takes
    std.debug.assert(@import("zlktr_core").discovery.nameOk(config.net.name) and config.net.port != 0);
    // a connection waits for a code a person types for as long as the code stands
    std.debug.assert(config.net.prove_within_ms * std.time.ns_per_ms >= @import("zlktr_core").constants.ninep.pairing.code_life_ns);
}

/// A connection being served: its socket, core's link over the tree, and what of the
/// socket is in flight on the ring.
const Served = struct {
    fd: ?i32 = null,
    link: Link = undefined,
    receiving: bool = false,
    sending: bool = false,
    /// The connection is over: closed once nothing of it is in flight.
    closing: bool = false,
    shut: bool = false,
    /// When it was accepted: closed if it has not proved itself by `net.prove_within_ms`.
    accepted_ns: u64 = 0,
};

shared: *Shared,
thread: Thread = .init(.{ .name = name, .cpu = board.cores.program, .class = .default, .stack_bytes = config.net.stack_bytes }),
host: tree.Host,
connections: [config.net.connections]Served = @splat(.{}),
/// The port served, for the log and for a test's far end.
port: u16,
/// The deck announced, and the devices found.
discovery: Discovery,
/// Which interface is the network's: the board's Ethernet, or one a test names.
network: os.net.Which = .{ .drivers = &board.ethernet_drivers },
/// When the interface is next looked at: at the start, at the kernel's word that the
/// network changed, and after a look or a join that failed; null when nothing asks it.
look_at_ns: ?u64 = 0,
/// Where the kernel's word that the network changed is received; it is not read.
changes_in: [512]u8 = undefined,
/// The watch is received from: false once its receive failed other than by losing words,
/// so a broken watch is said once and not asked again at every turn.
watching: bool = true,
/// The devices are to be published again though discovery heard nothing new: a key was
/// kept for one of them.
republish: bool = false,
/// A failed send keeps its datagram until it is tried again or the membership changes.
datagram_pending: usize = 0,
send_after_ns: u64 = 0,
/// A datagram received, and one to send; the receive's header, its one vector, and the
/// room for what the kernel says of where the datagram came from.
datagram_in: [mdns.datagram_most]u8 = undefined,
datagram_message: linux.msghdr = undefined,
datagram_vector: std.posix.iovec = undefined,
datagram_arrival: [os.net.arrival_bytes]u8 align(@alignOf(linux.cmsghdr)) = undefined,
datagram_out: [mdns.datagram_most]u8 = undefined,
/// The pairing as last published: its peer's name is filled in when discovery hears it.
pairing: net.pairing.Pairing = .{},
/// The tick's time, kept while its request is queued.
wait_for: linux.kernel_timespec = .{ .sec = 0, .nsec = 0 },

/// Make the thread's value, in place: `uid` is the deck's (`net/identity.zig`), `program`
/// the build `device` names. Nothing runs until `start`.
pub fn init(self: *Net, shared: *Shared, uid: tree.Uid, program: []const u8) void {
    self.* = .{ .shared = shared, .host = .init(uid, program), .port = config.net.port, .discovery = Discovery.init(.{ .uid = uid, .kind = .deck, .name = config.net.name, .host_prefix = "deck", .port = config.net.port }) catch unreachable }; // config's name and port, checked below
}

/// Make the thread's value again after it ended by itself, to be started again: as
/// `init` makes it, keeping the session keys kept (a desktop that paired comes back with
/// its key) and the interface it was told is the network's. The code shown, if one was,
/// is gone with the thread.
pub fn again(self: *Net) void {
    var pairs = self.host.pairs;
    pairs.cancel(.from(os.sys.monotonicNs()));
    _ = pairs.take();
    const network = self.network;
    self.init(self.shared, self.host.uid, self.host.program);
    self.host.pairs = pairs;
    self.network = network;
}

pub fn start(self: *Net) std.Thread.SpawnError!void {
    try self.thread.start(Net, self, body);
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
    const listener = switch (os.net.listen(self.port, config.net.backlog)) {
        .fd => |fd| fd,
        .failed => |f| {
            log.err("port {d} cannot be had ({t}: {t})", .{ self.port, f.at, f.err });
            return error.NoPort;
        },
    };
    defer os.sys.close(listener);
    const changes = switch (os.net.watch()) {
        .fd => |fd| fd,
        .failed => |f| {
            log.err("the network's changes cannot be watched ({t}: {t})", .{ f.at, f.err });
            return error.NoWatch;
        },
    };
    defer os.sys.close(changes);
    defer for (&self.connections) |*c| if (c.fd) |fd| os.sys.close(fd);
    var group = try multicast.Socket.open();
    defer group.close();
    // Controls cannot ask for the first code until this initial idle view exists.
    // Publish only after startup succeeds, before inPlace lets the callers proceed.
    self.shared.pairing.publish(&self.pairing);
    thread.inPlace();
    log.info("serving 9P on port {d}", .{self.port});

    var armed: struct { accept: bool = false, wake: bool = false, tick: bool = false, mdns: bool = false, changed: bool = false } = .{};
    while (!thread.stopAsked()) {
        const now = os.sys.monotonicNs();
        self.host.pairs.settle(.from(now));
        if (self.host.pairs.take()) |taken| {
            var view: net.pairing.Pairing = .of(taken);
            self.namePaired(&view);
            self.pairing = view;
            self.shared.pairing.publish(&view);
            // a key kept: the devices are published again with it
            if (view.ended == .paired and view.code == null) self.republish = true;
            if (view.ended) |why| if (view.code == null) log.info("the pairing code is gone: {t}", .{why});
        }
        self.discover(&group, now);
        self.unproved(now);

        if (!armed.accept and self.free() != null) {
            _ = try io.accept(@backingInt(Tag.accept), listener, null, null, linux.SOCK.CLOEXEC);
            armed.accept = true;
        }
        if (!armed.wake) {
            _ = try io.poll_add(@backingInt(Tag.wake), self.shared.wake, linux.POLL.IN);
            armed.wake = true;
        }
        // looked at again by the soonest of: a code shown, whose minute is watched; what
        // discovery has to send or let go; the interface, after a look that failed. With
        // none, the thread waits on its sockets alone
        if (!armed.tick) {
            var wait: ?u64 = if (self.look_at_ns) |at| at -| now else null;
            if (self.host.pairs.showing()) wait = @min(wait orelse std.math.maxInt(u64), config.net.tick_ms * std.time.ns_per_ms);
            if (self.discoveryDue()) |at| wait = @min(wait orelse std.math.maxInt(u64), at -| now);
            if (self.proveBy()) |at| wait = @min(wait orelse std.math.maxInt(u64), at -| now);
            if (wait) |w| {
                self.wait_for = .{ .sec = @intCast(w / std.time.ns_per_s), .nsec = @intCast(w % std.time.ns_per_s) };
                _ = try io.timeout(@backingInt(Tag.tick), &self.wait_for, 0, 0);
                armed.tick = true;
            }
        }
        if (!armed.changed and self.watching) {
            _ = try io.recv(@backingInt(Tag.changed), changes, .{ .buffer = &self.changes_in }, 0);
            armed.changed = true;
        }
        if (!armed.mdns) {
            os.net.receiving(&self.datagram_message, &self.datagram_vector, &self.datagram_in, &self.datagram_arrival);
            _ = try io.recvmsg(@backingInt(Tag.mdns), group.fd, &self.datagram_message, 0);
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
                            self.host.pairs.pair(random, .from(os.sys.monotonicNs()));
                            log.info("a pairing code is shown", .{});
                        },
                        .cancel => self.host.pairs.cancel(.from(os.sys.monotonicNs())),
                    };
                },
                .tick => armed.tick = false,
                .mdns => {
                    armed.mdns = false;
                    // heard only from the joined interface, sent to the group or to the
                    // deck: a datagram from anywhere else is not the link's
                    if (group.joined) |joined| if (cqe.res > 0) if (os.net.arrival(&self.datagram_message)) |from| {
                        if (from.index == joined.index and (std.mem.eql(u8, &from.destination, &mdns.group) or std.mem.eql(u8, &from.destination, &joined.address)))
                            self.discovery.heard(self.datagram_in[0..@intCast(cqe.res)], os.sys.monotonicNs());
                    };
                },
                // an interface, an address or a route changed, or the kernel's words were
                // too many to keep (`NOBUFS`), which says the same: the interface is looked
                // at now
                .changed => {
                    armed.changed = false;
                    self.look_at_ns = 0;
                    if (cqe.res < 0 and @as(linux.E, @fromBackingInt(@intCast(-cqe.res))) != .NOBUFS) {
                        log.warn("the network's changes can no longer be heard ({t}): the interface is looked at only after a failure", .{@as(linux.E, @fromBackingInt(@intCast(-cqe.res)))});
                        self.watching = false;
                    }
                },
            }
        }
    }

    // what is in flight on a socket is ended and waited for, so that every socket is let go
    // before the thread ends: a request still queued holds its socket past its close until
    // the ring's teardown, which the kernel finishes later, and a start straight after would
    // find the port held
    // Withdrawal must precede shutting down the datagram socket. It is best effort,
    // bounded to one nonblocking send: stopping never waits for the network.
    if (group.joined != null) {
        if (self.discovery.announcement(&self.datagram_out, true)) |bytes| {
            const err = group.send(bytes);
            if (err != .SUCCESS) log.warn("mDNS goodbye could not be sent ({t})", .{err});
        } else |_| {}
    }
    os.net.shutdown(listener);
    os.net.shutdown(group.fd);
    for (&self.connections) |*c| if (c.fd) |fd| os.net.shutdown(fd);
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
                // the watch holds no port: what it has queued goes with the ring
                .wake, .tick, .changed => {},
            }
        }
    }
    log.info("stopped", .{});
}

/// The connection to take a new client, if one is free.
fn free(self: *Net) ?*Served {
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
    _ = os.net.noDelay(res);
    reset(c);
    c.fd = res;
    c.accepted_ns = os.sys.monotonicNs();
    c.link.init();
}

/// A connection's own fields cleared, its link's buffers left where they are.
fn reset(c: *Served) void {
    c.fd = null;
    c.receiving = false;
    c.sending = false;
    c.closing = false;
    c.shut = false;
}

/// Hand over what a connection waits for: the bytes its link has to send, and a receive
/// into its link's space; or, once it is over, the shutdown that ends what it has in flight.
fn arm(io: *linux.IoUring, c: *Served, index: usize) !void {
    const fd = c.fd orelse return;
    if (c.closing) {
        if ((c.receiving or c.sending) and !c.shut) {
            os.net.shutdown(fd);
            c.shut = true;
        }
        return;
    }
    if (!c.sending) if (c.link.pending()) |bytes| {
        _ = try io.send(tagOf(index, .send), fd, bytes, linux.MSG.NOSIGNAL);
        c.sending = true;
    };
    if (!c.receiving) {
        const space = c.link.space();
        if (space.len != 0) {
            _ = try io.recv(tagOf(index, .receive), fd, .{ .buffer = space }, 0);
            c.receiving = true;
        }
    }
}

fn completed(self: *Net, c: *Served, op: Op, res: i32) void {
    switch (op) {
        .receive => {
            c.receiving = false;
            if (res <= 0) {
                c.closing = true;
            } else {
                c.link.arrived(@intCast(res));
            }
        },
        .send => {
            c.sending = false;
            if (res < 0) {
                c.closing = true;
            } else {
                c.link.sent(@intCast(res));
            }
        },
    }
    if (!c.closing) self.pump(c);
    if (c.closing and !c.receiving and !c.sending) {
        c.link.closed(&self.host);
        os.sys.close(c.fd.?);
        reset(c);
    }
}

/// Every whole message that has arrived is answered, each with the time and random bytes
/// fresh for it.
fn pump(self: *Net, c: *Served) void {
    while (true) {
        self.host.now_ns = os.sys.monotonicNs();
        fill(&self.host.random);
        self.host.connections_free = self.freeCount();
        switch (c.link.step(&self.host)) {
            .answered => {},
            .idle => return,
            // a message that is not 9P ends the connection
            .drop => {
                c.closing = true;
                return;
            },
        }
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

/// When discovery is next turned to: for a datagram, no sooner than a failed send's retry;
/// for a device whose records run out, then.
fn discoveryDue(self: *const Net) ?u64 {
    const next = self.discovery.due() orelse return null;
    if (next.what == .expiry) return if (self.datagram_pending != 0) @min(next.at_ns, self.send_after_ns) else next.at_ns;
    return if (self.datagram_pending != 0) self.send_after_ns else @max(next.at_ns, self.send_after_ns);
}

/// Discovery's turn: the interface looked at when that is due, devices past their time let
/// go, every datagram due sent, the devices published when they changed.
pub fn discover(self: *Net, group: *multicast.Socket, now: u64) void {
    const retry = config.net.retry_ms * std.time.ns_per_ms;
    if (self.look_at_ns) |at| if (now >= at) {
        self.look_at_ns = null;
        const selected: ?multicast.Interface = switch (multicast.current(self.network)) {
            .interface => |interface| interface,
            .none => null,
            .failed => |e| {
                // what is joined is kept: the interface is not known to have changed
                log.warn("the network's interface could not be looked at ({t}): looked at again in {d} ms", .{ e, config.net.retry_ms });
                self.look_at_ns = now + retry;
                return self.turn(group, now);
            },
        };
        const before = group.joined;
        group.select(selected) catch |err| {
            log.warn("the mDNS group could not be joined ({t}, {t}): tried again in {d} ms", .{ err, group.failure, config.net.retry_ms });
            self.look_at_ns = now + retry;
        };
        if (!std.meta.eql(before, group.joined)) {
            // through no address, so the peers and the timers start again even when only
            // the interface's index changed
            self.discovery.addressesAre(.{}, now);
            self.datagram_pending = 0;
            self.send_after_ns = 0;
            if (group.joined) |joined| {
                self.discovery.addressesAre(.{ .v4 = joined.address }, now);
                log.info("the mDNS group is joined: browsing and announcements begin again", .{});
            }
        }
    };
    self.turn(group, now);
}

/// What discovery does every turn, whatever the interface: devices past their time let go,
/// every datagram due sent, the devices published when they changed.
fn turn(self: *Net, group: *multicast.Socket, now: u64) void {
    self.discovery.expire(now);
    if (group.joined != null and now >= self.send_after_ns) while (true) {
        if (self.datagram_pending == 0) {
            const bytes = self.discovery.send(now, &self.datagram_out) orelse break;
            self.datagram_pending = bytes.len;
        }
        const err = group.send(self.datagram_out[0..self.datagram_pending]);
        if (err != .SUCCESS) {
            self.send_after_ns = now + config.net.retry_ms * std.time.ns_per_ms;
            log.warn("an mDNS datagram could not be sent ({t}): kept, and tried again in {d} ms", .{ err, config.net.retry_ms });
            break;
        }
        self.datagram_pending = 0;
        self.send_after_ns = 0;
    };
    const heard = self.discovery.changed();
    if (heard or self.republish) {
        self.republish = false;
        // a paired peer heard of only now: the pairing is published again with its name
        if (self.pairing.paired != null and self.pairing.paired_name_len == 0) {
            var view = self.pairing;
            self.namePaired(&view);
            if (view.paired_name_len != 0) {
                self.pairing = view;
                self.shared.pairing.publish(&view);
            }
        }
        var list: [config.net.peers]net.Found = undefined;
        var n: usize = 0;
        for (self.discovery.table()) |p| if (p) |held| {
            list[n] = .{ .peer = held, .key = self.host.pairs.keyFor(held.uid) };
            n += 1;
        };
        if (self.shared.peers.publish(list[0..n])) {
            if (self.shared.peer_wake) |wake| os.sys.signal(wake);
        }
    }
}

/// Every connection that has not proved itself by its time is ended: it holds a place no
/// client that can prove itself may have.
pub fn unproved(self: *Net, now: u64) void {
    for (&self.connections) |*c| {
        if (c.fd == null or c.closing or c.link.sealed != null) continue;
        if (now < c.accepted_ns + config.net.prove_within_ms * std.time.ns_per_ms) continue;
        log.warn("a connection did not prove itself within {d} ms: closed", .{config.net.prove_within_ms});
        c.closing = true;
        // with nothing of it in flight no completion will close it: closed now
        if (!c.receiving and !c.sending) {
            c.link.closed(&self.host);
            os.sys.close(c.fd.?);
            reset(c);
        }
    }
}

/// When the next connection not yet proved runs out of time, if one is open.
fn proveBy(self: *const Net) ?u64 {
    var soonest: ?u64 = null;
    for (&self.connections) |*c| {
        if (c.fd == null or c.closing or c.link.sealed != null) continue;
        const by = c.accepted_ns + config.net.prove_within_ms * std.time.ns_per_ms;
        soonest = @min(soonest orelse by, by);
    }
    return soonest;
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
