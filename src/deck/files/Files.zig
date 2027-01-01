//! The files a thread has in hand, and the ops in flight on them: where an `Op` becomes a
//! request on the thread's ring and a completion becomes a `Done`. The one place the
//! program asks a volume for anything. It never waits: `submit` queues a request and
//! returns, the thread hands each completion it took from its ring to `completed`, and takes
//! every op's result, a drive's or a peer's, from `take`.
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
const op = core.files.op;
const flights = core.files.flights;
const peer_volume = core.files.peer;
const dir = @import("dir.zig");

const ninep_link = core.ninep.link;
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
    /// session has stopped answering and ends (core's `files.peer`).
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
            /// A peer's file, as its session names it.
            remote: struct { volume: op.Volume, held: peer_volume.Held },
        };

        /// Another device's session as a volume: core's, its ops named as this table names them.
        const Peer = peer_volume.Peer(flights.Id, .{ .files = shape.peer.files, .requests = shape.peer.requests, .msize = shape.peer.msize, .flush_within_ns = shape.peer.flush_within_ns });
        /// It, with what of its socket is in flight. The caller's, placed once and not moved
        /// while its volume is attached: the ring reads and writes its buffers.
        pub const Link = struct {
            peer: Peer = .{},
            fd: i32 = -1,
            volume: op.Volume = .of(0),
            sending: bool = false,
            receiving: bool = false,
        };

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
        /// What waits to be taken.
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
                was.peer.peer.link.closed();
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
            link.peer.begin(ours, proof, random, asked);
            self.root[volume.index()] = .{ .peer = link };
            self.links[volume.index()] = link;
            self.flying.limit[volume.index()] = shape.peer.requests;
        }

        /// Each peer's socket handed what it waits for: the bytes its session has to send,
        /// and a receive. Called by the thread every turn.
        pub fn pump(self: *Self) !void {
            for (&self.links, 0..) |maybe, v| {
                const link = maybe orelse continue;
                const attached = self.root[v] == .peer;
                if (attached and !link.sending) {
                    if (link.peer.link.pending()) |bytes| {
                        try self.queue();
                        _ = try self.io.send(linkWord(link.volume, .send), link.fd, bytes, linux.MSG.NOSIGNAL);
                        link.sending = true;
                    }
                }
                if (attached and !link.receiving) {
                    const space = link.peer.link.space();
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

        /// What waits to be taken: each op's result, and a peer's news. The thread takes until
        /// null after each completion it hands over, and once a turn for what came by none (an
        /// op given up, a list the helper answered).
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
                    if (cqe.res < 0) link.peer.link.closed() else link.peer.link.sent(@intCast(cqe.res));
                },
                .receive => {
                    link.receiving = false;
                    if (cqe.res <= 0) link.peer.link.closed() else link.peer.link.arrived(@intCast(cqe.res));
                },
                .op, .give_up => unreachable,
            }
            if (self.root[v] == .peer) self.drain(link);
        }

        /// Everything a peer has to say, turned into results and news: called after whatever
        /// may give it something to say.
        fn drain(self: *Self, link: *Link) void {
            while (true) switch (link.peer.next()) {
                .none => return,
                .opened => |server| self.put(.{ .told = .{ .opened = .{ .volume = link.volume, .server = server } } }),
                .done => |d| self.peerDone(d.id, d.result),
                .ended => |reason| {
                    self.root[link.volume.index()] = .absent;
                    // what it has in flight on its socket ends at once
                    if (link.sending or link.receiving) os.net.shutdown(link.fd);
                    self.put(.{ .told = .{ .ended = .{ .volume = link.volume, .why = reason } } });
                    return;
                },
            };
        }

        /// A peer's op ended: its file's entry filled, moved on or freed, and its result put.
        fn peerDone(self: *Self, id: flights.Id, result: peer_volume.Result) void {
            const flight = self.flying.end(id).?;
            switch (flight.op) {
                .open => if (result != .opened) self.release(self.filling[id.slot]),
                .close => |f| self.release(f.slot),
                else => {},
            }
            self.put(.{ .done = .{ .who = flight.who, .done = switch (result) {
                .opened => |o| opened: {
                    const slot = self.filling[id.slot];
                    self.file[slot].held = .{ .remote = .{ .volume = flight.volume, .held = o.held } };
                    break :opened .{ .opened = .{ .file = .{ .slot = slot, .generation = self.file[slot].generation }, .bytes = o.bytes, .version = o.version } };
                },
                .read => |n| .{ .read = n },
                .listed => |l| listed: {
                    self.file[flight.op.list.file.slot].held.remote.held.next = l.next;
                    break :listed .{ .listed = l.bytes };
                },
                .wrote => .wrote,
                .ok => .ok,
                .failed => |why_not| failed: {
                    if (why_not == .gone) self.left += 1;
                    break :failed .{ .failed = why_not };
                },
            } } });
        }

        /// A peer's op given up: it has failed `late` when this returns. False for an op that
        /// is not a peer's.
        fn lateOnPeer(self: *Self, id: flights.Id, now_ns: u64) bool {
            const flight = self.flying.get(id) orelse return false;
            const link = switch (self.root[flight.volume.index()]) {
                .peer => |l| l,
                else => return false,
            };
            link.peer.late(id, .from(now_ns));
            self.drain(link);
            return true;
        }

        /// A file opened on a peer, as its session names it, or null.
        fn remoteOf(self: *const Self, f: op.File) ?struct { op.Volume, ?peer_volume.Held } {
            if (f.slot >= shape.open) return null;
            const entry = &self.file[f.slot];
            if (entry.generation != f.generation) return null;
            return switch (entry.held) {
                .remote => |remote| .{ remote.volume, remote.held },
                else => null,
            };
        }

        /// An op asked of a peer, or null when the op is not of one.
        fn submitPeer(self: *Self, asked: op.Op, who: Who, deadline_ns: u64) ?Submit {
            const volume: op.Volume, const held: ?peer_volume.Held = switch (asked) {
                .open => |o| if (self.root[o.volume.index()] == .peer) .{ o.volume, null } else return null,
                .remove => |r| if (self.root[r.volume.index()] == .peer) .{ r.volume, null } else return null,
                .read => |r| self.remoteOf(r.file) orelse return null,
                .list => |l| self.remoteOf(l.file) orelse return null,
                .write => |w| self.remoteOf(w.file) orelse return null,
                .sync, .close => |f| self.remoteOf(f) orelse return null,
            };
            const link = switch (self.root[volume.index()]) {
                .peer => |l| l,
                else => return self.goneFrom(asked),
            };
            // a place for the file an open will hold, before anything is in flight
            const slot: usize = if (asked != .open) 0 else for (&self.file, 0..) |*f, i| {
                if (f.held == .free) break i;
            } else return .full;
            const id = switch (self.flying.begin(.{ .who = who, .op = asked, .volume = volume, .deadline_ns = deadline_ns })) {
                .flying => |id| id,
                .full => return .full,
            };
            const submitted = link.peer.submit(id, asked, held);
            if (submitted != .flying) _ = self.flying.end(id);
            switch (submitted) {
                .flying => {},
                .full => return .full,
                .refused => |why_not| return if (why_not == .gone) self.goneFrom(asked) else .{ .refused = why_not },
            }
            switch (asked) {
                .open => {
                    self.file[slot].held = .{ .opening = .{ .volume = volume, .fd = null } };
                    self.filling[id.slot] = @intCast(slot);
                },
                .close => |f| self.file[f.slot].held = .{ .closing = .{ .volume = volume, .fd = -1 } },
                else => {},
            }
            return .flying;
        }

        /// An op of a session that has ended. A file of it is let go here: there is nobody to
        /// tell.
        fn goneFrom(self: *Self, asked: op.Op) Submit {
            if (asked == .close) self.release(asked.close.slot);
            return .{ .refused = .gone };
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
                    // what may is the packs' to bring with their own rules. A volume that left is
                    // gone to this too: a play's line for a desktop is then kept, not forgotten
                    if (o.access == .write) return .{ .refused = if (self.root[o.volume.index()] == .absent) .gone else .refused };
                    volume = o.volume;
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
                .remove => |r| {
                    try self.queue();
                    _ = try self.io.unlinkat(tag, under, r.path.ptr, 0);
                },
            }
            return .flying;
        }

        /// A completion the thread took from the ring. False when it is the thread's own and
        /// not of a file's op; else what came of it, if anything yet, waits to be taken.
        pub fn completed(self: *Self, cqe: linux.io_uring_cqe) !bool {
            if (cqe.user_data & mark_mask != mark) return false;
            const part: Part = @fromBackingInt(@as(u8, @truncate(cqe.user_data >> 32)));
            if (part == .send or part == .receive) {
                self.linkCompleted(cqe, part);
                return true;
            }
            // the completion of a giving up, or an op that goes on, has nothing to say
            if (@as(u8, @truncate(cqe.user_data >> 32)) != @backingInt(Part.op)) return true;
            const id: flights.Id = @bitCast(@as(u32, @truncate(cqe.user_data)));
            const flight = self.flying.get(id) orelse return true;
            const done = (try self.next(id, flight, cqe)) orelse return true;
            const who = flight.who;
            _ = self.flying.end(id);
            self.put(.{ .done = .{ .who = who, .done = done } });
            return true;
        }

        /// Give up every op past its deadline. Its result still comes, as `late` unless
        /// the kernel had finished it.
        pub fn overdue(self: *Self, now_ns: u64) !void {
            while (self.flying.overdue(now_ns)) |id| {
                self.late += 1;
                if (self.lateOnPeer(id, now_ns)) continue;
                try self.giveUp(id);
            }
            // and a flush of a peer's that was not answered in its time ends its session
            for (self.links) |maybe| if (maybe) |link| {
                link.peer.overdue(.from(now_ns));
                self.drain(link);
            };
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
            for (self.links) |maybe| if (maybe) |link| if (link.peer.wake()) |at| {
                soon = if (soon) |s| @min(s, at.value()) else at.value();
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
                            return .{ .opened = .{
                                .file = .{ .slot = @intCast(slot), .generation = self.file[slot].generation },
                                .bytes = facts.size,
                                .version = op.versionOf(facts.mtime.sec),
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
                .sync, .remove => return if (failed) .{ .failed = self.why(flight, cqe.err()) } else .ok,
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

/// A path that names something under the root: the root itself is not removed.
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
