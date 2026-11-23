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
const op = @import("op.zig");
const flights = @import("Flights.zig");

const linux = std.os.linux;

pub const Shape = struct {
    /// Ops in flight at once, of every volume.
    flights: u16,
    volumes: u8,
    /// Files held open at once.
    open: u16,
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
        };

        /// An entry of the files' table.
        const Held = union(enum) {
            free,
            /// Its open is in flight: `fd` once the kernel has given one.
            opening: struct { volume: op.Volume, fd: ?i32 },
            open: struct { volume: op.Volume, fd: i32 },
            /// Its close is in flight: no more is asked of it.
            closing: struct { volume: op.Volume, fd: i32 },
        };

        io: *linux.IoUring,
        flying: Table = .{},
        root: [shape.volumes]Root = @splat(.absent),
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
            self.root[volume.index()] = .absent;
            while (self.flying.leaving(volume)) |id| {
                self.left += 1;
                try self.giveUp(id);
            }
            return switch (was) {
                .absent => null,
                .drive => |fd| fd,
            };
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
            // which volume, which descriptor, and whether it may be asked at all
            var volume: op.Volume = undefined;
            var fd: i32 = undefined;
            switch (asked) {
                .open => |o| {
                    if (!op.wellFormed(o.path)) return .{ .refused = .refused };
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
                    volume, fd = .{ held.volume, held.fd };
                },
            }
            const dir: i32 = switch (self.root[volume.index()]) {
                .drive => |root_fd| root_fd,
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
                    try os.uring.openBeneath(self.io, tag, dir, path, how(o.access));
                    self.file[slot].held = .{ .opening = .{ .volume = volume, .fd = null } };
                    self.filling[id.slot] = @intCast(slot);
                },
                .read => |r| {
                    try self.queue();
                    _ = try self.io.read(tag, fd, .{ .buffer = r.into }, r.offset);
                },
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
                    _ = try self.io.renameat(tag, dir, r.from.ptr, dir, r.to.ptr, 0);
                },
                .remove => |r| {
                    try self.queue();
                    _ = try self.io.unlinkat(tag, dir, r.path.ptr, 0);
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
                try self.giveUp(id);
            }
        }

        /// Whether nothing of a volume is in hand: no op of it in flight, no file of it open.
        /// A volume that is leaving may be let go of when this is so.
        pub fn quiet(self: *const Self, volume: op.Volume) bool {
            if (self.flying.in_volume[volume.index()] != 0) return false;
            for (&self.file) |*entry| {
                const of: op.Volume = switch (entry.held) {
                    .free => continue,
                    .opening => |held| held.volume,
                    .open => |held| held.volume,
                    .closing => |held| held.volume,
                };
                if (of == volume) return false;
            }
            return true;
        }

        /// The soonest deadline among what is in flight, for the thread's wait.
        pub fn soonest(self: *const Self) ?u64 {
            return self.flying.soonest();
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
                                .directory => is_directory,
                                .device => is_device,
                            };
                            if (!as_asked) return try self.undo(id, flight, fd, .not_a_file);
                            held.* = .{ .open = .{ .volume = flight.volume, .fd = fd } };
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

        const Open = struct { volume: op.Volume, fd: i32 };

        /// A file as held open, or null: never opened, closed since, or being closed.
        fn opened(self: *const Self, f: op.File) ?Open {
            if (f.slot >= shape.open) return null;
            const entry = &self.file[f.slot];
            if (entry.generation != f.generation) return null;
            return switch (entry.held) {
                .open => |held| .{ .volume = held.volume, .fd = held.fd },
                .free, .opening, .closing => null,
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
