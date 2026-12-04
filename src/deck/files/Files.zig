//! The files a thread has in hand, and the ops in flight on them: where an `Op` becomes a
//! request on the thread's ring and a completion becomes a `Done`. The one place the
//! program asks a volume for anything. It never waits: `submit` queues a request and
//! returns, and the thread hands a completion it took from its ring to `completed`, which
//! says whose result it is.
//!
//! A drive's ops are the kernel's own ring requests, made under the drive's root
//! directory, which whoever mounted the drive opens and gives here (`attach`). An op is as
//! many of the kernel's requests as it takes, and one result: an open is the open, the
//! file's facts, and a close again when the file is not what was asked for; a read or a
//! write that came back short is asked on. Another device's files arrive as a second case
//! beside the drive's, with the 9P session that reaches them.
//!
//! Its ring is its thread's: every call here is made on that thread.
const std = @import("std");
const os = @import("os");
const core = @import("zlktr_core");
const op = @import("zlktr_core").files.op;
const flights = @import("zlktr_core").files.flights;
const dir = @import("dir.zig");

const ninep_link = core.ninep.link;
const client = core.ninep.client;
const opening = core.ninep.opening;
const Uid = core.ids.Uid;

const linux = std.os.linux;

pub const Shape = struct {
    /// Ops in flight at once, of every volume.
    flights: u16,
    volumes: u8,
    /// Files held open at once.
    open: u16,
    /// Another device's session: its files and requests at once, and its message size.
    peer: PeerShape,
};

pub const PeerShape = struct {
    files: u16,
    requests: u16,
    msize: u32,
    /// How long the flush of a request given up for its deadline may take: past it, the
    /// session has stopped answering and ends (core's client, `late`).
    flush_within_ns: u64,
};

/// The top byte of a ring request's word that says it is one of these: the rest of the
/// ring's requests are the thread's own and carry another.
pub const mark: u64 = 0xF1 << 56;
const mark_mask: u64 = 0xFF << 56;

/// Which of an op's requests a completion is of.
const Part = enum(u8) {
    /// The op's own request.
    op = 0,
    /// The request that gives it up: its completion says nothing of the op.
    give_up = 1,
    /// A peer's socket: bytes sent, and bytes received. The word carries the volume.
    send = 2,
    receive = 3,
};

fn word(id: flights.Id, part: Part) u64 {
    return mark | @as(u64, @backingInt(part)) << 32 | @as(u32, @bitCast(id));
}

/// The kernel's error as a fault. An error not named here is the volume failing.
pub fn fault(e: linux.E) op.Fault {
    return switch (e) {
        .NOENT => .not_found,
        .ISDIR, .NOTDIR => .not_a_file,
        .NOSPC, .DQUOT => .no_space,
        .ROFS => .read_only,
        // a path that would leave the root or follows a link; a name the volume cannot hold
        .XDEV, .LOOP, .NAMETOOLONG, .ACCES, .PERM, .INVAL => .refused,
        .CANCELED => .late,
        // the device under the file system is not there
        .NODEV, .NXIO, .NOMEDIUM => .gone,
        else => .failing,
    };
}

pub fn Files(comptime Who: type, comptime shape: Shape) type {
    return struct {
        const Self = @This();
        const Table = flights.Flights(Who, .{ .flights = shape.flights, .volumes = shape.volumes });
        pub const Flight = Table.Flight;

        /// A volume as an op meets it.
        const Root = union(enum) {
            /// Not there: an op on it is refused as `gone`.
            absent,
            /// A drive: its root directory, held open by whoever mounted it.
            drive: i32,
            /// Another device: its session, over a socket.
            peer: *Link,
        };

        /// An entry of the files' table.
        const Held = union(enum) {
            free,
            /// Its open is in flight: `fd` once the kernel has given one; none on a peer.
            opening: struct { volume: op.Volume, fd: ?i32 },
            open: struct { volume: op.Volume, fd: i32, directory: bool },
            /// Its close is in flight: no more is asked of it.
            closing: struct { volume: op.Volume, fd: i32 },
            /// A peer's file, as its session names it; a directory's next list is from `next`.
            remote: struct { volume: op.Volume, file: client.File, directory: bool, next: u64 = 0 },
        };

        /// A peer's session: core's link (its opening, then its client machine, over a
        /// socket's bytes), with what of its socket is in flight. The caller's, placed once and
        /// not moved while its volume is attached.
        pub const Session = ninep_link.Client(.{ .files = shape.peer.files, .requests = shape.peer.requests }, shape.peer.msize);
        pub const Link = struct {
            session: Session = .{},
            fd: i32 = -1,
            volume: op.Volume = .of(0),
            sending: bool = false,
            receiving: bool = false,
            /// The session is open: ops may be asked of it.
            opened: bool = false,
        };
        const requests_most = shape.peer.requests;

        /// What the thread is told of a peer, beside each op's result.
        pub const Told = union(enum) {
            /// The session is open, its files may be asked for.
            opened: struct { volume: op.Volume, server: Uid },
            /// The session ended, and the volume with it: every op on it has failed `gone`,
            /// and its socket is the caller's to close once nothing of it is in flight
            /// (`quiet`).
            ended: struct { volume: op.Volume, why: ninep_link.Ended },
        };

        /// What the thread takes after a completion (`take`): an op's result or a peer's news.
        pub const Taken = union(enum) {
            done: struct { who: Who, done: op.Done },
            told: Told,
        };

        io: *linux.IoUring,
        /// A peer request's op, by its token's slot; and what waits to be taken.
        tokens: [requests_most]?struct { id: flights.Id, generation: u16 } = @splat(null),
        /// Requests given up for their deadlines, whose flush is awaited: asked late once more
        /// past `deadline_ns`, which ends the session if the flush has not been answered.
        flushing: [requests_most]?struct { token: client.Token, deadline_ns: u64 } = @splat(null),
        waiting: [shape.flights + 4]Taken = undefined,
        waiting_from: usize = 0,
        waiting_count: usize = 0,
        flying: Table = .{},
        root: [shape.volumes]Root = @splat(.absent),
        /// Each peer's link while its socket may have something in flight, past its detach.
        links: [shape.volumes]?*Link = @splat(null),
        file: [shape.open]struct { generation: u16 = 0, held: Held = .free } = @splat(.{}),
        /// Where the kernel puts a file's facts, an op in flight each; and which entry of
        /// the files' table an open in flight is to fill.
        facts: [shape.flights]linux.Statx = undefined,
        filling: [shape.flights]u16 = undefined,
        /// Ops given up for being late, and those given up because their volume left.
        late: u32 = 0,
        left: u32 = 0,

        pub fn init(io: *linux.IoUring) Self {
            return .{ .io = io };
        }

        /// A drive is there: `root_fd` is its root directory, the caller's to close after
        /// `detach`; `most` is how many ops it may have in flight.
        pub fn attach(self: *Self, volume: op.Volume, root_fd: i32, most: u16) void {
            std.debug.assert(self.root[volume.index()] == .absent);
            self.root[volume.index()] = .{ .drive = root_fd };
            self.flying.limit[volume.index()] = most;
        }

        /// A volume has left, or is to: every op on it in flight is given up, and from now
        /// an op on it is refused as `gone`, a close apart: its files are still the
        /// caller's to close. The root that was attached, to close once they are.
        pub fn detach(self: *Self, volume: op.Volume) !?i32 {
            const was = self.root[volume.index()];
            if (was == .peer) {
                // a peer let go: its session ended here, said as any end is
                was.peer.session.closed();
                self.drain(was.peer);
                return was.peer.fd;
            }
            self.root[volume.index()] = .absent;
            while (self.flying.leaving(volume)) |id| {
                self.left += 1;
                try self.giveUp(id);
            }
            return switch (was) {
                .absent => null,
                .drive => |fd| fd,
                .peer => unreachable,
            };
        }

        // ---- a peer

        /// Another device is reached: `fd` is a connected socket, the caller's to close after
        /// the session ends; `link` holds the session and is the caller's, placed for as long
        /// as the volume is attached. The opening begins: `ours` is this device, `proof` what
        /// shows the far one it may attach, `random` 32 fresh bytes, `asked` the message size.
        /// The volume takes ops once `opened` is told.
        pub fn attachPeer(self: *Self, volume: op.Volume, link: *Link, fd: i32, ours: Uid, proof: opening.Proof, random: [32]u8, asked: u32) void {
            std.debug.assert(self.root[volume.index()] == .absent);
            link.* = .{ .fd = fd, .volume = volume };
            link.session.begin(ours, "", proof, random, asked);
            self.root[volume.index()] = .{ .peer = link };
            self.links[volume.index()] = link;
            self.flying.limit[volume.index()] = requests_most;
        }

        /// Each peer's socket handed what it waits for: the bytes its session has to send,
        /// and a receive. Called by the thread every turn.
        pub fn pump(self: *Self) !void {
            for (&self.links, 0..) |maybe, v| {
                const link = maybe orelse continue;
                const attached = self.root[v] == .peer;
                if (attached and !link.sending) {
                    if (link.session.pending()) |bytes| {
                        try self.queue();
                        _ = try self.io.send(linkWord(link.volume, .send), link.fd, bytes, linux.MSG.NOSIGNAL);
                        link.sending = true;
                    }
                }
                if (attached and !link.receiving) {
                    const space = link.session.space();
                    if (space.len > 0) {
                        try self.queue();
                        _ = try self.io.recv(linkWord(link.volume, .receive), link.fd, .{ .buffer = space }, 0);
                        link.receiving = true;
                    }
                }
                // let go: once nothing of its socket is in flight, the files forget it
                if (!attached and !link.sending and !link.receiving) self.links[v] = null;
            }
        }

        /// What waits to be taken after the completions handed over: a peer's results and
        /// news. The thread takes until null.
        pub fn take(self: *Self) ?Taken {
            if (self.waiting_count == 0) return null;
            const t = self.waiting[self.waiting_from];
            self.waiting_from = (self.waiting_from + 1) % self.waiting.len;
            self.waiting_count -= 1;
            return t;
        }

        fn put(self: *Self, t: Taken) void {
            // room for every op in flight and a peer's news: nothing is ever dropped
            std.debug.assert(self.waiting_count < self.waiting.len);
            self.waiting[(self.waiting_from + self.waiting_count) % self.waiting.len] = t;
            self.waiting_count += 1;
        }

        fn linkWord(volume: op.Volume, part: Part) u64 {
            return mark | @as(u64, @backingInt(part)) << 32 | volume.index();
        }

        /// A completion of a peer's socket.
        fn linkCompleted(self: *Self, cqe: linux.io_uring_cqe, part: Part) void {
            const v: usize = @intCast(cqe.user_data & 0xFF);
            const link = self.links[v] orelse return;
            switch (part) {
                .send => {
                    link.sending = false;
                    if (cqe.res < 0) link.session.closed() else link.session.sent(@intCast(cqe.res));
                },
                .receive => {
                    link.receiving = false;
                    if (cqe.res <= 0) link.session.closed() else link.session.arrived(@intCast(cqe.res));
                },
                .op, .give_up => unreachable,
            }
            if (self.root[v] == .peer) self.drain(link);
        }

        /// Everything a peer's session has to say, turned into results and news.
        fn drain(self: *Self, link: *Link) void {
            while (true) switch (link.session.next()) {
                .none => return,
                .opened => |session| {
                    link.opened = true;
                    self.put(.{ .told = .{ .opened = .{ .volume = link.volume, .server = session.server } } });
                },
                .done => |d| self.peerDone(d.token, d.done),
                .ended => |reason| {
                    self.peerEnded(link, reason);
                    return;
                },
            };
        }

        /// The session ended: every op of its volume fails `gone`, and the volume is absent.
        fn peerEnded(self: *Self, link: *Link, reason: ninep_link.Ended) void {
            const volume = link.volume;
            self.root[volume.index()] = .absent;
            while (self.flying.leaving(volume)) |id| {
                self.left += 1;
                const flight = self.flying.get(id).?;
                const who = flight.who;
                if (flight.op == .open) self.release(self.filling[id.slot]);
                if (flight.op == .close) self.release(flight.op.close.slot);
                _ = self.flying.end(id);
                self.put(.{ .done = .{ .who = who, .done = .{ .failed = .gone } } });
            }
            self.tokens = @splat(null);
            // its flushes are of this session: one left to come due would be asked late of
            // the next session, whose tokens begin again, and end it
            self.flushing = @splat(null);
            // what it has in flight on its socket ends at once
            if (link.sending or link.receiving) os.net.shutdown(link.fd);
            self.put(.{ .told = .{ .ended = .{ .volume = volume, .why = reason } } });
        }

        /// A request's result: its op's.
        fn peerDone(self: *Self, token: client.Token, done: client.Done) void {
            const held = self.tokens[token.slot] orelse return;
            if (held.generation != token.generation) return;
            self.tokens[token.slot] = null;
            const flight = self.flying.get(held.id) orelse return;
            const result: op.Done = switch (flight.op) {
                .open => |o| opened: {
                    const slot: usize = self.filling[held.id.slot];
                    switch (done) {
                        .opened => |file| {
                            const as_asked = if (o.access == .directory) file.directory else !file.directory;
                            self.file[slot].held = .{ .remote = .{ .volume = flight.volume, .file = file.file, .directory = file.directory } };
                            if (!as_asked) {
                                // not what was asked: the session lets it go, nobody waits for it
                                _ = self.root[flight.volume.index()].peer.session.submit(.{ .close = file.file });
                                self.release(slot);
                                break :opened .{ .failed = .not_a_file };
                            }
                            break :opened .{ .opened = .{ .file = .{ .slot = @intCast(slot), .generation = self.file[slot].generation }, .bytes = file.bytes, .version = file.version } };
                        },
                        else => {
                            self.release(slot);
                            break :opened .{ .failed = refusal(done) };
                        },
                    }
                },
                .read => switch (done) {
                    .read => |n| .{ .read = n },
                    else => .{ .failed = refusal(done) },
                },
                .list => |l| switch (done) {
                    .read => |n| listed: {
                        // the next list goes on from where this one ended
                        self.file[l.file.slot].held.remote.next += n;
                        break :listed .{ .listed = n };
                    },
                    else => .{ .failed = refusal(done) },
                },
                .close => |f| closed: {
                    self.release(f.slot);
                    break :closed if (done == .ok) .ok else .{ .failed = refusal(done) };
                },
                // every byte, or it was not written: a count short of what was asked is a
                // far end that did not take the whole of it
                .write => |w| switch (done) {
                    .wrote => |n| if (n == w.bytes.len) .wrote else .{ .failed = .failing },
                    else => .{ .failed = refusal(done) },
                },
                .sync, .rename, .remove => unreachable, // never asked of a peer
            };
            const who = flight.who;
            _ = self.flying.end(held.id);
            self.put(.{ .done = .{ .who = who, .done = result } });
        }

        /// A peer's answer that is not the result asked for, as a fault.
        fn refusal(done: client.Done) op.Fault {
            return switch (done) {
                .refused => |said| if (said) |r| switch (r) {
                    .no_such_file => .not_found,
                    .not_a_directory => .not_a_file,
                    .read_only => .read_only,
                    // not now: failing, which a play's ask tries again after its wait
                    .busy => .failing,
                    else => .refused,
                } else .refused,
                else => .failing,
            };
        }

        /// A peer's op past its deadline: it fails `late`, its request is flushed and the
        /// session goes on; the flush is given its own deadline (`flushesOverdue`). False for
        /// an op that is not a peer's.
        fn lateOnPeer(self: *Self, id: flights.Id, now_ns: u64) bool {
            const flight = self.flying.get(id) orelse return false;
            const link = switch (self.root[flight.volume.index()]) {
                .peer => |l| l,
                else => return false,
            };
            const token: client.Token = for (self.tokens, 0..) |t, slot| {
                if (t) |held| if (held.id.slot == id.slot and held.id.generation == id.generation) break .{ .slot = @intCast(slot), .generation = held.generation };
            } else {
                // an op the session never took has no request to flush: the session ends
                link.session.closed();
                self.drain(link);
                return true;
            };
            // core's rule: the request is flushed and the session goes on; the op fails `late`,
            // and whoever asked may ask again
            link.session.late(token);
            self.tokens[token.slot] = null;
            const who = flight.who;
            switch (flight.op) {
                .open => self.release(self.filling[id.slot]),
                .close => |f| self.release(f.slot),
                else => {},
            }
            _ = self.flying.end(id);
            self.put(.{ .done = .{ .who = who, .done = .{ .failed = .late } } });
            for (&self.flushing) |*entry| if (entry.* == null) {
                entry.* = .{ .token = token, .deadline_ns = now_ns + shape.peer.flush_within_ns };
                break;
            };
            self.drain(link);
            return true;
        }

        /// Flushes past their deadline: each request asked late once more, which ends the
        /// session when its flush has not been answered, and does nothing when it has.
        fn flushesOverdue(self: *Self, now_ns: u64) void {
            for (&self.flushing) |*entry| if (entry.*) |held| if (now_ns >= held.deadline_ns) {
                entry.* = null;
                for (self.links) |maybe| if (maybe) |link| if (self.root[link.volume.index()] == .peer) {
                    link.session.late(held.token);
                    self.drain(link);
                };
            };
        }

        /// A file opened on a peer, as its session names it, or null.
        fn remoteOf(self: *const Self, f: op.File) ?struct { volume: op.Volume, file: client.File, directory: bool, next: u64 } {
            if (f.slot >= shape.open) return null;
            const entry = &self.file[f.slot];
            if (entry.generation != f.generation) return null;
            return switch (entry.held) {
                .remote => |held| .{ .volume = held.volume, .file = held.file, .directory = held.directory, .next = held.next },
                else => null,
            };
        }

        /// An op asked of a peer, or null when the op is not of one.
        fn submitPeer(self: *Self, asked: op.Op, who: Who, deadline_ns: u64) ?Submit {
            const volume: op.Volume, const request: ?client.Request = switch (asked) {
                .open => |o| open: {
                    if (self.root[o.volume.index()] != .peer) return null;
                    if (!op.wellFormed(o.path)) return .{ .refused = .refused };
                    break :open .{
                        o.volume,
                        switch (o.access) {
                            .read, .directory => .{ .open = .{ .path = o.path, .access = .read } },
                            // a file of the peer's that is there, its `ctl`: nothing is made or
                            // emptied on another device
                            .write => .{ .open = .{ .path = o.path, .access = .write } },
                            .write_new, .device => null,
                        },
                    };
                },
                .read => |r| read: {
                    const held = self.remoteOf(r.file) orelse return null;
                    if (held.directory) return .{ .refused = .not_a_file };
                    if (r.into.len == 0 or r.into.len > std.math.maxInt(u32)) return .{ .refused = .refused };
                    break :read .{ held.volume, .{ .read = .{ .file = held.file, .offset = r.offset, .into = r.into } } };
                },
                .list => |l| list: {
                    const held = self.remoteOf(l.file) orelse return null;
                    if (!held.directory) return .{ .refused = .not_a_file };
                    if (l.into.len < op.list_least or l.into.len > std.math.maxInt(u32)) return .{ .refused = .refused };
                    // a directory's read is its entries, whole, from where the last ended
                    break :list .{ held.volume, .{ .read = .{ .file = held.file, .offset = held.next, .into = l.into } } };
                },
                .close => |f| close: {
                    const held = self.remoteOf(f) orelse return null;
                    // the session that held it ended: there is nothing to tell it
                    if (self.root[held.volume.index()] != .peer) {
                        self.release(f.slot);
                        return .{ .refused = .gone };
                    }
                    break :close .{ held.volume, .{ .close = held.file } };
                },
                .write => |w| write: {
                    const held = self.remoteOf(w.file) orelse return null;
                    if (held.directory) return .{ .refused = .not_a_file };
                    if (w.bytes.len == 0 or w.bytes.len > std.math.maxInt(u32)) return .{ .refused = .refused };
                    break :write .{ held.volume, .{ .write = .{ .file = held.file, .offset = w.offset, .bytes = w.bytes } } };
                },
                .sync => |f| sync: {
                    const held = self.remoteOf(f) orelse return null;
                    break :sync .{ held.volume, null };
                },
                .rename => |r| .{ r.volume, if (self.root[r.volume.index()] == .peer) null else return null },
                .remove => |r| .{ r.volume, if (self.root[r.volume.index()] == .peer) null else return null },
            };
            // what a peer is never asked: a file made, synced, renamed or removed
            const req = request orelse return .{ .refused = .read_only };
            const link = switch (self.root[volume.index()]) {
                .peer => |l| l,
                else => return .{ .refused = .gone },
            };
            if (!link.opened) return .full;
            var slot: usize = undefined;
            if (asked == .open) {
                slot = for (&self.file, 0..) |*f, i| {
                    if (f.held == .free) break i;
                } else return .full;
            }
            const id = switch (self.flying.begin(.{ .who = who, .op = asked, .volume = volume, .deadline_ns = deadline_ns })) {
                .flying => |id| id,
                .full => return .full,
            };
            switch (link.session.submit(req)) {
                .token => |t| {
                    self.tokens[t.slot] = .{ .id = id, .generation = t.generation };
                    if (asked == .open) {
                        self.file[slot].held = .{ .opening = .{ .volume = volume, .fd = null } };
                        self.filling[id.slot] = @intCast(slot);
                    }
                    if (asked == .close) self.file[asked.close.slot].held = .{ .closing = .{ .volume = volume, .fd = -1 } };
                    return .flying;
                },
                .full => {
                    _ = self.flying.end(id);
                    return .full;
                },
                .refused => {
                    _ = self.flying.end(id);
                    return .{ .refused = .refused };
                },
                .ended => {
                    _ = self.flying.end(id);
                    return .{ .refused = .gone };
                },
            }
        }

        pub const Submit = union(enum) {
            /// In flight: its result comes through `completed`.
            flying,
            /// No room: the table of ops, the volume's count, or the files' table. Nothing
            /// is kept: ask again.
            full,
            /// Not asked of the volume at all: its result, now.
            refused: op.Fault,
        };

        /// Hand an op over. `deadline_ns` is the monotonic clock's time past which it is
        /// given up (`overdue`).
        pub fn submit(self: *Self, asked: op.Op, who: Who, deadline_ns: u64) !Submit {
            if (self.submitPeer(asked, who, deadline_ns)) |s| return s;
            // which volume, which descriptor, and whether it may be asked at all
            var volume: op.Volume = undefined;
            var fd: i32 = undefined;
            switch (asked) {
                .open => |o| {
                    if (!op.wellFormed(o.path)) return .{ .refused = .refused };
                    // a drive's file is not written where it lies: nothing asks it, and
                    // what may is the packs' to bring with their own rules
                    if (o.access == .write) return .{ .refused = .refused };
                    volume = o.volume;
                },
                .rename => |r| {
                    if (!named(r.from) or !named(r.to)) return .{ .refused = .refused };
                    volume = r.volume;
                },
                .remove => |r| {
                    if (!named(r.path)) return .{ .refused = .refused };
                    volume = r.volume;
                },
                .read => |r| {
                    const held = self.opened(r.file) orelse return .{ .refused = .gone };
                    if (r.into.len == 0 or r.into.len > std.math.maxInt(u32)) return .{ .refused = .refused };
                    volume, fd = .{ held.volume, held.fd };
                },
                .list => |l| {
                    const held = self.opened(l.file) orelse return .{ .refused = .gone };
                    if (!held.directory) return .{ .refused = .not_a_file };
                    if (l.into.len < op.list_least or l.into.len > std.math.maxInt(u32)) return .{ .refused = .refused };
                    volume, fd = .{ held.volume, held.fd };
                },
                .write => |w| {
                    const held = self.opened(w.file) orelse return .{ .refused = .gone };
                    if (w.bytes.len == 0 or w.bytes.len > std.math.maxInt(u32)) return .{ .refused = .refused };
                    volume, fd = .{ held.volume, held.fd };
                },
                .sync => |f| {
                    const held = self.opened(f) orelse return .{ .refused = .gone };
                    volume, fd = .{ held.volume, held.fd };
                },
                .close => |f| {
                    const held = self.opened(f) orelse return .{ .refused = .gone };
                    // the helper is listing it: closed once that has answered
                    if (self.listing(f)) return .full;
                    volume, fd = .{ held.volume, held.fd };
                },
            }
            const under: i32 = switch (self.root[volume.index()]) {
                .drive => |root_fd| root_fd,
                .peer => unreachable, // a peer's ops are asked above
                // a file of a volume that left is still closed: its descriptor is ours
                .absent => if (asked == .close) -1 else return .{ .refused = .gone },
            };

            // a place for the file an open will hold, before anything is in flight
            var slot: usize = undefined;
            if (asked == .open) {
                slot = for (&self.file, 0..) |*f, i| {
                    if (f.held == .free) break i;
                } else return .full;
            }
            const id = switch (self.flying.begin(.{ .who = who, .op = asked, .volume = volume, .deadline_ns = deadline_ns })) {
                .flying => |id| id,
                .full => return .full,
            };
            errdefer _ = self.flying.end(id);
            const tag = word(id, .op);
            switch (asked) {
                .open => |o| {
                    // the root itself is the directory it is opened under
                    const path: [*:0]const u8 = if (o.path.len == 0) "." else o.path.ptr;
                    try self.queue();
                    try os.uring.openBeneath(self.io, tag, under, path, how(o.access));
                    self.file[slot].held = .{ .opening = .{ .volume = volume, .fd = null } };
                    self.filling[id.slot] = @intCast(slot);
                },
                .read => |r| {
                    try self.queue();
                    _ = try self.io.read(tag, fd, .{ .buffer = r.into }, r.offset);
                },
                // the kernel gives a ring no request for a directory's entries: the thread
                // hands it to its helper (`listOwed`), and says what came of it (`listed`)
                .list => {},
                .write => |w| {
                    try self.queue();
                    _ = try self.io.write(tag, fd, w.bytes, w.offset);
                },
                .sync => {
                    try self.queue();
                    _ = try self.io.fsync(tag, fd, 0);
                },
                .close => |f| {
                    try self.queue();
                    _ = try self.io.close(tag, fd);
                    self.file[f.slot].held = .{ .closing = .{ .volume = volume, .fd = fd } };
                },
                .rename => |r| {
                    try self.queue();
                    _ = try self.io.renameat(tag, under, r.from.ptr, under, r.to.ptr, 0);
                },
                .remove => |r| {
                    try self.queue();
                    _ = try self.io.unlinkat(tag, under, r.path.ptr, 0);
                },
            }
            return .flying;
        }

        pub const Completed = union(enum) {
            /// Not of a file's op: the thread's own.
            other,
            /// Of a file's op, with nothing to say: the op goes on, or it was the
            /// completion of a giving up.
            nothing,
            done: struct { who: Who, done: op.Done },
        };

        /// A completion the thread took from the ring.
        pub fn completed(self: *Self, cqe: linux.io_uring_cqe) !Completed {
            if (cqe.user_data & mark_mask != mark) return .other;
            const part: Part = @fromBackingInt(@as(u8, @truncate(cqe.user_data >> 32)));
            if (part == .send or part == .receive) {
                self.linkCompleted(cqe, part);
                return .nothing;
            }
            if (@as(u8, @truncate(cqe.user_data >> 32)) != @backingInt(Part.op)) return .nothing;
            const id: flights.Id = @bitCast(@as(u32, @truncate(cqe.user_data)));
            const flight = self.flying.get(id) orelse return .nothing;
            const done = (try self.next(id, flight, cqe)) orelse return .nothing;
            const who = flight.who;
            _ = self.flying.end(id);
            return .{ .done = .{ .who = who, .done = done } };
        }

        /// Give up every op past its deadline. Its result still comes, as `late` unless
        /// the kernel had finished it.
        pub fn overdue(self: *Self, now_ns: u64) !void {
            while (self.flying.overdue(now_ns)) |id| {
                self.late += 1;
                if (self.lateOnPeer(id, now_ns)) continue;
                try self.giveUp(id);
            }
            self.flushesOverdue(now_ns);
        }

        /// Whoever asked wants its op no more: every op of `who` in flight is given up now,
        /// as one past its deadline is. Its result still comes, `late` unless it had
        /// finished: at once for a peer's, whose request is flushed, and when the kernel or
        /// the helper lets go of it for a drive's. So what an op borrows is free as soon as
        /// may be, and not at a deadline set for a drive that stalls.
        pub fn abandon(self: *Self, who: Who, now_ns: u64) !void {
            for (&self.flying.slot, 0..) |*s, i| {
                const flight = if (s.flight) |*f| f else continue;
                if (flight.given_up or !std.meta.eql(flight.who, who)) continue;
                flight.given_up = true;
                const id: flights.Id = .{ .slot = @intCast(i), .generation = s.generation };
                if (self.lateOnPeer(id, now_ns)) continue;
                try self.giveUp(id);
            }
        }

        /// Whether nothing of a volume is in hand: no op of it in flight, no file of it open.
        /// A volume that is leaving may be let go of when this is so.
        pub fn quiet(self: *const Self, volume: op.Volume) bool {
            if (self.flying.in_volume[volume.index()] != 0) return false;
            if (self.links[volume.index()]) |link| if (link.sending or link.receiving) return false;
            for (&self.file) |*entry| {
                const of: op.Volume = switch (entry.held) {
                    .free => continue,
                    .opening => |held| held.volume,
                    .open => |held| held.volume,
                    .remote => |held| held.volume,
                    .closing => |held| held.volume,
                };
                if (of == volume) return false;
            }
            return true;
        }

        /// The soonest deadline among what is in flight, for the thread's wait.
        pub fn soonest(self: *const Self) ?u64 {
            var soon = self.flying.soonest();
            for (self.flushing) |entry| if (entry) |held| {
                soon = if (soon) |s| @min(s, held.deadline_ns) else held.deadline_ns;
            };
            return soon;
        }

        // ---- a drive's directory listed, by the thread's helper

        /// A list of a drive's directory to hand to the helper, which makes the call that
        /// waits on the drive (`dir.list`).
        pub const Owed = struct { id: flights.Id, fd: i32, into: []u8 };

        /// The next list of a drive not yet handed to the helper, taken as handed. The
        /// thread asks until null, and says `listUnasked` for one the helper had no room for.
        pub fn listOwed(self: *Self) ?Owed {
            for (&self.flying.slot, 0..) |*s, i| {
                const flight = if (s.flight) |*f| f else continue;
                if (flight.op != .list or flight.step != 0 or flight.given_up) continue;
                if (self.root[flight.volume.index()] != .drive) continue;
                const held = self.opened(flight.op.list.file) orelse continue;
                flight.step = 1;
                return .{ .id = .{ .slot = @intCast(i), .generation = s.generation }, .fd = held.fd, .into = flight.op.list.into };
            }
            return null;
        }

        /// The helper had no room: the list is owed again.
        pub fn listUnasked(self: *Self, id: flights.Id) void {
            if (self.flying.get(id)) |flight| flight.step = 0;
        }

        /// The helper's answer to a list: its op's result waits to be taken (`take`).
        pub fn listed(self: *Self, id: flights.Id, result: dir.Listed) void {
            const flight = self.flying.get(id) orelse return;
            const done: op.Done = if (flight.given_up) .{ .failed = self.why(flight, .CANCELED) } else switch (result) {
                .listed => |n| .{ .listed = n },
                .failed => |e| .{ .failed = self.why(flight, e) },
            };
            const who = flight.who;
            _ = self.flying.end(id);
            self.put(.{ .done = .{ .who = who, .done = done } });
        }

        /// Whether a list of this file is in flight.
        fn listing(self: *const Self, f: op.File) bool {
            for (&self.flying.slot) |*s| {
                const flight = if (s.flight) |*fl| fl else continue;
                if (flight.op == .list and flight.op.list.file.slot == f.slot and flight.op.list.file.generation == f.generation) return true;
            }
            return false;
        }

        // ---- an op's steps

        /// What a completion means for its op: the op's result, or null when another of
        /// the kernel's requests has been queued for it.
        fn next(self: *Self, id: flights.Id, flight: *Flight, cqe: linux.io_uring_cqe) !?op.Done {
            const failed = cqe.res < 0;
            switch (flight.op) {
                .open => |o| {
                    const slot: usize = self.filling[id.slot];
                    const held = &self.file[slot].held;
                    switch (flight.step) {
                        // the open
                        0 => {
                            if (failed) {
                                held.* = .free;
                                return .{ .failed = self.why(flight, cqe.err()) };
                            }
                            held.opening.fd = cqe.res;
                            // given up while the kernel was opening it: let it go again
                            if (flight.given_up) return try self.undo(id, flight, cqe.res, self.why(flight, .CANCELED));
                            try self.queue();
                            _ = try self.io.statx(word(id, .op), cqe.res, "", at_empty_path, .{ .TYPE = true, .SIZE = true, .MTIME = true }, &self.facts[id.slot]);
                            flight.step = 1;
                            return null;
                        },
                        // the file's facts
                        1 => {
                            const fd = held.opening.fd.?;
                            if (failed) return try self.undo(id, flight, fd, self.why(flight, cqe.err()));
                            const facts = &self.facts[id.slot];
                            const is_directory = facts.mode & linux.S.IFMT == linux.S.IFDIR;
                            const is_file = facts.mode & linux.S.IFMT == linux.S.IFREG;
                            const is_device = facts.mode & linux.S.IFMT == linux.S.IFBLK;
                            const as_asked = switch (o.access) {
                                .read, .write_new => is_file,
                                .write => unreachable, // refused of a drive at its submit
                                .directory => is_directory,
                                .device => is_device,
                            };
                            if (!as_asked) return try self.undo(id, flight, fd, .not_a_file);
                            held.* = .{ .open = .{ .volume = flight.volume, .fd = fd, .directory = is_directory } };
                            const changed: u64 = @as(u64, @bitCast(facts.mtime.sec)) *% std.time.ns_per_s +% facts.mtime.nsec;
                            return .{ .opened = .{
                                .file = .{ .slot = @intCast(slot), .generation = self.file[slot].generation },
                                .bytes = facts.size,
                                .version = changed,
                            } };
                        },
                        // the close of a file that is not to be held
                        else => {
                            self.release(slot);
                            return .{ .failed = flight.fault.? };
                        },
                    }
                },
                .read => |r| {
                    if (failed) return .{ .failed = self.why(flight, cqe.err()) };
                    flight.moved += @intCast(cqe.res);
                    // a read that gives nothing is the file's end, and nothing else is: the
                    // file's length when it was opened is not trusted for it
                    if (cqe.res == 0 or flight.moved == r.into.len) return .{ .read = flight.moved };
                    // short of what was asked: asked on, unless it was given up or its file
                    // is being closed
                    if (flight.given_up) return .{ .failed = self.why(flight, .CANCELED) };
                    const held = self.opened(r.file) orelse return .{ .failed = .gone };
                    try self.queue();
                    _ = try self.io.read(word(id, .op), held.fd, .{ .buffer = r.into[flight.moved..] }, r.offset + flight.moved);
                    return null;
                },
                .write => |w| {
                    if (failed) return .{ .failed = self.why(flight, cqe.err()) };
                    // a write that takes nothing has no room to take it
                    if (cqe.res == 0) return .{ .failed = .no_space };
                    flight.moved += @intCast(cqe.res);
                    if (flight.moved == w.bytes.len) return .wrote;
                    if (flight.given_up) return .{ .failed = self.why(flight, .CANCELED) };
                    const held = self.opened(w.file) orelse return .{ .failed = .gone };
                    try self.queue();
                    _ = try self.io.write(word(id, .op), held.fd, w.bytes[flight.moved..], w.offset + flight.moved);
                    return null;
                },
                .close => |f| {
                    // let go whatever the kernel said: a descriptor is closed even when its
                    // close reports an error
                    self.release(f.slot);
                    return if (failed) .{ .failed = self.why(flight, cqe.err()) } else .ok;
                },
                .sync, .rename, .remove => return if (failed) .{ .failed = self.why(flight, cqe.err()) } else .ok,
                .list => unreachable, // no ring request is a list's
            }
        }

        /// An open that is not to be held: its descriptor is closed, and the op fails with
        /// `because` when the close has come back.
        fn undo(self: *Self, id: flights.Id, flight: *Flight, fd: i32, because: op.Fault) !?op.Done {
            flight.fault = because;
            flight.step = 2;
            try self.queue();
            _ = try self.io.close(word(id, .op), fd);
            return null;
        }

        /// Why an op failed. Whatever the kernel said of an op whose volume has left, the
        /// volume left: a pulled drive's file system answers every request with an error
        /// of its own choosing.
        fn why(self: *const Self, flight: *const Flight, e: linux.E) op.Fault {
            if (self.root[flight.volume.index()] == .absent) return .gone;
            // a request given up while the kernel waited in it comes back interrupted
            if (flight.given_up and e == .INTR) return .late;
            return fault(e);
        }

        fn giveUp(self: *Self, id: flights.Id) !void {
            if (self.flying.get(id)) |flight| if (flight.op == .list) {
                // a list is the helper's, which no ring request reaches: one not yet handed
                // over ends here, and one it has ends when it answers (`listed`)
                if (flight.step == 0) {
                    const who = flight.who;
                    const done: op.Done = .{ .failed = self.why(flight, .CANCELED) };
                    _ = self.flying.end(id);
                    self.put(.{ .done = .{ .who = who, .done = done } });
                }
                return;
            };
            try self.queue();
            _ = try self.io.cancel(word(id, .give_up), word(id, .op), 0);
        }

        /// Room for one more request: what is queued is handed to the kernel when the
        /// ring's own queue is full. Handing over does not wait.
        fn queue(self: *Self) !void {
            if (self.io.sq_ready() < self.io.sq.sqes.len) return;
            _ = try self.io.submit();
        }

        fn release(self: *Self, slot: usize) void {
            self.file[slot].held = .free;
            self.file[slot].generation +%= 1;
        }

        const Open = struct { volume: op.Volume, fd: i32, directory: bool };

        /// A file as held open, or null: never opened, closed since, or being closed.
        fn opened(self: *const Self, f: op.File) ?Open {
            if (f.slot >= shape.open) return null;
            const entry = &self.file[f.slot];
            if (entry.generation != f.generation) return null;
            return switch (entry.held) {
                .open => |held| .{ .volume = held.volume, .fd = held.fd, .directory = held.directory },
                .free, .opening, .closing, .remote => null,
            };
        }
    };
}

/// A path that names something under the root: the root itself is not renamed or removed.
fn named(path: op.Path) bool {
    return path.len != 0 and op.wellFormed(path);
}

/// The facts asked are the descriptor's own, not those of a path under it.
const at_empty_path = linux.AT.EMPTY_PATH;

const read_how = os.uring.beneath(.{ .ACCMODE = .RDONLY }, 0);
const write_new_how = os.uring.beneath(.{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true }, 0o644);
const directory_how = os.uring.beneath(.{ .ACCMODE = .RDONLY, .DIRECTORY = true }, 0);

/// How the kernel is asked to open, an access each: values that stay where they are, as a
/// ring's open asks of them.
fn how(access: op.Access) *const os.uring.How {
    return switch (access) {
        .read => &read_how,
        .write_new => &write_new_how,
        .write => unreachable, // refused of a drive at its submit
        .directory => &directory_how,
        .device => &read_how,
    };
}

const testing = std.testing;

test "the kernel's errors as faults: what a caller acts on is named, the rest is the volume failing" {
    try testing.expectEqual(op.Fault.not_found, fault(.NOENT));
    try testing.expectEqual(op.Fault.not_a_file, fault(.ISDIR));
    try testing.expectEqual(op.Fault.not_a_file, fault(.NOTDIR));
    try testing.expectEqual(op.Fault.no_space, fault(.NOSPC));
    try testing.expectEqual(op.Fault.read_only, fault(.ROFS));
    // a path that leaves the root, and one through a link
    try testing.expectEqual(op.Fault.refused, fault(.XDEV));
    try testing.expectEqual(op.Fault.refused, fault(.LOOP));
    try testing.expectEqual(op.Fault.late, fault(.CANCELED));
    try testing.expectEqual(op.Fault.gone, fault(.NODEV));
    try testing.expectEqual(op.Fault.failing, fault(.IO));
    try testing.expectEqual(op.Fault.failing, fault(.BADF));
}

test "a ring request's word carries the mark, which of an op's requests it is, and the op's id" {
    const id: flights.Id = .{ .slot = 7, .generation = 0xBEEF };
    const own = word(id, .op);
    try testing.expectEqual(mark, own & mark_mask);
    try testing.expectEqual(@as(u32, @bitCast(id)), @as(u32, @truncate(own)));
    try testing.expect(word(id, .give_up) != own);
    // a word of the thread's own never carries the mark
    try testing.expect(@as(u64, 0xD15C) & mark_mask != mark);
}
